//
//  DMNetworkConfig.m
//  HJNetworkDemo
//
//  Created by navy on 2024/9/10.
//

#import "DMNetworkConfig.h"
#import "DMBaseUrlFilter.h"
#import "DMDNSManager.h"

@implementation DMNetworkConfig

+ (instancetype)sharedConfig {
    static id instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
#ifdef DEBUG
        self.debugLogEnabled = NO;
#endif
        NSString *appVersion = [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleShortVersionString"];
        NSDictionary *filterArguments = @{ @"appver": appVersion ?: @"", @"uid": @"login_uid" };
        self.sessionConfiguration.HTTPShouldSetCookies = YES;
        self.baseUrl = [DMBaseUrlFilter baseUrl];
        [self addUrlFilter:[DMBaseUrlFilter filterWithArguments:filterArguments]];
        self.jsonResponseContentTypes = @[@"text/html"];
        self.xmlResponseContentTypes = @[@"text/html"];
        self.securityPolicy.validatesDomainName = YES;
        self.securityPolicy.allowInvalidCertificates = NO;
        // The same as the default, as an example. Not `self` in the block: the config keeps it.
        AFSecurityPolicy *securityPolicy = self.securityPolicy;
        self.sessionAuthenticationChallengeHandler = ^id _Nullable(NSURLSession * _Nonnull session,
                                                                   NSURLSessionTask * _Nonnull task,
                                                                   NSURLAuthenticationChallenge * _Nonnull challenge,
                                                                   void (^ _Nonnull completionHandler)(NSURLSessionAuthChallengeDisposition, NSURLCredential * _Nullable)) {
            NSString *host = [task.currentRequest valueForHTTPHeaderField:@"Host"];
            if (!host || [HJCredentialChallenge isIPAddress:host]) host = task.currentRequest.URL.host;
            [HJCredentialChallenge challenge:challenge host:host securityPolicy:securityPolicy completionHandler:completionHandler];
            return nil; // completionHandler has the answer
        };
        self.useDNS = YES;
        self.dnsNodeBlock = ^HJDNSNode * _Nullable(NSString * _Nonnull originalURLString) {
            return [[DMDNSManager sharedManager] resolveURL:[NSURL URLWithString:originalURLString]];
        };
        self.collectingMetricsBlock = ^(NSURLSession * _Nonnull session,
                                        NSURLSessionTask * _Nonnull task,
                                        NSURLSessionTaskMetrics * _Nonnull metrics) {
            [[DMDNSManager sharedManager] reportMetrics:[[HJNetworkMetrics alloc] initWithMetrics:metrics session:session task:task]];
        };
    }
    return self;
}

@end
