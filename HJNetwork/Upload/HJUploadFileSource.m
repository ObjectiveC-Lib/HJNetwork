//
//  HJUploadFileSource.m
//  HJNetwork
//
//  Created by navy on 2022/9/5.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJUploadFileSource.h"
#if __has_include(<HJNetwork/HJRetryPolicy.h>)
#import <HJNetwork/HJRetryPolicy.h>
#else
#import "HJRetryPolicy.h"
#endif
#import <os/lock.h>
#import "HJUploadPrivate.h"

/// Bytes that are sent for the fragment
static int64_t HJUploadBytes(HJUploadFileFragment *fragment) {
    return (int64_t)(fragment.cryptoEnable ? fragment.cryptoSize : fragment.size);
}

static NSError *HJUploadErrorWithUnderlyingError(NSError *error, NSError *underlyingError) {
    if (!underlyingError || error.userInfo[NSUnderlyingErrorKey]) return error;
    NSMutableDictionary *info = [error.userInfo mutableCopy];
    info[NSUnderlyingErrorKey] = underlyingError;
    return [NSError errorWithDomain:error.domain code:error.code userInfo:info];
}

/// HJTaskManager keeps the source until the task has ended, also while it waits for a retry. So nothing here
/// has to keep it, and all blocks are weak.
@implementation HJUploadFileSource {
    // Guards the ivars below and the results of the fragments. Never held while calling out.
    os_unfair_lock _lock;
    NSUInteger _run;                ///< Changes with each start, cancel and end: what belongs to an older one is ignored
    NSMutableDictionary<NSString *, HJCoreRequest *> *_requests;    ///< By fragmentId
    NSMutableDictionary<NSString *, NSNumber *> *_sentBytes;        ///< By fragmentId
    int64_t _sentByteCount;         ///< Sum of _sentBytes
    int64_t _totalByteCount;
    NSMutableArray<HJUploadFileFragment *> *_waiting;               ///< Fragments of the current attempt that are not sent yet
    NSUInteger _activeCount;        ///< Fragments of the current attempt that have no result yet
    HJRetryPolicy *_retryPolicy;
    
    NSProgress *_fileProgress;      ///< Guarded by @synchronized(self), as is the report of the progress
}

@synthesize config = _config;
@synthesize taskKey = _taskKey, taskProgress = _taskProgress, taskCompletion = _taskCompletion;

- (instancetype)initWithFilePaths:(NSArray <NSString *>*)paths urls:(NSArray <NSString *>*)urls config:(id <HJUploadConfig>)config {
    self = [super init];
    if (self) {
        _config = config;
        _settings = HJUploadSettingsOfConfig(config);
        
        NSMutableArray *blocks = [NSMutableArray new];
        [paths enumerateObjectsUsingBlock:^(NSString *path, NSUInteger idx, BOOL *stop) {
            NSString *url = idx < urls.count ? urls[idx] : nil;
            HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:path url:url config:config];
            block.source = self;
            self.size += block.size;
            self.cryptoSize += block.cryptoSize;
            [blocks addObject:block];
        }];
        _blocks = [blocks copy];
        _sourceId = NSUUID.UUID.UUIDString;
        _taskKey = _sourceId;
        
        self.bufferSize = _settings.bufferSize;
        self.cryptoEnable = _settings.cryptoEnable;
        self.status = HJUploadStatusWaiting;
    }
    return self;
}

- (id<HJUploadConfig>)config {
    @synchronized (self) {
        return _config;
    }
}

- (void)setConfig:(id<HJUploadConfig>)config {
    @synchronized (self) {
        _config = config;
    }
    self.settings = HJUploadSettingsOfConfig(config);
    for (HJUploadFileBlock *block in self.blocks) block.config = config;
}

- (NSArray<HJUploadFileFragment *> *)fragments {
    NSMutableArray *fragments = [NSMutableArray array];
    for (HJUploadFileBlock *block in self.blocks) [fragments addObjectsFromArray:block.fragments];
    return fragments;
}

#pragma mark - Runs

- (BOOL)isCurrentRun:(NSUInteger)run {
    os_unfair_lock_lock(&_lock);
    BOOL isCurrent = run == _run;
    os_unfair_lock_unlock(&_lock);
    return isCurrent;
}

/// Ends the run and stops its requests. NO if it has ended before.
- (BOOL)endRun:(NSUInteger)run status:(HJUploadStatus)status {
    NSArray *fragments = [self fragments];
    os_unfair_lock_lock(&_lock);
    if (run != _run || !_requests) {
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    _run++;
    NSArray<HJCoreRequest *> *requests = _requests.allValues;
    _requests = nil;
    _waiting = nil;
    for (HJUploadFileFragment *fragment in fragments) {
        if (fragment.status == HJUploadStatusProcessing || fragment.status == HJUploadStatusWaiting) {
            fragment.status = HJUploadStatusCancel;
        }
    }
    self.status = status;
    os_unfair_lock_unlock(&_lock);
    
    for (HJCoreRequest *request in requests) [request stop];
    return YES;
}

/// preprocess, then everything that is not uploaded yet
- (void)startRun:(NSUInteger)run {
    for (HJUploadFileBlock *block in self.blocks) {
        NSDictionary *info = nil;
        NSError *error = [block checkFile];
        block.error = error;
        if (!error) {
            HJUploadPreprocessBlock preprocess = self.preprocess;
            if (preprocess) info = preprocess(block);
            if (![self isCurrentRun:run]) return;
            error = block.error ?: [block checkFile];
        }
        if (error) {
            if (![self endRun:run status:HJUploadStatusFailure]) return;
            block.status = HJUploadStatusFailure;
            block.callbackInfo = info;
            [self completeWithInfo:info error:error];
            return;
        }
    }
    
    NSMutableArray *waiting = [NSMutableArray array];
    os_unfair_lock_lock(&_lock);
    BOOL isCurrent = run == _run;
    if (isCurrent) {
        _totalByteCount = 0;
        for (HJUploadFileFragment *fragment in [self fragments]) {
            int64_t bytes = HJUploadBytes(fragment);
            _totalByteCount += bytes;
            if (fragment.status == HJUploadStatusSuccess) {
                _sentBytes[fragment.fragmentId] = @(bytes);
                _sentByteCount += bytes;
            } else {
                [waiting addObject:fragment];
            }
        }
    }
    os_unfair_lock_unlock(&_lock);
    if (!isCurrent) return;
    
    if (waiting.count > 0) {
        [self sendFragments:waiting run:run];
    } else {
        [self finishRun:run];
    }
}

- (void)sendFragments:(NSArray<HJUploadFileFragment *> *)fragments run:(NSUInteger)run {
    NSInteger limit = self.settings.maxConcurrentFragmentCount;
    NSUInteger count = limit > 0 ? MIN((NSUInteger)limit, fragments.count) : fragments.count;
    
    os_unfair_lock_lock(&_lock);
    BOOL isCurrent = run == _run;
    if (isCurrent) {
        _activeCount = fragments.count;
        _waiting = [fragments mutableCopy];
        for (HJUploadFileFragment *fragment in fragments) {
            fragment.status = HJUploadStatusWaiting;
            fragment.error = nil;
            fragment.callbackInfo = nil;
        }
    }
    os_unfair_lock_unlock(&_lock);
    if (!isCurrent) return;
    
    for (NSUInteger i = 0; i < count; i++) [self sendNextFragmentOfRun:run];
}

/// Called once for each fragment that has ended, so that there are never more at the same time
- (void)sendNextFragmentOfRun:(NSUInteger)run {
    HJUploadFileFragment *fragment = nil;
    os_unfair_lock_lock(&_lock);
    if (run == _run && _waiting.count > 0) {
        fragment = _waiting.firstObject;
        [_waiting removeObjectAtIndex:0];
        fragment.status = HJUploadStatusProcessing;
    }
    os_unfair_lock_unlock(&_lock);
    if (!fragment) return;
    
    @autoreleasepool {
        [self sendFragment:fragment run:run];
    }
}

- (void)sendFragment:(HJUploadFileFragment *)fragment run:(NSUInteger)run {
    HJUploadRequestBlock block = self.request;
    HJCoreRequest *request = block ? block(fragment) : nil;
    if (!request) {
        NSError *error = [NSError errorWithDomain:NSURLErrorDomain
                                             code:NSURLErrorBadURL
                                         userInfo:@{ NSLocalizedDescriptionKey: @"There is no request to send" }];
        [self fragment:fragment endedWithInfo:nil error:error canRetry:NO run:run];
        return;
    }
    
    os_unfair_lock_lock(&_lock);
    BOOL isCurrent = run == _run;
    if (isCurrent) _requests[fragment.fragmentId] = request;
    os_unfair_lock_unlock(&_lock);
    if (!isCurrent) return;
    
    __weak typeof(self) weakSelf = self;
    AFURLSessionTaskProgressBlock ownProgressBlock = request.uploadProgressBlock;
    request.uploadProgressBlock = ^(NSProgress *progress) {
        if (ownProgressBlock) ownProgressBlock(progress);
        [weakSelf fragment:fragment hasProgress:progress run:run];
    };
    [request startWithCompletionBlockWithSuccess:^(__kindof HJCoreRequest *request) {
        [weakSelf fragment:fragment endedWithInfo:request.responseObject error:nil canRetry:NO run:run];
    } failure:^(__kindof HJCoreRequest *request) {
        [weakSelf fragment:fragment failedWithRequest:request run:run];
    }];
    
    // Cancelled before the request was started: the stop came too early
    if (![self isCurrentRun:run]) [request stop];
}

- (void)fragment:(HJUploadFileFragment *)fragment failedWithRequest:(HJCoreRequest *)request run:(NSUInteger)run {
    if (![self isCurrentRun:run]) return;
    
    NSError *error = request.error ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorUnknown userInfo:nil];
    HJUploadConfig *settings = self.settings;
    BOOL canRetry = settings.retryEnable;
    if (canRetry) {
        BOOL (^shouldRetry)(HJCoreRequest *, NSError *) = settings.shouldRetryBlock;
        canRetry = shouldRetry ? shouldRetry(request, error) : [HJRetryPolicy isTemporaryError:error statusCode:request.response.statusCode];
    }
    [self fragment:fragment endedWithInfo:request.responseObject error:error canRetry:canRetry run:run];
}

- (void)fragment:(HJUploadFileFragment *)fragment
   endedWithInfo:(id)info
           error:(NSError *)error
        canRetry:(BOOL)canRetry
             run:(NSUInteger)run {
    if (!error) {
        // After the fragment was read: it can be a part of another content than the fragments before
        error = [fragment.block checkFile];
        if (error) info = nil;
    }
    os_unfair_lock_lock(&_lock);
    if (run != _run) {
        os_unfair_lock_unlock(&_lock);
        return;
    }
    [_requests removeObjectForKey:fragment.fragmentId];
    fragment.status = error ? HJUploadStatusFailure : HJUploadStatusSuccess;
    fragment.error = error;
    fragment.callbackInfo = info;
    int64_t count = [self setSentBytes:error ? 0 : HJUploadBytes(fragment) ofFragment:fragment];
    BOOL isLast = --_activeCount == 0;
    BOOL hasNext = _waiting.count > 0;
    os_unfair_lock_unlock(&_lock);
    
    if (error && !canRetry) {
        // The others would be useless
        [self finishRun:run];
        return;
    }
    if (!error) [self reportByteCount:count];
    if (hasNext) {
        // The result comes on the main queue, where no file should be read
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            [weakSelf sendNextFragmentOfRun:run];
        });
    }
    if (!isLast) return;
    
    NSMutableArray *failed = [NSMutableArray array];
    for (HJUploadFileFragment *fragment in [self fragments]) {
        if (fragment.status == HJUploadStatusFailure) [failed addObject:fragment];
    }
    if (failed.count > 0) {
        __weak typeof(self) weakSelf = self;
        if ([_retryPolicy scheduleRetry:^{ [weakSelf sendFragments:failed run:run]; }]) return;
    }
    [self finishRun:run];
}

/// Ends the run with the results of the fragments
- (void)finishRun:(NSUInteger)run {
    BOOL hasFailed = NO;
    for (HJUploadFileFragment *fragment in [self fragments]) {
        if (fragment.status != HJUploadStatusSuccess) hasFailed = YES;
    }
    // A file can change after its last fragment, while the others are still being sent
    NSMapTable<HJUploadFileBlock *, NSError *> *fileErrors = [NSMapTable strongToStrongObjectsMapTable];
    if (!hasFailed) {
        for (HJUploadFileBlock *block in self.blocks) {
            NSError *error = [block checkFile];
            if (error) [fileErrors setObject:error forKey:block];
        }
        hasFailed = fileErrors.count > 0;
    }
    if (![self endRun:run status:hasFailed ? HJUploadStatusFailure : HJUploadStatusSuccess]) return;
    
    NSDictionary *lastInfo = nil;
    NSError *lastError = nil;
    for (HJUploadFileBlock *block in self.blocks) {
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        NSError *error = nil;
        HJUploadStatus status = HJUploadStatusSuccess;
        for (HJUploadFileFragment *fragment in block.fragments) {
            info[fragment.fragmentId] = fragment.callbackInfo;
            if (fragment.error) error = HJUploadErrorWithUnderlyingError(fragment.error, error);
            if (fragment.status == HJUploadStatusFailure) status = HJUploadStatusFailure;
            if (fragment.status != HJUploadStatusSuccess && status == HJUploadStatusSuccess) status = HJUploadStatusCancel;
        }
        NSError *fileError = [fileErrors objectForKey:block];
        if (fileError) {
            error = fileError;
            status = HJUploadStatusFailure;
        }
        block.status = status;
        block.error = error;
        block.callbackInfo = info.count > 0 ? [info copy] : nil;
        lastInfo = block.callbackInfo;
        if (error) lastError = HJUploadErrorWithUnderlyingError(error, lastError);
    }
    
    if (!hasFailed) [self reportByteCount:_totalByteCount isEnd:YES];
    [self completeWithInfo:lastInfo error:lastError];
}

- (void)completeWithInfo:(id)info error:(NSError *)error {
    self.callbackInfo = info;
    self.error = error;
    HJTaskCompletionHandler taskCompletion = self.taskCompletion;
    if (taskCompletion) taskCompletion(info, error);
}

#pragma mark - Progress

/// Returns the bytes of all fragments. Call it with the lock.
- (int64_t)setSentBytes:(int64_t)bytes ofFragment:(HJUploadFileFragment *)fragment {
    _sentByteCount += bytes - _sentBytes[fragment.fragmentId].longLongValue;
    _sentBytes[fragment.fragmentId] = @(bytes);
    return _sentByteCount;
}

/// The request also counts the bytes around those of the fragment
- (void)fragment:(HJUploadFileFragment *)fragment hasProgress:(NSProgress *)progress run:(NSUInteger)run {
    int64_t size = HJUploadBytes(fragment), total = progress.totalUnitCount, sent = progress.completedUnitCount;
    int64_t bytes = total > 0 ? (int64_t)(size * MIN((double)sent / total, 1)) : MIN(sent, size);
    
    os_unfair_lock_lock(&_lock);
    BOOL isCurrent = run == _run && _requests[fragment.fragmentId] != nil;
    int64_t count = isCurrent ? [self setSentBytes:bytes ofFragment:fragment] : 0;
    os_unfair_lock_unlock(&_lock);
    if (isCurrent) [self reportByteCount:count];
}

- (void)reportByteCount:(int64_t)count {
    [self reportByteCount:count isEnd:NO];
}

/// The progress never goes back, for example for a retry, and is complete only when the server has answered everything
- (void)reportByteCount:(int64_t)count isEnd:(BOOL)isEnd {
    @synchronized (self) {
        int64_t total = _totalByteCount;
        if (count <= _fileProgress.completedUnitCount || (count >= total && !isEnd)) return;
        _fileProgress.totalUnitCount = total;
        _fileProgress.completedUnitCount = count;
        HJTaskProgressHandler taskProgress = self.taskProgress;
        if (taskProgress) taskProgress(_fileProgress);
    }
}

#pragma mark - HJTaskProtocol

- (BOOL)taskAllowBackground {
    return self.settings.allowBackground;
}

- (void)startTask {
    HJUploadConfig *settings = self.settings;
    @synchronized (self) {
        _fileProgress = [NSProgress discreteProgressWithTotalUnitCount:NSURLSessionTransferSizeUnknown];
    }
    os_unfair_lock_lock(&_lock);
    NSUInteger run = ++_run;
    _requests = [NSMutableDictionary dictionary];
    _sentBytes = [NSMutableDictionary dictionary];
    _sentByteCount = 0;
    _retryPolicy = [HJRetryPolicy policyWithRetryEnable:settings.retryEnable
                                             retryCount:settings.retryCount
                                          retryInterval:settings.retryInterval];
    self.status = HJUploadStatusProcessing;
    self.error = nil;
    self.callbackInfo = nil;
    os_unfair_lock_unlock(&_lock);
    
    // Not here: cancelTask is called after this has returned, and preprocess can take long
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [weakSelf startRun:run];
    });
}

- (void)cancelTask {
    os_unfair_lock_lock(&_lock);
    NSUInteger run = _run;
    os_unfair_lock_unlock(&_lock);
    [self endRun:run status:HJUploadStatusCancel];
}

#pragma mark - NSSecureCoding

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if (self = [super initWithCoder:coder]) {
        _settings = HJUploadSettingsOfConfig(nil);
        self.sourceId = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(sourceId))];
        self.taskKey = self.sourceId;
        self.blocks = [coder decodeArrayOfObjectsOfClass:[HJUploadFileBlock class] forKey:NSStringFromSelector(@selector(blocks))] ?: @[];
        for (HJUploadFileBlock *block in self.blocks) block.source = self;
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [super encodeWithCoder:coder];
    [coder encodeObject:self.sourceId forKey:NSStringFromSelector(@selector(sourceId))];
    [coder encodeObject:self.blocks forKey:NSStringFromSelector(@selector(blocks))];
}

#pragma mark - NSCopying

- (id)copyWithZone:(NSZone *)zone {
    HJUploadFileSource *source = [super copyWithZone:zone];
    // Tasks with the same key would cancel each other
    source.sourceId = NSUUID.UUID.UUIDString;
    source.taskKey = source.sourceId;
    source.blocks = [[NSArray alloc] initWithArray:self.blocks copyItems:YES];
    for (HJUploadFileBlock *block in source.blocks) block.source = source;
    source.config = self.config;
    source.preprocess = self.preprocess;
    source.request = self.request;
    return source;
}

@end
