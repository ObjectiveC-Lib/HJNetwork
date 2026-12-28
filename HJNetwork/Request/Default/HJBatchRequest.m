//
//  HJBatchRequest.m
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJBatchRequest.h"
#import "HJNetworkPrivate.h"
#import "HJRequestGroupRun.h"
#import "HJBaseRequest.h"
#import <os/lock.h>

@interface HJBatchRequest() <HJRequestAccessoryHost>
@property (nonatomic, strong, readwrite) HJBaseRequest *failedRequest;
@property (nonatomic, strong, readwrite) NSArray<HJBaseRequest *> *failedRequestArray;
@property (nonatomic, strong, readwrite) NSError *error;
/// nil when the batch is not running
@property (atomic, strong) HJRequestGroupRun *run;
@end


@implementation HJBatchRequest {
    os_unfair_lock _runLock;
    os_unfair_lock _accessoriesLock;
    NSUInteger _runCount;
    /// `run` while a start method with arguments has not begun it yet, guarded by _runLock
    HJRequestGroupRun *_preparedRun;
    /// What belongs to _preparedRun is set
    BOOL _isPrepared;
}

@synthesize requestAccessories = _requestAccessories;

- (instancetype)initWithRequestArray:(NSArray<HJBaseRequest *> *)requestArray {
    self = [super init];
    if (self) {
        _requestArray = [requestArray copy];
        _failedRequestArray = @[];
        for (HJBaseRequest * req in _requestArray) {
            if (![req isKindOfClass:[HJBaseRequest class]]) {
                HJLog(nil, @"Error, request item must be HJBaseRequest instance.");
                return nil;
            }
        }
    }
    return self;
}

/// The run of a start method with arguments, or a new one. nil if the batch is running.
- (nullable HJRequestGroupRun *)takeRun {
    // Released after the lock: an error can be an object of the app, whose dealloc can use the batch
    NS_VALID_UNTIL_END_OF_SCOPE HJRequestGroupRun *last = nil;
    NS_VALID_UNTIL_END_OF_SCOPE NSError *oldError = nil;
    NS_VALID_UNTIL_END_OF_SCOPE HJBaseRequest *oldFailedRequest = nil;
    NS_VALID_UNTIL_END_OF_SCOPE NSArray<HJBaseRequest *> *oldFailedRequests = nil;
    HJRequestGroupRun *run = nil;
    os_unfair_lock_lock(&_runLock);
    last = self.run;
    if (last && last == _preparedRun && _isPrepared) {
        run = last;
    } else if (!last || last.isStopped) {
        run = [HJRequestGroupRun new];
        self.run = run;
    }
    if (run) {
        _preparedRun = nil;
        _runCount++;
        oldError = _error;
        oldFailedRequest = _failedRequest;
        oldFailedRequests = _failedRequestArray;
        _error = nil;
        _failedRequest = nil;
        _failedRequestArray = @[];
    }
    os_unfair_lock_unlock(&_runLock);
    return run;
}

/// Calls `start`, which a subclass can override, once the block has set what belongs to the run. Another start meanwhile
/// changes nothing: nobody can set anything for a batch that is running.
- (void)startAfterPreparing:(NS_NOESCAPE dispatch_block_t)prepare {
    HJRequestGroupRun *run = [HJRequestGroupRun new];
    NS_VALID_UNTIL_END_OF_SCOPE HJRequestGroupRun *last = nil;
    os_unfair_lock_lock(&_runLock);
    last = self.run;
    BOOL isFree = !last || last.isStopped;
    if (isFree) {
        self.run = run;
        _preparedRun = run;
        _isPrepared = NO;
    }
    os_unfair_lock_unlock(&_runLock);
    if (!isFree) {
        HJLog(nil, @"Error! Batch request has already started.");
        return;
    }
    
    prepare();
    os_unfair_lock_lock(&_runLock);
    _isPrepared = YES;
    os_unfair_lock_unlock(&_runLock);
    [self start];
    
    // A subclass can decide not to start, or to do it later
    os_unfair_lock_lock(&_runLock);
    if (_preparedRun == run) {
        _preparedRun = nil;
        self.run = last;  // nil, or one that was stopped and still has to be reported
    }
    os_unfair_lock_unlock(&_runLock);
}

- (void)start {
    HJRequestGroupRun *run = [self takeRun];
    if (!run) {
        HJLog(nil, @"Error! Batch request has already started.");
        return;
    }
    HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStart:), self);
    
    // The same request can be in the array twice
    NSMutableOrderedSet<HJBaseRequest *> *waiting = [NSMutableOrderedSet orderedSetWithArray:_requestArray];
    // Those that have not ended, only used on the main queue
    NSMutableSet<HJBaseRequest *> *pending = [waiting.set mutableCopy];
    BOOL empty = waiting.count == 0;
    while (waiting.count > 0 && !run.isStopped) {
        if (self.run != run) return;  // started again by a callback
        HJBaseRequest *req = waiting.firstObject;
        [waiting removeObjectAtIndex:0];
        req.delegate = nil;
        req.loadMore = self.loadMore;
        [req clearCompletionBlock];
        // Keeps the batch while it runs: the request releases the block when it calls it
        [req addGroupCompletion:^(HJBaseRequest *request, BOOL succeed) {
            [self request:request didEnd:succeed pending:pending run:run];
        }];
        [req start];
        if (run.isStopped && self.run == run) [req stop];  // `stop` can have missed it
    }
    
    if (empty || waiting.count > 0) {
        // Empty, or stopped before all have started
        NSSet *unstarted = [waiting.set copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            [pending minusSet:unstarted];
            if (pending.count == 0) [self finishRun:run];
        });
    }
}

- (void)stop {
    os_unfair_lock_lock(&_runLock);
    HJRequestGroupRun *run = self.run;
    BOOL isPreparing = run && run == _preparedRun;
    os_unfair_lock_unlock(&_runLock);
    if (isPreparing) return;  // as if it was called just before the start
    if (!run) {
        self.loadMore = NO;
        [self clearCompletionBlock];
        return;
    }
    if (![run stop]) return;
    
    // Accessories of the batch and of the requests can start the batch again: the new run goes on
    NSMutableArray<dispatch_block_t> *stops = [NSMutableArray array];
    for (HJBaseRequest *req in _requestArray) [stops addObject:[req blockToStopCurrentRun]];
    HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStop:), self);
    if (self.run == run) self.loadMore = NO;
    // They end as cancelled, and with the last one the batch
    for (dispatch_block_t stop in stops) stop();
    HJNotifyAccessories([self accessoriesSnapshot], @selector(requestDidStop:), self);
}

- (void)startWithCompletionBlockWithSuccess:(void (^)(HJBatchRequest *batchRequest))success
                                    failure:(void (^)(HJBatchRequest *batchRequest))failure {
    [self startWithCompletionBlockWithSuccess:success
                                      failure:failure
                                     loadMore:NO];
}

- (void)startWithCompletionBlockWithSuccess:(void (^)(HJBatchRequest *batchRequest))success
                                    failure:(void (^)(HJBatchRequest *batchRequest))failure
                                   loadMore:(BOOL)loadMore {
    [self startAfterPreparing:^{
        self.loadMore = loadMore;
        [self setCompletionBlockWithSuccess:success failure:failure];
    }];
}

- (void)setCompletionBlockWithSuccess:(void (^)(HJBatchRequest *batchRequest))success
                              failure:(void (^)(HJBatchRequest *batchRequest))failure {
    self.successCompletionBlock = success;
    self.failureCompletionBlock = failure;
}

- (void)clearCompletionBlock {
    // nil out to break the retain cycle.
    self.successCompletionBlock = nil;
    self.failureCompletionBlock = nil;
}

- (BOOL)isDataFromCache {
    if (_requestArray.count == 0) return NO;
    BOOL result = YES;
    for (HJBaseRequest *request in _requestArray) {
        if (!request.isDataFromCache) {
            result = NO;
            break;
        }
    }
    return result;
}

#pragma mark - Private

- (void)request:(HJBaseRequest *)request didEnd:(BOOL)succeed pending:(NSMutableSet *)pending run:(HJRequestGroupRun *)run {
    if (self.run != run) return;
    
    [pending removeObject:request];
    if (!succeed) {
        if (!self.failedRequest) self.failedRequest = request;
        self.failedRequestArray = [self.failedRequestArray arrayByAddingObject:request];
    }
    if (pending.count == 0) [self finishRun:run];
}

- (void)finishRun:(HJRequestGroupRun *)run {
    os_unfair_lock_lock(&_runLock);
    if (self.run != run || ![run end]) {
        os_unfair_lock_unlock(&_runLock);
        return;
    }
    // The batch has ended before the callbacks: they can start it again
    self.run = nil;
    NSUInteger count = _runCount;
    os_unfair_lock_unlock(&_runLock);

    BOOL stopped = run.isStopped;
    BOOL succeed = !stopped && !self.failedRequest;
    self.error = stopped ? HJCancelledError() : self.failedRequest.error;
    
    // Before the accessories are called: they can start the batch again with new blocks, which belong to the new run
    void (^completion)(HJBatchRequest *) = succeed ? self.successCompletionBlock : self.failureCompletionBlock;
    [self clearCompletionBlock];
    id<HJBatchRequestDelegate> delegate = _delegate;
    NSError *error = self.error;
    HJBaseRequest *failedRequest = self.failedRequest;
    NSArray<HJBaseRequest *> *failedRequests = self.failedRequestArray;
    NSMapTable<HJBaseRequest *, HJRequestResult *> *results = [NSMapTable strongToStrongObjectsMapTable];
    for (HJBaseRequest *request in _requestArray) {
        HJRequestResult *result = request.result;
        if (result) [results setObject:result forKey:request];
    }

    if (!stopped) HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStop:), self);

    // Re-check before each callback: either requestWillStop: or delegate may have started a new run.
    void (^report)(dispatch_block_t) = ^(dispatch_block_t block) {
        os_unfair_lock_lock(&self->_runLock);
        BOOL restarted = self->_runCount != count;
        os_unfair_lock_unlock(&self->_runLock);
        if (!restarted) {
            block();
            return;
        }
        NSError *savedError = self.error;
        HJBaseRequest *savedFailed = self.failedRequest;
        NSArray<HJBaseRequest *> *savedFailedArray = self.failedRequestArray;
        self.error = error;
        self.failedRequest = failedRequest;
        self.failedRequestArray = failedRequests;
        dispatch_block_t wrapped = block;
        for (HJBaseRequest *request in results) {
            HJRequestResult *result = [results objectForKey:request];
            dispatch_block_t inner = wrapped;
            wrapped = ^{ [request performWithResult:result block:inner]; };
        }
        wrapped();
        if (self.error == error) self.error = savedError;
        if (self.failedRequest == failedRequest) self.failedRequest = savedFailed;
        if (self.failedRequestArray == failedRequests) self.failedRequestArray = savedFailedArray;
    };

    report(^{
        if (succeed) {
            if ([delegate respondsToSelector:@selector(batchRequestFinished:)]) [delegate batchRequestFinished:self];
        } else {
            if ([delegate respondsToSelector:@selector(batchRequestFailed:)]) [delegate batchRequestFailed:self];
        }
    });
    if (completion) report(^{ completion(self); });
    
    if (!stopped) HJNotifyAccessories([self accessoriesSnapshot], @selector(requestDidStop:), self);
}

#pragma mark - Request Accessories

- (NSMutableArray<id<HJRequestAccessory>> *)requestAccessories {
    os_unfair_lock_lock(&_accessoriesLock);
    NSMutableArray<id<HJRequestAccessory>> *copy = [_requestAccessories mutableCopy];
    os_unfair_lock_unlock(&_accessoriesLock);
    return copy;
}

- (void)setRequestAccessories:(NSMutableArray<id<HJRequestAccessory>> *)requestAccessories {
    NSMutableArray<id<HJRequestAccessory>> *copy = requestAccessories ? [requestAccessories mutableCopy] : nil;
    // Released after the lock, here and below: the dealloc of an accessory is code of the app and can use the request
    NS_VALID_UNTIL_END_OF_SCOPE NSMutableArray<id<HJRequestAccessory>> *old = nil;
    os_unfair_lock_lock(&_accessoriesLock);
    old = _requestAccessories;
    _requestAccessories = copy;
    os_unfair_lock_unlock(&_accessoriesLock);
}

- (void)addAccessory:(id<HJRequestAccessory>)accessory {
    if (!accessory) return;
    os_unfair_lock_lock(&_accessoriesLock);
    if (!_requestAccessories) _requestAccessories = [NSMutableArray array];
    [_requestAccessories addObject:accessory];
    os_unfair_lock_unlock(&_accessoriesLock);
}

- (NSArray<id<HJRequestAccessory>> *)accessoriesSnapshot {
    os_unfair_lock_lock(&_accessoriesLock);
    NSArray<id<HJRequestAccessory>> *snapshot = [_requestAccessories copy];
    os_unfair_lock_unlock(&_accessoriesLock);
    return snapshot;
}

- (void)removeAccessory:(id<HJRequestAccessory>)accessory {
    if (!accessory) return;
    NS_VALID_UNTIL_END_OF_SCOPE id<HJRequestAccessory> removed = accessory;
    os_unfair_lock_lock(&_accessoriesLock);
    [_requestAccessories removeObjectIdenticalTo:removed];
    os_unfair_lock_unlock(&_accessoriesLock);
}

- (void)replaceSingleRunAccessory:(id<HJRequestAccessory>)accessory ofClass:(Class)cls {
    if (!accessory) return;
    NS_VALID_UNTIL_END_OF_SCOPE NSArray<id<HJRequestAccessory>> *old = nil;
    os_unfair_lock_lock(&_accessoriesLock);
    old = [_requestAccessories copy];
    if (!_requestAccessories) {
        _requestAccessories = [NSMutableArray array];
    } else if (cls) {
        for (NSInteger i = (NSInteger)_requestAccessories.count - 1; i >= 0; i--) {
            if ([_requestAccessories[(NSUInteger)i] isKindOfClass:cls]) {
                [_requestAccessories removeObjectAtIndex:(NSUInteger)i];
            }
        }
    }
    [_requestAccessories addObject:accessory];
    os_unfair_lock_unlock(&_accessoriesLock);
}

@end
