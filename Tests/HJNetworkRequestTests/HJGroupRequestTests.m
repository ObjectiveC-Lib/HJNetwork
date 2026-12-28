//
//  HJGroupRequestTests.m
//  HJNetwork
//
//  HJBatchRequest and HJChainRequest
//

#import "HJTestRequest.h"
#import <stdatomic.h>

/// Counts the released batches. A weak variable can keep the last object stored in it.
@interface HJCountedBatchRequest : HJBatchRequest
@end

static atomic_int HJReleasedBatches;

@implementation HJCountedBatchRequest
- (void)dealloc { atomic_fetch_add(&HJReleasedBatches, 1); }
@end

@interface HJGroupRequestTests : HJRequestTestCase
@end

@implementation HJGroupRequestTests {
    HJTestObserver *_observer;
}

- (void)setUp {
    [super setUp];
    _observer = [HJTestObserver new];
}

- (NSArray<HJTestRequest *> *)requests:(NSArray<NSString *> *)paths {
    NSMutableArray *requests = [NSMutableArray array];
    for (NSString *path in paths) [requests addObject:[self request:path]];
    return requests;
}

- (void)waitForEnd {
    NSMutableArray *events = _observer.events;
    XCTAssertTrue([self waitUntil:^{ return [events containsObject:@"didStop"]; }]);
    [self waitFor:0.05];
}

- (HJBatchRequest *)batch:(NSArray<NSString *> *)paths {
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:[self requests:paths]];
    batch.delegate = _observer;
    [batch addAccessory:_observer];
    return batch;
}

- (HJChainRequest *)chain:(NSArray<NSString *> *)paths {
    HJChainRequest *chain = [HJChainRequest new];
    chain.delegate = _observer;
    [chain addAccessory:_observer];
    for (HJTestRequest *request in [self requests:paths]) [chain addRequest:request callback:nil];
    return chain;
}

#pragma mark - Batch

- (void)testBatchFinishes {
    HJBatchRequest *batch = [self batch:@[@"/ok", @"/slow", @"/ok"]];
    NSMutableArray *events = _observer.events;
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) {
        for (HJBaseRequest *request in b.requestArray) XCTAssertNotNil(request.responseJSONObject);
        [events addObject:@"success block"];
    } failure:^(HJBatchRequest *b) { XCTFail(@"%@", b.failedRequest.error); }];
    [self waitForEnd];
    NSArray *expected = @[@"willStart", @"willStop", @"finished", @"success block", @"didStop"];
    XCTAssertEqualObjects(events, expected);
    XCTAssertFalse(batch.isDataFromCache);
}

- (void)testBatchFails {
    HJBatchRequest *batch = [self batch:@[@"/ok", @"/fail", @"/slow"]];
    __block int failures = 0;
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { XCTFail(); } failure:^(HJBatchRequest *b) {
        failures++;
        XCTAssertEqual(b.failedRequest, b.requestArray[1]);
        XCTAssertEqualObjects(b.failedRequestArray, @[b.requestArray[1]]);
        XCTAssertNotNil(b.requestArray[2].responseJSONObject, @"waits for the others");
    }];
    [self waitForEnd];
    NSArray *expected = @[@"willStart", @"willStop", @"failed", @"didStop"];
    XCTAssertEqualObjects(_observer.events, expected);
    XCTAssertEqual(failures, 1);
}

/// Before: never called back and never released
- (void)testEmptyBatchFinishes {
    HJBatchRequest *batch = [self batch:@[]];
    __block int finished = 0;
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { finished++; } failure:nil];
    XCTAssertEqual(finished, 0, @"after start returns, like any other batch");
    [self waitForEnd];
    XCTAssertEqual(finished, 1);
}

- (void)testBatchAcceptsOnlyBaseRequests {
    NSArray *wrong = @[[HJCoreRequest new]];
    XCTAssertNil([[HJBatchRequest alloc] initWithRequestArray:wrong]);
}

/// Before: the batch waited forever for the stopped request
- (void)testBatchFailsWhenOneRequestIsStopped {
    HJBatchRequest *batch = [self batch:@[@"/ok", @"/slow"]];
    [batch start];
    [batch.requestArray[1] stop];
    [self waitForEnd];
    XCTAssertTrue([_observer.events containsObject:@"failed"]);
    XCTAssertEqual(batch.failedRequest.error.code, NSURLErrorCancelled);
}

- (void)testBatchFailsWhenAllRequestsAreCancelled {
    [[self batch:@[@"/slow", @"/slow"]] start];
    [[HJNetworkAgent sharedAgent] cancelAllRequests];
    [self waitForEnd];
    XCTAssertTrue([_observer.events containsObject:@"failed"]);
}

/// Before: "already started", a batch worked only once
- (void)testBatchCanStartAgain {
    HJBatchRequest *batch = [self batch:@[@"/ok", @"/fail"]];
    __block int failures = 0, successes = 0;
    void (^success)(HJBatchRequest *) = ^(HJBatchRequest *b) { successes++; };
    [batch startWithCompletionBlockWithSuccess:success failure:^(HJBatchRequest *b) {
        failures++;
        ((HJTestRequest *)b.requestArray[1]).url = ((HJTestRequest *)b.requestArray[0]).url;
        [b startWithCompletionBlockWithSuccess:success failure:nil];
    }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes == 1); }]);
    XCTAssertEqual(failures, 1);
    XCTAssertNil(batch.failedRequest);
    XCTAssertEqual(batch.failedRequestArray.count, 0);
    
    [batch startWithCompletionBlockWithSuccess:success failure:nil];
    [batch stop];
    [batch startWithCompletionBlockWithSuccess:success failure:^(HJBatchRequest *b) { XCTFail(); }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes == 2); }]);
}

- (void)testBatchWithTheSameRequestTwice {
    HJTestRequest *request = [self request:@"/ok"];
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[request, request]];
    batch.delegate = _observer;
    [batch addAccessory:_observer];
    [batch start];
    [self waitForEnd];
    XCTAssertTrue([_observer.events containsObject:@"finished"]);
}

- (void)testBatchWithARequestThatCannotBeBuilt {
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[HJTestRequest requestWithUrl:@""], [self request:@"/ok"]]];
    batch.delegate = _observer;
    [batch addAccessory:_observer];
    [batch start];
    [self waitForEnd];
    XCTAssertTrue([_observer.events containsObject:@"failed"]);
    XCTAssertEqual(batch.failedRequestArray.count, 1);
}

- (void)testStartingARunningBatchDoesNothing {
    HJBatchRequest *batch = [self batch:@[@"/slow", @"/slow"]];
    [batch start];
    [batch start];
    [self waitForEnd];
    NSArray *expected = @[@"willStart", @"willStop", @"finished", @"didStop"];
    XCTAssertEqualObjects(_observer.events, expected);
    XCTAssertEqual(self.server.requests.count, 2);
}

/// Before: releasing the batch stopped its requests, whoever used them by then
- (void)testReleasedBatchLeavesItsRequestsAlone {
    HJTestRequest *request = [self request:@"/ok"];
    __weak HJBatchRequest *weakBatch = nil;
    __block int finished = 0;
    @autoreleasepool {
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[request]];
        weakBatch = batch;
        [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) {
            finished += batch != nil;  // captures the batch on purpose
        } failure:nil];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(finished == 1); }]);
        request.url = [self.server.baseUrl stringByAppendingString:@"/slow"];
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { finished++; } failure:^(HJCoreRequest *r) { XCTFail(@"%@", r.error); }];
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakBatch == nil); }]);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(finished == 2); }]);
}

#pragma mark - Chain

- (void)testChainRunsInOrder {
    HJChainRequest *chain = [self chain:@[]];
    NSMutableArray *events = _observer.events;
    HJTestServer *server = self.server;
    [chain addRequest:[self request:@"/slow"] callback:^(HJChainRequest *c, HJCoreRequest *first) {
        XCTAssertNotNil(first.responseJSONObject);
        XCTAssertEqual(server.requests.count, 1);
        [events addObject:@"first"];
        // the next request usually depends on the answer
        [c addRequest:[self request:@"/ok"] callback:^(HJChainRequest *c, HJCoreRequest *second) { [events addObject:@"second"]; }];
    }];
    [chain start];
    [self waitForEnd];
    NSArray *expected = @[@"willStart", @"first", @"second", @"willStop", @"finished", @"didStop"];
    XCTAssertEqualObjects(events, expected);
    XCTAssertEqual(chain.requestArray.count, 2);
}

- (void)testChainStopsAtTheFirstFailure {
    [[self chain:@[@"/ok", @"/fail", @"/ok"]] start];
    [self waitForEnd];
    NSArray *expected = @[@"willStart", @"willStop", @"failed", @"didStop"];
    XCTAssertEqualObjects(_observer.events, expected);
    XCTAssertEqual(self.server.requests.count, 2);
}

// The cycle the compiler warns about is what this test is for
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-retain-cycles"
/// Before: only a chain with a delegate was released
- (void)testChainWithoutDelegateIsReleased {
    for (NSString *path in @[@"/ok", @"/fail"]) {
        __weak HJChainRequest *weakChain = nil;
        @autoreleasepool {
            HJChainRequest *chain = [HJChainRequest new];
            weakChain = chain;
            [chain addRequest:[self request:path] callback:^(HJChainRequest *c, HJCoreRequest *r) {
                XCTAssertEqual(c, chain);  // captures the chain on purpose
            }];
            if ([path isEqualToString:@"/fail"]) {
                [chain addRequest:[self request:@"/ok"] callback:^(HJChainRequest *c, HJCoreRequest *r) {
                    XCTFail(@"never runs, %@", chain);
                }];
            }
            [chain start];
        }
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakChain == nil); }], @"%@", path);
    }
}

#pragma clang diagnostic pop

- (void)testEmptyChainFinishes {
    [[self chain:@[]] start];
    [self waitForEnd];
    XCTAssertTrue([_observer.events containsObject:@"finished"]);
}

- (void)testNothingIsSentAfterStoppingAChainInItsCallback {
    HJChainRequest *chain = [self chain:@[]];
    [chain addRequest:[self request:@"/ok"] callback:^(HJChainRequest *c, HJCoreRequest *r) { [c stop]; }];
    [chain addRequest:[self request:@"/ok"] callback:nil];
    [chain start];
    [self waitForEnd];
    XCTAssertFalse([_observer.events containsObject:@"finished"]);
    XCTAssertEqual(self.server.requests.count, 1);
}

- (void)testStoppedChainCanBeFilledAgain {
    HJChainRequest *chain = [self chain:@[@"/slow", @"/ok"]];
    [chain start];
    [chain stop];
    XCTAssertEqual(chain.requestArray.count, 0);
    [self waitFor:0.2];
    [_observer.events removeAllObjects];
    [chain addRequest:[self request:@"/ok"] callback:nil];
    [chain start];
    [self waitForEnd];
    XCTAssertTrue([_observer.events containsObject:@"finished"]);
}

- (void)testChainFailsWhenItsRequestIsStopped {
    HJChainRequest *chain = [self chain:@[@"/slow", @"/ok"]];
    [chain start];
    [chain.requestArray[0] stop];
    [self waitForEnd];
    XCTAssertTrue([_observer.events containsObject:@"failed"]);
}

#pragma mark - One request in several groups

/// Before: the first batch never ended, and was never released
- (void)testTwoBatchesWithTheSameRequest {
    HJTestObserver *observer = _observer, *other = [HJTestObserver new];
    atomic_store(&HJReleasedBatches, 0);
    // The callbacks run in the pool too: they can autorelease the batches
    @autoreleasepool {
        HJTestRequest *shared = [self request:@"/slow"];
        HJBatchRequest *first = [[HJCountedBatchRequest alloc] initWithRequestArray:@[shared, [self request:@"/ok"]]];
        HJBatchRequest *second = [[HJCountedBatchRequest alloc] initWithRequestArray:@[shared]];
        first.delegate = observer;
        second.delegate = other;
        [first start];
        [second start];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(observer.events.count > 0 && other.events.count > 0); }]);
        [self waitFor:0.2];
    }
    XCTAssertEqualObjects(observer.events, @[@"finished"]);
    XCTAssertEqualObjects(other.events, @[@"finished"]);
    XCTAssertEqual(atomic_load(&HJReleasedBatches), 2);
}

- (void)testTwoChainsWithTheSameRequest {
    HJTestObserver *other = [HJTestObserver new];
    HJTestRequest *shared = [self request:@"/slow"];
    HJChainRequest *first = [HJChainRequest new], *second = [HJChainRequest new];
    first.delegate = _observer;
    second.delegate = other;
    __block int callbacks = 0;
    [first addRequest:shared callback:^(HJChainRequest *chain, HJCoreRequest *request) { callbacks++; }];
    [first addRequest:[self request:@"/ok"] callback:^(HJChainRequest *chain, HJCoreRequest *request) { callbacks++; }];
    [second addRequest:shared callback:^(HJChainRequest *chain, HJCoreRequest *request) { callbacks++; }];
    [first start];
    [second start];
    HJTestObserver *observer = _observer;
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(observer.events.count > 0 && other.events.count > 0); }]);
    [self waitFor:0.2];
    XCTAssertEqualObjects(_observer.events, @[@"finished"]);
    XCTAssertEqualObjects(other.events, @[@"finished"]);
    XCTAssertEqual(callbacks, 3);
}

- (void)testStoppingOneOfTwoBatchesWithTheSameRequest {
    HJTestObserver *other = [HJTestObserver new];
    HJTestRequest *shared = [self request:@"/slow"];
    HJBatchRequest *first = [[HJBatchRequest alloc] initWithRequestArray:@[shared]];
    HJBatchRequest *second = [[HJBatchRequest alloc] initWithRequestArray:@[shared]];
    first.delegate = _observer;
    second.delegate = other;
    [first start];
    [second start];
    [second stop];
    HJTestObserver *observer = _observer;
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(observer.events.count > 0 && other.events.count > 0); }]);
    [self waitFor:0.2];
    XCTAssertEqualObjects(_observer.events, @[@"failed"]);
    XCTAssertEqualObjects(other.events, @[@"failed"]);
    XCTAssertEqual(first.error.code, NSURLErrorCancelled);
}

/// [N-L16] Empty batch request must return NO from isDataFromCache.
- (void)testEmptyBatchIsDataFromCacheReturnsNO {
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[]];
    XCTAssertNotNil(batch);
    XCTAssertFalse([batch isDataFromCache]);
}

@end
