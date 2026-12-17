//
//  HJRetryRequestManager.h
//  HJNetwork
//
//  Created by navy on 2023/6/13.
//  Copyright © 2023 HJNetwork. All rights reserved.

#import <Foundation/Foundation.h>
#import "HJRetryRequestSource.h"

NS_ASSUME_NONNULL_BEGIN

/// 发送请求，失败后按 config 重试。
///
/// 用类方法发送的请求共用一个内部实例，不限制并发数，在主线程回调。需要自己的并发数、回调队列，或者要一起取消时，
/// 创建一个实例并保存它：实例之间互不影响，实例释放时，它的请求会被取消并回调。可以在任意线程使用。
@interface HJRetryRequestManager : NSObject

/// 同时进行的请求数，等待重试的请求也算在内。小于等于 0 表示不限制，默认是 0。
@property (atomic, assign) NSInteger maxConcurrentCount;

/// requestProgress 和 requestCompletion 在这个队列调用，只影响之后发送的请求。默认是主队列，设为 nil 恢复默认。
@property (atomic, strong, null_resettable) dispatch_queue_t callbackQueue;

/// @param config nil 时使用默认配置。会被复制，之后的修改不起作用。
/// @param retryRequest 每次尝试调用一次，返回要发送的请求，在后台线程调用。见 HJRetryRequestSource 的 retryRequestBlock。
/// @param requestProgress 设置了 resumableDownloadPath 的 GET 请求是下载进度，其他有请求体的请求是上传进度。重试时重新计算。
/// @param requestCompletion 成功、最终失败或取消后调用一次。之后所有 block 都会释放。
/// @return 取消时使用的 key
- (HJRetryRequestKey)requestWithConfig:(nullable HJRetryRequestConfig *)config
                          retryRequest:(HJCoreRequest * _Nullable (^)(void))retryRequest
                       requestProgress:(nullable void (^)(NSProgress * _Nullable progress))requestProgress
                     requestCompletion:(nullable void (^)(HJRetryRequestStatus status, id _Nullable callbackInfo, NSError * _Nullable error))requestCompletion;

/// 停止进行中的请求或等待中的重试，completion 收到 HJRetryRequestStatusCancel。未知的 key 和其他实例的 key 没有作用。
- (void)cancelRequest:(nullable HJRetryRequestKey)key;

/// 只取消这个实例的请求
- (void)cancelAllRequests;

#pragma mark - 共用的实例

/// 和实例方法相同
+ (HJRetryRequestKey)requestWithConfig:(nullable HJRetryRequestConfig *)config
                          retryRequest:(HJCoreRequest * _Nullable (^)(void))retryRequest
                       requestProgress:(nullable void (^)(NSProgress * _Nullable progress))requestProgress
                     requestCompletion:(nullable void (^)(HJRetryRequestStatus status, id _Nullable callbackInfo, NSError * _Nullable error))requestCompletion;

/// 只能取消用类方法发送的请求
+ (void)cancelRequest:(nullable HJRetryRequestKey)key;

@end

NS_ASSUME_NONNULL_END
