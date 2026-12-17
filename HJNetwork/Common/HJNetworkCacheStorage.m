//
//  HJNetworkCacheStorage.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJNetworkCacheStorage.h"

@implementation HJNetworkCacheItem

- (instancetype)initWithData:(NSData *)data metadata:(NSData *)metadata {
    self = [super init];
    if (self) {
        _data = [data copy];
        _metadata = [metadata copy];
    }
    return self;
}

@end
