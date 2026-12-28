//
//  HJGroupStopTests.m
//  HJNetwork
//
//  Batches and chains that are stopped or started again, and accessories of requests that are used again
//

#import <stdatomic.h>
#import "HJTestRequest.h"
#import <HJNetwork/HJNetworkAccessory.h>

/// Where two threads wait for each other, but not forever: one of them can be kept out by a lock
@interface HJTestMeeting : NSObject
- (void)arrive;
@end

@implementation HJTestMeeting {
    dispatch_semaphore_t _second;
    atomic_int _count;
}
- (instancetype)init {
    self = [super init];
    if (self) _second = dispatch_semaphore_create(0);
    return self;
}
- (void)arrive {
    int number = atomic_fetch_add(&_count, 1);
    if (number == 0) dispatch_semaphore_wait(_second, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
    else if (number == 1) dispatch_semaphore_signal(_second);
}
@end

/// Not public
@interface HJBatchRequest (HJTest)
@property (atomic, strong) id run;
@end
@interface HJChainRequest (HJTest)
@property (atomic, strong) id run;
@end

/// The two threads meet after they have read `run`
@interface HJRacingBatch : HJBatchRequest
@property (atomic, strong) HJTestMeeting *meeting;
@property (atomic, readonly) int runs;
@end
@implementation HJRacingBatch {
    atomic_int _runs;
}
- (id)run {
    id run = [super run];
    [self.meeting arrive];
    return run;
}
- (void)setRun:(id)run {
    if (run) atomic_fetch_add(&_runs, 1);
    [super setRun:run];
}
- (int)runs { return atomic_load(&_runs); }
@end

@interface HJRacingChain : HJChainRequest
@property (atomic, strong) HJTestMeeting *meeting;
@property (atomic, readonly) int runs;
@end
@implementation HJRacingChain {
    atomic_int _runs;
}
- (id)run {
    id run = [super run];
    [self.meeting arrive];
    return run;
}
- (void)setRun:(id)run {
    if (run) atomic_fetch_add(&_runs, 1);
    [super setRun:run];
}
- (int)runs { return atomic_load(&_runs); }
@end

/// Like a page that stops its requests in its dealloc
@interface HJTestOwner : NSObject
@property (nonatomic, copy) dispatch_block_t onDealloc;
+ (instancetype)ownerWithBlock:(dispatch_block_t)onDealloc;
@end
@implementation HJTestOwner
+ (instancetype)ownerWithBlock:(dispatch_block_t)onDealloc {
    HJTestOwner *owner = [self new];
    owner.onDealloc = onDealloc;
    return owner;
}
- (void)dealloc { if (_onDealloc) _onDealloc(); }
@end

@interface HJOwningRequest : HJTestRequest
@property (nonatomic, strong) HJTestOwner *owner;
@end
@implementation HJOwningRequest
@end

typedef NS_ENUM(NSInteger, HJOverriddenStart) { HJOverriddenStartNow, HJOverriddenStartLater, HJOverriddenStartNever, HJOverriddenStartAfterStop };

@interface HJOverridingBatch : HJBatchRequest
@property (nonatomic) HJOverriddenStart kind;
@property (nonatomic) int starts;
@property (nonatomic) BOOL sawBlock;
@property (nonatomic) BOOL sawLoadMore;
@end
@implementation HJOverridingBatch
- (void)start {
    self.starts++;
    self.sawBlock = self.successCompletionBlock != nil;
    self.sawLoadMore = self.isLoadMore;
    switch (self.kind) {
        case HJOverriddenStartNow: [super start]; break;
        case HJOverriddenStartLater: { dispatch_async(dispatch_get_main_queue(), ^{ [super start]; }); break; }
        case HJOverriddenStartNever: break;
        case HJOverriddenStartAfterStop: [self stop]; [super start]; break;
    }
}
@end

/// Stops itself while the agent asks for the address
@interface HJStoppingRequest : HJTestRequest
@property (nonatomic) BOOL stopsWhenAsked;
@end
@implementation HJStoppingRequest
- (NSString *)requestUrl {
    if (self.stopsWhenAsked) {
        self.stopsWhenAsked = NO;
        [self stop];
    }
    return [super requestUrl];
}
@end

/// Starts the request again just before one of its runs is cancelled here
@interface HJRestartingAgent : HJNetworkAgent
@property (nonatomic, copy) dispatch_block_t beforeCancel;
@end
@implementation HJRestartingAgent
- (void)cancelRequest:(HJCoreRequest *)request {
    dispatch_block_t block = self.beforeCancel;
    self.beforeCancel = nil;
    if (block) block();
    [super cancelRequest:request];
}
@end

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
        any.requestAccessories = nil;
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

#pragma mark - Starting again from requestWillStop:

/// Before: the new block was called for the old run, the old one never
- (void)testBatchStartedAgainBeforeTheCallbacks {
    for (NSString *path in @[@"/ok", @"/fail"]) {
        BOOL fails = [path isEqualToString:@"/fail"];
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:path], [self request:@"/ok"]]];
        HJTestObserver *observer = [HJTestObserver new];
        [batch addAccessory:observer];
        NSMutableArray *events = [NSMutableArray array];
        __weak HJBatchRequest *weakBatch = batch;
        __block BOOL isStartedAgain = NO;
        void (^ended)(NSString *, HJBatchRequest *) = ^(NSString *name, HJBatchRequest *b) {
            NSInteger status = b.requestArray[0].responseStatusCode;
            [events addObject:[NSString stringWithFormat:@"%@ %ld", name, (long)status]];
            XCTAssertEqual(b.error != nil, fails);
            XCTAssertEqual(b.failedRequest != nil, fails);
            XCTAssertEqual(b.failedRequestArray.count, fails ? 1 : 0);
        };
        observer.onEvent = ^(NSString *event) {
            if (![event isEqualToString:@"willStop"] || isStartedAgain) return;
            isStartedAgain = YES;
            [weakBatch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { ended(@"new", b); }
                                                   failure:^(HJBatchRequest *b) { ended(@"new", b); }];
        };
        [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { ended(@"old", b); }
                                           failure:^(HJBatchRequest *b) { ended(@"old", b); }];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 1); }], @"%@", path);
        [self waitFor:0.1];
        NSArray *expected = fails ? @[@"old 500", @"new 500"] : @[@"old 200", @"new 200"];
        XCTAssertEqualObjects(events, expected);
    }
}

/// Before: `stop` cancelled the new run
- (void)testGroupsStartedAgainWhileTheyAreStopped {
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/slow"]]];
    HJTestObserver *observer = [HJTestObserver new];
    [batch addAccessory:observer];
    NSMutableArray *events = [NSMutableArray array];
    __weak HJBatchRequest *weakBatch = batch;
    observer.onEvent = ^(NSString *event) {
        if (![event isEqualToString:@"willStop"] || events.count > 0) return;
        [events addObject:@"again"];
        [weakBatch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { [events addObject:@"new"]; }
                                               failure:^(HJBatchRequest *b) { [events addObject:@"cancelled"]; }];
    };
    [batch startWithCompletionBlockWithSuccess:nil failure:^(HJBatchRequest *b) { [events addObject:@"old"]; }];
    NSURLSessionTask *task = batch.requestArray[0].requestTask;
    [batch stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 1); }]);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(task.state == NSURLSessionTaskStateCompleted); }]);
    XCTAssertEqual(task.error.code, NSURLErrorCancelled);
    NSArray *expected = @[@"again", @"new"];
    XCTAssertEqualObjects(events, expected);

    HJChainRequest *chain = [HJChainRequest new];
    observer = [HJTestObserver new];
    chain.delegate = observer;
    [chain addAccessory:observer];
    __weak HJChainRequest *weakChain = chain;
    __block BOOL isStartedAgain = NO;
    HJCoreRequest *next = [self request:@"/ok"];
    observer.onEvent = ^(NSString *event) {
        if (![event isEqualToString:@"willStop"] || isStartedAgain) return;
        isStartedAgain = YES;
        [weakChain addRequest:next callback:nil];
        [weakChain start];
    };
    [chain addRequest:[self request:@"/slow"] callback:nil];
    [chain start];
    [chain stop];
    XCTAssertTrue([self waitUntil:^{ return [observer.events containsObject:@"finished"]; }]);
    XCTAssertEqual(next.responseStatusCode, 200);
    XCTAssertFalse([observer.events containsObject:@"failed"]);
}

/// Before: the old `stop` went on with the other requests, and cancelled their new runs
- (void)testBatchStartedAgainByARequestThatIsStopped {
    for (int index = 0; index < 2; index++) {
        NSArray<HJTestRequest *> *requests = @[[self request:@"/slow"], [self request:@"/slow"]];
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:requests];
        HJTestObserver *observer = [HJTestObserver new];
        [requests[index] addAccessory:observer];
        NSMutableArray *events = [NSMutableArray array];
        __weak HJBatchRequest *weakBatch = batch;
        observer.onEvent = ^(NSString *event) {
            if (![event isEqualToString:@"willStop"] || events.count > 0) return;
            [events addObject:@"again"];
            [weakBatch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { [events addObject:@"new"]; }
                                                   failure:^(HJBatchRequest *b) { [events addObject:@"cancelled"]; }];
        };
        [batch startWithCompletionBlockWithSuccess:nil failure:^(HJBatchRequest *b) { [events addObject:@"old"]; }];
        NSArray<NSURLSessionTask *> *tasks = [requests valueForKey:@"requestTask"];
        [batch stop];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 1); }]);
        for (NSURLSessionTask *task in tasks) {
            XCTAssertTrue([self waitUntil:^{ return (BOOL)(task.state == NSURLSessionTaskStateCompleted); }]);
            XCTAssertEqual(task.error.code, NSURLErrorCancelled, @"%d", index);
        }
        NSArray *expected = @[@"again", @"new"];
        XCTAssertEqualObjects(events, expected, @"%d", index);
    }
}

/// The same with a request that is stopped, and started again, before the batch has started the others
- (void)testBatchStartedAgainWhileItStarts {
    NSArray<HJTestRequest *> *requests = @[[self request:@"/slow"], [self request:@"/slow"]];
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:requests];
    HJTestObserver *observer = [HJTestObserver new];
    [requests[0] addAccessory:observer];
    NSMutableArray *events = [NSMutableArray array];
    __weak HJBatchRequest *weakBatch = batch;
    observer.onEvent = ^(NSString *event) {
        if (![event isEqualToString:@"willStart"] || events.count > 0) return;
        [events addObject:@"again"];
        [weakBatch stop];
        [weakBatch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { [events addObject:@"new"]; }
                                               failure:^(HJBatchRequest *b) { [events addObject:@"cancelled"]; }];
    };
    [batch startWithCompletionBlockWithSuccess:nil failure:^(HJBatchRequest *b) { [events addObject:@"old"]; }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 1); }]);
    [self waitFor:0.1];
    NSArray *expected = @[@"again", @"new"];
    XCTAssertEqualObjects(events, expected);
}

/// Before: a request that was started again by the accessory of another one was cancelled too
- (void)testRequestStartedAgainWhileAllAreCancelled {
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:[HJNetworkConfig config]];
    NSArray<HJTestRequest *> *requests = @[[self request:@"/slow"], [self request:@"/slow"]];
    NSMutableArray *events = [NSMutableArray array];
    for (int i = 0; i < 2; i++) {
        // The order in which they are cancelled is not known
        HJTestObserver *observer = [HJTestObserver new];
        __weak HJTestRequest *other = requests[1 - i];
        observer.onEvent = ^(NSString *event) {
            if (![event isEqualToString:@"willStop"] || events.count > 0) return;
            [events addObject:@"again"];
            [other startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { [events addObject:@"new"]; }
                                               failure:^(HJCoreRequest *r) { [events addObject:@"cancelled"]; }];
        };
        requests[i].networkAgent = agent;
        [requests[i] addAccessory:observer];
        [requests[i] start];
    }
    NSArray<NSURLSessionTask *> *tasks = [requests valueForKey:@"requestTask"];
    [agent cancelAllRequests];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 1); }]);
    for (NSURLSessionTask *task in tasks) XCTAssertEqual(task.error.code, NSURLErrorCancelled);
    NSArray *expected = @[@"again", @"new"];
    XCTAssertEqualObjects(events, expected);
}

/// Before: the run of the other agent was cancelled
- (void)testCancellingAllOfTheAgentThatHadTheRequestBefore {
    HJNetworkAgent *old = [HJNetworkAgent agentWithConfig:[HJNetworkConfig config]];
    HJTestRequest *request = [self request:@"/slow"];
    NSMutableArray *events = [NSMutableArray array];
    request.networkAgent = old;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { [events addObject:@"old"]; }
                                         failure:^(HJCoreRequest *r) { [events addObject:@"old"]; }];
    NSURLSessionTask *task = request.requestTask;
    request.networkAgent = [HJNetworkAgent agentWithConfig:[HJNetworkConfig config]];
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { [events addObject:@"new"]; }
                                         failure:^(HJCoreRequest *r) { [events addObject:@"cancelled"]; }];
    [old cancelAllRequests];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 0 && task.state == NSURLSessionTaskStateCompleted); }]);
    XCTAssertEqual(task.error.code, NSURLErrorCancelled);
    [self waitFor:0.1];
    XCTAssertEqualObjects(events, @[@"new"]);
}

/// Starts again on the main thread while all are cancelled on others. Each run ends once, and the last one is reported.
- (void)testCancellingAllWhileARequestIsStartedAgain {
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:[HJNetworkConfig config]];
    HJTestRequest *request = [self request:@"/slow"];
    request.networkAgent = agent;
    __block NSInteger ends = 0;
    __block BOOL isDone = NO;
    dispatch_group_t group = dispatch_group_create();
    for (int i = 0; i < 200; i++) {
        BOOL isLast = i == 199;
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { ends++; isDone = isLast; }
                                             failure:^(HJCoreRequest *r) { ends++; isDone = isLast; }];
        if (!isLast) dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [agent cancelAllRequests]; });
    }
    XCTAssertEqual(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)), 0);
    XCTAssertTrue([self waitUntil:^{ return isDone; }]);
    [self waitFor:0.3];
    XCTAssertEqual(ends, 1);
}

/// [M14] Calling startWithCompletionBlockWithSuccess:failure:loadMore: while running must not overwrite state.
- (void)testBatchStartWhileRunningDoesNotOverwriteState {
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/slow"]]];
    __block int firstCalls = 0, secondCalls = 0;
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { firstCalls++; }
                                       failure:^(HJBatchRequest *b) { XCTFail(); }
                                      loadMore:YES];
    // Duplicate start while running should be ignored without mutating loadMore or completion block
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { secondCalls++; }
                                       failure:^(HJBatchRequest *b) { XCTFail(); }
                                      loadMore:NO];
    XCTAssertTrue(batch.isLoadMore);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(firstCalls == 1 || secondCalls == 1); }]);
    [self waitFor:0.1];
    XCTAssertEqual(firstCalls, 1);
    XCTAssertEqual(secondCalls, 0);
}

/// [M15] Restarting a batch inside delegate must still give old run's snapshot to old completion block.
- (void)testBatchDelegateRestartPreservesOldSnapshotForCompletion {
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/fail"]]];
    __block BOOL restarted = NO;
    __block NSError *oldCompletionError = nil;
    __block HJBaseRequest *oldCompletionFailed = nil;
    __block int newCalls = 0;
    HJTestObserver *delegateObserver = [HJTestObserver new];
    delegateObserver.onEvent = ^(NSString *event) {
        if ([event isEqualToString:@"failed"] && !restarted) {
            restarted = YES;
            [batch startWithCompletionBlockWithSuccess:nil failure:^(HJBatchRequest *b) { newCalls++; }];
        }
    };
    batch.delegate = delegateObserver;
    [batch startWithCompletionBlockWithSuccess:nil failure:^(HJBatchRequest *b) {
        oldCompletionError = b.error;
        oldCompletionFailed = b.failedRequest;
    }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(newCalls == 1); }]);
    XCTAssertNotNil(oldCompletionError, @"old completion block must see old error after delegate restart");
    XCTAssertNotNil(oldCompletionFailed, @"old completion block must see old failedRequest after delegate restart");
}

/// [H10] Concurrent reads/writes/adds/starts/stops on requestAccessories must be thread-safe.
- (void)testConcurrentRequestAccessoriesAccess {
    HJTestRequest *request = [self request:@"/ok"];
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"]]];
    HJChainRequest *chain = [HJChainRequest new];
    HJTestConcurrently(400, ^(size_t i) {
        @autoreleasepool {
            HJRequestEventAccessory *obs = [HJRequestEventAccessory new];
            switch (i % 6) {
                case 0:
                    [request addAccessory:obs];
                    [batch addAccessory:obs];
                    [chain addAccessory:obs];
                    break;
                case 1:
                    (void)request.requestAccessories.count;
                    (void)batch.requestAccessories.count;
                    (void)chain.requestAccessories.count;
                    break;
                case 2:
                    request.requestAccessories = [NSMutableArray arrayWithObject:obs];
                    batch.requestAccessories = [NSMutableArray arrayWithObject:obs];
                    chain.requestAccessories = [NSMutableArray arrayWithObject:obs];
                    break;
                case 3:
                    [request startWithWillStart:nil willStop:nil success:nil failure:nil didStop:nil];
                    break;
                case 4:
                    [request stop];
                    break;
                default:
                    request.requestAccessories = nil;
                    batch.requestAccessories = nil;
                    chain.requestAccessories = nil;
                    break;
            }
        }
    });
    [request stop];
    [batch stop];
    [chain stop];
}

/// [H8][H9] Concurrent start, startWithoutCache, and stop must not race or cancel a newer run.
- (void)testConcurrentStartStartWithoutCacheAndStop {
    HJTestRequest *request = [self request:@"/ok"];
    request.cacheTime = 60;
    HJTestConcurrently(200, ^(size_t i) {
        if (i % 3 == 0) [request start];
        else if (i % 3 == 1) [request startWithoutCache];
        else [request stop];
    });
    __block BOOL finished = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { finished = YES; }
                                         failure:^(HJCoreRequest *r) { finished = YES; }];
    XCTAssertTrue([self waitUntil:^{ return finished; }]);
}

/// [M13] Two threads that start at the same time both see that nothing runs, unless looking and starting is one step.
- (void)testConcurrentBatchAndChainStart {
    HJRacingBatch *batch = [[HJRacingBatch alloc] initWithRequestArray:@[[self request:@"/ok"]]];
    HJRacingChain *chain = [HJRacingChain new];
    [chain addRequest:[self request:@"/ok"] callback:nil];
    for (HJBatchRequest *group in @[batch, (id)chain]) {
        HJTestObserver *observer = [HJTestObserver new];
        group.delegate = observer;
        batch.meeting = chain.meeting = [HJTestMeeting new];
        dispatch_group_t threads = dispatch_group_create();
        for (int i = 0; i < 2; i++) {
            dispatch_group_enter(threads);
            [NSThread detachNewThreadWithBlock:^{
                [group start];
                dispatch_group_leave(threads);
            }];
        }
        XCTAssertEqual(dispatch_group_wait(threads, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)), 0);
        batch.meeting = chain.meeting = nil;
        XCTAssertTrue([self waitUntil:^{ return [observer.events containsObject:@"finished"]; }]);
        XCTAssertEqual(group == batch ? batch.runs : chain.runs, 1, @"%@", group);
    }
}

/// [M15] HJChainRequest stop must use scoped cancellation so restarting with the same request in requestWillStop: is not killed.
- (void)testChainStopDoesNotKillSameRequestRestartedInWillStop {
    HJTestRequest *sharedReq = [self request:@"/slow"];
    HJChainRequest *chain = [HJChainRequest new];
    HJTestObserver *delegateObs = [HJTestObserver new];
    HJTestObserver *accObs = [HJTestObserver new];
    chain.delegate = delegateObs;
    [chain addAccessory:accObs];
    [chain addRequest:sharedReq callback:nil];

    __block BOOL restarted = NO;
    __weak HJChainRequest *weakChain = chain;
    accObs.onEvent = ^(NSString *event) {
        if ([event isEqualToString:@"willStop"] && !restarted) {
            restarted = YES;
            [weakChain addRequest:sharedReq callback:nil];
            [weakChain start];
        }
    };
    [chain start];
    [chain stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)([delegateObs.events containsObject:@"finished"]); }], @"restarted chain with same request must finish, not be cancelled: %@", delegateObs.events);
    XCTAssertFalse([delegateObs.events containsObject:@"failed"]);
}

/// [H9] A run that was stopped before the agent has recorded it ends alone, not the one that was started after it.
- (void)testStoppedRunDoesNotCancelTheNextOne {
    HJRestartingAgent *agent = [HJRestartingAgent agentWithConfig:[HJNetworkConfig config]];
    HJStoppingRequest *request = [HJStoppingRequest requestWithUrl:[self.server.baseUrl stringByAppendingString:@"/ok"]];
    request.networkAgent = agent;
    request.stopsWhenAsked = YES;
    NSMutableArray *events = [NSMutableArray array];
    __weak HJStoppingRequest *weakRequest = request;
    __block int restarts = 0;
    dispatch_block_t startAgain = ^{
        restarts++;
        [weakRequest startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { [events addObject:@"new"]; }
                                                 failure:^(HJCoreRequest *r) { [events addObject:@"cancelled"]; }];
    };
    agent.beforeCancel = startAgain;
    [request start];
    agent.beforeCancel = nil;
    if (restarts == 0) startAgain();
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 0); }]);
    XCTAssertEqualObjects(events, @[@"new"]);
    XCTAssertEqual(restarts, 1);
}

#pragma mark - What is released when something is replaced

/// Before: it was released with the lock, and the app crashed when its dealloc used the request
- (void)replaceAccessoryWith:(void (^)(HJCoreRequest *request, void *accessory))replace {
    for (HJCoreRequest *request in @[[self request:@"/ok"], [self batch:@[]], [self chain:@[]]]) {
        request.requestAccessories = nil;
        __weak HJCoreRequest *weakRequest = request;
        __block int deallocs = 0;
        void *pointer = NULL;
        @autoreleasepool {
            HJRequestEventAccessory *accessory = [HJRequestEventAccessory new];
            HJTestOwner *owner = [HJTestOwner ownerWithBlock:^{
                deallocs++;
                (void)weakRequest.requestAccessories.count;
            }];
            accessory.didStopBlock = ^(id r) { (void)owner; };
            [request addAccessory:accessory];
            pointer = (__bridge void *)accessory;
        }
        @autoreleasepool { replace(request, pointer); }
        XCTAssertEqual(deallocs, 1, @"%@", request);
    }
}

- (void)testDeallocOfAnAccessoryThatIsAssignedOver {
    [self replaceAccessoryWith:^(HJCoreRequest *request, void *accessory) { request.requestAccessories = nil; }];
}

- (void)testDeallocOfAnAccessoryThatIsRemoved {
    [self replaceAccessoryWith:^(HJCoreRequest *request, void *accessory) {
        // The array has the last reference
        SEL selector = NSSelectorFromString(@"removeAccessory:");
        ((void (*)(id, SEL, void *))[request methodForSelector:selector])(request, selector, accessory);
    }];
}

- (void)testDeallocOfAnAccessoryOfAnEarlierRun {
    [self replaceAccessoryWith:^(HJCoreRequest *request, void *accessory) {
        SEL selector = NSSelectorFromString(@"replaceSingleRunAccessory:ofClass:");
        ((void (*)(id, SEL, id, Class))[request methodForSelector:selector])(request, selector, [HJRequestEventAccessory new], HJRequestEventAccessory.class);
        XCTAssertEqual(request.requestAccessories.count, 1);
    }];
}

/// The blocks of a run that was stopped have the last reference to a page
- (void)testDeallocOfTheBlocksOfAStoppedBatch {
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"]]];
    __weak HJBatchRequest *weakBatch = batch;
    __block int deallocs = 0;
    @autoreleasepool {
        HJTestOwner *page = [HJTestOwner ownerWithBlock:^{
            deallocs++;
            [weakBatch stop];
        }];
        [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { (void)page; } failure:^(HJBatchRequest *b) { (void)page; }];
    }
    [batch stop];
    __block int successes = 0;
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { successes++; } failure:^(HJBatchRequest *b) { XCTFail(); }];
    XCTAssertEqual(deallocs, 1);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes == 1); }]);
}

- (void)testDeallocOfTheLastResultOfABatch {
    for (NSString *key in @[@"error", @"failedRequest", @"failedRequestArray"]) {
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"]]];
        __weak HJBatchRequest *weakBatch = batch;
        __block int deallocs = 0;
        @autoreleasepool {
            HJTestOwner *owner = [HJTestOwner ownerWithBlock:^{
                deallocs++;
                [weakBatch stop];
            }];
            HJOwningRequest *request = [HJOwningRequest new];
            request.owner = owner;
            id value = @{ @"error": [NSError errorWithDomain:@"app" code:1 userInfo:@{ @"owner": owner }],
                          @"failedRequest": request, @"failedRequestArray": @[request] }[key];
            [batch setValue:value forKey:key];
        }
        @autoreleasepool { [batch start]; }
        XCTAssertEqual(deallocs, 1, @"%@", key);
    }
}

- (void)testDeallocOfTheLastResultOfARequest {
    for (NSNumber *cached in @[@YES, @NO]) {
        HJTestRequest *request = [self request:@"/ok"];
        __weak HJTestRequest *weakRequest = request;
        __block int deallocs = 0;
        @autoreleasepool {
            // From the cache: replaced by the next start. Otherwise by the next answer.
            NSObject *result = [NSClassFromString(@"HJRequestResult") new];
            [result setValue:[HJTestOwner ownerWithBlock:^{
                deallocs++;
                (void)weakRequest.isLoadMore;
            }] forKey:@"object"];
            [result setValue:cached forKey:@"cached"];
            [request setValue:result forKey:@"result"];
        }
        __block int successes = 0;
        @autoreleasepool {
            [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { successes++; } failure:nil];
        }
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes == 1); }]);
        XCTAssertEqual(deallocs, 1);
    }
}

/// The record of the agent can have the last reference to a request
- (void)testDeallocOfARequestThatTheAgentForgets {
    for (NSString *name in @[@"removeTaskFromRecord:", @"takeRun:"]) {
        HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:[HJNetworkConfig config]];
        NSObject *run = [NSObject new];
        XCTestExpectation *ended = [self expectationWithDescription:name];
        __block int deallocs = 0;
        @autoreleasepool {
            HJOwningRequest *request = [HJOwningRequest new];
            request.owner = [HJTestOwner ownerWithBlock:^{
                deallocs++;
                [agent cancelAllRequests];
            }];
            [[agent valueForKey:@"_requestsRecord"] setObject:request forKey:run];
        }
        // On another thread: it would wait for its own lock forever
        [NSThread detachNewThreadWithBlock:^{
            @autoreleasepool {
                SEL selector = NSSelectorFromString(name);
                ((void (*)(id, SEL, id))[agent methodForSelector:selector])(agent, selector, run);
            }
            [ended fulfill];
        }];
        [self waitForExpectations:@[ended] timeout:5];
        XCTAssertEqual(deallocs, 1);
    }
}

#pragma mark - A batch that overrides start

/// Before: the methods with blocks did not call it
- (void)testOverriddenStartOfABatchIsCalled {
    NSArray *starts = @[
        ^(HJBatchRequest *batch, void (^success)(HJBatchRequest *)) { [batch startWithCompletionBlockWithSuccess:success failure:nil]; },
        ^(HJBatchRequest *batch, void (^success)(HJBatchRequest *)) { [batch startWithCompletionBlockWithSuccess:success failure:nil loadMore:YES]; },
        ^(HJBatchRequest *batch, void (^success)(HJBatchRequest *)) { [batch startWithWillStart:nil willStop:nil success:success failure:nil didStop:nil]; }];
    for (NSUInteger i = 0; i < starts.count; i++) {
        for (NSNumber *kind in @[@(HJOverriddenStartNow), @(HJOverriddenStartLater)]) {
            HJOverridingBatch *batch = [[HJOverridingBatch alloc] initWithRequestArray:@[[self request:@"/ok"]]];
            batch.kind = kind.integerValue;
            __block int successes = 0;
            void (^start)(HJBatchRequest *, void (^)(HJBatchRequest *)) = starts[i];
            start(batch, ^(HJBatchRequest *b) { successes++; });
            XCTAssertEqual(batch.starts, 1);
            XCTAssertTrue(batch.sawBlock, @"set before");
            XCTAssertEqual(batch.sawLoadMore, i == 1);
            XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes == 1); }], @"%lu %@", (unsigned long)i, kind);
        }
    }
}

- (void)testOverriddenStartOfABatchThatDoesNotStart {
    HJOverridingBatch *batch = [[HJOverridingBatch alloc] initWithRequestArray:@[[self request:@"/ok"]]];
    batch.kind = HJOverriddenStartNever;
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { XCTFail(); } failure:^(HJBatchRequest *b) { XCTFail(); }];
    XCTAssertEqual(self.server.requests.count, 0);
    // It is not running, so it can be started, also by an override that stops the last run first
    for (NSNumber *kind in @[@(HJOverriddenStartNow), @(HJOverriddenStartAfterStop)]) {
        batch.kind = kind.integerValue;
        __block int successes = 0;
        [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) { successes++; } failure:^(HJBatchRequest *b) { XCTFail(); }];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes == 1); }], @"%@", kind);
    }
}

/// The run that was stopped is still reported when the next start does not take place
- (void)testStoppedBatchIsReportedWhenTheNextStartIsRefused {
    HJOverridingBatch *batch = [[HJOverridingBatch alloc] initWithRequestArray:@[[self request:@"/slow"]]];
    batch.delegate = _observer;
    [batch start];
    [batch stop];
    batch.kind = HJOverriddenStartNever;
    [batch startWithCompletionBlockWithSuccess:nil failure:nil];
    XCTAssertTrue([self waitForEvent:@"failed"]);
}

/// The blocks and loadMore belong to the start that won
- (void)testConcurrentStartsOfABatchWithBlocks {
    for (int round = 0; round < 20; round++) @autoreleasepool {
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"]]];
        __block int ends = 0;
        __block BOOL matches = NO;
        HJTestConcurrently(8, ^(size_t i) {
            BOOL loadMore = i % 2;
            void (^block)(HJBatchRequest *) = ^(HJBatchRequest *b) { ends++; matches = b.isLoadMore == loadMore; };
            [batch startWithCompletionBlockWithSuccess:block failure:block loadMore:loadMore];
        });
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(ends > 0); }]);
        XCTAssertEqual(ends, 1);
        XCTAssertTrue(matches);
    }
}

@end
