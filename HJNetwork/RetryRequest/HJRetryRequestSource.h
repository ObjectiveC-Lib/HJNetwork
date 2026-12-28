//
//  HJRetryRequestSource.h
//  HJNetwork
//
//  Created by navy on 2023/6/13.
//  Copyright © 2023 HJNetwork. All rights reserved.

#import <Foundation/Foundation.h>
#import <HJTask/HJTask.h>
#if __has_include(<HJNetwork/HJRequest.h>)
#import <HJNetwork/HJRequest.h>
#else
#import "HJRequest.h"
#endif
#import "HJRetryRequestConfig.h"

NS_ASSUME_NONNULL_BEGIN

/// 请求状态
typedef NS_ENUM(NSUInteger, HJRetryRequestStatus) {
    HJRetryRequestStatusWaiting = 0,    /// 准备
    HJRetryRequestStatusProcessing = 1, /// 进行中
    HJRetryRequestStatusSuccess = 2,    /// 成功
    HJRetryRequestStatusFailure = 3,    /// 失败
    HJRetryRequestStatusCancel = 4,     /// 取消
};

typedef NSString * HJRetryRequestKey;

typedef void (^HJRetryRequestProgressBlock)(NSProgress * _Nullable progress);
typedef void (^HJRetryRequestCompletionBlock)(HJRetryRequestStatus status, id _Nullable callbackInfo, NSError *_Nullable error);

/// 一次带重试的请求，由 HJRetryRequestManager 创建，也可以用自己的 HJTaskManager 运行（例如需要限制并发数或更换回调队列）。
/// 自己的 HJTaskManager 默认优先级较低，设备忙时可能晚几秒才开始，用户在等结果时把 qualityOfService 设为 NSQualityOfServiceUserInitiated。
/// 结束后可以再次运行，重试次数重新计算。每次运行使用 startTask 时的 taskProgress 和 taskCompletion，之后再设置只用于下一次运行。
@interface HJRetryRequestSource : NSObject <HJTaskProtocol>
/// identifier，也是默认的 taskKey，每个对象都不同
@property (nonatomic, copy, readonly) NSString *sourceId;
/// 状态，等待重试时仍是进行中
@property (atomic, assign, readonly) HJRetryRequestStatus status;
/// 每次尝试调用一次，返回要发送的请求，在后台线程调用。
/// 请求的成功和失败回调会被替换，进度回调仍然会调用。返回 nil 时以失败结束。
/// 每次都要返回新的请求，不要重复使用同一个。
@property (atomic, copy, nullable) HJCoreRequest * _Nullable (^retryRequestBlock)(void);

/// config 会被复制，之后的修改不起作用
- (instancetype)initWithConfig:(nullable HJRetryRequestConfig *)config NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
