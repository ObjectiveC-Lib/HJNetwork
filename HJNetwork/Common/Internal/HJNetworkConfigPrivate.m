//
//  HJNetworkConfigPrivate.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJNetworkConfigPrivate.h"
#import "HJDNSCookieIsolation.h"
#include <limits.h>
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import "HJDNSNode.h"
#import "HJNetworkConfig.h"
#import "HJNetworkLog.h"
#import "HJChallengeAnswer.h"
#import <CommonCrypto/CommonDigest.h>

void HJNetworkSetupManager(AFHTTPSessionManager *manager, HJNetworkConfig *config) {
    // Not with the setter of AFHTTPSessionManager: it throws for certificate pinning if the base URL is not https,
    // but requests can have their own URL.
    IMP setter = [AFURLSessionManager instanceMethodForSelector:@selector(setSecurityPolicy:)];
    ((void (*)(id, SEL, AFSecurityPolicy *))setter)(manager, @selector(setSecurityPolicy:), config.securityPolicy);
    HJURLSessionTaskAuthenticationChallengeBlock handler = config.sessionAuthenticationChallengeHandler;
    // AFNetworking throws for an invalid result, and waits if the handler drops its block
    [manager setAuthenticationChallengeHandler:handler ? ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge,
                                                             void (^completionHandler)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) {
        return HJNetworkAskChallengeHandler(handler, session, task, challenge, completionHandler);
    } : nil];
    [manager setTaskDidFinishCollectingMetricsBlock:config.collectingMetricsBlock];
}

HJDNSNode *HJNetworkDNSNode(HJNetworkConfig *config, NSString *URLString) {
    HJDNSNodeBlock block = config.useDNS ? config.dnsNodeBlock : nil;
    return block && URLString ? block(URLString) : nil;
}

NSURL *HJNetworkURLOfNode(HJDNSNode *node) {
    if (node.url.length == 0) return nil;
    NSURL *URL = [NSURL URLWithString:node.url];
    NSString *scheme = URL.scheme.lowercaseString;
    if (URL.host.length > 0 && ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) return URL;
    HJLog(nil, @"The DNS node %@ is not an http or https URL with a host, the original URL is used", node.url);
    return nil;
}

static NSNumber *HJPortOfURL(NSURL *URL) {
    if (URL.port) return URL.port;
    return [URL.scheme caseInsensitiveCompare:@"https"] == NSOrderedSame ? @443 : @80;
}

BOOL HJNetworkIsSameServer(NSURL *one, NSURL *two) {
    return one.host && two.host && [one.host caseInsensitiveCompare:two.host] == NSOrderedSame &&
           one.scheme && two.scheme && [one.scheme caseInsensitiveCompare:two.scheme] == NSOrderedSame &&
           [HJPortOfURL(one) isEqual:HJPortOfURL(two)];
}

/// What a request had before the node: a dictionary with the keys below. Properties are kept by the task, its redirects and its
/// resume data.
static NSString *const HJIsolationProperty = @"com.hj.dns.URLCache";
static NSString *const HJIsolationPolicy = @"policy";       ///< The cache policy
static NSString *const HJIsolationLogicalURL = @"logical";  ///< With the parameters; missing if it is not certain
static NSString *const HJIsolationSentURL = @"sent";        ///< The URL and the Host header that belong to HJIsolationLogicalURL
static NSString *const HJIsolationSentHost = @"host";
static NSString *const HJIsolationSamePath = @"samePath";   ///< Whether only the server was replaced, so that paths of the node are those of the domain

BOOL HJNetworkCanUseNode(NSURLRequestCachePolicy cachePolicy, NSURLSessionConfiguration *configuration) {
    if (cachePolicy == NSURLRequestUseProtocolCachePolicy) cachePolicy = configuration.requestCachePolicy;
    return cachePolicy != NSURLRequestReturnCacheDataDontLoad;
}

static NSDictionary *HJIsolationOfRequest(NSURLRequest *request) {
    return request ? [NSURLProtocol propertyForKey:HJIsolationProperty inRequest:request] : nil;
}

static BOOL HJIsSameURL(NSURL *one, NSURL *two) {
    if (!HJNetworkIsSameServer(one, two)) return NO;
    NSURLComponents *first = [NSURLComponents componentsWithURL:one resolvingAgainstBaseURL:YES];
    NSURLComponents *second = [NSURLComponents componentsWithURL:two resolvingAgainstBaseURL:YES];
    NSString *path = first.percentEncodedPath.length ? first.percentEncodedPath : @"/";
    return [path isEqualToString:second.percentEncodedPath.length ? second.percentEncodedPath : @"/"] &&
           (first.percentEncodedQuery == second.percentEncodedQuery || [first.percentEncodedQuery isEqualToString:second.percentEncodedQuery ?: @""]);
}

/// `logicalURL` with the parameters that were added to `nodeURL`; nil if they can't be told
static NSString *HJLogicalURLWithParameters(NSURL *logicalURL, NSURL *nodeURL, NSURL *sentURL) {
    NSString *sent = sentURL.absoluteString, *node = nodeURL.absoluteString;
    if (!logicalURL || !node || ![sent hasPrefix:node]) return nil;
    NSString *added = [sent substringFromIndex:node.length];
    if (added.length == 0) return logicalURL.absoluteString;
    if (![added hasPrefix:@"?"] && ![added hasPrefix:@"&"]) return nil;
    // As AFNetworking adds them
    return [logicalURL.absoluteString stringByAppendingFormat:logicalURL.query ? @"&%@" : @"?%@", [added substringFromIndex:1]];
}

/// The URL of a host, which can have a port. A domain can be written with percent encoding; in an IPv6 address % is that of the zone.
static NSURL *HJURLOfHost(NSString *host, NSString *scheme) {
    NSString *plain = [host hasPrefix:@"["] ? host : host.stringByRemovingPercentEncoding ?: host;
    return [NSURL URLWithString:[NSString stringWithFormat:@"%@://%@", scheme, plain]];
}

/// Unlike the `host` of NSURL, that of its components is the same for all the ways to write a domain, also with Punycode. Not
/// -caseInsensitiveCompare:, for which faß.test is fass.test, another domain.
static BOOL HJIsSameDomain(NSURL *one, NSURL *two) {
    NSString *first = [NSURLComponents componentsWithURL:one resolvingAgainstBaseURL:YES].host;
    NSString *second = [NSURLComponents componentsWithURL:two resolvingAgainstBaseURL:YES].host;
    return first && second && [first.lowercaseString isEqualToString:second.lowercaseString];
}

/// Whether the `host` of a node, which can have a port, names another server than the URL. NO without a host.
static BOOL HJIsOtherHost(NSString *host, NSURL *URL) {
    if (host.length == 0 || !URL) return NO;
    NSURL *named = HJURLOfHost(host, URL.scheme);
    return !named || !HJIsSameDomain(named, URL) || ![HJPortOfURL(named) isEqual:HJPortOfURL(URL)];
}

BOOL HJNetworkIsDomainInUserName(NSURL *URL, NSString *nodeHost) {
    if (nodeHost.length == 0 || URL.user.length == 0 || URL.password) return NO;
    NSURL *named = HJURLOfHost(nodeHost, @"http"), *user = HJURLOfHost(URL.user, @"http");
    return named && user && HJIsSameDomain(named, user);
}

void HJNetworkIsolateURLCache(NSMutableURLRequest *request, NSURL *logicalURL, NSURL *nodeURL, NSString *nodeHost) {
    if (HJIsolationOfRequest(request)) return;
    BOOL isSamePath = [(request.URL.path ?: @"") isEqualToString:logicalURL.path ?: @""];
    BOOL isSameURL = HJNetworkIsSameServer(request.URL, logicalURL) && isSamePath, isOtherHost = HJIsOtherHost(nodeHost, logicalURL);
    if (isSameURL && !isOtherHost) return;
    // The original URL does not name the domain, or only as its user name
    if (isOtherHost && (isSameURL || HJNetworkIsDomainInUserName(logicalURL, nodeHost))) logicalURL = nil;
    NSURLRequestCachePolicy policy = request.cachePolicy;
    NSMutableDictionary *isolation = [NSMutableDictionary dictionary];
    isolation[HJIsolationPolicy] = @(policy);
    isolation[HJIsolationLogicalURL] = HJLogicalURLWithParameters(logicalURL, nodeURL, request.URL);
    isolation[HJIsolationSentURL] = request.URL.absoluteString;
    isolation[HJIsolationSentHost] = [request valueForHTTPHeaderField:@"Host"];
    isolation[HJIsolationSamePath] = @(isSamePath);
    [NSURLProtocol setProperty:isolation forKey:HJIsolationProperty inRequest:request];
    if (policy != NSURLRequestReloadIgnoringLocalAndRemoteCacheData) request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
}

void HJNetworkRestoreURLCache(NSMutableURLRequest *request) {
    NSDictionary *isolation = HJIsolationOfRequest(request);
    if (!isolation) return;
    [NSURLProtocol removePropertyForKey:HJIsolationProperty inRequest:request];
    request.cachePolicy = [isolation[HJIsolationPolicy] unsignedIntegerValue];
}

BOOL HJNetworkIsURLCacheIsolated(NSURLSessionTask *task) {
    return HJIsolationOfRequest(task.currentRequest ?: task.originalRequest) != nil;
}

/// The original URL of a request to a node, nil if it is not certain
static NSURL *HJLogicalURLOfRequest(NSURL *URL, NSString *host, NSDictionary *isolation) {
    NSString *logical = isolation[HJIsolationLogicalURL], *sentHost = isolation[HJIsolationSentHost];
    // The app can have changed either in a redirect
    if (!logical || !HJIsSameURL(URL, [NSURL URLWithString:isolation[HJIsolationSentURL]])) return nil;
    if (host != sentHost && ![host isEqualToString:sentHost ?: @""]) return nil;
    return [NSURL URLWithString:logical];
}

static BOOL HJVariesWithEverything(NSURLResponse *response) {
    if (![response isKindOfClass:NSHTTPURLResponse.class]) return NO;
    for (NSString *name in [[(NSHTTPURLResponse *)response valueForHTTPHeaderField:@"Vary"] componentsSeparatedByString:@","]) {
        if ([[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] isEqualToString:@"*"]) return YES;
    }
    return NO;
}

NSCachedURLResponse *HJNetworkCacheResponse(NSURLSession *session, NSURLSessionDataTask *task, NSCachedURLResponse *response) {
    if (!HJNetworkIsURLCacheIsolated(task)) return response;
    
    NSURLRequest *sent = task.currentRequest;
    NSURL *logicalURL = HJLogicalURLOfRequest(sent.URL, [sent valueForHTTPHeaderField:@"Host"], HJIsolationOfRequest(sent));
    NSURLCache *cache = session.configuration.URLCache;
    if (!response || response.storagePolicy == NSURLCacheStorageNotAllowed || !logicalURL || !cache) return nil;
    // The system proposes an answer without content too, but does not use it. If it was stored here, that of a 304 or a HEAD request
    // would replace the one with the content.
    if (response.data.length == 0) return nil;
    // Can't be used again, but the system would connect even with NSURLRequestReturnCacheDataDontLoad if there was one
    if (HJVariesWithEverything(response.response)) return nil;
    
    // With the headers it was sent with, the system compares them if the answer has Vary
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:logicalURL];
    request.HTTPMethod = sent.HTTPMethod;
    request.allHTTPHeaderFields = sent.allHTTPHeaderFields;
    [request setValue:nil forHTTPHeaderField:@"Host"];
    dispatch_block_t store = ^{
        // As it is: another response could not be made with everything this one has. So its URL is that of the node.
        [cache storeCachedResponse:response forRequest:request];
    };
    if (NSThread.isMainThread) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), store);
    else store();
    return nil;
}

/// The next one of the same server. What belongs to the old URL has to follow.
static NSURLRequest *HJIsolatedRequestForRedirect(NSURLRequest *newRequest, NSURL *oldURL) {
    NSDictionary *isolation = HJIsolationOfRequest(newRequest);
    if (!isolation) return newRequest;
    
    NSString *host = [newRequest valueForHTTPHeaderField:@"Host"];
    NSURL *oldLogicalURL = [isolation[HJIsolationSamePath] boolValue] ? HJLogicalURLOfRequest(oldURL, host, isolation) : nil;
    NSURLComponents *logical = oldLogicalURL ? [NSURLComponents componentsWithURL:oldLogicalURL resolvingAgainstBaseURL:YES] : nil;
    NSURLComponents *sent = [NSURLComponents componentsWithURL:newRequest.URL resolvingAgainstBaseURL:YES];
    logical.percentEncodedPath = sent.percentEncodedPath;
    logical.percentEncodedQuery = sent.percentEncodedQuery;
    logical.percentEncodedFragment = sent.percentEncodedFragment;
    NSMutableDictionary *next = [isolation mutableCopy];
    next[HJIsolationLogicalURL] = logical.URL.absoluteString;
    next[HJIsolationSentURL] = newRequest.URL.absoluteString;
    NSMutableURLRequest *request = [newRequest mutableCopy];
    [NSURLProtocol setProperty:next forKey:HJIsolationProperty inRequest:request];
    return request;
}

NSURLRequest *HJNetworkRequestForRedirect(NSURLRequest *newRequest, NSURLSessionTask *task, NSURLResponse *response) {
    NSURL *oldURL = response.URL ?: task.currentRequest.URL;
    if (HJNetworkIsSameServer(oldURL, newRequest.URL)) return HJIsolatedRequestForRedirect(newRequest, oldURL);
    
    NSMutableURLRequest *request = [newRequest mutableCopy];
    [request setValue:nil forHTTPHeaderField:@"Host"];
    HJNetworkRestoreURLCache(request);
    return request;
}

NSURLRequest *HJNetworkRequestOfAppForRedirect(NSURLRequest *appRequest, NSURLRequest *redirect) {
    if (!appRequest || !HJIsolationOfRequest(redirect) || HJIsolationOfRequest(appRequest) ||
        !HJNetworkIsSameServer(appRequest.URL, redirect.URL)) return appRequest;
    
    // Nothing tells which domain it asks the node for, so there is no original URL
    NSMutableURLRequest *request = [appRequest mutableCopy];
    HJNetworkIsolateURLCache(request, nil, nil, nil);
    return request;
}

static NSString *HJSHA256(NSData *data) {
    if (data.length > UINT32_MAX) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}

static NSMutableDictionary<NSString *, NSString *> *HJCombinedHeaders(NSURLRequest *request, NSURLSessionConfiguration *configuration) {
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    [configuration.HTTPAdditionalHeaders enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        headers[[key description].lowercaseString] = [value description];
    }];
    [request.allHTTPHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        headers[key.lowercaseString] = value;
    }];
    // Added by the system if it is missing
    if (!headers[@"accept-language"]) headers[@"accept-language"] = [NSLocale.preferredLanguages componentsJoinedByString:@","];
    return headers;
}

NSDictionary<NSString *, NSString *> *HJNetworkRequestHeaders(NSURLRequest *request, NSURLSessionConfiguration *configuration) {
    NSMutableDictionary *headers = HJCombinedHeaders(request, configuration);
    [headers removeObjectForKey:@"cache-control"];
    return headers;
}

NSDictionary<NSString *, NSString *> *HJNetworkDownloadHeaders(NSURLRequest *request, NSURLSessionConfiguration *configuration) {
    return HJCombinedHeaders(request, configuration);
}

static BOOL HJScanByteCount(NSScanner *scanner, long long *result) {
    // scanLongLong also accepts signs and saturates on overflow.
    NSString *digits = nil;
    if (![scanner scanCharactersFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange('0', 10)] intoString:&digits]) return NO;
    long long value = 0;
    for (NSUInteger i = 0; i < digits.length; i++) {
        int digit = [digits characterAtIndex:i] - '0';
        if (value > (LLONG_MAX - digit) / 10) return NO;
        value = value * 10 + digit;
    }
    *result = value;
    return YES;
}

BOOL HJParseContentRange(NSString *header, long long *start, long long *end, long long *total) {
    if (![header.lowercaseString hasPrefix:@"bytes "]) return NO;
    NSScanner *scanner = [NSScanner scannerWithString:header];
    scanner.charactersToBeSkipped = nil;
    scanner.scanLocation = 6;
    return HJScanByteCount(scanner, start) && [scanner scanString:@"-" intoString:NULL] &&
           HJScanByteCount(scanner, end) && [scanner scanString:@"/" intoString:NULL] &&
           HJScanByteCount(scanner, total) && scanner.isAtEnd && *end >= *start && *end < *total;
}

NSString *HJNetworkVaryIdentity(NSString *vary, NSDictionary<NSString *, NSString *> *headers) {
    NSMutableArray *fields = [NSMutableArray array];
    for (NSString *part in [vary componentsSeparatedByString:@","]) {
        NSString *name = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
        // Missing and present but empty are different variants.
        if (name.length) [fields addObject:@[name, headers[name] ?: NSNull.null]];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:fields options:0 error:nil];
    return data ? HJSHA256(data) : nil;
}

NSString *HJNetworkRequestIdentity(NSURLRequest *request, NSDictionary<NSString *, NSString *> *headers, NSString *logicalURL) {
    if (!request.URL || request.HTTPBodyStream) return nil;
    
    NSString *URLString = request.URL.absoluteString;
    NSMutableDictionary<NSString *, NSString *> *identifyingHeaders = [NSMutableDictionary dictionaryWithDictionary:headers ?: @{}];
    if (logicalURL) {
        // The parameters are only in the query of the serialized request
        URLString = [NSString stringWithFormat:@"%@\n%@", logicalURL, request.URL.query ?: @""];
        // Set together with the address of a node, and says nothing new
        NSURL *logical = [NSURL URLWithString:logicalURL];
        NSString *host = logical.host;
        NSString *hostAndPort = host ? [NSString stringWithFormat:@"%@:%@", host, HJPortOfURL(logical)] : nil;
        NSString *header = identifyingHeaders[@"host"];
        if (host && header && ([header caseInsensitiveCompare:host] == NSOrderedSame ||
                               [header caseInsensitiveCompare:hostAndPort] == NSOrderedSame)) identifyingHeaders[@"host"] = nil;
    }
    
    NSData *body = request.HTTPBody;
    NSString *bodyDigest = body ? HJSHA256(body) : @"";
    if (!bodyDigest) return nil;
    NSArray *parts = @[request.HTTPMethod ?: @"GET", URLString, @(HJNetworkRequestHandlesCookies(request)), identifyingHeaders, bodyDigest];
    NSData *identity = [NSJSONSerialization dataWithJSONObject:parts options:NSJSONWritingSortedKeys error:nil];
    return identity ? HJSHA256(identity) : nil;
}

BOOL HJNetworkRequestHandlesCookies(NSURLRequest *request) {
    return request.HTTPShouldHandleCookies || HJDNSCookieLogicalURLForRequest(request) != nil;
}

BOOL HJNetworkHasSessionCookies(NSURLRequest *request, NSURLSessionConfiguration *configuration) {
    if (!request.URL || !configuration.HTTPShouldSetCookies) return NO;
    NSURL *logicalURL = HJDNSCookieLogicalURLForRequest(request);
    if (logicalURL) {
        return [configuration.HTTPCookieStorage cookiesForURL:logicalURL].count > 0;
    }
    return request.HTTPShouldHandleCookies && [configuration.HTTPCookieStorage cookiesForURL:request.URL].count > 0;
}
