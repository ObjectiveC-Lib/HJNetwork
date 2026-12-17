//
//  HJCoreRequestTests.m
//  HJNetwork
//

#import "HJTestRequest.h"
#import <HJNetwork/HJNetworkAgent.h>
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif

/// Implements none of the optional methods
@interface HJSilentDelegate : NSObject <HJRequestDelegate>
@end
@implementation HJSilentDelegate
@end

@interface HJFirstAgent : HJNetworkAgent
@end
@implementation HJFirstAgent
@end

@interface HJSecondAgent : HJNetworkAgent
@end
@implementation HJSecondAgent
@end

@interface HJCoreRequestTests : HJRequestTestCase
@end

@implementation HJCoreRequestTests

#pragma mark - Callbacks

- (void)testCallbacksInOrder {
    for (NSString *path in @[@"/ok", @"/fail", @"/text"]) {
        NSString *result = [path isEqualToString:@"/ok"] ? @"finished" : @"failed";
        HJTestObserver *observer = [HJTestObserver new];
        HJTestRequest *request = [self request:path];
        request.delegate = observer;
        [request addAccessory:observer];
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *finished) {
            XCTAssertTrue(NSThread.isMainThread);
            XCTAssertEqualObjects(finished.responseJSONObject, @{ @"ok": @1 });
            XCTAssertNil(finished.error);
            [observer.events addObject:@"success block"];
        } failure:^(HJCoreRequest *failed) {
            XCTAssertNotNil(failed.error);
            [observer.events addObject:@"failure block"];
        }];
        XCTAssertTrue([self waitUntil:^{ return [observer.events containsObject:@"didStop"]; }]);
        [self waitFor:0.05];
        NSString *block = [result isEqualToString:@"finished"] ? @"success block" : @"failure block";
        NSArray *expected = @[@"willStart", @"willStop", result, block, @"didStop"];
        XCTAssertEqualObjects(observer.events, expected);
    }
}

/// Before: crashed, the methods of the delegate are optional
- (void)testDelegateWithoutTheOptionalMethods {
    HJSilentDelegate *delegate = [HJSilentDelegate new];
    for (NSString *path in @[@"/ok", @"/fail"]) {
        HJTestRequest *request = [self request:path];
        request.delegate = delegate;
        __block BOOL done = NO;
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { done = YES; } failure:^(HJCoreRequest *r) { done = YES; }];
        XCTAssertTrue([self waitUntil:^{ return done; }]);
    }
}

- (void)testStopReportsACancelledRequest {
    HJTestRequest *request = [self request:@"/slow"];
    __block NSError *error = nil;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(@"stopped"); } failure:^(HJCoreRequest *r) { error = r.error; }];
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(error != nil); }]);
    XCTAssertEqual(error.code, NSURLErrorCancelled);
}

#pragma mark - Starting again

/// Before: the new blocks were cleared right after the callback, the second answer never arrived
- (void)testStartingAgainInTheCallback {
    HJTestRequest *request = [self request:@"/fail"];
    __block int failures = 0;
    __block BOOL finished = NO;
    [request startWithCompletionBlockWithSuccess:nil failure:^(HJCoreRequest *failed) {
        failures++;
        ((HJTestRequest *)failed).url = [self.server.baseUrl stringByAppendingString:@"/ok"];
        [failed startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
            XCTAssertNil(r.error, @"the error of the first run is gone");
            finished = YES;
        } failure:^(HJCoreRequest *r) { XCTFail(@"%@", r.error); }];
    }];
    XCTAssertTrue([self waitUntil:^{ return finished; }]);
    XCTAssertEqual(failures, 1);
}

/// Before: the cancellation of the first run was reported to the second one
- (void)testStartingAgainRightAfterStop {
    HJTestRequest *request = [self request:@"/slow"];
    [request startWithCompletionBlockWithSuccess:nil failure:nil];
    [request stop];
    __block int finished = 0;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { finished++; } failure:^(HJCoreRequest *r) { XCTFail(@"%@", r.error); }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(finished > 0); }]);
    [self waitFor:0.1];
    XCTAssertEqual(finished, 1);
}

/// Before: crashed, the list of accessories changed while it was enumerated
- (void)testStartingAgainFromAnAccessory {
    HJTestRequest *request = [self request:@"/ok"];
    NSMutableArray *events = [NSMutableArray array];
    [request startWithWillStart:nil willStop:nil success:nil failure:nil didStop:^(HJCoreRequest *first) {
        [events addObject:@"first"];
        [first startWithWillStart:nil willStop:nil success:^(HJCoreRequest *r) {
            [events addObject:@"success"];
        } failure:nil didStop:^(HJCoreRequest *second) {
            [events addObject:@"second"];
        }];
    }];
    XCTAssertTrue([self waitUntil:^{ return [events containsObject:@"second"]; }]);
    NSArray *expected = @[@"first", @"success", @"second"];
    XCTAssertEqualObjects(events, expected);
}

#pragma mark - Requests that cannot be built

/// Before: the blocks were never cleared, or the app crashed
- (void)testArgumentThatCannotBeSerialized {
    __weak HJTestRequest *weakRequest = nil;
    __block NSError *error = nil;
    @autoreleasepool {
        HJTestRequest *request = [self request:@"/ok"];
        weakRequest = request;
        request.method = HJRequestMethodPOST;
        request.bodyType = HJRequestSerializerTypeJSON;
        request.argument = @{ @"date": [NSDate date] };
        [request startWithCompletionBlockWithSuccess:nil failure:^(HJCoreRequest *failed) {
            // captures the request on purpose
            error = request.error;
        }];
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(error != nil); }]);
    XCTAssertEqualObjects(error.domain, AFURLRequestSerializationErrorDomain);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakRequest == nil); }], @"the request is released");
    XCTAssertEqual(self.server.requests.count, 0);
}

- (void)testWithoutAURL {
    for (NSString *url in @[@"", @"http://[bad"]) {
        HJTestRequest *request = [HJTestRequest requestWithUrl:url];
        __block NSError *error = nil;
        XCTAssertNoThrow([request startWithCompletionBlockWithSuccess:nil failure:^(HJCoreRequest *failed) { error = failed.error; }]);
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(error != nil); }], @"%@", url);
        XCTAssertEqualObjects(error.domain, NSURLErrorDomain);
    }
}

#pragma mark - Cached answers

- (void)testCachedAnswerHasTheSameCallbacks {
    NSString *path = [@"/cached/" stringByAppendingString:NSUUID.UUID.UUIDString];
    for (int round = 0; round < 2; round++) {
        HJTestObserver *observer = [HJTestObserver new];
        HJTestRequest *request = [self request:path];
        request.cacheTime = 60;
        request.delegate = observer;
        [request addAccessory:observer];
        [request start];
        XCTAssertTrue([self waitUntil:^{ return [observer.events containsObject:@"didStop"]; }]);
        NSArray *expected = @[@"willStart", @"willStop", @"finished", @"didStop"];
        XCTAssertEqualObjects(observer.events, expected);
        XCTAssertEqual(request.isDataFromCache, round == 1);
    }
}

/// Show the cached answer, then load a new one
- (void)testRefreshingInTheCallbackOfACachedAnswer {
    NSString *path = [@"/cached/" stringByAppendingString:NSUUID.UUID.UUIDString];
    __block BOOL saved = NO, refreshed = NO;
    HJTestRequest *first = [self request:path];
    first.cacheTime = 60;
    [first startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { saved = YES; } failure:nil];
    XCTAssertTrue([self waitUntil:^{ return saved; }]);
    
    HJTestRequest *request = [self request:path];
    request.cacheTime = 60;
    [request startWithCompletionBlockWithSuccess:^(HJTestRequest *cached) {
        XCTAssertTrue(cached.isDataFromCache);
        [cached setCompletionBlockWithSuccess:^(HJTestRequest *fresh) {
            XCTAssertFalse(fresh.isDataFromCache);
            refreshed = YES;
        } failure:nil];
        [cached startWithoutCache];
    } failure:nil];
    XCTAssertTrue([self waitUntil:^{ return refreshed; }]);
}

#pragma mark - Lifetime

- (void)testRequestIsReleasedAfterTheCallback {
    for (NSString *path in @[@"/ok", @"/fail", @"/text"]) {
        __weak HJTestRequest *weakRequest = nil;
        __block BOOL done = NO;
        @autoreleasepool {
            HJTestRequest *request = [self request:path];
            weakRequest = request;
            void (^block)(HJCoreRequest *) = ^(HJCoreRequest *r) {
                done = request != nil;  // captures the request on purpose
            };
            [request startWithCompletionBlockWithSuccess:block failure:block];
        }
        XCTAssertTrue([self waitUntil:^{ return done; }]);
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakRequest == nil); }], @"%@", path);
    }
}

/// Before: the session kept its manager alive forever
- (void)testAgentIsReleased {
    __weak HJNetworkAgent *weakAgent = nil;
    __weak AFHTTPSessionManager *weakManager = nil;
    @autoreleasepool {
        HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:nil];
        weakAgent = agent;
        weakManager = [agent valueForKey:@"manager"];
        __block BOOL done = NO;
        HJTestRequest *request = [self request:@"/ok"];
        [request setCompletionBlockWithSuccess:^(HJCoreRequest *r) { done = YES; } failure:nil];
        [agent addRequest:request];
        XCTAssertTrue([self waitUntil:^{ return done; }]);
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakAgent == nil); }]);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakManager == nil); }]);
}

/// Before: one instance for all classes, of whichever was asked first
- (void)testEachAgentClassHasItsOwnSharedAgent {
    XCTAssertTrue([[HJFirstAgent sharedAgent] isMemberOfClass:HJFirstAgent.class]);
    XCTAssertTrue([[HJSecondAgent sharedAgent] isMemberOfClass:HJSecondAgent.class]);
    XCTAssertTrue([[HJNetworkAgent sharedAgent] isMemberOfClass:HJNetworkAgent.class]);
    XCTAssertEqual([HJFirstAgent sharedAgent], [HJFirstAgent sharedAgent]);
    XCTAssertEqual([HJFirstAgent sharedAgent].config, [HJNetworkAgent sharedAgent].config, @"what the app has set up applies to all");
}

/// Requests choose their agent; the others do not notice
- (void)testOwnAgent {
    HJTestServer *other = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) { return [HJTestServerResponse JSON:@{ @"other": @1 }]; }];
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.baseUrl = other.baseUrl;
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:config];
    
    HJTestRequest *request = [HJTestRequest requestWithUrl:@"/ok"];
    XCTAssertEqual(request.networkAgent, [HJNetworkAgent sharedAgent]);
    request.networkAgent = agent;
    XCTAssertEqual(request.networkAgent, agent);
    __block int successes = 0;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { successes++; } failure:^(HJCoreRequest *r) { XCTFail(@"%@", r.error); }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes == 1); }]);
    XCTAssertEqualObjects(request.responseJSONObject, @{ @"other": @1 });
    
    // `stop` goes to the agent that runs it; cancelling the shared one does not matter
    __block int failures = 0;
    HJTestServer *slow = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{}];
        response.delay = 0.5;
        return response;
    }];
    config.baseUrl = slow.baseUrl;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(); } failure:^(HJCoreRequest *r) { failures++; }];
    request.networkAgent = nil;
    XCTAssertEqual(request.networkAgent, [HJNetworkAgent sharedAgent]);
    [[HJNetworkAgent sharedAgent] cancelAllRequests];
    [self waitFor:0.05];
    XCTAssertEqual(failures, 0);
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(failures == 1); }]);
    XCTAssertEqual(request.error.code, NSURLErrorCancelled);
    [slow stop];
    [other stop];
}

/// Before: the new session had neither the security policy nor the serializer of the agent
- (void)testResettingTheSession {
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:nil];
    NSMutableArray *results = [NSMutableArray array];
    for (int round = 0; round < 2; round++) {
        HJTestRequest *request = [self request:round == 0 ? @"/slow" : @"/ok"];
        [request setCompletionBlockWithSuccess:^(HJCoreRequest *r) { [results addObject:r.responseJSONObject]; } failure:^(HJCoreRequest *r) { XCTFail(@"%@", r.error); }];
        [agent addRequest:request];
        if (round == 0) [agent resetURLSessionManager];
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(results.count == 2); }], @"both the old and the new session answer");
    XCTAssertEqual([[agent valueForKey:@"manager"] securityPolicy], agent.config.securityPolicy);
}

/// Before: a request that got the old session while it was replaced made a task in an invalid session, and crashed
- (void)testResettingTheSessionWhileRequestsStart {
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:nil];
    const int count = 400;
    __block int successes = 0, failures = 0;
    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    for (int thread = 0; thread < 4; thread++) {
        dispatch_async(queue, ^{
            for (int i = 0; i < count / 4; i++) @autoreleasepool {
                HJTestRequest *request = [self request:@"/ok"];
                [request setCompletionBlockWithSuccess:^(HJCoreRequest *r) { successes++; } failure:^(HJCoreRequest *r) { failures++; }];
                [agent addRequest:request];
            }
        });
    }
    for (int thread = 0; thread < 2; thread++) {
        dispatch_async(queue, ^{
            for (int i = 0; i < 100; i++) @autoreleasepool { [agent resetURLSessionManager]; }
        });
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(successes + failures == count); }], @"%d + %d", successes, failures);
    XCTAssertEqual(failures, 0);
}

- (void)testCancelAllRequests {
    NSMutableArray *errors = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        [[self request:@"/slow"] startWithCompletionBlockWithSuccess:nil failure:^(HJCoreRequest *r) { [errors addObject:@(r.error.code)]; }];
    }
    [[HJNetworkAgent sharedAgent] cancelAllRequests];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(errors.count == 3); }]);
    XCTAssertEqualObjects([NSSet setWithArray:errors], [NSSet setWithObject:@(NSURLErrorCancelled)]);
}

- (void)testFailedReplacementKeepsExistingDownload {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSData *old = [@"old file" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([old writeToFile:path atomically:YES]);
    HJTestRequest *request = [self request:@"/fail"];
    request.resumableDownloadPath = path;
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(@"unexpected success"); }
                                        failure:^(HJCoreRequest *r) { done = YES; }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], old);
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

- (void)testDownloadReportsStagingFailure {
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    HJTestRequest *request = [self request:@"/ok"];
    request.resumableDownloadPath = [folder stringByAppendingPathComponent:@"missing-parent"];
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(@"unexpected success"); }
                                        failure:^(HJCoreRequest *r) {
        XCTAssertNotNil(r.error);
        XCTAssertNil(r.responseObject);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
}

- (void)testDownloadReleasesItsProgressBlock {
    __weak HJTestRequest *weakRequest = nil;
    __block BOOL done = NO, progressed = NO;
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    @autoreleasepool {
        HJTestRequest *request = [self request:@"/ok"];
        weakRequest = request;
        request.resumableDownloadPath = path;
        request.resumableDownloadProgressBlock = ^(NSProgress *progress) {
            progressed = request != nil;  // captures the request on purpose
        };
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { done = YES; } failure:^(HJCoreRequest *r) { XCTFail(@"%@", r.error); }];
    }
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakRequest == nil); }]);
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:path]);
    XCTAssertTrue([NSFileManager.defaultManager removeItemAtPath:path error:nil]);
}

@end
