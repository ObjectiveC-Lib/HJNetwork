//
//  HJNetworkConfig+UrlFilter.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#if __has_include(<HJNetwork/HJNetworkConfig.h>)
#import <HJNetwork/HJNetworkConfig.h>
#else
#import "HJNetworkConfig.h"
#endif
#import "HJCoreRequest.h"

NS_ASSUME_NONNULL_BEGIN

///  Can be used to append common parameters to requests before sending them.
@protocol HJUrlFilterProtocol <NSObject>
///  `originUrl` is the requestUrl of the request, or the result of the filter before. Not called for a requestUrl
///  that has a scheme and a host. Called on the thread that starts the request.
- (NSString *)filterUrl:(NSString *)originUrl withRequest:(HJCoreRequest *)request;
@end

///  The filters of the agents that use this config. Can be used on any thread, a change applies to the next request.
@interface HJNetworkConfig (UrlFilter)

///  In the order in which they were added
@property (nonatomic, copy, readonly) NSArray<id<HJUrlFilterProtocol>> *urlFilters;

- (void)addUrlFilter:(id<HJUrlFilterProtocol>)filter;
- (void)clearUrlFilter;

@end

NS_ASSUME_NONNULL_END
