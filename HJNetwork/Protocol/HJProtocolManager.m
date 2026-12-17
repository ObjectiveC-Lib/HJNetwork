//
//  HJProtocolManager.m
//  HJNetwork
//
//  Created by navy on 2022/5/30.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJProtocolManager.h"
#import "HJURLProtocolPrivate.h"
#import "HJChallengeAnswer.h"

@interface HJProtocolManager () <HJURLProtocolDelegate>
@end

@implementation HJProtocolManager {
    AFSecurityPolicy *_securityPolicy;
}

+ (instancetype)sharedManager {
    static id instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[self alloc] initShared];
        [HJURLProtocol setDefaultDelegate:instance];
    });
    return instance;
}

- (instancetype)initShared {
    return [super init];
}

+ (NSURLSessionConfiguration *)configurationWithProtocol:(Class)protocol {
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration defaultSessionConfiguration];
    if (protocol) config.protocolClasses = [@[protocol] arrayByAddingObjectsFromArray:config.protocolClasses ?: @[]];
    return config;
}

- (AFSecurityPolicy *)securityPolicy {
    @synchronized (self) {
        if (!_securityPolicy) _securityPolicy = [AFSecurityPolicy defaultPolicy];
        return _securityPolicy;
    }
}

- (void)setSecurityPolicy:(AFSecurityPolicy *)securityPolicy {
    @synchronized (self) {
        _securityPolicy = securityPolicy;
    }
}

- (NSURLSessionConfiguration *)sessionConfiguration {
    return [HJURLProtocol sessionConfiguration];
}

- (void)setSessionConfiguration:(NSURLSessionConfiguration *)sessionConfiguration {
    [HJURLProtocol setSessionConfiguration:sessionConfiguration];
}

- (NSDictionary *)requestHeaderField {
    return [HJURLProtocol requestHeaderField];
}

- (void)setRequestHeaderField:(NSDictionary *)requestHeaderField {
    [HJURLProtocol setRequestHeaderField:requestHeaderField];
}

// The requests need the settings, so there has to be a manager

+ (void)registerProtocol:(Class)protocol {
    [self sharedManager];
    if ([protocol respondsToSelector:@selector(registerProtocol)]) [protocol registerProtocol];
}

+ (void)unregisterProtocol:(Class)protocol {
    if ([protocol respondsToSelector:@selector(unregisterProtocol)]) [protocol unregisterProtocol];
}

+ (void)registerCustomScheme:(NSString *)scheme selector:(SEL)selector {
    [self sharedManager];
    [HJURLProtocol registerCustomScheme:scheme selector:selector];
}

+ (void)unregisterCustomScheme:(NSString *)scheme {
    [HJURLProtocol unregisterCustomScheme:scheme];
}

#pragma mark - HJURLProtocolDelegate

- (BOOL)HJURLProtocol:(HJURLProtocol *)protocol canAuthenticateAgainstProtectionSpace:(NSURLProtectionSpace *)protectionSpace {
    // We accept any server trust authentication challenges.
    return [[protectionSpace authenticationMethod] isEqual:NSURLAuthenticationMethodServerTrust];
}

- (void)HJURLProtocol:(HJURLProtocol *)protocol
              session:(NSURLSession *)session
                 task:(NSURLSessionTask *)task
  didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential))completionHandler {
    // Only called for server trust challenges, see -HJURLProtocol:canAuthenticateAgainstProtectionSpace:
    
    
    HJURLSessionTaskAuthenticationChallengeBlock handler = self.sessionAuthenticationChallengeHandler;
    if (!handler) {
        [self evaluateChallenge:challenge task:task completionHandler:completionHandler];
        return;
    }
    
    id result = HJNetworkAskChallengeHandler(handler, session, task, challenge, completionHandler);
    if (!result) return;
    if ([result isKindOfClass:NSURLCredential.class]) {
        completionHandler(NSURLSessionAuthChallengeUseCredential, result);
    } else if ([result isEqual:@(NSURLSessionAuthChallengePerformDefaultHandling)]) {
        [self evaluateChallenge:challenge task:task completionHandler:completionHandler];
    } else if ([result isEqual:@(NSURLSessionAuthChallengeRejectProtectionSpace)]) {
        completionHandler(NSURLSessionAuthChallengeRejectProtectionSpace, nil);
    } else {
        completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
    }
}

/// The same rules as for the other requests of this library: registered certificates, system check, securityPolicy
- (void)evaluateChallenge:(NSURLAuthenticationChallenge *)challenge
                     task:(NSURLSessionTask *)task
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential))completionHandler {
    [HJCredentialChallenge challenge:challenge
                                host:[task.originalRequest valueForHTTPHeaderField:@"Host"]
                      securityPolicy:self.securityPolicy
                   completionHandler:completionHandler];
}

- (HJDNSNode *_Nullable)HJURLProtocol:(HJURLProtocol *)protocol generateDNSNodeWithOriginalURL:(NSURL *)originalURL {
    HJDNSNodeBlock block = self.useDNS ? self.dnsNodeBlock : nil;
    return block ? block([originalURL absoluteString]) : nil;
}

- (void)HJURLProtocol:(HJURLProtocol *)protocol
              session:(NSURLSession *)session
                 task:(NSURLSessionTask *)task
didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)metrics {
    HJURLSessionTaskDidFinishCollectingMetricsBlock block = self.collectingMetricsBlock;
    if (block) block(session, task, metrics);
}

- (void)HJURLProtocol:(HJURLProtocol *)protocol logWithFormat:(NSString *)format arguments:(va_list)arguments {
    // Many messages for each request: format them only if somebody reads them
    if (!self.debugLogEnabled || !HJNetworkLog.enabled) return;
    NSString *prefix = protocol ? [NSString stringWithFormat:@"%@ %p", protocol.class, protocol] : @"HJURLProtocol";
    HJLog(prefix, @"%@", [[NSString alloc] initWithFormat:format arguments:arguments]);
}

@end
