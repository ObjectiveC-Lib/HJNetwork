//
//  HJRetryRequestConfig.h
//  HJNetwork
//
//  Created by navy on 2023/6/13.
//  Copyright © 2023 HJNetwork. All rights reserved.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class HJCoreRequest;

@interface HJRetryRequestConfig : NSObject <NSSecureCoding, NSCopying>

@property (nonatomic, assign) BOOL retryEnable;         // default: YES;
@property (nonatomic, assign) BOOL allowBackground;     // default: YES;
@property (nonatomic, assign) NSUInteger retryCount;    // default: 3;
@property (nonatomic, assign) NSUInteger retryInterval; // default: 1s;

/// 失败后是否值得重试，次数仍受 retryEnable 和 retryCount 限制。在主线程调用，不参与归档。
/// 默认仅对幂等 HTTP 方法重试暂时性错误（见 +[HJRetryPolicy isTemporaryError:statusCode:]）。
/// 对 POST、PATCH 等方法，可在服务端能保证重复提交安全时用此 block 显式启用重试。
@property (nonatomic, copy, nullable) BOOL (^shouldRetryBlock)(__kindof HJCoreRequest *request, NSError *error);

+ (instancetype)defaultConfig;

@end

NS_ASSUME_NONNULL_END
