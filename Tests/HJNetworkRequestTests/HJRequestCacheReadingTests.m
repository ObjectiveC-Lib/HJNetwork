//
//  HJRequestCacheReadingTests.m
//  HJNetwork
//
//  What happens while a started request reads its cache in the background
//

#import "HJTestRequest.h"
#import <HJNetwork/HJNetworkCacheStorage.h>

/// Reads wait until the gate is open
@interface HJGatedStorage : NSObject <HJNetworkCacheStorage>
@property (atomic, strong, nullable) HJNetworkCacheItem *item;
@property (nonatomic, strong, readonly) dispatch_semaphore_t gate;
@property (atomic, assign) int reads;
@property (atomic, assign) int mainThreadReads;
@end

@implementation HJGatedStorage
- (instancetype)init {
    self = [super init];
    if (self) _gate = dispatch_semaphore_create(0);
    return self;
}
- (HJNetworkCacheItem *)itemForKey:(NSString *)key {
    @synchronized (self) {
        self.reads += 1;
        if (NSThread.isMainThread) self.mainThreadReads += 1;
    }
    dispatch_semaphore_wait(self.gate, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    return self.item;
}
- (void)setItem:(HJNetworkCacheItem *)item forKey:(NSString *)key { self.item = item; }
@end

@interface HJGatedRequest : HJTestRequest
@property (nonatomic, strong) HJGatedStorage *storage;
@property (nonatomic, assign) BOOL checksThreads;
@property (atomic, copy) dispatch_block_t onCacheValidation;
@property (atomic, copy) dispatch_block_t onCachePreprocessing;
/// Called for an answer of the server
@property (atomic, copy) dispatch_block_t onValidation;
@property (atomic, copy) dispatch_block_t onPreprocessing;
@end

@implementation HJGatedRequest
- (BOOL)customErrorValidator:(NSError **)error {
    if (self.isDataFromCache && self.onCacheValidation) self.onCacheValidation();
    dispatch_block_t block = self.isDataFromCache ? nil : self.onValidation;
    if (block) block();
    return [super customErrorValidator:error];
}
- (void)requestCompletePreprocessor {
    [super requestCompletePreprocessor];
    dispatch_block_t block = self.isDataFromCache ? self.onCachePreprocessing : self.onPreprocessing;
    if (block) block();
}
- (id<HJNetworkCacheStorage>)networkCache { return self.storage; }
- (void)check { if (self.checksThreads) XCTAssertTrue(NSThread.isMainThread, @"the thread that calls start"); }
- (long long)cacheVersion { [self check]; return 3; }
- (id)cacheSensitiveData { [self check]; return @"user"; }
- (id)requestArgument { [self check]; return [super requestArgument]; }
@end

@interface HJRequestCacheReadingTests : HJRequestTestCase
@end

@implementation HJRequestCacheReadingTests {
    HJGatedStorage *_storage;
    HJTestObserver *_observer;
    int _successes, _failures;
}

- (void)setUp {
    [super setUp];
    _storage = [HJGatedStorage new];
    _observer = [HJTestObserver new];
    _successes = _failures = 0;
}

- (HJGatedRequest *)gated:(NSString *)path cached:(BOOL)cached {
    HJGatedRequest *request = [HJGatedRequest requestWithUrl:[self.server.baseUrl stringByAppendingString:path]];
    request.storage = _storage;
    request.cacheTime = 60;
    if (cached) [request saveResponseDataToCacheFile:[@"{\"cached\":1}" dataUsingEncoding:NSUTF8StringEncoding]];
    [request addAccessory:_observer];
    return request;
}

- (void)start:(HJCoreRequest *)request {
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
        XCTAssertTrue(NSThread.isMainThread);
        self->_successes++;
    } failure:^(HJCoreRequest *r) {
        XCTAssertTrue(NSThread.isMainThread);
        self->_failures++;
    }];
}

- (BOOL)waitForAnswers:(int)count {
    BOOL done = [self waitUntil:^{ return (BOOL)(self->_successes + self->_failures >= count); }];
    [self waitFor:0.1];
    return done && _successes + _failures == count;
}

- (void)testCachedPreprocessorCannotStopRestart {
    HJGatedRequest *request = [self gated:@"/ok" cached:YES];
    __weak HJGatedRequest *weakRequest = request;
    __block BOOL restarted = NO;
    request.onCachePreprocessing = ^{
        HJGatedRequest *active = weakRequest;
        active.ignoreCache = YES;
        restarted = YES;
        [self start:active];
        [active stop];
    };
    dispatch_semaphore_signal(_storage.gate);
    [self start:request];
    XCTAssertTrue([self waitForAnswers:1]);
    XCTAssertTrue(restarted);
    XCTAssertEqual(_successes, 1);
    XCTAssertNil(request.error);
    XCTAssertFalse(request.isDataFromCache);
}

/// Before: `start` read the cache on the calling thread
- (void)testStartDoesNotWaitForTheCache {
    for (int cached = 0; cached < 2; cached++) {
        _storage.item = nil;
        _successes = 0;
        [_observer.events removeAllObjects];
        NSUInteger sent = self.server.requests.count;
        HJGatedRequest *request = [self gated:@"/ok" cached:cached];
        request.checksThreads = YES;
        
        CFTimeInterval begin = CACurrentMediaTime();
        [self start:request];
        XCTAssertLessThan(CACurrentMediaTime() - begin, 0.5);
        XCTAssertTrue(request.isExecuting);
        XCTAssertFalse(request.isCancelled);
        XCTAssertFalse(request.isDataFromCache);
        [self waitFor:0.05];
        XCTAssertEqualObjects(_observer.events, @[@"willStart"]);
        request.checksThreads = cached;  // the answer of the server is stored on another thread, as always
        
        dispatch_semaphore_signal(_storage.gate);
        XCTAssertTrue([self waitForAnswers:1]);
        XCTAssertEqual(_successes, 1);
        XCTAssertFalse(request.isExecuting);
        XCTAssertEqual(request.isDataFromCache, cached);
        XCTAssertEqualObjects(request.responseJSONObject, cached ? @{ @"cached": @1 } : @{ @"ok": @1 });
        NSArray *expected = @[@"willStart", @"willStop", @"didStop"];
        XCTAssertEqualObjects(_observer.events, expected);
        XCTAssertEqual(self.server.requests.count - sent, cached ? 0 : 1);
    }
    XCTAssertEqual(_storage.mainThreadReads, 0);
}

- (void)testStoppedReaderSkipsValidation {
    HJGatedRequest *request = [self gated:@"/ok" cached:YES];
    request.onCacheValidation = ^{ XCTFail(@"validated after cancellation"); };
    [self start:request];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_storage.reads == 1); }]);
    [request stop];
    XCTAssertTrue([self waitForAnswers:1]);
    XCTAssertEqual(request.error.code, NSURLErrorCancelled);
    dispatch_semaphore_signal(_storage.gate);
    [self waitFor:0.2];
}

- (void)testOldCacheValidatorCannotStopRestart {
    for (int entered = 0; entered < 2; entered++) {
        _storage.reads = _successes = _failures = 0;
        NSUInteger sent = self.server.requests.count;
        HJGatedRequest *request = [self gated:@"/slow" cached:YES];
        __weak HJGatedRequest *weakRequest = request;
        XCTestExpectation *inside = [[XCTestExpectation alloc] initWithDescription:@"inside validator"];
        XCTestExpectation *resume = [[XCTestExpectation alloc] initWithDescription:@"restart sent"];
        request.onCacheValidation = ^{
            XCTAssertTrue(entered);
            [inside fulfill];
            XCTAssertEqual([XCTWaiter waitForExpectations:@[resume] timeout:5], XCTWaiterResultCompleted);
            [weakRequest stop];
        };
        [self start:request];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_storage.reads == 1); }]);
        if (entered) {
            dispatch_semaphore_signal(_storage.gate);
            [self waitForExpectations:@[inside] timeout:5];
        }
        request.ignoreCache = YES;
        [self start:request];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(self.server.requests.count > sent); }]);
        [resume fulfill];
        if (!entered) dispatch_semaphore_signal(_storage.gate);
        XCTAssertTrue([self waitForAnswers:1]);
        XCTAssertEqual(_successes, 1);
        XCTAssertNil(request.error);
    }
}

/// Before: a method that still looked at the answer of the last run stopped the new one
- (void)testMethodsForAnOldAnswerCannotStopRestart {
    for (int mode = 0; mode < 2; mode++) {
        _successes = _failures = 0;
        NSUInteger sent = self.server.requests.count;
        HJGatedRequest *request = [self gated:@"/ok" cached:NO];
        request.ignoreCache = YES;
        __weak HJGatedRequest *weakRequest = request;
        XCTestExpectation *inside = [[XCTestExpectation alloc] initWithDescription:@"looks at the answer"];
        XCTestExpectation *resume = [[XCTestExpectation alloc] initWithDescription:@"restart sent"];
        dispatch_block_t block = ^{
            [inside fulfill];
            XCTAssertEqual([XCTWaiter waitForExpectations:@[resume] timeout:5], XCTWaiterResultCompleted);
            [weakRequest stop];
        };
        if (mode == 0) request.onValidation = block;
        else request.onPreprocessing = block;
        [self start:request];
        [self waitForExpectations:@[inside] timeout:5];
        request.onValidation = request.onPreprocessing = nil;
        request.url = [self.server.baseUrl stringByAppendingString:@"/slow"];
        [self start:request];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(self.server.requests.count == sent + 2); }]);
        [resume fulfill];
        XCTAssertTrue([self waitForAnswers:1]);
        XCTAssertEqual(_successes, 1, @"mode %d", mode);
        XCTAssertNil(request.error);
    }
}

/// The same methods still stop their own run
- (void)testMethodsForAnAnswerStopTheirRun {
    for (int mode = 0; mode < 2; mode++) {
        _successes = _failures = 0;
        HJGatedRequest *request = [self gated:@"/ok" cached:NO];
        request.ignoreCache = YES;
        __weak HJGatedRequest *weakRequest = request;
        dispatch_block_t block = ^{ [weakRequest stop]; };
        if (mode == 0) request.onValidation = block;
        else request.onPreprocessing = block;
        [self start:request];
        XCTAssertTrue([self waitForAnswers:1]);
        XCTAssertEqual(_failures, 1);
        XCTAssertEqual(request.error.code, NSURLErrorCancelled);
        // A stop in the callback is for the run that was started there
        request.onValidation = request.onPreprocessing = nil;
        __block BOOL ended = NO;
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
            [r startWithCompletionBlockWithSuccess:nil failure:^(HJCoreRequest *again) { ended = again.error.code == NSURLErrorCancelled; }];
            [r stop];
        } failure:nil];
        XCTAssertTrue([self waitUntil:^{ return ended; }]);
    }
}

- (void)testStopWhileReading {
    for (int cached = 0; cached < 2; cached++) {
        _storage.item = nil;
        _failures = 0;
        [_observer.events removeAllObjects];
        HJGatedRequest *request = [self gated:@"/ok" cached:cached];
        [self start:request];
        [request stop];
        XCTAssertTrue(request.isCancelled);
        XCTAssertFalse(request.isExecuting);
        NSArray *expected = @[@"willStart", @"willStop", @"didStop"];
        XCTAssertEqualObjects(_observer.events, expected, @"right away");
        // does not wait for the cache
        XCTAssertTrue([self waitForAnswers:1]);
        XCTAssertEqualObjects(request.error.domain, NSURLErrorDomain);
        XCTAssertEqual(request.error.code, NSURLErrorCancelled);
        
        dispatch_semaphore_signal(_storage.gate);
        [self waitFor:0.2];
        XCTAssertEqual(_failures, 1);
        XCTAssertEqual(_successes, 0);
        XCTAssertFalse(request.isDataFromCache);
        XCTAssertEqualObjects(_observer.events, expected);
    }
    XCTAssertEqual(self.server.requests.count, 0, @"nothing is sent any more");
}

- (void)testCancelAllWhileReading {
    HJGatedRequest *request = [self gated:@"/ok" cached:NO];
    [self start:request];
    [[HJNetworkAgent sharedAgent] cancelAllRequests];
    XCTAssertTrue([self waitForAnswers:1]);
    XCTAssertEqual(_failures, 1);
    dispatch_semaphore_signal(_storage.gate);
    [self waitFor:0.1];
    XCTAssertEqual(self.server.requests.count, 0);
}

/// Only the last run is reported
- (void)testStartAgainWhileReading {
    for (int stopped = 0; stopped < 2; stopped++) {
        _successes = _failures = 0;
        NSUInteger sent = self.server.requests.count;
        _storage.item = nil;
        HJGatedRequest *request = [self gated:@"/ok" cached:NO];
        [self start:request];
        if (stopped) [request stop];
        [self start:request];
        dispatch_semaphore_signal(_storage.gate);
        dispatch_semaphore_signal(_storage.gate);
        XCTAssertTrue([self waitForAnswers:1]);
        XCTAssertEqual(_successes, 1);
        XCTAssertEqual(self.server.requests.count - sent, 1);
        XCTAssertFalse(request.isExecuting);
    }
}

/// What is sent was decided by `start`, and it is stored under its own key
- (void)testArgumentsChangedWhileReading {
    HJGatedRequest *request = [self gated:@"/ok" cached:NO];
    request.argument = @{ @"p": @"1" };
    [self start:request];
    request.argument = @{ @"p": @"2" };
    dispatch_semaphore_signal(_storage.gate);
    XCTAssertTrue([self waitForAnswers:1]);
    XCTAssertEqualObjects(self.server.requests.lastObject.query, @"p=1");
    XCTAssertNotNil(_storage.item);
}

- (void)testNoReadWithoutNeed {
    HJGatedRequest *request = [self gated:@"/ok" cached:NO];
    request.cacheTime = -1;
    [self start:request];
    XCTAssertTrue([self waitForAnswers:1]);
    request.cacheTime = 60;
    request.ignoreCache = YES;
    [self start:request];
    XCTAssertTrue([self waitForAnswers:2]);
    XCTAssertEqual(_storage.reads, 0);
}

- (void)testRequestIsReleased {
    for (int kind = 0; kind < 3; kind++) {
        __weak HJGatedRequest *weakRequest = nil;
        _successes = _failures = 0;
        _storage.item = nil;
        @autoreleasepool {
            HJGatedRequest *request = [self gated:@"/ok" cached:kind == 1];
            weakRequest = request;
            [self start:request];
            if (kind == 2) [request stop];
        }
        XCTAssertNotNil(weakRequest, @"kept while it runs");
        dispatch_semaphore_signal(_storage.gate);
        XCTAssertTrue([self waitForAnswers:1]);
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakRequest == nil); }]);
    }
}

/// Stopped by other threads at any moment: exactly one answer each
- (void)testStoppedAtAnyMoment {
    const int count = 200;
    for (int i = 0; i < count; i++) dispatch_semaphore_signal(_storage.gate);
    for (int i = 0; i < count; i++) @autoreleasepool {
        HJGatedRequest *request = [self gated:@"/ok" cached:NO];
        request.requestAccessories = nil;
        [self start:request];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (i % 40) * 20 * NSEC_PER_USEC), dispatch_get_global_queue(0, 0), ^{ [request stop]; });
    }
    XCTAssertTrue([self waitForAnswers:count], @"%d + %d", _successes, _failures);
}

- (void)testBatchWithCachedRequests {
    NSMutableArray *requests = [NSMutableArray array];
    for (int i = 0; i < 20; i++) {
        dispatch_semaphore_signal(_storage.gate);
        [requests addObject:[self gated:@"/ok" cached:YES]];
    }
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:requests];
    __block int done = 0;
    [batch startWithCompletionBlockWithSuccess:^(HJBatchRequest *b) {
        XCTAssertTrue(b.isDataFromCache);
        done++;
    } failure:^(HJBatchRequest *b) { XCTFail(); done++; }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(done > 0); }]);
    XCTAssertEqual(done, 1);
    XCTAssertEqual(self.server.requests.count, 0);
}

@end
