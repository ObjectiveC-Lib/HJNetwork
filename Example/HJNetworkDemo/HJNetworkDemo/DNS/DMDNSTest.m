//
//  DMDNSTest.m
//  HJNetworkDemo
//
//  Created by navy on 2022/11/15.
//

#import "DMDNSTest.h"
#import "DMDNSManager.h"

static NSString *const kHost = @"map.aaa.com";
static NSString *lastUrl = nil;

@implementation DMDNSTest

+ (NSString *)resolveURL {
    HJDNSNode *node = [[DMDNSManager sharedManager] resolveURL:[NSURL URLWithString:[@"https://" stringByAppendingString:kHost]]];
    lastUrl = node.url;
    return [NSString stringWithFormat:@"url = %@，host = %@", node.url, node.host];
}

+ (NSString *)negative {
    if (!lastUrl) return @"请先解析域名";
    [[DMDNSManager sharedManager] setNegativeUrl:lastUrl host:kHost];
    return lastUrl;
}

+ (NSString *)positive {
    if (!lastUrl) return @"请先解析域名";
    [[DMDNSManager sharedManager] setPositiveUrl:lastUrl host:kHost];
    return lastUrl;
}

@end
