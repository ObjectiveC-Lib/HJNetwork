//
//  HJRetryPolicy.h
//  HJNetwork
//
//  Created by navy on 2026/12/15.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 通用重试策略：统一管理"是否重试、剩余次数、重试间隔"，供 RetryRequest、Upload 等模块共用。
@interface HJRetryPolicy : NSObject <NSSecureCoding, NSCopying>

@property (nonatomic, assign, readonly) BOOL retryEnable;
@property (nonatomic, assign, readonly) NSUInteger retryCount;      /// 最大重试次数
@property (nonatomic, assign, readonly) NSTimeInterval retryInterval;
@property (nonatomic, assign, readonly) NSUInteger remainingCount;  /// 剩余重试次数
@property (nonatomic, assign, readonly) NSUInteger retriedCount;    /// 已重试次数

+ (instancetype)policyWithRetryEnable:(BOOL)retryEnable
                           retryCount:(NSUInteger)retryCount
                        retryInterval:(NSTimeInterval)retryInterval;

- (instancetype)initWithRetryEnable:(BOOL)retryEnable
                         retryCount:(NSUInteger)retryCount
                      retryInterval:(NSTimeInterval)retryInterval NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// 同样的请求再发一次是否可能成功：连接类错误（超时、断网、DNS 失败等），以及 408、425、429 和 5xx 状态码。
/// 其他 4xx、取消、证书错误、解析或校验失败都返回 NO。statusCode 没有响应时传 0。
+ (BOOL)isTemporaryError:(nullable NSError *)error statusCode:(NSInteger)statusCode;

/// 是否还能重试（开关打开且剩余次数大于 0）
- (BOOL)canRetry;

/// 能重试时扣减一次剩余次数，并在 retryInterval 秒后于全局队列执行 block，返回 YES；否则不执行，返回 NO。
- (BOOL)scheduleRetry:(dispatch_block_t)block;

/// 恢复剩余次数为 retryCount
- (void)reset;

@end

NS_ASSUME_NONNULL_END
