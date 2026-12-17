//
//  HJHTTPSessionManagerTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJHTTPDefault.h>
#import <HJNetwork/HJProtocol.h>
#import "HJTestServer.h"
#import "HJTestConcurrency.h"

@interface HJTestSessionManager : HJHTTPSessionManager
@property (nonatomic, assign) NSInteger setups;
@end

@implementation HJTestSessionManager
- (void)setupDefaultConfig {
    [super setupDefaultConfig];
    self.setups++;
    self.requestSerializer.timeoutInterval = 7;
}
@end

@interface HJTestDefaultProtocol : HJURLProtocol
@end
@implementation HJTestDefaultProtocol
@end

@interface HJHTTPSessionManagerTests : XCTestCase
@end

@implementation HJHTTPSessionManagerTests {
    HJTestServer *_server;
    HJNetworkConfig *_config;
    HJHTTPSessionManager *_manager;
}

- (void)setUp {
    self.continueAfterFailure = NO;
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{ @"path": request.path }];
    }];
    _config = [HJNetworkConfig config];
    _config.baseUrl = _server.baseUrl;
    _manager = [HJHTTPSessionManager manager:_config];
}

- (void)tearDown {
    [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// Runs `start` with a success and a failure block; returns the answer or the error
- (id)wait:(void (^)(void (^success)(NSURLSessionDataTask *, id), void (^failure)(NSURLSessionDataTask *, NSError *)))start {
    XCTestExpectation *done = [self expectationWithDescription:@"done"];
    __block id result = nil;
    start(^(NSURLSessionDataTask *task, id answer) {
        result = answer;
        [done fulfill];
    }, ^(NSURLSessionDataTask *task, NSError *error) {
        result = error;
        [done fulfill];
    });
    [self waitForExpectations:@[done] timeout:30];
    return result;
}

- (id)get:(NSString *)url with:(AFHTTPSessionManager *)manager headers:(NSDictionary *)headers {
    return [self wait:^(id success, id failure) {
        [manager GET:url parameters:nil headers:headers progress:nil success:success failure:failure];
    }];
}

/// Maps a.test to the server; everything else stays as it is and has no node
- (void)mapHost:(NSMutableArray *)asked {
    NSString *base = _server.baseUrl;
    _config.useDNS = YES;
    _config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        @synchronized (asked) {
            [asked addObject:url];
        }
        if (![url hasPrefix:@"http://a.test"]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:@"http://a.test" withString:base];
        node.host = @"a.test";
        return node;
    };
}

- (NSString *)bodyOf:(HJTestServerRequest *)request {
    return [[NSString alloc] initWithData:request.body encoding:NSUTF8StringEncoding];
}

#pragma mark - Requests

- (void)testAllMethods {
    XCTAssertEqualObjects([self get:@"/get" with:_manager headers:nil], @{ @"path": @"/get" });
    [self wait:^(id success, id failure) { [self->_manager POST:@"/post" parameters:@{ @"a": @"1" } headers:nil progress:nil success:success failure:failure]; }];
    XCTAssertEqualObjects([self bodyOf:_server.requests.lastObject], @"a=1");
    [self wait:^(id success, id failure) { [self->_manager PUT:@"/put" parameters:nil headers:nil success:success failure:failure]; }];
    [self wait:^(id success, id failure) { [self->_manager PATCH:@"/patch" parameters:nil headers:nil success:success failure:failure]; }];
    [self wait:^(id success, id failure) { [self->_manager DELETE:@"/delete" parameters:nil headers:nil success:success failure:failure]; }];
    XCTAssertEqualObjects([_server.requests valueForKey:@"method"], (@[@"GET", @"POST", @"PUT", @"PATCH", @"DELETE"]));
}

- (void)testMultipartForm {
    // Big enough for several pieces, for small ones see testProgressOfSmallBodies
    NSMutableData *file = [[@"content of the file" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [file appendData:[[@"" stringByPaddingToLength:1 << 20 withString:@"x" startingAtIndex:0] dataUsingEncoding:NSUTF8StringEncoding]];
    for (NSNumber *dns in @[@NO, @YES]) {
        if (dns.boolValue) [self mapHost:[NSMutableArray array]];
        NSString *url = dns.boolValue ? @"http://a.test/form" : @"/form";
        __block int64_t sent = 0;
        id answer = [self wait:^(id success, id failure) {
            [self->_manager POST:url parameters:@{ @"name": @"value" } headers:@{ @"X-Own": @"1" } constructingBodyWithBlock:^(id<AFMultipartFormData> form) {
                [form appendPartWithFileData:file name:@"file" fileName:@"a.txt" mimeType:@"text/plain"];
            } progress:^(NSProgress *progress) {
                @synchronized (self) { sent = progress.completedUnitCount; }
            } success:success failure:failure];
        }];
        XCTAssertEqualObjects(answer, @{ @"path": @"/form" });
        HJTestServerRequest *request = _server.requests.lastObject;
        XCTAssertTrue([request.headers[@"content-type"] hasPrefix:@"multipart/form-data"], @"%@", request.headers);
        XCTAssertTrue([[self bodyOf:request] containsString:@"content of the file"]);
        XCTAssertTrue([[self bodyOf:request] containsString:@"value"]);
        XCTAssertEqualObjects(request.headers[@"x-own"], @"1");
        if (dns.boolValue) XCTAssertEqualObjects(request.headers[@"host"], @"a.test");
        // the progress comes on another thread, it may be later than the answer
        NSPredicate *hasProgress = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
            @synchronized (self) { return sent > 0; }
        }];
        [self waitForExpectations:@[[self expectationForPredicate:hasProgress evaluatedWithObject:self handler:nil]] timeout:30];
    }
}

#pragma mark - DNS

- (void)testHostHeaderBelongsToOneRequest {
    [self mapHost:[NSMutableArray array]];
    XCTAssertEqualObjects([self get:@"http://a.test/x" with:_manager headers:nil], @{ @"path": @"/x" });
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"a.test");
    
    [self get:[_server.baseUrl stringByAppendingString:@"/y"] with:_manager headers:nil];
    XCTAssertTrue([_server.requests.lastObject.headers[@"host"] hasPrefix:@"127.0.0.1"], @"%@", _server.requests.lastObject.headers[@"host"]);
    XCTAssertNil([_manager.requestSerializer valueForHTTPHeaderField:@"host"]);
    
    // headers of the caller are kept, and win
    [self get:@"http://a.test/x" with:_manager headers:@{ @"X-Own": @"1", @"Host": @"own.test" }];
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"x-own"], @"1");
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"own.test");
}

- (void)testDNSWithBaseUrl {
    NSMutableArray *asked = [NSMutableArray array];
    [self mapHost:asked];
    _config.baseUrl = @"http://a.test/v1";
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:_config];
    XCTAssertEqualObjects([self get:@"users?id=1" with:manager headers:nil], @{ @"path": @"/v1/users" });
    XCTAssertEqualObjects(asked, @[@"http://a.test/v1/users?id=1"]);
    XCTAssertEqualObjects(_server.requests.lastObject.query, @"id=1");
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"a.test");
    
    _config.useDNS = NO;
    [self get:_server.baseUrl with:manager headers:nil];
    XCTAssertEqual(asked.count, 1);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// An unusable address must not stop the request
- (void)testBadNode {
    _config.useDNS = YES;
    for (NSString *url in @[@"", @"http://["]) {
        _config.dnsNodeBlock = ^HJDNSNode *(NSString *original) {
            HJDNSNode *node = [HJDNSNode new];
            node.url = url;
            return node;
        };
        XCTAssertEqualObjects([self get:@"/z" with:_manager headers:nil], @{ @"path": @"/z" });
    }
    _config.dnsNodeBlock = nil;
    XCTAssertEqualObjects([self get:@"/z" with:_manager headers:nil], @{ @"path": @"/z" });
}

- (void)testConcurrentHosts {
    [self mapHost:[NSMutableArray array]];
    NSString *direct = _server.baseUrl;
    HJHTTPSessionManager *manager = _manager;
    dispatch_group_t group = dispatch_group_create();
    HJTestConcurrently(60, ^(size_t i) {
        dispatch_group_enter(group);
        [manager GET:[i % 2 ? @"http://a.test" : direct stringByAppendingFormat:@"/%zu", i % 2] parameters:nil headers:nil progress:nil
             success:^(NSURLSessionDataTask *task, id answer) { dispatch_group_leave(group); }
             failure:^(NSURLSessionDataTask *task, NSError *error) {
            XCTFail(@"%@", error);
            dispatch_group_leave(group);
        }];
    });
    XCTestExpectation *done = [self expectationWithDescription:@"all"];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{ [done fulfill]; });
    [self waitForExpectations:@[done] timeout:30];
    XCTAssertEqual(_server.requests.count, 60);
    for (HJTestServerRequest *request in _server.requests) {
        XCTAssertEqual([request.headers[@"host"] isEqualToString:@"a.test"], [request.path isEqualToString:@"/1"], @"%@", request.headers);
    }
}

#pragma mark - Certificates

- (void)testConfigRulesApply {
    HJTestServer *safe = [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{ @"safe": @1 }];
    }];
    _config.baseUrl = safe.baseUrl;
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:_config];
    XCTAssertTrue([[self get:@"/" with:manager headers:nil] isKindOfClass:NSError.class]);
    _config.trustedCertificateFingerprints = @[HJTestServer.certificateFingerprint];
    XCTAssertEqualObjects([self get:@"/" with:manager headers:nil], @{ @"safe": @1 });
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// Before: an exception for an invalid value, and no end before the timeout when the block was dropped
- (void)testHandlerAnswers {
    HJTestServer *safe = [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{ @"safe": @1 }];
    }];
    typedef void (^HJTestAnswer)(NSURLSessionAuthChallengeDisposition, NSURLCredential *);
    id (^run)(id (^)(NSURLAuthenticationChallenge *, HJTestAnswer)) = ^id(id (^answer)(NSURLAuthenticationChallenge *, HJTestAnswer)) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.baseUrl = safe.baseUrl;
        config.sessionConfiguration.timeoutIntervalForRequest = 8;
        config.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) {
            return answer(challenge, completion);
        };
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:config];
        manager.requestSerializer.timeoutInterval = 8;
        NSDate *start = [NSDate date];
        id result = [self get:@"/" with:manager headers:nil];
        XCTAssertLessThan(-start.timeIntervalSinceNow, 4, @"%@", result);
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
        return result;
    };
    NSDictionary *safeAnswer = @{ @"safe": @1 };
    // accepted: returned, called, called later, or both
    NSURLCredential *(^credential)(NSURLAuthenticationChallenge *) = ^(NSURLAuthenticationChallenge *challenge) {
        return [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust];
    };
    XCTAssertEqualObjects(run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) { return credential(challenge); }), safeAnswer);
    XCTAssertEqualObjects(run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_global_queue(0, 0), ^{ completion(NSURLSessionAuthChallengeUseCredential, credential(challenge)); });
        return nil;
    }), safeAnswer);
    XCTAssertEqualObjects(run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) {
        completion(NSURLSessionAuthChallengeUseCredential, credential(challenge));
        return credential(challenge);
    }), safeAnswer);
    // refused
    NSError *own = [NSError errorWithDomain:@"own" code:7 userInfo:nil];
    XCTAssertEqualObjects(run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) { return own; }), own);
    for (id value in @[NSNull.null, @"yes", @42, @(NSURLSessionAuthChallengeUseCredential), @(NSURLSessionAuthChallengeCancelAuthenticationChallenge)]) {
        id result = run(^id(NSURLAuthenticationChallenge *challenge, HJTestAnswer completion) { return value == NSNull.null ? nil : value; });
        XCTAssertTrue([result isKindOfClass:NSError.class], @"%@", value);
    }
}

/// AFHTTPSessionManager throws if the base URL is not https, also when only absolute https URLs are used
- (void)testPinningWithoutASecureBaseUrl {
    AFSecurityPolicy *policy = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModePublicKey withPinnedCertificates:[NSSet set]];
    _config.securityPolicy = policy;
    for (NSString *base in @[_server.baseUrl, @""]) {
        _config.baseUrl = base;
        HJHTTPSessionManager *manager = nil;
        XCTAssertNoThrow(manager = [HJHTTPSessionManager manager:self->_config]);
        XCTAssertEqual(manager.securityPolicy, policy, @"a handler can ask for the check with this policy");
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

#pragma mark - Creation

- (void)testWithoutConfig {
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:nil];
    XCTAssertNotNil(manager.securityPolicy, @"without a policy every certificate is refused");
    XCTAssertNil(manager.baseURL);
    XCTAssertEqualObjects([self get:[_server.baseUrl stringByAppendingString:@"/n"] with:manager headers:nil], @{ @"path": @"/n" });
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
}

- (void)testSubclassSetup {
    HJTestSessionManager *one = [HJTestSessionManager manager:_config];
    HJTestSessionManager *two = [HJTestSessionManager manager:nil];
    for (HJTestSessionManager *manager in @[one, two]) {
        XCTAssertEqualObjects(manager.class, HJTestSessionManager.class);
        XCTAssertEqual(manager.setups, 1);
        XCTAssertEqual(manager.requestSerializer.timeoutInterval, 7);
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

- (void)testInstancesAreIndependent {
    HJHTTPSessionManager *other = [HJHTTPSessionManager manager:[HJNetworkConfig config]];
    XCTAssertNotEqual(other, _manager);
    [other.requestSerializer setValue:@"1" forHTTPHeaderField:@"X-Other"];
    [self get:@"/" with:_manager headers:nil];
    XCTAssertNil(_server.requests.lastObject.headers[@"x-other"]);
    [other invalidateSessionCancelingTasks:YES resetSession:NO];
}

- (void)testCopyKeepsTheConfig {
    [self mapHost:[NSMutableArray array]];
    [_manager.requestSerializer setValue:@"1" forHTTPHeaderField:@"X-Copied"];
    HJHTTPSessionManager *copy = [_manager copy];
    XCTAssertEqualObjects(copy.baseURL, _manager.baseURL);
    XCTAssertEqualObjects([self get:@"http://a.test/c" with:copy headers:nil], @{ @"path": @"/c" });
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"x-copied"], @"1");
    [copy invalidateSessionCancelingTasks:YES resetSession:NO];
}

/// Both modules together, without depending on each other
- (void)testRequestsThroughAProtocol {
    HJProtocolManager *shared = [HJProtocolManager sharedManager];
    shared.sessionConfiguration = [HJProtocolManager configurationWithProtocol:HJTestDefaultProtocol.class];
    shared.requestHeaderField = @{ @"X-Protocol": @"1" };
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.sessionConfiguration = shared.sessionConfiguration;
    HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:config];
    XCTAssertEqualObjects([self get:[_server.baseUrl stringByAppendingString:@"/p"] with:manager headers:nil], @{ @"path": @"/p" });
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"x-protocol"], @"1");
    // a form goes through the protocol as well
    [self wait:^(id success, id failure) {
        [manager POST:[self->_server.baseUrl stringByAppendingString:@"/f"] parameters:nil headers:nil constructingBodyWithBlock:^(id<AFMultipartFormData> form) {
            [form appendPartWithFormData:[@"part" dataUsingEncoding:NSUTF8StringEncoding] name:@"n"];
        } progress:nil success:success failure:failure];
    }];
    XCTAssertTrue([[self bodyOf:_server.requests.lastObject] containsString:@"part"]);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    shared.requestHeaderField = nil;
    shared.sessionConfiguration = nil;
}

/// The system sometimes reports nothing for a small body that is sent at once. Run many times, it is rare.
- (void)testProgressOfSmallBodies {
    HJTestServer *refusing = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse status:413 body:nil];
    }];
    for (int i = 0; i < 600; i++) {
        _config.baseUrl = i % 2 ? refusing.baseUrl : _server.baseUrl;
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:_config]; // it happens with new connections
        __block int64_t sent = 0, total = 0, sentAtEnd = -1;
        __block BOOL isBackwards = NO;
        NSObject *lock = [NSObject new];
        XCTestExpectation *done = [self expectationWithDescription:@"done"];
        void (^end)(void) = ^{
            @synchronized (lock) { sentAtEnd = sent; }
            [done fulfill];
        };
        NSURLSessionDataTask *task = [manager POST:@"/form" parameters:nil headers:nil constructingBodyWithBlock:^(id<AFMultipartFormData> form) {
            [form appendPartWithFormData:[@"abc" dataUsingEncoding:NSUTF8StringEncoding] name:@"name"];
        } progress:^(NSProgress *progress) {
            @synchronized (lock) {
                isBackwards = isBackwards || progress.completedUnitCount < sent;
                sent = progress.completedUnitCount;
                total = progress.totalUnitCount;
            }
        } success:^(NSURLSessionDataTask *t, id answer) { end(); } failure:^(NSURLSessionDataTask *t, NSError *error) { end(); }];
        [self waitForExpectations:@[done] timeout:30];
        int64_t length = [task.originalRequest valueForHTTPHeaderField:@"Content-Length"].longLongValue;
        XCTAssertGreaterThan(length, 0);
        @synchronized (lock) {
            XCTAssertEqual(sentAtEnd, length, @"number %d", i);
            XCTAssertEqual(total, length, @"number %d", i);
            XCTAssertFalse(isBackwards);
        }
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

/// The new session counts its tasks from 1 again
- (void)testResetSession {
    HJTestServer *slow = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"slow": request.path }];
        response.delay = 0.4;
        return response;
    }];
    for (NSNumber *cancel in @[@YES, @NO]) {
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:_config];
        NSMutableDictionary *results = [NSMutableDictionary dictionary]; // on the main thread
        XCTestExpectation *done = [self expectationWithDescription:@"each request, once"];
        done.expectedFulfillmentCount = 6;
        void (^get)(NSString *, NSString *) = ^(NSString *name, NSString *url) {
            [manager GET:url parameters:nil headers:nil progress:nil success:^(NSURLSessionDataTask *task, id answer) {
                XCTAssertNil(results[name]);
                results[name] = answer;
                [done fulfill];
            } failure:^(NSURLSessionDataTask *task, NSError *error) {
                XCTAssertNil(results[name]);
                results[name] = @(error.code);
                [done fulfill];
            }];
        };
        for (int i = 0; i < 3; i++) get([NSString stringWithFormat:@"old%d", i], [slow.baseUrl stringByAppendingFormat:@"/%d", i]);
        [manager invalidateSessionCancelingTasks:cancel.boolValue resetSession:YES];
        for (int i = 0; i < 3; i++) get([NSString stringWithFormat:@"new%d", i], [NSString stringWithFormat:@"/%d", i]);
        [self waitForExpectations:@[done] timeout:30];
        for (int i = 0; i < 3; i++) {
            NSString *path = [NSString stringWithFormat:@"/%d", i];
            XCTAssertEqualObjects(results[([NSString stringWithFormat:@"new%d", i])], @{ @"path": path });
            XCTAssertEqualObjects(results[([NSString stringWithFormat:@"old%d", i])], cancel.boolValue ? (id)@(NSURLErrorCancelled) : @{ @"slow": path });
        }
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
}

/// Before: an exception if the session became invalid between reading it and creating the task
- (void)testResetSessionWhileOtherThreadsStartRequests {
    HJHTTPSessionManager *manager = _manager;
    dispatch_group_t group = dispatch_group_create();
    HJTestConcurrently(400, ^(size_t i) {
        if (i % 4 == 0) {
            [manager invalidateSessionCancelingTasks:i % 8 == 0 resetSession:YES];
            return;
        }
        dispatch_group_enter(group);
        [manager GET:@"/r" parameters:nil headers:nil progress:nil
             success:^(NSURLSessionDataTask *task, id answer) { dispatch_group_leave(group); }
             failure:^(NSURLSessionDataTask *task, NSError *error) { dispatch_group_leave(group); }];
    });
    XCTestExpectation *done = [self expectationWithDescription:@"every request ends"];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{ [done fulfill]; });
    [self waitForExpectations:@[done] timeout:30];
}

- (void)testReleasedAfterInvalidation {
    __weak HJHTTPSessionManager *weakManager = nil;
    __weak HJNetworkConfig *weakConfig = nil;
    @autoreleasepool {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.baseUrl = _server.baseUrl;
        HJHTTPSessionManager *manager = [HJHTTPSessionManager manager:config];
        weakManager = manager;
        weakConfig = config;
        [self get:@"/r" with:manager headers:nil];
        [manager invalidateSessionCancelingTasks:NO resetSession:NO];
    }
    for (int i = 0; i < 100 && (weakManager || weakConfig); i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    XCTAssertNil(weakManager);
    XCTAssertNil(weakConfig);
}

/// Before: the other server got the Host header of the first one
- (void)testRedirectDropsTheHostOfTheNode {
    NSString *host = [NSString stringWithFormat:@"localhost:%d", _server.port];
    HJTestServer *first = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"path": request.path }];
        if ([request.path isEqualToString:@"/end"]) return response;
        response.statusCode = 302;
        response.headers = @{ @"Location": [request.path isEqualToString:@"/relative"] ? @"/end" : [NSString stringWithFormat:@"http://%@/final", host] };
        return response;
    }];
    NSString *base = first.baseUrl;
    _config.useDNS = YES;
    _config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:@"http://a.test" withString:base];
        node.host = @"a.test";
        return node;
    };
    XCTAssertEqualObjects([self get:@"http://a.test/start" with:_manager headers:nil], @{ @"path": @"/final" });
    XCTAssertEqualObjects(first.requests.lastObject.headers[@"host"], @"a.test");
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], host);
    XCTAssertEqualObjects([self get:@"http://a.test/relative" with:_manager headers:nil], @{ @"path": @"/end" });
    XCTAssertEqualObjects(first.requests.lastObject.headers[@"host"], @"a.test");
    
    // The block of the app is still asked, and has the last word
    __block NSString *seen = @"not asked";
    [_manager setTaskWillPerformHTTPRedirectionBlock:^NSURLRequest *(NSURLSession *session, NSURLSessionTask *task, NSURLResponse *response, NSURLRequest *request) {
        seen = [request valueForHTTPHeaderField:@"Host"];
        NSMutableURLRequest *own = [request mutableCopy];
        [own setValue:@"own.test" forHTTPHeaderField:@"Host"];
        return own;
    }];
    [self get:@"http://a.test/start" with:_manager headers:nil];
    XCTAssertNil(seen);
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"own.test");
}

@end
