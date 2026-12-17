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

@interface HJBatchRequest()
@property (nonatomic, strong, readwrite) HJBaseRequest *failedRequest;
@property (nonatomic, strong, readwrite) NSArray<HJBaseRequest *> *failedRequestArray;
@property (nonatomic, strong, readwrite) NSError *error;
/// nil when the batch is not running
@property (atomic, strong) HJRequestGroupRun *run;
@end


@implementation HJBatchRequest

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

- (void)start {
    HJRequestGroupRun *last = self.run;
    if (last && !last.isStopped) {
        HJLog(nil, @"Error! Batch request has already started.");
        return;
    }
    HJRequestGroupRun *run = [HJRequestGroupRun new];
    self.run = run;
    self.error = nil;
    self.failedRequest = nil;
    self.failedRequestArray = @[];
    HJNotifyAccessories(self.requestAccessories, @selector(requestWillStart:), self);
    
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
    HJRequestGroupRun *run = self.run;
    if (!run) {
        self.loadMore = NO;
        [self clearCompletionBlock];
        return;
    }
    if (![run stop]) return;
    
    // Accessories of the batch and of the requests can start the batch again: the new run goes on
    NSMutableArray<dispatch_block_t> *stops = [NSMutableArray array];
    for (HJBaseRequest *req in _requestArray) [stops addObject:[req blockToStopCurrentRun]];
    HJNotifyAccessories(self.requestAccessories, @selector(requestWillStop:), self);
    if (self.run == run) self.loadMore = NO;
    // They end as cancelled, and with the last one the batch
    for (dispatch_block_t stop in stops) stop();
    HJNotifyAccessories(self.requestAccessories, @selector(requestDidStop:), self);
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
    self.loadMore = loadMore;
    [self setCompletionBlockWithSuccess:success failure:failure];
    [self start];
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
    BOOL result = YES;
    for (HJBaseRequest *request in _requestArray) {
        if (!request.isDataFromCache) {
            result = NO;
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
    if (self.run != run || ![run end]) return;
    
    // The batch has ended before the callbacks: they can start it again
    self.run = nil;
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

    if (!stopped) HJNotifyAccessories(self.requestAccessories, @selector(requestWillStop:), self);

    // A new run has cleared them. Its own results only come later, on the main queue.
    BOOL startedAgain = self.run != nil;
    if (startedAgain) {
        self.error = error;
        self.failedRequest = failedRequest;
        self.failedRequestArray = failedRequests;
    }
    dispatch_block_t report = ^{
        if (succeed) {
            if ([delegate respondsToSelector:@selector(batchRequestFinished:)]) [delegate batchRequestFinished:self];
        } else {
            if ([delegate respondsToSelector:@selector(batchRequestFailed:)]) [delegate batchRequestFailed:self];
        }
        if (completion) completion(self);
    };
    if (startedAgain) {
        // The requests show the answers of this run meanwhile
        for (HJBaseRequest *request in results) {
            HJRequestResult *result = [results objectForKey:request];
            dispatch_block_t inner = report;
            report = ^{ [request performWithResult:result block:inner]; };
        }
    }
    report();
    if (startedAgain) {
        self.error = nil;
        self.failedRequest = nil;
        self.failedRequestArray = @[];
    }
    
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
