//
//  DMDNSManager.m
//  HJNetworkDemo
//
//  Created by navy on 2024/9/9.
//

#import "DMDNSManager.h"

@implementation DMDNSManager

+ (instancetype)sharedManager {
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
        self.debug = YES;
#endif
        NSDictionary *defaultDNSDict = @{
            @"https://map.aaa.com":@[@"https://map.bbb.com", @"https://map0.bbb.com"],
            @"https://map0.bbb.com":@[@"https://map1.bbb.com", @"https://map2.bbb.com", @"https://map3.bbb.com", @"https://map4.bbb.com"],
            @"https://map1.bbb.com":@[@"https://8.8.8.100", @"https://8.8.8.101", @"https://8.8.8.102"],
            @"https://map2.bbb.com":@[@"https://8.8.8.200", @"https://8.8.8.201", @"https://8.8.8.202"],
            @"https://map3.bbb.com":@[@"https://dog11.com", @"https://dog12.com", @"https://dog13.com"],
            @"https://map4.bbb.com":@[@"https://8.8.4.100", @"https://8.8.4.101", @"https://8.8.4.102"],
            @"https://map.bbb.com":@[@"https://dog01.com", @"https://dog02.com", @"https://dog03.com"],
        };
        // Before setDefaultDNS:, which fetches the remote map. An app would ask its server here.
        self.dnsRemoteDictBlock = ^(NSString * _Nullable dnsRemoteUrl, HJDNSDictBlock dnsDict) {
            dnsDict(@{});
        };
        [self setDefaultDNS:defaultDNSDict];
    }
    return self;
}

- (void)reportMetrics:(HJNetworkMetrics *)metrics {
    NSString *url = metrics.req_url;
    if (url.length == 0) return;
    if (metrics.status_code > 0 && metrics.status_code < 500) {   // 0: no answer
        [self setPositiveUrl:url host:metrics.req_headers[@"Host"]];
    } else {
        [self setNegativeUrl:url host:metrics.req_headers[@"Host"]];
    }
}

@end
