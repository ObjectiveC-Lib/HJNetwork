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

/// A request that has not been started yet
@interface HJChainStep : NSObject
@property (nonatomic, strong) HJCoreRequest *request;
@property (nonatomic, copy) HJChainCallback callback;
@end

@implementation HJChainStep
@end


@interface HJChainRequest()
@property (nonatomic, strong, readwrite) NSError *error;
/// nil when the chain is not running
@property (atomic, strong) HJRequestGroupRun *run;
/// The last one that was started
@property (atomic, strong) HJCoreRequest *currentRequest;
/// Set if the last run failed
@property (nonatomic, strong) HJCoreRequest *failedRequest;
@end


@implementation HJChainRequest {
    /// Both guarded by @synchronized on _requests: `stop` can be called on any thread
    NSMutableArray<HJCoreRequest *> *_requests;
    /// A step is removed when it starts. Not keeping the callback breaks the retain cycle when it captures the chain.
    NSMutableArray<HJChainStep *> *_steps;
    BOOL _ended;
}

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
    HJRequestGroupRun *last = self.run;
    if (last && !last.isStopped) {
        HJLog(nil, @"Error! Chain request has already started.");
        return;
    }
    HJRequestGroupRun *run = [HJRequestGroupRun new];
    self.run = run;
    BOOL empty = ![self hasSteps];
    if (!empty) [self clearResult];
    HJNotifyAccessories(self.requestAccessories, @selector(requestWillStart:), self);
    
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
    HJRequestGroupRun *run = self.run;
    BOOL running = [run stop];
    HJCoreRequest *request = self.currentRequest;
    // Before the accessories are called: they can add new requests and start the chain again
    if (running || !run) {
        @synchronized (_requests) {
            [_requests removeAllObjects];
            [_steps removeAllObjects];
        }
    }
    if (!running) return;
    HJNotifyAccessories(self.requestAccessories, @selector(requestWillStop:), self);
    // Ends as cancelled, and with it the chain
    if (self.run == run || self.currentRequest != request) [request stop];
    HJNotifyAccessories(self.requestAccessories, @selector(requestDidStop:), self);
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
    if (self.run != run || ![run end]) return;
    
    // The chain has ended before the callbacks: they can start it again
    self.run = nil;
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
    
    if (!stopped) HJNotifyAccessories(self.requestAccessories, @selector(requestWillStop:), self);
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
    if (!stopped) HJNotifyAccessories(self.requestAccessories, @selector(requestDidStop:), self);
}

#pragma mark - Request Accessoies

- (void)addAccessory:(id<HJRequestAccessory>)accessory {
    if (!self.requestAccessories) {
        self.requestAccessories = [NSMutableArray array];
    }
    [self.requestAccessories addObject:accessory];
}

@end
