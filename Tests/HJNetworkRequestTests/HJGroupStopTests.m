//
//  HJGroupStopTests.m
//  HJNetwork
//
//  Batches and chains that are stopped or started again, and accessories of requests that are used again
//

#import "HJTestRequest.h"
#import <HJNetwork/HJNetworkAccessory.h>

@interface HJGroupStopTests : HJRequestTestCase
@end

/// Keeps the last failed request of a chain
@interface HJChainObserver : HJTestObserver
@property (nonatomic, strong) HJCoreRequest *failedRequest;
@end
@implementation HJChainObserver
- (void)chainRequestFailed:(HJChainRequest *)chainRequest failedCoreRequest:(HJCoreRequest *)request {
    self.failedRequest = request;
    [super chainRequestFailed:chainRequest failedCoreRequest:request];
}
@end

@implementation HJGroupStopTests {
    HJChainObserver *_observer;
}

- (void)setUp {
    [super setUp];
    _observer = [HJChainObserver new];
}

- (HJBatchRequest *)batch:(NSArray<NSString *> *)paths {
    NSMutableArray *requests = [NSMutableArray array];
    for (NSString *path in paths) [requests addObject:[self request:path]];
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:requests];
    batch.delegate = _observer;
    [batch addAccessory:_observer];
    return batch;
}

- (HJChainRequest *)chain:(NSArray<NSString *> *)paths {
    HJChainRequest *chain = [HJChainRequest new];
    chain.delegate = _observer;
    [chain addAccessory:_observer];
    for (NSString *path in paths) [chain addRequest:[self request:path] callback:nil];
    return chain;
}

- (BOOL)waitForEvent:(NSString *)event {
    NSMutableArray *events = _observer.events;
    BOOL seen = [self waitUntil:^{ return [events containsObject:event]; }];
    [self waitFor:0.1];
    return seen;
}

static NSArray *HJStopped(void) { return @[@"willStart", @"willStop", @"didStop", @"failed"]; }

#pragma mark - Batch

/// Before: nobody was told
- (void)testStoppedBatchFailsOnce {
    for (NSArray *paths in @[@[@"/slow", @"/slow"], @[@"/ok", @"/slow"], @[]]) {
        [_observer.events removeAllObjects];
        HJBatchRequest *batch = [self batch:paths];
        __block int failures = 0;
        [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { XCTFail(); } failure:^(HJBatchRequest *b) { failures++; }];
        [batch stop];
        [batch stop];
        XCTAssertEqual(failures, 0, @"after stop returns");
        XCTAssertTrue([self waitForEvent:@"failed"]);
        XCTAssertEqual(failures, 1);
        XCTAssertEqual(batch.error.code, NSURLErrorCancelled);
        XCTAssertEqualObjects(_observer.events, HJStopped());
        for (HJBaseRequest *request in batch.failedRequestArray) XCTAssertEqual(request.error.code, NSURLErrorCancelled);
    }
}

- (void)testStoppingABatchWhileItStarts {
    HJBatchRequest *batch = [self batch:@[@"/ok", @"/ok"]];
    __weak HJBatchRequest *weakBatch = batch;
    _observer.onEvent = ^(NSString *event) { if ([event isEqualToString:@"willStart"]) [weakBatch stop]; };
    __block int failures = 0;
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { XCTFail(); } failure:^(HJBatchRequest *b) { failures++; }];
    XCTAssertTrue([self waitForEvent:@"failed"]);
    XCTAssertEqual(failures, 1);
    XCTAssertEqualObjects(_observer.events, HJStopped());
    XCTAssertEqual(self.server.requests.count, 0);
}

/// Only the last run is reported, as with single requests
- (void)testBatchStartedAgainRightAfterStop {
    HJBatchRequest *batch = [self batch:@[@"/ok", @"/ok"]];
    __block int successes = 0;
    [batch start];
    [batch stop];
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { successes++; } failure:^(HJBatchRequest *b) { XCTFail(); }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes == 1); }]);
    [self waitFor:0.1];
    XCTAssertEqual(successes, 1);
    NSArray *expected = @[@"willStart", @"willStop", @"didStop", @"willStart", @"willStop", @"finished", @"didStop"];
    XCTAssertEqualObjects(_observer.events, expected);
}

- (void)testBatchStoppedByAnotherThreadAtAnyMoment {
    const int count = 100;
    __block int answers = 0;
    for (int i = 0; i < count; i++) @autoreleasepool {
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"], [self request:@"/ok"]]];
        void (^block)(HJBatchRequest *) = ^(HJBatchRequest *b) { answers++; };
        [batch startWithCompletionBlockWithSuccess:block failure:block];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (i % 50) * 100 * NSEC_PER_USEC), dispatch_get_global_queue(0, 0), ^{ [batch stop]; });
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(answers >= count); }], @"%d", answers);
    [self waitFor:0.2];
    XCTAssertEqual(answers, count);
}

- (void)testGroupsStartedOnOtherThreads {
    const int count = 50;
    __block int successes = 0;
    for (int i = 0; i < count; i++) {
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"], [self request:@"/ok"]]];
        HJChainRequest *chain = [HJChainRequest new];
        chain.delegate = _observer;
        [chain addRequest:[self request:@"/ok"] callback:nil];
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { successes++; } failure:^(HJBatchRequest *b) { XCTFail(@"%@", b.error); }];
            [chain start];
        });
    }
    NSMutableArray *events = _observer.events;
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes >= count && events.count >= count); }]);
    [self waitFor:0.1];
    XCTAssertEqual(successes, count);
    XCTAssertEqual([events indexesOfObjectsPassingTest:^(id event, NSUInteger i, BOOL *stop) { return [event isEqual:@"finished"]; }].count, count);
}

- (void)testGroupsAreKeptWhileTheyRunAndReleasedAfterwards {
    for (int stopped = 0; stopped < 2; stopped++) {
        __weak HJBatchRequest *weakBatch = nil;
        __weak HJChainRequest *weakChain = nil;
        @autoreleasepool {
            HJBatchRequest *batch = [self batch:@[@"/slow"]];
            HJChainRequest *chain = [self chain:@[@"/slow"]];
            weakBatch = batch;
            weakChain = chain;
            [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { XCTAssertEqual(b, batch); } failure:^(HJBatchRequest *b) { XCTAssertEqual(b, batch); }];
            [chain start];
        }
        XCTAssertNotNil(weakBatch);
        XCTAssertNotNil(weakChain);
        if (stopped) {
            [weakBatch stop];
            [weakChain stop];
        }
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(!weakBatch && !weakChain); }]);
    }
}

#pragma mark - Chain

/// Before: nobody was told
- (void)testStoppedChainFailsOnce {
    for (NSArray *paths in @[@[@"/slow", @"/ok"], @[]]) {
        [_observer.events removeAllObjects];
        _observer.failedRequest = nil;
        HJChainRequest *chain = [self chain:paths];
        [chain start];
        [chain stop];
        [chain stop];
        XCTAssertEqual(chain.requestArray.count, 0);
        XCTAssertTrue([self waitForEvent:@"failed"]);
        XCTAssertEqualObjects(_observer.events, HJStopped());
        XCTAssertNotNil(_observer.failedRequest, @"not nil for Swift, also when the chain was empty");
        XCTAssertEqual(chain.error.code, NSURLErrorCancelled);
        if (paths.count) XCTAssertEqual(_observer.failedRequest.error.code, NSURLErrorCancelled);
    }
}

- (void)testChainStoppedInACallbackFailsOnce {
    HJChainRequest *chain = [self chain:@[]];
    [chain addRequest:[self request:@"/ok"] callback:^(HJChainRequest *c, HJCoreRequest *r) { [c stop]; }];
    [chain addRequest:[self request:@"/ok"] callback:^(HJChainRequest *c, HJCoreRequest *r) { XCTFail(); }];
    [chain start];
    XCTAssertTrue([self waitForEvent:@"failed"]);
    XCTAssertEqualObjects(_observer.events, HJStopped());
    XCTAssertEqual(self.server.requests.count, 1);
}

- (void)testStoppingAChainWhileItStarts {
    HJChainRequest *chain = [self chain:@[@"/ok"]];
    __weak HJChainRequest *weakChain = chain;
    _observer.onEvent = ^(NSString *event) { if ([event isEqualToString:@"willStart"]) [weakChain stop]; };
    [chain start];
    XCTAssertTrue([self waitForEvent:@"failed"]);
    XCTAssertEqualObjects(_observer.events, HJStopped());
    XCTAssertEqual(self.server.requests.count, 0);
}

/// Before: `start` did nothing after the chain had ended, without any callback
- (void)testChainCanBeUsedAgain {
    HJChainRequest *chain = [self chain:@[@"/ok"]];
    [chain start];
    XCTAssertTrue([self waitForEvent:@"didStop"]);
    
    [_observer.events removeAllObjects];
    __block int callbacks = 0;
    HJTestRequest *added = [self request:@"/ok"];
    [chain addRequest:added callback:^(HJChainRequest *c, HJCoreRequest *r) {
        XCTAssertEqual(r, added);
        callbacks++;
    }];
    [chain start];
    XCTAssertTrue([self waitForEvent:@"didStop"]);
    NSArray *expected = @[@"willStart", @"willStop", @"finished", @"didStop"];
    XCTAssertEqualObjects(_observer.events, expected);
    XCTAssertEqual(callbacks, 1);
    XCTAssertEqual(self.server.requests.count, 2, @"the first one is not sent again");
    XCTAssertEqualObjects(chain.requestArray, @[added]);
}

/// Nothing left to run: the result is still the last one, not a success
- (void)testChainStartedAgainWithoutNewRequests {
    HJChainRequest *chain = [self chain:@[@"/fail", @"/ok"]];
    for (int round = 0; round < 2; round++) {
        [_observer.events removeAllObjects];
        [chain start];
        XCTAssertTrue([self waitForEvent:@"didStop"]);
        NSArray *expected = @[@"willStart", @"willStop", @"failed", @"didStop"];
        XCTAssertEqualObjects(_observer.events, expected);
        XCTAssertEqual(_observer.failedRequest, chain.requestArray.firstObject);
        XCTAssertEqualObjects(chain.error, _observer.failedRequest.error);
    }
    XCTAssertEqual(self.server.requests.count, 1);
    
    [_observer.events removeAllObjects];
    [chain addRequest:[self request:@"/ok"] callback:nil];
    [chain start];
    XCTAssertTrue([self waitForEvent:@"finished"], @"a new request, a new result");
}

- (void)testChainStartedAgainInItsDelegate {
    HJChainRequest *chain = [self chain:@[@"/ok"]];
    HJTestRequest *second = [self request:@"/ok"];
    __weak HJChainRequest *weakChain = chain;
    __block int finished = 0;
    _observer.onEvent = ^(NSString *event) {
        if (![event isEqualToString:@"finished"] || finished++ > 0) return;
        [weakChain addRequest:second callback:nil];
        [weakChain start];
    };
    [chain start];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(finished == 2); }]);
    XCTAssertEqual(self.server.requests.count, 2);
}

/// The last callback has run, the delegate has not been told yet
- (void)testRequestAddedJustBeforeTheChainEnds {
    HJChainRequest *chain = [self chain:@[]];
    HJTestRequest *late = [self request:@"/ok"];
    __block int callbacks = 0;
    [chain addRequest:[self request:@"/ok"] callback:^(HJChainRequest *c, HJCoreRequest *r) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [c addRequest:late callback:^(HJChainRequest *c, HJCoreRequest *r) { callbacks++; }];
        });
    }];
    [chain start];
    XCTAssertTrue([self waitForEvent:@"didStop"]);
    XCTAssertEqual(callbacks, 1);
    
    // The same for a chain that is started without any
    for (NSString *path in @[@"/ok", @"/fail"]) {
        [_observer.events removeAllObjects];
        chain = [self chain:@[path]];
        [chain start];
        XCTAssertTrue([self waitForEvent:@"didStop"]);
        [_observer.events removeAllObjects];
        [chain start];
        [chain addRequest:[self request:@"/ok"] callback:^(HJChainRequest *c, HJCoreRequest *r) { callbacks++; }];
        XCTAssertTrue([self waitForEvent:@"didStop"]);
        XCTAssertTrue([_observer.events containsObject:@"finished"]);
        XCTAssertNil(chain.error);
    }
    XCTAssertEqual(callbacks, 3);
}

/// What was added between `stop` and its report belongs to the next run
- (void)testChainFilledRightAfterStop {
    HJChainRequest *chain = [self chain:@[@"/slow"]];
    [chain start];
    [chain stop];
    [chain addRequest:[self request:@"/ok"] callback:nil];
    XCTAssertTrue([self waitForEvent:@"failed"]);
    [_observer.events removeAllObjects];
    [chain start];
    XCTAssertTrue([self waitForEvent:@"finished"]);
    XCTAssertEqual(chain.requestArray.count, 1);
}

- (void)testChainStoppedByAnotherThreadAtAnyMoment {
    const int count = 100;
    NSMutableArray *chains = [NSMutableArray array];
    for (int i = 0; i < count; i++) @autoreleasepool {
        HJChainRequest *chain = [HJChainRequest new];
        chain.delegate = _observer;
        for (int n = 0; n < 3; n++) [chain addRequest:[self request:@"/ok"] callback:^(HJChainRequest *c, HJCoreRequest *r) { }];
        [chains addObject:chain];
        [chain start];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (i % 50) * 200 * NSEC_PER_USEC), dispatch_get_global_queue(0, 0), ^{ [chain stop]; });
    }
    NSMutableArray *events = _observer.events;
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count >= count); }], @"%lu", (unsigned long)events.count);
    [self waitFor:0.2];
    XCTAssertEqual(events.count, count);
}

#pragma mark - Accessories

/// Before: each start left an accessory behind
- (void)testEventAccessoriesDoNotPileUp {
    HJTestRequest *request = [self request:@"/ok"];
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"]]];
    HJRequestEventAccessory *own = [HJRequestEventAccessory new];
    [request addAccessory:own];
    __block int ends = 0;
    for (int round = 1; round <= 3; round++) {
        NSMutableArray *events = [NSMutableArray array];
        [request startWithWillStart:^(HJCoreRequest *r) { [events addObject:@"willStart"]; }
                           willStop:^(HJCoreRequest *r) { [events addObject:@"willStop"]; }
                            success:^(HJCoreRequest *r) { [events addObject:@"success"]; }
                            failure:nil
                            didStop:^(HJCoreRequest *r) { [events addObject:@"didStop"]; ends++; }];
        [batch startWithWillStart:nil willStop:nil success:nil failure:nil didStop:^(HJBatchRequest *b) { ends++; }];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(ends == round * 2); }]);
        [self waitFor:0.05];
        NSArray *expected = @[@"willStart", @"willStop", @"success", @"didStop"];
        XCTAssertEqualObjects(events, expected);
        XCTAssertEqualObjects(request.requestAccessories, @[own], @"that of the user stays");
        XCTAssertEqual(batch.requestAccessories.count, 0);
    }
}

/// Before: the blocks of the first start were called at the end of the second one
- (void)testEventsOfAReplacedRunAreNotReported {
    HJTestRequest *request = [self request:@"/ok"];
    __block int first = 0, second = 0;
    [request startWithWillStart:nil willStop:^(HJCoreRequest *r) { first++; } success:nil failure:nil didStop:^(HJCoreRequest *r) { first++; }];
    [request startWithWillStart:nil willStop:^(HJCoreRequest *r) { second++; } success:nil failure:nil didStop:^(HJCoreRequest *r) { second++; }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(second == 2); }]);
    XCTAssertEqual(first, 0);
}

- (void)testAnimatingViewAndText {
    UIView *view = [UIView new];
    for (id request in @[[self request:@"/ok"], [self batch:@[]], [self chain:@[]]]) {
        HJCoreRequest *any = request;
        [any.requestAccessories removeAllObjects];
        XCTAssertNil(any.animatingView);
        XCTAssertNil(any.animatingText);
        any.animatingView = nil;
        XCTAssertEqual(any.requestAccessories.count, 0, @"nothing to hold");
        any.animatingView = view;
        any.animatingText = @"text";
        XCTAssertEqual(any.animatingView, view);
        XCTAssertEqualObjects(any.animatingText, @"text");
        XCTAssertEqual(any.requestAccessories.count, 1);
        any.animatingText = nil;
        XCTAssertNil(any.animatingText);
    }
}

@end
