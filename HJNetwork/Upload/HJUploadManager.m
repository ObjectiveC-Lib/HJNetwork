//
//  HJUploadManager.m
//  HJNetwork
//
//  Created by navy on 2023/7/28.
//  Copyright © 2023 HJNetwork. All rights reserved.
//

#import "HJUploadManager.h"
#import <HJTask/HJTask.h>
#import "HJUploadPrivate.h"

@implementation HJUploadManager {
    /// One for each limit, so that an upload doesn't change the limit of the others. Guarded by @synchronized(_taskManagers).
    /// They cancel their tasks when they are released.
    NSMutableDictionary<NSNumber *, HJTaskManager *> *_taskManagers;
    dispatch_queue_t _callbackQueue;        ///< Guarded as well
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _taskManagers = [NSMutableDictionary dictionary];
        _callbackQueue = dispatch_get_main_queue();
    }
    return self;
}

- (dispatch_queue_t)callbackQueue {
    @synchronized (_taskManagers) {
        return _callbackQueue;
    }
}

- (void)setCallbackQueue:(dispatch_queue_t)callbackQueue {
    @synchronized (_taskManagers) {
        _callbackQueue = callbackQueue ?: dispatch_get_main_queue();
        for (HJTaskManager *manager in _taskManagers.objectEnumerator) manager.callbackQueue = _callbackQueue;
    }
}

- (HJTaskManager *)taskManagerWithLimit:(NSInteger)limit {
    limit = MAX(limit, 0);
    @synchronized (_taskManagers) {
        HJTaskManager *manager = _taskManagers[@(limit)];
        if (!manager) {
            manager = [HJTaskManager new];
            manager.maxConcurrentTaskCount = limit;
            // As other requests. The default of HJTask comes last on a busy device.
            manager.qualityOfService = NSQualityOfServiceUserInitiated;
            manager.callbackQueue = _callbackQueue;
            _taskManagers[@(limit)] = manager;
        }
        return manager;
    }
}

- (NSArray<HJTaskManager *> *)allTaskManagers {
    @synchronized (_taskManagers) {
        return _taskManagers.allValues;
    }
}

- (HJUploadKey)uploadWithFilePath:(NSString *)path
                              url:(NSString *)url
                           config:(id <HJUploadConfig>)config
                       preprocess:(HJUploadPreprocessBlock)preprocess
                    uploadRequest:(HJUploadRequestBlock)uploadRequest
                   uploadProgress:(HJUploadProgressBlock)uploadProgress
                 uploadCompletion:(HJUploadCompletionBlock)uploadCompletion {
    if (!config) config = [HJUploadConfig defaultConfig];
    
    HJUploadFileSource *source = [[HJUploadFileSource alloc] initWithFilePaths:@[path ?: @""] urls:url ? @[url] : nil config:config];
    source.preprocess = preprocess;
    source.request = uploadRequest;
    HJTaskManager *manager = [self taskManagerWithLimit:source.settings.maxConcurrentCount];
    return [manager runTask:source progress:uploadProgress ? ^(HJTaskKey key, NSProgress *progress) {
        uploadProgress(progress);
    } : nil completion:^(HJTaskKey key, HJTaskStage stage, id callbackInfo, NSError *error) {
        if (!uploadCompletion) return;
        HJUploadStatus status = error ? HJUploadStatusFailure : HJUploadStatusSuccess;
        if (stage == HJTaskStageCancelled) status = HJUploadStatusCancel;
        uploadCompletion(status, key, callbackInfo, error);
    }];
}

- (void)cancelUpload:(HJUploadKey)key {
    if (key.length == 0) return;
    for (HJTaskManager *manager in [self allTaskManagers]) [manager cancelWithKey:key];
}

- (void)cancelAllUpload {
    for (HJTaskManager *manager in [self allTaskManagers]) [manager cancelAll];
}

#pragma mark - Shared

/// Not public: a callback queue set by one caller would apply to all others
+ (HJUploadManager *)sharedManager {
    static HJUploadManager *manager = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        manager = [HJUploadManager new];
    });
    return manager;
}

+ (HJUploadKey)uploadWithFilePath:(NSString *)path
                              url:(NSString *)url
                           config:(id <HJUploadConfig>)config
                       preprocess:(HJUploadPreprocessBlock)preprocess
                    uploadRequest:(HJUploadRequestBlock)uploadRequest
                   uploadProgress:(HJUploadProgressBlock)uploadProgress
                 uploadCompletion:(HJUploadCompletionBlock)uploadCompletion {
    return [[self sharedManager] uploadWithFilePath:path
                                                url:url
                                             config:config
                                         preprocess:preprocess
                                      uploadRequest:uploadRequest
                                     uploadProgress:uploadProgress
                                   uploadCompletion:uploadCompletion];
}

+ (void)cancelUpload:(HJUploadKey)key {
    [[self sharedManager] cancelUpload:key];
}

+ (void)cancelAllUpload {
    [[self sharedManager] cancelAllUpload];
}

@end
