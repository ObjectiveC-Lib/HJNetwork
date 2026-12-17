//
//  DMDNSTest.h
//  HJNetworkDemo
//
//  Created by navy on 2022/11/15.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface DMDNSTest : NSObject

/// The address and the Host header for https://map.aaa.com
+ (NSString *)resolveURL;
/// Reports the last address as not reachable, so that the next one is used
+ (NSString *)negative;
/// Reports that it works again
+ (NSString *)positive;

@end

NS_ASSUME_NONNULL_END
