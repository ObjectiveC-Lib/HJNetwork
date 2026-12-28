//
//  HJCoreRequestTests.m
//  HJNetwork
//

#import "HJTestRequest.h"
#import <HJNetwork/HJNetwork.h>
#import <HJNetwork/HJNetworkAgent.h>
#import <HJNetwork/HJDownloadSessionManager.h>
#import <errno.h>
#import <string.h>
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

@interface HJRestartingRequest : HJTestRequest
@property (nonatomic, copy) dispatch_block_t onFilter;
@end

@implementation HJRestartingRequest
- (void)requestCompleteFilter { if (self.onFilter) self.onFilter(); }
- (void)requestFailedFilter { if (self.onFilter) self.onFilter(); }
@end

@interface HJStopAfterCommitRequest : HJTestRequest
@end

@implementation HJStopAfterCommitRequest
- (void)requestCompletePreprocessor {
    [super requestCompletePreprocessor];
    [self stop];
}
@end

@interface HJStopBeforeCommitRequest : HJTestRequest
@end

@implementation HJStopBeforeCommitRequest
- (BOOL)statusCodeValidator {
    [self stop];
    return [super statusCodeValidator];
}
@end

/// Lists the folder of the target while the finished file waits for the checks
@interface HJLookBeforeCommitRequest : HJTestRequest
@property (atomic, copy) NSArray<NSString *> *files;
@end

@implementation HJLookBeforeCommitRequest
- (BOOL)statusCodeValidator {
    self.files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:self.resumableDownloadPath.stringByDeletingLastPathComponent error:nil];
    return [super statusCodeValidator];
}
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

- (void)testStopAfterReplacingDownloadReportsSuccess {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSData *old = [@"old file" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([old writeToFile:path atomically:YES]);
    HJStopAfterCommitRequest *request = [HJStopAfterCommitRequest requestWithUrl:[self.server.baseUrl stringByAppendingString:@"/ok"]];
    request.resumableDownloadPath = path;
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
        XCTAssertNil(r.error);
        XCTAssertEqualObjects([r.responseObject path], path);
        done = YES;
    } failure:^(HJCoreRequest *r) {
        XCTFail(@"%@", r.error);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    NSData *data = [NSData dataWithContentsOfFile:path];
    XCTAssertNotNil(data);
    XCTAssertEqualObjects([NSJSONSerialization JSONObjectWithData:data options:0 error:nil], (@{@"ok": @1}));
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

- (void)testRequestDownloadCannotReplaceAnotherDownloadsCache {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([files createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:nil]);
    NSString *cache = [folder stringByAppendingPathComponent:@"cache"];
    NSString *alias = [folder stringByAppendingPathComponent:@"alias"];
    NSData *incomplete = [@"incomplete" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([incomplete writeToFile:cache atomically:YES]);
    XCTAssertTrue([files linkItemAtPath:cache toPath:alias error:nil]);

    HJDownloadSessionManager *manager = [HJDownloadSessionManager manager:nil];
    NSURL *url = [NSURL URLWithString:[self.server.baseUrl stringByAppendingString:@"/ok"]];
    HJDownloadSessionTask *pending = [manager downloadTaskBreakPointsWithRequest:[NSURLRequest requestWithURL:url]
                                                                       targetPath:[folder stringByAppendingPathComponent:@"download"]
                                                                        cachePath:cache shouldResume:NO completionHandler:nil];
    for (NSString *path in @[cache, alias]) {
        HJTestRequest *request = [self request:@"/ok"];
        request.resumableDownloadPath = path;
        __block BOOL done = NO;
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
            XCTFail(@"Replaced another download's cache at %@", path);
            done = YES;
        } failure:^(HJCoreRequest *r) {
            XCTAssertEqualObjects(r.error.domain, NSPOSIXErrorDomain);
            XCTAssertEqual(r.error.code, EBUSY);
            done = YES;
        }];
        XCTAssertTrue([self waitUntil:^{ return done; }]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], incomplete);
    }

    [pending.task cancel];
    XCTAssertTrue([self waitUntil:^BOOL{ return manager.afDownloadTasks.count == 0; }]);
    HJTestRequest *request = [self request:@"/ok"];
    request.resumableDownloadPath = cache;
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
        XCTAssertEqualObjects(r.responseObject, [NSURL fileURLWithPath:cache]);
        done = YES;
    } failure:^(HJCoreRequest *r) {
        XCTFail(@"%@", r.error);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:alias], incomplete);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    XCTAssertTrue([files removeItemAtPath:folder error:nil]);
}

- (void)testFailedDownloadReadsOnlyAPrefixOfTheResponse {
    NSMutableData *body = [NSMutableData dataWithLength:128 * 1024];
    memset(body.mutableBytes, 'e', body.length);
    HJTestServer *server = [HJTestServer serverWithHandler:^HJTestServerResponse *(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:500 body:body];
        response.headers = @{@"Content-Type": @"text/plain; charset=utf-8"};
        return response;
    }];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/large-error"]];
    request.resumableDownloadPath = path;
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
        XCTFail(@"Unexpected success");
        done = YES;
    } failure:^(HJCoreRequest *r) {
        XCTAssertEqual(r.responseStatusCode, 500);
        XCTAssertEqualObjects(r.responseData, [body subdataWithRange:NSMakeRange(0, 64 * 1024)]);
        XCTAssertEqual(r.responseString.length, 64 * 1024);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:path]);
    [server stop];
}

- (void)testStopBeforeReplacingDownloadDiscardsTheResponseFile {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([files createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:nil]);
    NSString *path = [folder stringByAppendingPathComponent:@"target"];
    NSData *old = [@"original" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([old writeToFile:path atomically:YES]);
    HJStopBeforeCommitRequest *request = [HJStopBeforeCommitRequest requestWithUrl:[self.server.baseUrl stringByAppendingString:@"/ok"]];
    request.resumableDownloadPath = path;
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
        XCTFail(@"Unexpected success");
        done = YES;
    } failure:^(HJCoreRequest *r) {
        XCTAssertEqualObjects(r.error.domain, NSURLErrorDomain);
        XCTAssertEqual(r.error.code, NSURLErrorCancelled);
        XCTAssertNil(r.responseData);
        XCTAssertNil(r.responseString);
        XCTAssertNil(r.responseObject);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], old);
    XCTAssertEqualObjects([files contentsOfDirectoryAtPath:folder error:nil], (@[@"target"]));
    XCTAssertTrue([files removeItemAtPath:folder error:nil]);
}

/// Before: the finished file waited next to the target, and stayed there forever if the app was ended meanwhile
- (void)testDownloadIsNotNextToTheTargetBeforeItIsValid {
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:nil]);
    HJLookBeforeCommitRequest *request = [HJLookBeforeCommitRequest requestWithUrl:[self.server.baseUrl stringByAppendingString:@"/ok"]];
    request.resumableDownloadPath = [folder stringByAppendingPathComponent:@"target"];
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { done = YES; } failure:^(HJCoreRequest *r) {
        XCTFail(@"%@", r.error);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertEqualObjects(request.files, @[]);
    XCTAssertEqualObjects([NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil], @[@"target"]);
    XCTAssertTrue([NSFileManager.defaultManager removeItemAtPath:folder error:nil]);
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

#pragma mark - Starting again while a run ends

/// Before: the new block was called with the old answer, the old one and the new answer were lost
- (void)testStartingAgainFromTheMethodsBeforeTheCallbacks {
    for (NSString *path in @[@"/ok", @"/fail"]) {
        for (int i = 0; i < 2; i++) {
            HJRestartingRequest *request = [HJRestartingRequest requestWithUrl:[self.server.baseUrl stringByAppendingString:path]];
            HJTestObserver *observer = [HJTestObserver new];
            NSMutableArray *events = [NSMutableArray array];
            __weak HJRestartingRequest *weakRequest = request;
            __block BOOL isStartedAgain = NO;
            dispatch_block_t again = ^{
                if (isStartedAgain) return;
                isStartedAgain = YES;
                HJRequestCompletionBlock ended = ^(HJCoreRequest *r) {
                    [events addObject:[NSString stringWithFormat:@"new %ld", (long)r.responseStatusCode]];
                };
                weakRequest.method = HJRequestMethodPOST;
                [weakRequest startWithCompletionBlockWithSuccess:ended failure:ended];
            };
            if (i == 0) {
                request.onFilter = again;
            } else {
                observer.onEvent = ^(NSString *event) { if ([event isEqualToString:@"willStop"]) again(); };
                [request addAccessory:observer];
            }
            __block NSURLSessionTask *oldTask = nil;
            HJRequestCompletionBlock ended = ^(HJCoreRequest *r) {
                oldTask = r.requestTask;
                [events addObject:[NSString stringWithFormat:@"old %ld %d", (long)r.responseStatusCode, r.error != nil]];
                XCTAssertEqualObjects(r.originalRequest.HTTPMethod, @"GET");
            };
            [request startWithCompletionBlockWithSuccess:ended failure:ended];
            XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 1); }], @"%@ %d", path, i);
            [self waitFor:0.1];
            BOOL fails = [path isEqualToString:@"/fail"];
            NSArray *expected = fails ? @[@"old 500 1", @"new 500"] : @[@"old 200 0", @"new 200"];
            XCTAssertEqualObjects(events, expected, @"%d", i);
            XCTAssertNotEqual(request.requestTask, oldTask);
            XCTAssertNil(request.successCompletionBlock);
            XCTAssertNil(request.failureCompletionBlock);
        }
    }
}

/// Before: `stop` cancelled the new run
- (void)testStartingAgainWhileItIsStopped {
    HJTestRequest *request = [self request:@"/slow"];
    HJTestObserver *observer = [HJTestObserver new];
    [request addAccessory:observer];
    NSMutableArray *events = [NSMutableArray array];
    __weak HJTestRequest *weakRequest = request;
    observer.onEvent = ^(NSString *event) {
        if (![event isEqualToString:@"willStop"] || events.count > 0) return;
        [events addObject:@"again"];
        [weakRequest startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { [events addObject:@"new"]; }
                                                 failure:^(HJCoreRequest *r) { [events addObject:@"cancelled"]; }];
    };
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { [events addObject:@"old"]; }
                                         failure:^(HJCoreRequest *r) { [events addObject:@"old"]; }];
    NSURLSessionTask *task = request.requestTask;
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(events.count > 1); }]);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(task.state == NSURLSessionTaskStateCompleted); }]);
    XCTAssertEqual(task.error.code, NSURLErrorCancelled);
    [self waitFor:0.1];
    NSArray *expected = @[@"again", @"new"];
    XCTAssertEqualObjects(events, expected);
}

/// Before: `stop` also cleared what was set for the next run after it was called
- (void)testStopKeepsWhatWasSetMeanwhile {
    for (NSNumber *sets in @[@NO, @YES]) {
        HJTestRequest *request = [self request:@"/slow"];
        HJSilentDelegate *first = [HJSilentDelegate new], *next = [HJSilentDelegate new];
        HJTestObserver *observer = [HJTestObserver new];
        [request addAccessory:observer];
        __weak HJTestRequest *weakRequest = request;
        observer.onEvent = ^(NSString *event) {
            if (![event isEqualToString:@"willStop"] || !sets.boolValue) return;
            weakRequest.delegate = next;
            weakRequest.loadMore = YES;
        };
        request.delegate = first;
        __block BOOL isDone = NO;
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { isDone = YES; }
                                             failure:^(HJCoreRequest *r) { isDone = YES; }
                                            loadMore:YES];
        [request stop];
        XCTAssertEqual(request.delegate, sets.boolValue ? next : nil);
        XCTAssertEqual(request.isLoadMore, sets.boolValue);
        XCTAssertTrue([self waitUntil:^{ return isDone; }]);
    }
}

/// Before: the delegate that was set for the next run was told that the stopped one failed, and setting loadMore kept the
/// delegate of the stopped run
- (void)testStoppedRunTellsNoDelegate {
    for (NSString *setting in @[@"delegate", @"loadMore"]) {
        HJTestRequest *request = [self request:@"/slow"];
        HJTestObserver *observer = [HJTestObserver new], *old = [HJTestObserver new], *next = [HJTestObserver new];
        NSMutableArray *events = [NSMutableArray array];
        old.onEvent = ^(NSString *event) { [events addObject:[@"old " stringByAppendingString:event]]; };
        next.onEvent = ^(NSString *event) { [events addObject:[@"next " stringByAppendingString:event]]; };
        [request addAccessory:observer];
        __weak HJTestRequest *weakRequest = request;
        observer.onEvent = ^(NSString *event) {
            if (![event isEqualToString:@"willStop"]) return;
            if ([setting isEqualToString:@"delegate"]) weakRequest.delegate = next; else weakRequest.loadMore = YES;
        };
        request.delegate = old;
        __block BOOL isDone = NO;
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { isDone = YES; }
                                             failure:^(HJCoreRequest *r) { isDone = YES; }];
        [request stop];
        XCTAssertTrue([self waitUntil:^{ return isDone; }]);
        [self waitFor:0.1];
        XCTAssertEqualObjects(events, @[], @"%@", setting);
        XCTAssertEqual(request.delegate, [setting isEqualToString:@"delegate"] ? next : nil);
    }
}

/// Before: the failure block got the error of the answer, which was there before `stop`
- (void)testStoppedAfterItFailed {
    HJTestRequest *request = [self request:@"/fail"];
    __block NSError *error = nil;
    __block BOOL isDone = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { isDone = YES; }
                                         failure:^(HJCoreRequest *r) { error = r.error; isDone = YES; }];
    NSURLSessionTask *task = request.requestTask;
    // The main queue is busy meanwhile: the failure waits for it
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:5];
    while (task.state != NSURLSessionTaskStateCompleted && end.timeIntervalSinceNow > 0) usleep(10000);
    usleep(300000);
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return isDone; }]);
    XCTAssertEqualObjects(error.domain, NSURLErrorDomain);
    XCTAssertEqual(error.code, NSURLErrorCancelled);
    XCTAssertNotNil(error.userInfo[NSUnderlyingErrorKey], @"the error of the answer");
    XCTAssertEqual(request.error.code, NSURLErrorCancelled);
}

/// Before: the text was nil when the limit cut a character
- (void)testFailedDownloadCutInACharacter {
    // 3 bytes each: the limit falls inside one
    NSMutableData *body = [NSMutableData data];
    while (body.length < 64 * 1024 + 10) [body appendData:[@"中" dataUsingEncoding:NSUTF8StringEncoding]];
    HJTestServer *server = [HJTestServer serverWithHandler:^HJTestServerResponse *(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:500 body:body];
        response.headers = @{@"Content-Type": @"text/plain; charset=utf-8"};
        return response;
    }];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/large-error"]];
    request.resumableDownloadPath = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
        XCTFail(@"Unexpected success");
        done = YES;
    } failure:^(HJCoreRequest *r) {
        XCTAssertEqual(r.responseData.length, 64 * 1024);
        XCTAssertEqual(r.responseString.length, 64 * 1024 / 3);
        XCTAssertTrue([r.responseString hasPrefix:@"中中"]);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    [server stop];
}

- (void)testErrorBodyAtTheLimitDoesNotHideInvalidTrailingBytes {
    NSMutableData *body = [NSMutableData dataWithLength:64 * 1024];
    memset(body.mutableBytes, 'a', body.length);
    ((uint8_t *)body.mutableBytes)[body.length - 1] = 0xff;
    HJTestServer *server = [HJTestServer serverWithHandler:^HJTestServerResponse *(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:500 body:body];
        response.headers = @{@"Content-Type": @"text/plain; charset=utf-8"};
        return response;
    }];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/error-at-limit"]];
    request.resumableDownloadPath = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) {
        XCTFail(@"Unexpected success");
        done = YES;
    } failure:^(HJCoreRequest *r) {
        XCTAssertEqual(r.responseStatusCode, 500);
        XCTAssertEqualObjects(r.responseData, body);
        XCTAssertNil(r.responseString);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    [server stop];
}

/// [N-L12] clearCompletionBlock must also clear resumableDownloadProgressBlock.
- (void)testClearCompletionBlockClearsResumableDownloadProgressBlock {
    HJTestRequest *request = [self request:@"/ok"];
    request.successCompletionBlock = ^(HJCoreRequest *r) {};
    request.failureCompletionBlock = ^(HJCoreRequest *r) {};
    request.uploadProgressBlock = ^(NSProgress *p) {};
    request.resumableDownloadProgressBlock = ^(NSProgress *p) {};
    [request clearCompletionBlock];
    XCTAssertNil(request.successCompletionBlock);
    XCTAssertNil(request.failureCompletionBlock);
    XCTAssertNil(request.uploadProgressBlock);
    XCTAssertNil(request.resumableDownloadProgressBlock);
}

/// [N-L2] Umbrella target must export HJNetworkVersionNumber and HJNetworkVersionString under SPM.
- (void)testUmbrellaVersionSymbolsLinked {
    XCTAssertEqual(HJNetworkVersionNumber, 3.0);
    XCTAssertTrue(strstr((const char *)HJNetworkVersionString, "HJNetwork-3.0.0") != NULL);
}

@end
