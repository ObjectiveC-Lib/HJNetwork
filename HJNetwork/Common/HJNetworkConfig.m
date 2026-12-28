//
//  HJNetworkConfig.m
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJNetworkConfig.h"
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import "HJNetworkLog.h"
#import "HJNetworkMetrics.h"
#import "HJCredentialChallenge.h"

/// What the default blocks read. They capture this instead of the config: no retain cycle, and certificate pinning
/// still applies when a block outlives its config.
@interface HJNetworkConfigState : NSObject
@property (atomic, strong) AFSecurityPolicy *securityPolicy;
@property (atomic, copy) NSArray<NSString *> *trustedCertificateFingerprints;
@property (atomic, assign) BOOL debugLogEnabled;
@end

@implementation HJNetworkConfigState
@end

@implementation HJNetworkConfig {
    HJNetworkConfigState *_state;
}

+ (instancetype)config {
    return [[self alloc] init];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        HJNetworkConfigState *state = [HJNetworkConfigState new];
        state.securityPolicy = [AFSecurityPolicy defaultPolicy];
        _state = state;
        _sessionConfiguration = [NSURLSessionConfiguration defaultSessionConfiguration];
        _sessionAuthenticationChallengeHandler = ^id _Nullable(NSURLSession * _Nonnull session,
                                                               NSURLSessionTask * _Nonnull task,
                                                               NSURLAuthenticationChallenge * _Nonnull challenge,
                                                               void (^ _Nonnull completionHandler)(NSURLSessionAuthChallengeDisposition, NSURLCredential * _Nullable)) {
            NSString *host = [task.currentRequest valueForHTTPHeaderField:@"Host"];
            if (!host || [HJCredentialChallenge isIPAddress:host]) {
                host = task.currentRequest.URL.host;
            }
            __block NSURLCredential *credential = nil;
            __block NSURLSessionAuthChallengeDisposition disposition = NSURLSessionAuthChallengePerformDefaultHandling;
            [HJCredentialChallenge challenge:challenge
                                        host:host
                              securityPolicy:state.securityPolicy
                         trustedFingerprints:state.trustedCertificateFingerprints
                           completionHandler:^(NSURLSessionAuthChallengeDisposition disp, NSURLCredential * _Nullable cred) {
                disposition = disp;
                credential = cred;
            }];
            if (!credential) {
                if (completionHandler) {
                    completionHandler(disposition, credential);
                }
            }
            return credential;
        };
        _collectingMetricsBlock = ^(NSURLSession * _Nonnull session,
                                    NSURLSessionTask * _Nonnull task,
                                    NSURLSessionTaskMetrics * _Nonnull metrics) {
            HJNetworkMetrics *metric = [[HJNetworkMetrics alloc] initWithMetrics:metrics session:session task:task];
            if (state.debugLogEnabled) HJLog(nil, @"%@", metric);
        };
    }
    return self;
}

- (AFSecurityPolicy *)securityPolicy {
    return _state.securityPolicy;
}

- (void)setSecurityPolicy:(AFSecurityPolicy *)securityPolicy {
    _state.securityPolicy = securityPolicy;
}

- (NSArray<NSString *> *)trustedCertificateFingerprints {
    return _state.trustedCertificateFingerprints;
}

- (void)setTrustedCertificateFingerprints:(NSArray<NSString *> *)trustedCertificateFingerprints {
    _state.trustedCertificateFingerprints = trustedCertificateFingerprints;
}

- (BOOL)debugLogEnabled {
    return _state.debugLogEnabled;
}

- (void)setDebugLogEnabled:(BOOL)debugLogEnabled {
    _state.debugLogEnabled = debugLogEnabled;
}

#pragma mark - NSObject

- (NSString *)description {
    return [NSString stringWithFormat:@"<%@: %p>{ baseURL: %@ } { cdnURL: %@ }",
            NSStringFromClass([self class]), self,
            self.baseUrl,
            self.cdnUrl];
}

@end
