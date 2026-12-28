//
//  HJChainRequest.m
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJChainRequest.h"
#import "HJNetworkPrivate.h"
#import "HJRequestGroupRun.h"
#import "HJCoreRequest.h"
#import <os/lock.h>

/// A request that has not been started yet
@interface HJChainStep : NSObject
@property (nonatomic, strong) HJCoreRequest *request;
@property (nonatomic, copy) HJChainCallback callback;
@end

@implementation HJChainStep
@end


@interface HJChainRequest() <HJRequestAccessoryHost>
@property (nonatomic, strong, readwrite) NSError *error;
/// nil when the chain is not running
@property (atomic, strong) HJRequestGroupRun *run;
/// The last one that was started
@property (atomic, strong) HJCoreRequest *currentRequest;
/// Set if the last run failed
@property (nonatomic, strong) HJCoreRequest *failedRequest;
@end


@implementation HJChainRequest {
    os_unfair_lock _runLock;
    os_unfair_lock _accessoriesLock;
    /// Both guarded by @synchronized on _requests: `stop` can be called on any thread
    NSMutableArray<HJCoreRequest *> *_requests;
    /// A step is removed when it starts. Not keeping the callback breaks the retain cycle when it captures the chain.
    NSMutableArray<HJChainStep *> *_steps;
    BOOL _ended;
}

@synthesize requestAccessories = _requestAccessories;

- (instancetype)init {
    self = [super init];
    if (self) {
        _requests = [NSMutableArray array];
        _steps = [NSMutableArray array];
    }
    return self;
}

- (NSArray<HJCoreRequest *> *)requestArray {
    @synchronized (_requests) {
        return [_requests copy];
    }
}

- (void)addRequest:(HJCoreRequest *)request callback:(HJChainCallback)callback {
    HJChainStep *step = [HJChainStep new];
    step.request = request;
    step.callback = callback;
    @synchronized (_requests) {
        if (_ended) {
            // The first one for the next run
            _ended = NO;
            [_requests removeAllObjects];
        }
        [_requests addObject:request];
        [_steps addObject:step];
    }
}

- (void)start {
    HJRequestGroupRun *run = [HJRequestGroupRun new];
    os_unfair_lock_lock(&_runLock);
    HJRequestGroupRun *last = self.run;
    if (last && !last.isStopped) {
        os_unfair_lock_unlock(&_runLock);
        HJLog(nil, @"Error! Chain request has already started.");
        return;
    }
    self.run = run;
    os_unfair_lock_unlock(&_runLock);

    BOOL empty = ![self hasSteps];
    if (!empty) [self clearResult];
    HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStart:), self);
    
    if (empty) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.run == run && [self hasSteps]) {
                // Added since
                [self clearResult];
                [self continueRun:run];
            } else {
                [self finishRun:run failedRequest:self.failedRequest error:self.error];
            }
        });
    } else {
        [self continueRun:run];
    }
}

- (void)stop {
    os_unfair_lock_lock(&_runLock);
    HJRequestGroupRun *run = self.run;
    os_unfair_lock_unlock(&_runLock);
    BOOL running = [run stop];
    HJCoreRequest *request = self.currentRequest;
    dispatch_block_t stopCurrent = [request blockToStopCurrentRun];
    // Before the accessories are called: they can add new requests and start the chain again
    if (running || !run) {
        @synchronized (_requests) {
            [_requests removeAllObjects];
            [_steps removeAllObjects];
        }
    }
    if (!running) return;
    HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStop:), self);
    // Scoped to the run active when `stop` was called: a restarted chain or request goes on.
    if (stopCurrent) stopCurrent();
    HJNotifyAccessories([self accessoriesSnapshot], @selector(requestDidStop:), self);
}

#pragma mark - Private

- (BOOL)hasSteps {
    @synchronized (_requests) {
        return _steps.count > 0;
    }
}

- (void)clearResult {
    self.error = nil;
    self.failedRequest = nil;
}

/// Starts the next request, or finishes after the last one
- (void)continueRun:(HJRequestGroupRun *)run {
    if (self.run != run) return;  // started again by a callback
    
    HJChainStep *step = nil;
    if (!run.isStopped) {
        @synchronized (_requests) {
            step = _steps.firstObject;
            if (step) [_steps removeObjectAtIndex:0];
        }
    }
    if (!step) {
        // After the callbacks of `stop`, if it was called in one of ours
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!run.isStopped && [self hasSteps]) {
                [self continueRun:run];  // added since
            } else {
                [self finishRun:run failedRequest:nil error:nil];
            }
        });
        return;
    }
    
    HJCoreRequest *request = step.request;
    self.currentRequest = request;
    request.delegate = nil;
    [request clearCompletionBlock];
    // Keeps the chain while it runs: the request releases the block when it calls it
    [request addGroupCompletion:^(HJCoreRequest *request, BOOL succeed) {
        if (self.run != run) return;
        if (succeed && !run.isStopped) {
            if (step.callback) step.callback(self, request);
            [self continueRun:run];
        } else {
            [self finishRun:run failedRequest:request error:request.error];
        }
    }];
    [request start];
    if (run.isStopped && self.run == run) [request stop];  // `stop` can have missed it
}

- (void)finishRun:(HJRequestGroupRun *)run failedRequest:(HJCoreRequest *)request error:(NSError *)error {
    os_unfair_lock_lock(&_runLock);
    if (self.run != run || ![run end]) {
        os_unfair_lock_unlock(&_runLock);
        return;
    }
    // The chain has ended before the callbacks: they can start it again
    self.run = nil;
    os_unfair_lock_unlock(&_runLock);

    BOOL stopped = run.isStopped;
    if (stopped) {
        error = HJCancelledError();
        // Never nil for the delegate, also when the chain had not reached any
        request = request ?: self.currentRequest ?: [HJCoreRequest new];
    } else {
        @synchronized (_requests) {
            _ended = YES;
            [_steps removeAllObjects];
        }
    }
    self.currentRequest = nil;
    self.failedRequest = request;
    self.error = error;
    id<HJChainRequestDelegate> delegate = _delegate;
    
    if (!stopped) HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStop:), self);
    BOOL startedAgain = self.run != nil;
    if (startedAgain) {
        // By an accessory, the new run has cleared them
        self.failedRequest = request;
        self.error = error;
    }
    if (request) {
        if ([delegate respondsToSelector:@selector(chainRequestFailed:failedCoreRequest:)]) {
            [delegate chainRequestFailed:self failedCoreRequest:request];
        }
    } else {
        if ([delegate respondsToSelector:@selector(chainRequestFinished:)]) {
            [delegate chainRequestFinished:self];
        }
    }
    if (startedAgain) [self clearResult];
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
