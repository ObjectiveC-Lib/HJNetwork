//
//  HJNetworkConfig+UrlFilter.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJNetworkConfig+UrlFilter.h"
#import <objc/runtime.h>

/// An immutable array that is replaced, guarded by @synchronized on the config
static const void *const HJUrlFiltersKey = &HJUrlFiltersKey;

@implementation HJNetworkConfig (UrlFilter)

- (NSArray<id<HJUrlFilterProtocol>> *)urlFilters {
    @synchronized (self) {
        return objc_getAssociatedObject(self, HJUrlFiltersKey) ?: @[];
    }
}

- (void)addUrlFilter:(id<HJUrlFilterProtocol>)filter {
    if (!filter) return;
    @synchronized (self) {
        objc_setAssociatedObject(self, HJUrlFiltersKey, [self.urlFilters arrayByAddingObject:filter], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

- (void)clearUrlFilter {
    @synchronized (self) {
        objc_setAssociatedObject(self, HJUrlFiltersKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

@end
