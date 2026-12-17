//
//  HJNetworkConfigPrivate.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJNetworkConfigPrivate.h"
#include <limits.h>
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import "HJDNSNode.h"
#import "HJNetworkConfig.h"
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

NSString *HJNetworkURLStringWithNode(HJDNSNode *node, NSString *URLString) {
    return node.url.length > 0 && [NSURL URLWithString:node.url] ? node.url : URLString;
}

static NSNumber *HJPortOfURL(NSURL *URL) {
    if (URL.port) return URL.port;
    return [URL.scheme caseInsensitiveCompare:@"https"] == NSOrderedSame ? @443 : @80;
}

NSURLRequest *HJNetworkRequestForRedirect(NSURLRequest *newRequest, NSURLSessionTask *task, NSURLResponse *response) {
    if (![newRequest valueForHTTPHeaderField:@"Host"]) return newRequest;
    
    NSURL *from = response.URL ?: task.currentRequest.URL, *to = newRequest.URL;
    if (from.host && to.host && [from.host caseInsensitiveCompare:to.host] == NSOrderedSame &&
        from.scheme && to.scheme && [from.scheme caseInsensitiveCompare:to.scheme] == NSOrderedSame &&
        [HJPortOfURL(from) isEqual:HJPortOfURL(to)]) return newRequest;
    
    NSMutableURLRequest *request = [newRequest mutableCopy];
    [request setValue:nil forHTTPHeaderField:@"Host"];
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
    NSArray *parts = @[request.HTTPMethod ?: @"GET", URLString, @(request.HTTPShouldHandleCookies), identifyingHeaders, bodyDigest];
    NSData *identity = [NSJSONSerialization dataWithJSONObject:parts options:NSJSONWritingSortedKeys error:nil];
    return identity ? HJSHA256(identity) : nil;
}

BOOL HJNetworkHasSessionCookies(NSURLRequest *request, NSURLSessionConfiguration *configuration) {
    return request.URL && request.HTTPShouldHandleCookies && configuration.HTTPShouldSetCookies &&
           [configuration.HTTPCookieStorage cookiesForURL:request.URL].count > 0;
}
