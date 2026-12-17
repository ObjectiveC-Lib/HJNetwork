//
//  HJRetryRequestManager.m
//  HJNetwork
//
//  Created by navy on 2023/6/13.
//  Copyright © 2023 HJNetwork. All rights reserved.

#import "HJRetryRequestManager.h"
#import <HJTask/HJTask.h>

@implementation HJRetryRequestManager {
    /// Cancels its tasks when it is released
    HJTaskManager *_taskManager;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _taskManager = [HJTaskManager new];
        // As requests without retries. The default of HJTask comes last on a busy device.
        _taskManager.qualityOfService = NSQualityOfServiceUserInitiated;
    }
    return self;
}

- (NSInteger)maxConcurrentCount {
    return _taskManager.maxConcurrentTaskCount;
}

- (void)setMaxConcurrentCount:(NSInteger)maxConcurrentCount {
    _taskManager.maxConcurrentTaskCount = maxConcurrentCount;
}

- (dispatch_queue_t)callbackQueue {
    return _taskManager.callbackQueue;
}

- (void)setCallbackQueue:(dispatch_queue_t)callbackQueue {
    _taskManager.callbackQueue = callbackQueue;
}

- (HJRetryRequestKey)requestWithConfig:(HJRetryRequestConfig *)config
                          retryRequest:(HJCoreRequest *(^)(void))retryRequest
                       requestProgress:(void (^)(NSProgress *progress))requestProgress
                     requestCompletion:(void (^)(HJRetryRequestStatus status, id callbackInfo, NSError *error))requestCompletion {
    HJRetryRequestSource *source = [[HJRetryRequestSource alloc] initWithConfig:config];
    source.retryRequestBlock = retryRequest;
    return [_taskManager runTask:source progress:requestProgress ? ^(HJTaskKey key, NSProgress *progress) {
        requestProgress(progress);
    } : nil completion:^(HJTaskKey key, HJTaskStage stage, id callbackInfo, NSError *error) {
        if (!requestCompletion) return;
        HJRetryRequestStatus status = error ? HJRetryRequestStatusFailure : HJRetryRequestStatusSuccess;
        if (stage == HJTaskStageCancelled) status = HJRetryRequestStatusCancel;
        requestCompletion(status, callbackInfo, error);
    }];
}

- (void)cancelRequest:(HJRetryRequestKey)key {
    if (key.length > 0) [_taskManager cancelWithKey:key];
}

- (void)cancelAllRequests {
    [_taskManager cancelAll];
}

#pragma mark - Shared

/// Not public: a limit set by one caller would apply to all others
+ (HJRetryRequestManager *)sharedManager {
    static HJRetryRequestManager *manager = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        manager = [HJRetryRequestManager new];
    });
    return manager;
}

+ (HJRetryRequestKey)requestWithConfig:(HJRetryRequestConfig *)config
                          retryRequest:(HJCoreRequest *(^)(void))retryRequest
                       requestProgress:(void (^)(NSProgress *progress))requestProgress
                     requestCompletion:(void (^)(HJRetryRequestStatus status, id callbackInfo, NSError *error))requestCompletion {
    return [[self sharedManager] requestWithConfig:config
                                      retryRequest:retryRequest
                                   requestProgress:requestProgress
                                 requestCompletion:requestCompletion];
}

+ (void)cancelRequest:(HJRetryRequestKey)key {
    [[self sharedManager] cancelRequest:key];
}

@end
