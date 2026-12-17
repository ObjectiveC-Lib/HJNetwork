//
//  DMBaseRequest.m
//  HJNetworkDemo
//
//  Created by navy on 2020/12/25.
//

#import "DMBaseRequest.h"
#import "DMNetworkAgent.h"

@implementation DMBaseRequest

+ (Class)agentClass {
    return [DMNetworkAgent class];
}

- (NSDictionary *)requestHeaderFieldValueDictionary {
    return @{ @"Cache-Control":@"no-store" };
}

@end
