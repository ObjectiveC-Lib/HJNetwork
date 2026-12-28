//
//  HJRetryRequestTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import <HJNetwork/HJNetworkCommon.h>
#import <HJNetwork/HJRetryRequest.h>
#import "HJTestConcurrency.h"
#import "HJTestServer.h"
#import <HJTask/HJTask.h>
#import <stdatomic.h>

@interface HJLowercaseMethodURLRequest : NSURLRequest
@property (nonatomic, copy) NSString *rawMethod;
@end

@implementation HJLowercaseMethodURLRequest
- (NSString *)HTTPMethod { return self.rawMethod; }
@end

@interface HJRetryTestRequest : HJBaseRequest
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) void (^onStart)(void);
@property (nonatomic, assign) BOOL failsValidation;
@property (nonatomic, assign) HJRequestMethod method;
@property (nonatomic, strong) id requestArgumentForTest;
@property (nonatomic, copy) NSURLRequest *customRequest;
@property (nonatomic, copy) NSString *overrideOriginalMethod;
@end

@implementation HJRetryTestRequest
- (NSString *)requestUrl { return self.url; }
- (HJRequestMethod)requestMethod { return self.method; }
- (id)requestArgument { return self.requestArgumentForTest; }
- (NSURLRequest *)buildCustomUrlRequest { return self.customRequest; }
- (NSURLRequest *)originalRequest {
    NSURLRequest *req = [super originalRequest];
    if (self.overrideOriginalMethod && req.URL) {
        HJLowercaseMethodURLRequest *custom = [[HJLowercaseMethodURLRequest alloc] initWithURL:req.URL];
        custom.rawMethod = self.overrideOriginalMethod;
        return custom;
    }
    return req;
}
- (NSInteger)cacheTimeInSeconds { return -1; }
- (id)jsonValidator { return self.failsValidation ? @{ @"ok": NSString.class } : nil; }
- (void)start {
    if (self.onStart) self.onStart();
    [super start];
}
@end

/// Sends nothing
@interface HJRetryIdleRequest : HJCoreRequest
@property (nonatomic, copy) dispatch_block_t onDealloc;
@end
@implementation HJRetryIdleRequest
- (void)start { }
- (void)dealloc { if (_onDealloc) _onDealloc(); }
@end

@interface HJRetryRequestTests : XCTestCase
@end

@implementation HJRetryRequestTests {
    HJTestServer *_server;
    HJRetryRequestConfig *_config;
    NSInteger _failures;        ///< This many answers have the status _status, then they are good
    NSInteger _status;
    NSTimeInterval _delay;
    
    // Of the last run
    NSInteger _completions;
    HJRetryRequestStatus _result;
    id _info;
    NSError *_error;
}

- (void)setUp {
    _failures = 0;
    _status = 503;
    _delay = 0;
    _completions = 0;
    __weak typeof(self) weakSelf = self;
    __block NSInteger count = 0;
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        __strong typeof(weakSelf) self = weakSelf;
        BOOL fails = self && count++ < self->_failures;
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"ok": @(!fails) }];
        if (fails) response.statusCode = self->_status;
        if (self) response.delay = self->_delay;
        if ([request.path isEqualToString:@"/file"]) response.body = [NSMutableData dataWithLength:200000];
        return response;
    }];
    XCTAssertNotNil(_server);
    _config = [HJRetryRequestConfig defaultConfig];
    _config.retryInterval = 0;
}

- (void)tearDown {
    [_server stop];
    _server = nil;
}

#pragma mark - Helpers

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while (YES) {
        // The pool also covers the condition, which may read weak variables
        @autoreleasepool {
            if (condition()) return YES;
            if (limit.timeIntervalSinceNow < 0) return NO;
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
}

- (void)waitFor:(NSTimeInterval)seconds {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    [self waitUntil:^{ return (BOOL)(end.timeIntervalSinceNow < 0); }];
}

- (HJRetryTestRequest *)request {
    HJRetryTestRequest *request = [HJRetryTestRequest new];
    request.url = [_server.baseUrl stringByAppendingString:@"/data"];
    return request;
}

- (HJRetryRequestKey)start:(HJCoreRequest *(^)(void))block {
    return [HJRetryRequestManager requestWithConfig:_config retryRequest:block requestProgress:^(NSProgress *progress) {
    } requestCompletion:^(HJRetryRequestStatus status, id info, NSError *error) {
        XCTAssertTrue(NSThread.isMainThread);
        self->_completions++;
        self->_result = status;
        self->_info = info;
        self->_error = error;
    }];
}

- (void)run:(HJCoreRequest *(^)(void))block {
    _completions = 0;
    [self start:block];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_completions > 0); }], @"no completion");
    [self waitFor:0.1];
    XCTAssertEqual(_completions, 1);
}

- (void)run {
    [self run:^HJCoreRequest *{ return [self request]; }];
}

#pragma mark - Results

- (void)testSuccess {
    [self run];
    XCTAssertEqual(_result, HJRetryRequestStatusSuccess);
    XCTAssertNotNil(_info);
    XCTAssertNil(_error);
    XCTAssertEqual(_server.requests.count, 1);
}

- (void)testRetriesUntilSuccess {
    _failures = 2;
    [self run];
    XCTAssertEqual(_result, HJRetryRequestStatusSuccess);
    XCTAssertNil(_error);
    XCTAssertEqual(_server.requests.count, 3);
}

- (void)testGivesUp {
    _failures = 100;
    _config.retryCount = 2;
    [self run];
    XCTAssertEqual(_result, HJRetryRequestStatusFailure);
    XCTAssertNotNil(_error);
    XCTAssertEqual(_server.requests.count, 3);
}

- (void)testRetryDisabled {
    _failures = 100;
    _config.retryEnable = NO;
    [self run];
    XCTAssertEqual(_result, HJRetryRequestStatusFailure);
    XCTAssertEqual(_server.requests.count, 1);
}

- (void)testInterval {
    _failures = 1;
    _config.retryInterval = 1;
    NSDate *start = [NSDate date];
    [self run];
    XCTAssertEqual(_result, HJRetryRequestStatusSuccess);
    XCTAssertGreaterThan(-start.timeIntervalSinceNow, 1);
}

- (void)testNoConfig {
    _config = nil;
    [self run];
    XCTAssertEqual(_result, HJRetryRequestStatusSuccess);
}

/// The config is read when the request is made
- (void)testConfigChangedLater {
    _failures = 100;
    _config.retryCount = 1;
    [self run:^HJCoreRequest *{
        self->_config.retryCount = 50;
        return [self request];
    }];
    XCTAssertEqual(_server.requests.count, 2);
}

- (void)testDownloadProgress {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    __block NSInteger calls = 0;
    __block BOOL done = NO;
    [HJRetryRequestManager requestWithConfig:_config retryRequest:^HJCoreRequest *{
        HJRetryTestRequest *request = [self request];
        request.url = [self->_server.baseUrl stringByAppendingString:@"/file"];
        request.resumableDownloadPath = path;
        return request;
    } requestProgress:^(NSProgress *progress) {
        XCTAssertTrue(NSThread.isMainThread);
        XCTAssertFalse(done);
        calls++;
    } requestCompletion:^(HJRetryRequestStatus status, id info, NSError *error) {
        XCTAssertEqual(status, HJRetryRequestStatusSuccess);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertGreaterThan(calls, 0);
    XCTAssertEqual([NSData dataWithContentsOfFile:path].length, 200000);
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

/// Also for small bodies, for other ways to send a body, and together with a block of the request itself
- (void)testUploadProgress {
    NSData *small = [NSMutableData dataWithLength:10], *big = [NSMutableData dataWithLength:HJTestLength(2000000, 50000)];
    for (NSString *kind in @[@"form", @"small", @"custom", @"patch"]) {
        __block int64_t sent = -1, total = -1, own = -1;
        __block BOOL done = NO;
        [HJRetryRequestManager requestWithConfig:_config retryRequest:^HJCoreRequest *{
            HJRetryTestRequest *request = [self request];
            if ([kind isEqualToString:@"custom"]) {
                NSMutableURLRequest *custom = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:request.url]];
                custom.HTTPMethod = @"POST";
                custom.HTTPBody = big;
                request.customRequest = custom;
            } else if ([kind isEqualToString:@"patch"]) {
                request.method = HJRequestMethodPATCH;
                request.requestArgumentForTest = @{ @"a": [@"" stringByPaddingToLength:big.length withString:@"x" startingAtIndex:0] };
            } else {
                request.method = HJRequestMethodPOST;
                request.constructingBodyBlock = ^(id<AFMultipartFormData> form) {
                    [form appendPartWithFormData:[kind isEqualToString:@"form"] ? big : small name:@"file"];
                };
            }
            request.uploadProgressBlock = ^(NSProgress *progress) { @synchronized (self) { own = progress.completedUnitCount; } };
            return request;
        } requestProgress:^(NSProgress *progress) {
            XCTAssertTrue(NSThread.isMainThread);
            XCTAssertFalse(done);
            sent = progress.completedUnitCount;
            total = progress.totalUnitCount;
        } requestCompletion:^(HJRetryRequestStatus status, id info, NSError *error) {
            XCTAssertEqual(status, HJRetryRequestStatusSuccess, @"%@", error);
            done = YES;
        }];
        XCTAssertTrue([self waitUntil:^{ return done; }]);
        XCTAssertGreaterThan(sent, 10, @"%@", kind);
        XCTAssertEqual(sent, total, @"%@", kind);
        @synchronized (self) { XCTAssertEqual(own, sent, @"%@", kind); }
    }
}

#pragma mark - What is worth a retry

- (void)testNoRetryForClientErrors {
    _failures = 100;
    for (NSNumber *status in @[@400, @401, @403, @404, @422]) {
        _status = status.integerValue;
        NSUInteger count = _server.requests.count;
        [self run];
        XCTAssertEqual(_result, HJRetryRequestStatusFailure);
        XCTAssertNotNil(_error);
        XCTAssertEqual(_server.requests.count - count, 1, @"%@", status);
    }
}

- (void)testRetryForTemporaryStatus {
    _failures = 100;
    _config.retryCount = 1;
    for (NSNumber *status in @[@408, @429, @500, @502, @503, @504]) {
        _status = status.integerValue;
        NSUInteger count = _server.requests.count;
        [self run];
        XCTAssertEqual(_server.requests.count - count, 2, @"%@", status);
    }
}

- (void)testNonIdempotentCustomRequestNeedsExplicitOptIn {
    _failures = 100;
    _config.retryCount = 1;
    HJCoreRequest *(^post)(void) = ^HJCoreRequest *{
        HJRetryTestRequest *request = [self request];
        NSMutableURLRequest *custom = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:request.url]];
        custom.HTTPMethod = @"POST";
        request.customRequest = custom;
        return request;
    };
    [self run:post];
    XCTAssertEqual(_result, HJRetryRequestStatusFailure);
    XCTAssertEqual(_server.requests.count, 1);

    _config.shouldRetryBlock = ^BOOL(HJCoreRequest *request, NSError *error) {
        return [request.originalRequest.HTTPMethod isEqualToString:@"POST"];
    };
    [self run:post];
    XCTAssertEqual(_server.requests.count, 3);
}

- (void)testNoRetryForWrongContent {
    [self run:^HJCoreRequest *{
        HJRetryTestRequest *request = [self request];
        request.failsValidation = YES;
        return request;
    }];
    XCTAssertEqual(_result, HJRetryRequestStatusFailure);
    XCTAssertEqual(_server.requests.count, 1);
}

- (void)testRetryWithoutConnection {
    NSString *url = [_server.baseUrl stringByAppendingString:@"/data"];
    [_server stop];
    __block atomic_int count = 0;
    [self run:^HJCoreRequest *{
        atomic_fetch_add(&count, 1);
        HJRetryTestRequest *request = [HJRetryTestRequest new];
        request.url = url;
        return request;
    }];
    XCTAssertEqual(_result, HJRetryRequestStatusFailure);
    XCTAssertEqual(_error.code, NSURLErrorCannotConnectToHost);
    XCTAssertEqual(atomic_load(&count), 4);
}

/// Somebody else stopped the request: it must not start again
- (void)testStoppedRequestIsNotRetried {
    _delay = 0.5;
    __block atomic_int count = 0;
    [self run:^HJCoreRequest *{
        atomic_fetch_add(&count, 1);
        HJRetryTestRequest *request = [self request];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{ [request stop]; });
        return request;
    }];
    XCTAssertEqual(_result, HJRetryRequestStatusFailure);
    XCTAssertEqual(_error.code, NSURLErrorCancelled);
    XCTAssertEqual(atomic_load(&count), 1);
}

- (void)testNoRequest {
    [self run:^HJCoreRequest *{ return (id _Nonnull)nil; }];
    XCTAssertEqual(_result, HJRetryRequestStatusFailure);
    XCTAssertNotNil(_error);
}

- (void)testShouldRetryBlock {
    _failures = 2;
    _status = 404;
    __block NSInteger calls = 0;
    _config.shouldRetryBlock = ^BOOL(HJCoreRequest *request, NSError *error) {
        XCTAssertTrue(NSThread.isMainThread);
        XCTAssertNotNil(error);
        calls++;
        return request.response.statusCode == 404;
    };
    [self run];
    XCTAssertEqual(_result, HJRetryRequestStatusSuccess);
    XCTAssertEqual(_server.requests.count, 3);
    XCTAssertEqual(calls, 2);
    
    _failures = 100;
    _status = 503;
    [self run];
    XCTAssertEqual(_result, HJRetryRequestStatusFailure);
    XCTAssertEqual(_server.requests.count, 4);
}

- (void)testNoCallbacks {
    [HJRetryRequestManager requestWithConfig:nil retryRequest:^HJCoreRequest *{
        return [self request];
    } requestProgress:nil requestCompletion:nil];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 1); }]);
    [self waitFor:0.1];
}

#pragma mark - A task manager of the app

- (void)testSourceRunsAgain {
    _failures = 100;
    _config.retryCount = 1;
    HJTaskManager *manager = [HJTaskManager new];
    manager.qualityOfService = NSQualityOfServiceUserInitiated;
    HJRetryRequestSource *source = [[HJRetryRequestSource alloc] initWithConfig:_config];
    source.retryRequestBlock = ^HJCoreRequest *{ return [self request]; };
    XCTAssertEqual(source.status, HJRetryRequestStatusWaiting);
    for (NSUInteger run = 1; run <= 3; run++) {
        if (run == 3) _failures = 0;
        __block BOOL done = NO;
        [manager runTask:source progress:nil completion:^(HJTaskKey key, HJTaskStage stage, id info, NSError *error) {
            XCTAssertEqualObjects(key, source.sourceId);
            done = YES;
        }];
        XCTAssertTrue([self waitUntil:^{ return done; }]);
        XCTAssertEqual(source.status, run == 3 ? HJRetryRequestStatusSuccess : HJRetryRequestStatusFailure);
        XCTAssertEqual(_server.requests.count, run == 3 ? 5 : run * 2);
    }
}

/// HJTaskManager sets the properties for the next run before it starts that. Before: the current run used them.
- (void)testRunKeepsItsHandlers {
    NSMutableArray<HJRetryIdleRequest *> *requests = [NSMutableArray array];
    NSMutableArray<NSString *> *events = [NSMutableArray array];
    HJRetryRequestSource *source = [[HJRetryRequestSource alloc] initWithConfig:_config];
    source.retryRequestBlock = ^HJCoreRequest *{
        [requests addObject:[HJRetryIdleRequest new]];
        return requests.lastObject;
    };
    void (^useHandlers)(NSString *) = ^(NSString *name) {
        source.taskProgress = ^(NSProgress *progress) { [events addObject:[name stringByAppendingString:@" progress"]]; };
        source.taskCompletion = ^(id info, NSError *error) { [events addObject:[name stringByAppendingString:@" completion"]]; };
    };
    useHandlers(@"first");
    [source startTask];
    XCTAssertEqual(requests.count, 1);
    useHandlers(@"second");
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    HJRetryIdleRequest *first = requests[0];
    first.uploadProgressBlock(progress);
    first.successCompletionBlock(first);
    XCTAssertEqualObjects(events, (@[@"first progress", @"first completion"]));
    
    [events removeAllObjects];
    [source startTask];
    HJRetryIdleRequest *second = requests[1];
    second.uploadProgressBlock(progress);
    second.successCompletionBlock(second);
    XCTAssertEqualObjects(events, (@[@"second progress", @"second completion"]));
}

/// Releasing the manager ends its requests, also while they wait
- (void)testManagerReleased {
    _failures = 100;
    _config.retryInterval = 1;
    __weak HJRetryRequestSource *weakSource = nil;
    @autoreleasepool {
        HJTaskManager *manager = [HJTaskManager new];
        manager.qualityOfService = NSQualityOfServiceUserInitiated;
        HJRetryRequestSource *source = [[HJRetryRequestSource alloc] initWithConfig:_config];
        source.retryRequestBlock = ^HJCoreRequest *{ return [self request]; };
        weakSource = source;
        [manager runTask:source progress:nil completion:nil];
        source = nil;
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 1); }]);
        [self waitFor:0.2];
        XCTAssertEqual(weakSource.status, HJRetryRequestStatusProcessing);
        manager = nil;
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakSource == nil); }]);
    [self waitFor:1.2];
    XCTAssertEqual(_server.requests.count, 1);
}

#pragma mark - Cancel

- (void)testCancelWhileRunning {
    _delay = 1;
    __weak __block HJCoreRequest *weakRequest = nil;
    HJRetryRequestKey key = [self start:^HJCoreRequest *{
        HJCoreRequest *request = [self request];
        weakRequest = request;
        return request;
    }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 1); }]);
    [HJRetryRequestManager cancelRequest:key];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_completions == 1); }]);
    XCTAssertEqual(_result, HJRetryRequestStatusCancel);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakRequest == nil); }], @"not stopped");
    [self waitFor:0.2];
    XCTAssertEqual(_completions, 1);
    XCTAssertEqual(_server.requests.count, 1);
}

- (void)testCancelWhileWaiting {
    _failures = 100;
    _config.retryInterval = 1;
    NSObject *object = [NSObject new];
    __weak NSObject *weakObject = object;
    HJRetryRequestKey key = nil;
    @autoreleasepool {
        key = [self start:^HJCoreRequest *{
            [object self];
            return [self request];
        }];
        object = nil;
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 1); }]);
    [self waitFor:0.3];
    [HJRetryRequestManager cancelRequest:key];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_completions == 1); }]);
    XCTAssertEqual(_result, HJRetryRequestStatusCancel);
    [self waitFor:1.2];
    XCTAssertEqual(_completions, 1);
    XCTAssertEqual(_server.requests.count, 1);
    XCTAssertNil(weakObject, @"kept after the cancel");
}

/// The cancel comes after the request was made, but before it is started
- (void)testCancelWhileStarting {
    _failures = 100;
    __block HJRetryRequestKey key = nil;
    __block atomic_int count = 0;
    __weak __block HJCoreRequest *weakRequest = nil;
    key = [self start:^HJCoreRequest *{
        HJRetryTestRequest *request = [self request];
        if (atomic_fetch_add(&count, 1) == 1) {
            weakRequest = request;
            request.onStart = ^{
                // The second attempt runs on another queue than the cancel
                self->_delay = 20;
                [HJRetryRequestManager cancelRequest:key];
                [NSThread sleepForTimeInterval:0.2];
            };
        }
        return request;
    }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_completions == 1); }]);
    XCTAssertEqual(_result, HJRetryRequestStatusCancel);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakRequest == nil); }], @"not stopped");
    XCTAssertLessThanOrEqual(_server.requests.count, 2);
    [self waitFor:0.5];
    XCTAssertEqual(atomic_load(&count), 2);
    XCTAssertEqual(_completions, 1);
}

- (void)testCancelUnknownKey {
    [HJRetryRequestManager cancelRequest:nil];
    [HJRetryRequestManager cancelRequest:@""];
    [HJRetryRequestManager cancelRequest:@"unknown"];
}

#pragma mark - Managers of the app

/// Starts requests that are told apart by their number, and counts how many are under way at the same time
- (NSArray *)start:(NSInteger)count with:(HJRetryRequestManager *)manager ended:(void (^)(HJRetryRequestStatus status))ended {
    NSMutableArray *keys = [NSMutableArray array];
    for (NSInteger i = 0; i < count; i++) {
        [keys addObject:[manager requestWithConfig:_config retryRequest:^HJCoreRequest *{
            return [self request];
        } requestProgress:nil requestCompletion:^(HJRetryRequestStatus status, id info, NSError *error) {
            ended(status);
        }]];
    }
    return keys;
}

/// The limit of one does not change the others, nor the requests of the class methods
- (void)testLimitBelongsToOneManager {
    _delay = 0.5;
    HJRetryRequestManager *narrow = [HJRetryRequestManager new], *wide = [HJRetryRequestManager new];
    XCTAssertEqual(narrow.maxConcurrentCount, 0);
    narrow.maxConcurrentCount = 1;
    XCTAssertEqual(wide.maxConcurrentCount, 0);
    __block NSInteger narrowEnded = 0, wideEnded = 0;
    [self start:3 with:narrow ended:^(HJRetryRequestStatus status) { narrowEnded++; }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 1); }]);
    [self waitFor:0.2];
    XCTAssertEqual(_server.requests.count, 1);
    [self start:3 with:wide ended:^(HJRetryRequestStatus status) { wideEnded++; }];
    [self start:^HJCoreRequest *{ return [self request]; }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(wideEnded == 3 && self->_completions == 1); }]);
    XCTAssertLessThan(narrowEnded, 3);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(narrowEnded == 3); }]);
    XCTAssertEqual(_server.requests.count, 7);
}

- (void)testCancelBelongsToOneManager {
    _delay = 0.5;
    HJRetryRequestManager *one = [HJRetryRequestManager new], *two = [HJRetryRequestManager new];
    __block NSInteger oneCancelled = 0, twoCancelled = 0, twoSucceeded = 0;
    NSArray *keys = [self start:3 with:one ended:^(HJRetryRequestStatus status) { if (status == HJRetryRequestStatusCancel) oneCancelled++; }];
    [self start:2 with:two ended:^(HJRetryRequestStatus status) {
        if (status == HJRetryRequestStatusCancel) twoCancelled++;
        if (status == HJRetryRequestStatusSuccess) twoSucceeded++;
    }];
    [self start:^HJCoreRequest *{ return [self request]; }];
    
    [two cancelRequest:keys[0]];
    [HJRetryRequestManager cancelRequest:keys[0]];
    [two cancelRequest:nil];
    [self waitFor:0.1];
    XCTAssertEqual(oneCancelled, 0);
    [one cancelRequest:keys[0]];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(oneCancelled == 1); }]);
    [one cancelAllRequests];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(oneCancelled == 3); }]);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(twoSucceeded == 2 && self->_completions == 1); }]);
    XCTAssertEqual(twoCancelled, 0);
    XCTAssertEqual(_result, HJRetryRequestStatusSuccess);
}

/// Nothing keeps a manager but its user, and its requests end with it: running, waiting for a retry, or not started yet
- (void)testManagerReleasedCancels {
    _failures = 100;
    _config.retryInterval = 30;
    __block NSInteger cancelled = 0;
    __weak HJRetryRequestManager *weakManager = nil;
    @autoreleasepool {
        HJRetryRequestManager *manager = [HJRetryRequestManager new];
        weakManager = manager;
        manager.maxConcurrentCount = 2;
        [self start:4 with:manager ended:^(HJRetryRequestStatus status) { if (status == HJRetryRequestStatusCancel) cancelled++; }];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 2); }]);
        [self waitFor:0.2];
        XCTAssertEqual(_server.requests.count, 2, @"a request waiting for its retry counts");
        manager = nil;
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakManager == nil && cancelled == 4); }]);
    [self waitFor:0.2];
    XCTAssertEqual(_server.requests.count, 2);
}

- (void)testCallbackQueue {
    static char key;
    dispatch_queue_t queue = dispatch_queue_create("callbacks", NULL);
    dispatch_queue_set_specific(queue, &key, &key, NULL);
    HJRetryRequestManager *manager = [HJRetryRequestManager new];
    XCTAssertEqual(manager.callbackQueue, dispatch_get_main_queue());
    manager.callbackQueue = queue;
    XCTAssertEqual(manager.callbackQueue, queue);
    XCTestExpectation *done = [self expectationWithDescription:@"done"];
    __block int64_t sent = 0; // on the queue
    [manager requestWithConfig:_config retryRequest:^HJCoreRequest *{
        HJRetryTestRequest *request = [self request];
        request.method = HJRequestMethodPOST;
        request.constructingBodyBlock = ^(id<AFMultipartFormData> form) { [form appendPartWithFormData:[NSMutableData dataWithLength:100000] name:@"file"]; };
        return request;
    } requestProgress:^(NSProgress *progress) {
        XCTAssertTrue(dispatch_get_specific(&key) != NULL);
        sent = progress.completedUnitCount;
    } requestCompletion:^(HJRetryRequestStatus status, id info, NSError *error) {
        XCTAssertTrue(dispatch_get_specific(&key) != NULL);
        XCTAssertGreaterThan(sent, 100000);
        [done fulfill];
    }];
    manager.callbackQueue = nil;
    XCTAssertEqual(manager.callbackQueue, dispatch_get_main_queue());
    [self waitForExpectations:@[done] timeout:30];
}

/// The progress starts again for each attempt, and is complete at the end
- (void)testUploadProgressOfRetries {
    _failures = 2;
    _config.shouldRetryBlock = ^BOOL(HJCoreRequest *request, NSError *error) {
        return [HJRetryPolicy isTemporaryError:error statusCode:request.response.statusCode];
    };
    NSData *body = [NSMutableData dataWithLength:HJTestLength(3000000, 50000)];
    __block int64_t sent = 0, total = 0;
    __block NSInteger restarts = 0;
    __block BOOL done = NO;
    [HJRetryRequestManager requestWithConfig:_config retryRequest:^HJCoreRequest *{
        HJRetryTestRequest *request = [self request];
        request.method = HJRequestMethodPOST;
        request.constructingBodyBlock = ^(id<AFMultipartFormData> form) { [form appendPartWithFormData:body name:@"file"]; };
        return request;
    } requestProgress:^(NSProgress *progress) {
        if (progress.completedUnitCount < sent) restarts++;
        sent = progress.completedUnitCount;
        total = progress.totalUnitCount;
    } requestCompletion:^(HJRetryRequestStatus status, id info, NSError *error) {
        XCTAssertEqual(status, HJRetryRequestStatusSuccess);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertEqual(_server.requests.count, 3);
    XCTAssertGreaterThan(total, (int64_t)body.length);
    XCTAssertEqual(sent, total);
    XCTAssertLessThanOrEqual(restarts, 2);
}

/// Before: below requests without retries, so that it took much longer on a busy device
- (void)testPriority {
    __block atomic_uint priority = 0;
    [self run:^HJCoreRequest *{
        atomic_store(&priority, qos_class_self());
        return [self request];
    }];
    XCTAssertGreaterThanOrEqual(atomic_load(&priority), QOS_CLASS_USER_INITIATED);
}

#pragma mark - Memory

/// Nothing is kept after the end, whatever it was
- (void)testRelease {
    for (NSNumber *failures in @[@0, @1, @100]) {
        _failures = (NSInteger)_server.requests.count + failures.integerValue;
        NSObject *object = [NSObject new];
        __weak NSObject *weakObject = object;
        __weak __block HJCoreRequest *weakRequest = nil;
        @autoreleasepool {
            [self run:^HJCoreRequest *{
                [object self];
                HJCoreRequest *request = [self request];
                weakRequest = request;
                return request;
            }];
            object = nil;
        }
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakObject == nil && weakRequest == nil); }], @"%@", failures);
    }
}

#pragma mark - Many at once

/// Two requests with the same key would cancel each other
- (void)testKeysAreUnique {
    NSMutableSet *keys = [NSMutableSet set];
    for (int i = 0; i < 20000; i++) {
        @autoreleasepool {
            [keys addObject:[[HJRetryRequestSource alloc] initWithConfig:_config].sourceId];
        }
    }
    XCTAssertEqual(keys.count, 20000);
}

- (void)testConcurrentRequests {
    _failures = 10;
    _config.retryCount = 20;
    __block NSInteger succeeded = 0, ended = 0;
    HJRetryRequestConfig *config = _config;
    NSMutableArray *keys = [NSMutableArray array];
    HJTestConcurrently(60, ^(size_t i) {
        HJRetryRequestKey key = [HJRetryRequestManager requestWithConfig:config retryRequest:^HJCoreRequest *{
            return [self request];
        } requestProgress:^(NSProgress *progress) {
        } requestCompletion:^(HJRetryRequestStatus status, id info, NSError *error) {
            ended++;
            if (status == HJRetryRequestStatusSuccess) succeeded++;
        }];
        @synchronized (keys) {
            [keys addObject:key];
        }
        if (i % 3 == 0) [HJRetryRequestManager cancelRequest:key];
    });
    XCTAssertEqual([NSSet setWithArray:keys].count, 60);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(ended == 60); }]);
    [self waitFor:0.2];
    XCTAssertEqual(ended, 60);
    XCTAssertEqual(succeeded, 40);
}

/// Requests waiting for their retry don't keep others from running
- (void)testManyWaitingRequests {
    NSMutableArray *keys = [NSMutableArray array];
    _config.retryInterval = 30;
    __block atomic_int failed = 0;
    for (int i = 0; i < 150; i++) {
        [keys addObject:[self start:^HJCoreRequest *{
            atomic_fetch_add(&failed, 1);
            HJRetryTestRequest *request = [HJRetryTestRequest new];
            request.url = @"http://127.0.0.1:1/";
            return request;
        }]];
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(atomic_load(&failed) == 150); }], @"%d", atomic_load(&failed));
    __block BOOL done = NO;
    [HJRetryRequestManager requestWithConfig:_config retryRequest:^HJCoreRequest *{
        return [self request];
    } requestProgress:^(NSProgress *progress) {
    } requestCompletion:^(HJRetryRequestStatus status, id info, NSError *error) {
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    for (HJRetryRequestKey key in keys) [HJRetryRequestManager cancelRequest:key];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_completions == 150); }]);
}

#pragma mark - Config

- (void)testConfigCopyAndCoding {
    _config.retryEnable = NO;
    _config.allowBackground = NO;
    _config.retryCount = 7;
    _config.retryInterval = 9;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:_config requiringSecureCoding:YES error:nil];
    HJRetryRequestConfig *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:HJRetryRequestConfig.class fromData:data error:nil];
    for (HJRetryRequestConfig *config in @[[_config copy], decoded ?: NSNull.null]) {
        XCTAssertFalse(config.retryEnable);
        XCTAssertFalse(config.allowBackground);
        XCTAssertEqual(config.retryCount, 7);
        XCTAssertEqual(config.retryInterval, 9);
    }
}

/// [N-L17] Lowercase/mixed-case idempotent HTTP method on originalRequest must be uppercased before idempotency check.
- (void)testLowercaseIdempotentMethodIsRetried {
    _failures = 1;
    _config.retryCount = 1;
    [self run:^HJCoreRequest *{
        HJRetryTestRequest *request = [self request];
        request.overrideOriginalMethod = @"get";
        return request;
    }];
    XCTAssertEqual(_result, HJRetryRequestStatusSuccess);
    XCTAssertEqual(_server.requests.count, 2);
}

/// Before: released with the lock, and the app crashed when its dealloc used the source
- (void)testDeallocOfTheRequestThatIsReplaced {
    HJRetryRequestSource *source = [[HJRetryRequestSource alloc] initWithConfig:_config];
    __weak HJRetryRequestSource *weakSource = source;
    __block int deallocs = 0;
    source.retryRequestBlock = ^HJCoreRequest *{
        HJRetryIdleRequest *request = [HJRetryIdleRequest new];
        request.onDealloc = ^{
            deallocs++;
            if (deallocs == 1) [weakSource cancelTask];
        };
        return request;
    };
    @autoreleasepool { [source startTask]; }
    XCTAssertEqual(deallocs, 0);
    @autoreleasepool { [source startTask]; }
    XCTAssertGreaterThan(deallocs, 0);
}

@end
