//
//  HJNetworkConfigPrivate.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJNetworkConfigPrivate.h"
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


static NSString *HJSHA256(NSData *data) {
    if (data.length > UINT32_MAX) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}

NSDictionary<NSString *, NSString *> *HJNetworkRequestHeaders(NSURLRequest *request, NSURLSessionConfiguration *configuration) {
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    [configuration.HTTPAdditionalHeaders enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        headers[[key description].lowercaseString] = [value description];
    }];
    [request.allHTTPHeaderFields enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        headers[key.lowercaseString] = value;
    }];
    [headers removeObjectForKey:@"cache-control"];
    return headers;
}

NSString *HJNetworkRequestIdentity(NSURLRequest *request, NSDictionary<NSString *, NSString *> *headers, NSString *logicalURL) {
    if (!request.URL || request.HTTPBodyStream) return nil;
    
    NSString *URLString = request.URL.absoluteString;
    NSMutableDictionary<NSString *, NSString *> *identifyingHeaders = [NSMutableDictionary dictionaryWithDictionary:headers ?: @{}];
    if (logicalURL) {
        // The parameters are only in the query of the serialized request
        URLString = [NSString stringWithFormat:@"%@\n%@", logicalURL, request.URL.query ?: @""];
        // Set together with the address of a node, and says nothing new
        NSString *host = [NSURL URLWithString:logicalURL].host;
        if (host && [identifyingHeaders[@"host"] caseInsensitiveCompare:host] == NSOrderedSame) identifyingHeaders[@"host"] = nil;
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
