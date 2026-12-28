//
//  HJDNSCookieIsolation.m
//  HJNetwork
//

#import "HJDNSCookieIsolation.h"
#import "HJCredentialChallenge.h"
#import <objc/runtime.h>

static NSString *const kHJDNSCookieLogicalURLKey = @"com.hj.dns.cookie.logicalURL";
static NSString *const kHJDNSCookieOriginalHeaderKey = @"com.hj.dns.cookie.originalHeader";
static const char kHJDNSCookieTaskContextKey;

@interface HJDNSCookieTaskContext : NSObject
@property (nonatomic, copy, nullable) NSURL *logicalURL;
@property (nonatomic, copy, nullable) NSString *originalCookieHeader;
@property (nonatomic, weak, nullable) NSURLResponse *lastStoredResponse;
@end

@implementation HJDNSCookieTaskContext
@end

static NSNumber *HJDNSEffectivePort(NSURL *URL) {
    if (URL.port) return URL.port;
    return [URL.scheme caseInsensitiveCompare:@"https"] == NSOrderedSame ? @443 : @80;
}

static BOOL HJDNSSameOrigin(NSURL * _Nullable first, NSURL * _Nullable second) {
    return first.host.length > 0 && second.host.length > 0 &&
           first.scheme.length > 0 && second.scheme.length > 0 &&
           [first.host caseInsensitiveCompare:second.host] == NSOrderedSame &&
           [first.scheme caseInsensitiveCompare:second.scheme] == NSOrderedSame &&
           [HJDNSEffectivePort(first) isEqual:HJDNSEffectivePort(second)];
}

/// Keeps the host/port of `logicalBase` and takes the rest from `rewrittenURL`. The scheme too: whether a cookie may be
/// sent or stored depends on the connection that is really used, and a Secure one must not go over http.
static NSURL *HJDNSCombineLogicalBaseWithURL(NSURL *logicalBase, NSURL * _Nullable rewrittenURL) {
    if (!rewrittenURL) return logicalBase;
    NSURLComponents *logical = [NSURLComponents componentsWithURL:logicalBase resolvingAgainstBaseURL:YES];
    NSURLComponents *actual = [NSURLComponents componentsWithURL:rewrittenURL resolvingAgainstBaseURL:YES];
    if (!logical || !actual) return logicalBase;
    if (actual.scheme) logical.scheme = actual.scheme;
    logical.percentEncodedPath = actual.percentEncodedPath;
    logical.percentEncodedQuery = actual.percentEncodedQuery;
    logical.percentEncodedFragment = actual.percentEncodedFragment;
    return logical.URL ?: logicalBase;
}

static NSSet<NSString *> *HJDNSCookieNamesInHeader(NSString * _Nullable header) {
    if (header.length == 0) return [NSSet set];
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (NSString *part in [header componentsSeparatedByString:@";"]) {
        NSRange eq = [part rangeOfString:@"="];
        if (eq.location == NSNotFound) continue;
        NSString *name = [[part substringToIndex:eq.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (name.length > 0) [names addObject:name];
    }
    return names;
}

/// The session adds this one to a request without a Cookie header, and then none of the storage
static BOOL HJDNSSessionHasCookieHeader(NSURLSessionConfiguration * _Nullable configuration) {
    for (id header in configuration.HTTPAdditionalHeaders) {
        if ([[header description] caseInsensitiveCompare:@"Cookie"] == NSOrderedSame) return YES;
    }
    return NO;
}

static void HJDNSApplyCookiesToRequest(NSMutableURLRequest *request,
                                       NSURL *logicalURL,
                                       NSString * _Nullable callerCookieHeader,
                                       NSURLSessionConfiguration * _Nullable configuration) {
    if (!callerCookieHeader && HJDNSSessionHasCookieHeader(configuration)) return;
    // Always start from caller's original Cookie header so redirects/retries never carry stale injected cookies.
    [request setValue:callerCookieHeader forHTTPHeaderField:@"Cookie"];
    if (!configuration || !configuration.HTTPShouldSetCookies || !configuration.HTTPCookieStorage) return;

    NSArray<NSHTTPCookie *> *cookies = [configuration.HTTPCookieStorage cookiesForURL:logicalURL];
    if (cookies.count == 0) return;

    if (callerCookieHeader.length > 0) {
        NSSet<NSString *> *existingNames = HJDNSCookieNamesInHeader(callerCookieHeader);
        NSMutableArray<NSHTTPCookie *> *filtered = [NSMutableArray arrayWithCapacity:cookies.count];
        for (NSHTTPCookie *cookie in cookies) {
            if (![existingNames containsObject:cookie.name]) {
                [filtered addObject:cookie];
            }
        }
        cookies = filtered;
    }
    if (cookies.count == 0) return;

    NSDictionary<NSString *, NSString *> *fields = [NSHTTPCookie requestHeaderFieldsWithCookies:cookies];
    NSString *injected = fields[@"Cookie"];
    if (injected.length == 0) return;

    if (callerCookieHeader.length > 0) {
        [request setValue:[NSString stringWithFormat:@"%@; %@", callerCookieHeader, injected] forHTTPHeaderField:@"Cookie"];
    } else {
        [request setValue:injected forHTTPHeaderField:@"Cookie"];
    }
}

static void HJDNSStoreResponseCookies(NSURLResponse * _Nullable response,
                                      NSURL * _Nullable logicalURL,
                                      NSURLSessionConfiguration * _Nullable configuration) {
    if (!logicalURL || ![response isKindOfClass:[NSHTTPURLResponse class]]) return;
    if (!configuration || !configuration.HTTPShouldSetCookies || !configuration.HTTPCookieStorage) return;
    if (configuration.HTTPCookieAcceptPolicy == NSHTTPCookieAcceptPolicyNever) return;

    NSHTTPURLResponse *httpResponse = (NSHTTPURLResponse *)response;
    NSDictionary *headerFields = httpResponse.allHeaderFields;
    if (headerFields.count == 0) return;

    NSArray<NSHTTPCookie *> *cookies = [NSHTTPCookie cookiesWithResponseHeaderFields:headerFields forURL:logicalURL];
    if (cookies.count > 0) {
        [configuration.HTTPCookieStorage setCookies:cookies forURL:logicalURL mainDocumentURL:logicalURL];
    }
}

BOOL HJDNSDidRewriteHostToIP(NSURL * _Nullable originalURL, NSURL * _Nullable rewrittenURL) {
    NSString *origHost = originalURL.host;
    NSString *newHost = rewrittenURL.host;
    if (origHost.length == 0 || newHost.length == 0) return NO;
    if ([origHost caseInsensitiveCompare:newHost] == NSOrderedSame) return NO;
    return [HJCredentialChallenge isIPAddress:newHost];
}

BOOL HJDNSCookieMarkRequest(NSMutableURLRequest *request, NSURL * _Nullable originalURL) {
    if (!request || !originalURL) return NO;
    if ([NSURLProtocol propertyForKey:kHJDNSCookieLogicalURLKey inRequest:request]) return YES;
    if (!request.HTTPShouldHandleCookies) return NO;
    if (!HJDNSDidRewriteHostToIP(originalURL, request.URL)) return NO;

    NSURL *effectiveLogical = HJDNSCombineLogicalBaseWithURL(originalURL, request.URL);
    NSString *callerCookie = [request valueForHTTPHeaderField:@"Cookie"];
    [NSURLProtocol setProperty:effectiveLogical forKey:kHJDNSCookieLogicalURLKey inRequest:request];
    [NSURLProtocol setProperty:(callerCookie ?: @"") forKey:kHJDNSCookieOriginalHeaderKey inRequest:request];
    request.HTTPShouldHandleCookies = NO;
    return YES;
}

void HJDNSCookieInjectForMarkedRequest(NSMutableURLRequest *request, NSURLSessionConfiguration * _Nullable configuration) {
    if (!request) return;
    NSURL *logicalURL = [NSURLProtocol propertyForKey:kHJDNSCookieLogicalURLKey inRequest:request];
    if (![logicalURL isKindOfClass:[NSURL class]]) return;

    NSString *storedHeader = [NSURLProtocol propertyForKey:kHJDNSCookieOriginalHeaderKey inRequest:request];
    NSString *callerCookie = ([storedHeader isKindOfClass:[NSString class]] && storedHeader.length > 0) ? storedHeader : nil;
    HJDNSApplyCookiesToRequest(request, logicalURL, callerCookie, configuration);
}

BOOL HJDNSCookiePrepareRequest(NSMutableURLRequest *request,
                               NSURL * _Nullable originalURL,
                               NSURLSessionConfiguration * _Nullable configuration) {
    if (!HJDNSCookieMarkRequest(request, originalURL)) return NO;
    HJDNSCookieInjectForMarkedRequest(request, configuration);
    return YES;
}

NSURL * _Nullable HJDNSCookieLogicalURLForRequest(NSURLRequest * _Nullable request) {
    if (!request) return nil;
    id value = [NSURLProtocol propertyForKey:kHJDNSCookieLogicalURLKey inRequest:request];
    return [value isKindOfClass:[NSURL class]] ? value : nil;
}

void HJDNSCookieAttachToTask(NSURLSessionTask * _Nullable task, NSURLRequest * _Nullable request) {
    if (!task || !request) return;
    NSURL *logicalURL = HJDNSCookieLogicalURLForRequest(request);
    if (!logicalURL) return;

    NSString *storedHeader = [NSURLProtocol propertyForKey:kHJDNSCookieOriginalHeaderKey inRequest:request];
    HJDNSCookieTaskContext *context = [HJDNSCookieTaskContext new];
    context.logicalURL = logicalURL;
    context.originalCookieHeader = ([storedHeader isKindOfClass:[NSString class]] && storedHeader.length > 0) ? storedHeader : nil;
    objc_setAssociatedObject(task, &kHJDNSCookieTaskContextKey, context, OBJC_ASSOCIATION_RETAIN);
}

NSURL * _Nullable HJDNSCookieLogicalURLForTask(NSURLSessionTask * _Nullable task) {
    if (!task) return nil;
    HJDNSCookieTaskContext *context = objc_getAssociatedObject(task, &kHJDNSCookieTaskContextKey);
    if (!context) return nil;
    @synchronized (context) {
        return context.logicalURL;
    }
}

void HJDNSCookieStoreResponseForTask(NSURLSessionTask * _Nullable task,
                                     NSURLResponse * _Nullable response,
                                     NSURLSessionConfiguration * _Nullable configuration) {
    if (!task || !response) return;
    HJDNSCookieTaskContext *context = objc_getAssociatedObject(task, &kHJDNSCookieTaskContextKey);
    if (!context) return;

    NSURL *logicalURL = nil;
    @synchronized (context) {
        if (!context.logicalURL || context.lastStoredResponse == response) return;
        logicalURL = context.logicalURL;
        context.lastStoredResponse = response;
    }
    HJDNSStoreResponseCookies(response, logicalURL, configuration);
}

NSURLRequest *HJDNSCookieHandleRedirectForTask(NSURLSessionTask * _Nullable task,
                                               NSURLResponse * _Nullable response,
                                               NSURLRequest *newRequest,
                                               NSURLSessionConfiguration * _Nullable configuration) {
    if (!task || !newRequest) return newRequest;
    HJDNSCookieTaskContext *context = objc_getAssociatedObject(task, &kHJDNSCookieTaskContextKey);
    if (!context) return newRequest;

    // 1. Store cookies from the 3xx response under the current logical URL.
    HJDNSCookieStoreResponseForTask(task, response, configuration);

    NSURL *currentLogical = nil;
    NSString *callerCookie = nil;
    @synchronized (context) {
        currentLogical = context.logicalURL;
        callerCookie = context.originalCookieHeader;
    }
    if (!currentLogical) return newRequest;

    NSURL *fromURL = response.URL ?: task.currentRequest.URL;
    NSMutableURLRequest *redirect = [newRequest mutableCopy];
    if (HJDNSSameOrigin(fromURL, newRequest.URL)) {
        // Same IP endpoint (e.g. relative redirect): keep logical-URL isolation with updated path/query.
        NSURL *nextLogical = HJDNSCombineLogicalBaseWithURL(currentLogical, newRequest.URL);
        @synchronized (context) {
            context.logicalURL = nextLogical;
        }
        [NSURLProtocol setProperty:nextLogical forKey:kHJDNSCookieLogicalURLKey inRequest:redirect];
        [NSURLProtocol setProperty:(callerCookie ?: @"") forKey:kHJDNSCookieOriginalHeaderKey inRequest:redirect];
        redirect.HTTPShouldHandleCookies = NO;
        HJDNSApplyCookiesToRequest(redirect, nextLogical, callerCookie, configuration);
    } else {
        // Redirecting away from the IP endpoint: stop manual isolation and let NSURLSession handle the new host.
        @synchronized (context) {
            context.logicalURL = nil;
            context.originalCookieHeader = nil;
        }
        [NSURLProtocol removePropertyForKey:kHJDNSCookieLogicalURLKey inRequest:redirect];
        [NSURLProtocol removePropertyForKey:kHJDNSCookieOriginalHeaderKey inRequest:redirect];
        [redirect setValue:callerCookie forHTTPHeaderField:@"Cookie"];
        redirect.HTTPShouldHandleCookies = YES;
    }
    return redirect;
}

void HJDNSCookieRestoreRequestForClientRedirect(NSMutableURLRequest *redirectRequest,
                                                NSURLRequest * _Nullable originalRequest) {
    if (!redirectRequest) return;
    NSURLRequest *source = HJDNSCookieLogicalURLForRequest(redirectRequest) ? redirectRequest : originalRequest;
    if (!HJDNSCookieLogicalURLForRequest(source)) return;

    NSString *storedHeader = [NSURLProtocol propertyForKey:kHJDNSCookieOriginalHeaderKey inRequest:source];
    NSString *callerCookie = ([storedHeader isKindOfClass:[NSString class]] && storedHeader.length > 0) ? storedHeader : nil;
    [NSURLProtocol removePropertyForKey:kHJDNSCookieLogicalURLKey inRequest:redirectRequest];
    [NSURLProtocol removePropertyForKey:kHJDNSCookieOriginalHeaderKey inRequest:redirectRequest];
    [redirectRequest setValue:callerCookie forHTTPHeaderField:@"Cookie"];
    redirectRequest.HTTPShouldHandleCookies = YES;
}
