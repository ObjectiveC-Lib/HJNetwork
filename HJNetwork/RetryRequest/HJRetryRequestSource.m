//
//  HJRetryRequestSource.m
//  HJNetwork
//
//  Created by navy on 2023/6/13.
//  Copyright © 2023 HJNetwork. All rights reserved.

#import "HJRetryRequestSource.h"
#if __has_include(<HJNetwork/HJRetryPolicy.h>)
#import <HJNetwork/HJRetryPolicy.h>
#else
#import "HJRetryPolicy.h"
#endif
#import <os/lock.h>

@interface HJRetryRequestSource ()
@property (atomic, assign, readwrite) HJRetryRequestStatus status;
@end

/// HJTaskManager keeps the source until the task has ended, also while it waits for a retry. So nothing here
/// has to keep it, and all blocks are weak.
@implementation HJRetryRequestSource {
    HJRetryRequestConfig *_config;
    
    // Guards the ivars below. Never held while calling out.
    os_unfair_lock _lock;
    NSUInteger _run;            ///< Changes with each start, cancel and end: what belongs to an older one is ignored
    HJCoreRequest *_request;
    HJRetryPolicy *_retryPolicy;
    // Those of the current run. The properties belong to the next one as soon as the source is submitted again.
    HJTaskProgressHandler _runProgress;
    HJTaskCompletionHandler _runCompletion;
}

@synthesize taskKey = _taskKey, taskProgress = _taskProgress, taskCompletion = _taskCompletion;

- (instancetype)initWithConfig:(HJRetryRequestConfig *)config {
    self = [super init];
    if (self) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _config = [config copy] ?: [HJRetryRequestConfig defaultConfig];
        _status = HJRetryRequestStatusWaiting;
        _sourceId = NSUUID.UUID.UUIDString;
        _taskKey = _sourceId;
    }
    return self;
}

#pragma mark - Runs

/// Ends the current run, and starts another one if the status is Processing. Returns the number of the new run.
/// With `run`, only if that is still the current one; 0 if not.
/// @param completion Gets the one of the run that has ended
- (NSUInteger)changeStatus:(HJRetryRequestStatus)status
                     ofRun:(NSUInteger)run
                   request:(HJCoreRequest **)request
                completion:(HJTaskCompletionHandler *)completion {
    BOOL isStart = status == HJRetryRequestStatusProcessing;
    HJTaskProgressHandler newProgress = isStart ? self.taskProgress : nil;
    HJTaskCompletionHandler newCompletion = isStart ? self.taskCompletion : nil;
    HJRetryPolicy *newPolicy = isStart ? [HJRetryPolicy policyWithRetryEnable:_config.retryEnable
                                                                   retryCount:_config.retryCount
                                                                retryInterval:_config.retryInterval] : nil;
    // Released after the lock: the dealloc of a request is code of the app and can use the source
    NS_VALID_UNTIL_END_OF_SCOPE HJCoreRequest *oldRequest = nil;
    NS_VALID_UNTIL_END_OF_SCOPE HJTaskProgressHandler oldProgress = nil;
    NS_VALID_UNTIL_END_OF_SCOPE HJTaskCompletionHandler oldCompletion = nil;
    NS_VALID_UNTIL_END_OF_SCOPE HJRetryPolicy *oldPolicy = nil;
    os_unfair_lock_lock(&_lock);
    NSUInteger newRun = 0;
    if (run == 0 || run == _run) {
        newRun = ++_run;
        oldRequest = _request;
        if (request) *request = oldRequest;
        _request = nil;
        oldProgress = _runProgress;
        oldCompletion = _runCompletion;
        oldPolicy = _retryPolicy;
        if (completion) *completion = oldCompletion;
        _runProgress = newProgress;
        _runCompletion = newCompletion;
        _retryPolicy = newPolicy;
        self.status = status;
    }
    os_unfair_lock_unlock(&_lock);
    return newRun;
}

- (BOOL)isCurrentRun:(NSUInteger)run {
    os_unfair_lock_lock(&_lock);
    BOOL isCurrent = run == _run;
    os_unfair_lock_unlock(&_lock);
    return isCurrent;
}

- (void)startRequestOfRun:(NSUInteger)run {
    if (![self isCurrentRun:run]) return;
    
    HJCoreRequest *(^block)(void) = self.retryRequestBlock;
    HJCoreRequest *request = block ? block() : nil;
    if (!request) {
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain
                                             code:NSURLErrorBadURL
                                         userInfo:@{ NSLocalizedDescriptionKey: @"There is no request to send" }];
        [self finishRun:run status:HJRetryRequestStatusFailure callbackInfo:nil error:error];
        return;
    }
    
    NS_VALID_UNTIL_END_OF_SCOPE HJCoreRequest *oldRequest = nil;
    os_unfair_lock_lock(&_lock);
    BOOL isCurrent = run == _run;
    if (isCurrent) {
        oldRequest = _request;
        _request = request;
    }
    os_unfair_lock_unlock(&_lock);
    if (!isCurrent) return;
    
    __weak typeof(self) weakSelf = self;
    // A request reports either the one or the other: a download has no body
    request.resumableDownloadProgressBlock = [self progressBlockOfRun:run calling:request.resumableDownloadProgressBlock];
    request.uploadProgressBlock = [self progressBlockOfRun:run calling:request.uploadProgressBlock];
    [request startWithCompletionBlockWithSuccess:^(__kindof HJCoreRequest *request) {
        [weakSelf finishRun:run status:HJRetryRequestStatusSuccess callbackInfo:request.responseObject error:nil];
    } failure:^(__kindof HJCoreRequest *request) {
        [weakSelf request:request failedInRun:run];
    }];
    
    // Cancelled before the request was started: the stop came too early
    if (![self isCurrentRun:run]) [request stop];
}

/// @param block The one the request had before
- (AFURLSessionTaskProgressBlock)progressBlockOfRun:(NSUInteger)run calling:(AFURLSessionTaskProgressBlock)block {
    __weak typeof(self) weakSelf = self;
    return ^(NSProgress *progress) {
        if (block) block(progress);
        
        typeof(self) self = weakSelf;
        if (!self) return;
        os_unfair_lock_lock(&self->_lock);
        HJTaskProgressHandler taskProgress = run == self->_run ? self->_runProgress : nil;
        os_unfair_lock_unlock(&self->_lock);
        if (taskProgress) taskProgress(progress);
    };
}

- (void)request:(HJCoreRequest *)request failedInRun:(NSUInteger)run {
    if (![self isCurrentRun:run]) return;
    
    NSError *error = request.error ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorUnknown userInfo:nil];
    BOOL (^shouldRetry)(HJCoreRequest *, NSError *) = _config.shouldRetryBlock;
    BOOL retry;
    if (shouldRetry) {
        retry = shouldRetry(request, error);
    } else {
        // Use the serialized method, including requests built by buildCustomUrlRequest.
        NSString *method = request.originalRequest.HTTPMethod.uppercaseString;
        BOOL idempotent = method && [@[@"GET", @"HEAD", @"PUT", @"DELETE", @"OPTIONS", @"TRACE"] containsObject:method];
        retry = idempotent && [HJRetryPolicy isTemporaryError:error statusCode:request.response.statusCode];
    }
    if (retry) {
        os_unfair_lock_lock(&_lock);
        HJRetryPolicy *retryPolicy = run == _run ? _retryPolicy : nil;
        os_unfair_lock_unlock(&_lock);
        __weak typeof(self) weakSelf = self;
        if ([retryPolicy scheduleRetry:^{ [weakSelf startRequestOfRun:run]; }]) return;
    }
    [self finishRun:run status:HJRetryRequestStatusFailure callbackInfo:request.responseObject error:error];
}

- (void)finishRun:(NSUInteger)run status:(HJRetryRequestStatus)status callbackInfo:(id)callbackInfo error:(NSError *)error {
    HJTaskCompletionHandler taskCompletion = nil;
    if (![self changeStatus:status ofRun:run request:NULL completion:&taskCompletion]) return;
    
    if (taskCompletion) taskCompletion(callbackInfo, error);
}

#pragma mark - HJTaskProtocol

- (BOOL)taskAllowBackground {
    return _config.allowBackground;
}

- (void)startTask {
    [self startRequestOfRun:[self changeStatus:HJRetryRequestStatusProcessing ofRun:0 request:NULL completion:NULL]];
}

- (void)cancelTask {
    HJCoreRequest *request = nil;
    [self changeStatus:HJRetryRequestStatusCancel ofRun:0 request:&request completion:NULL];
    [request stop];
}

@end
