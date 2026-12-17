//
//  HJRequestStateTests.m
//  HJNetwork
//
//  Cache keys, DNS nodes, stop and resumed downloads
//

#import "HJTestRequest.h"
#import <HJNetwork/HJDNSNode.h>
#import <HJNetwork/HJNetworkCache.h>
#import <HJNetwork/HJNetworkAgent.h>

@interface HJStateRequest : HJTestRequest
@property (nonatomic, copy) NSString *base;
@property (nonatomic, copy) NSString *cdn;
@property (nonatomic, assign) BOOL cdnEnabled;
@property (nonatomic, assign) BOOL dnsEnabled;
@property (nonatomic, assign) BOOL dropsNull;
@property (nonatomic, strong) HJNetworkCache *cache;
@end

@implementation HJStateRequest
- (NSString *)baseUrl { return self.base ?: @""; }
- (NSString *)cdnUrl { return self.cdn ?: @""; }
- (BOOL)useCDN { return self.cdnEnabled; }
- (BOOL)useDNS { return self.dnsEnabled; }
- (BOOL)removesKeysWithNullValues { return self.dropsNull; }
- (HJNetworkCache *)networkCache { return self.cache ?: [super networkCache]; }
@end

@interface HJRequestStateTests : HJRequestTestCase
@end

@implementation HJRequestStateTests {
    HJTestServer *_echo;
    NSString *_folder;
    HJNetworkCache *_cache;
}

- (void)setUp {
    [super setUp];
    _echo = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{ @"path": request.path, @"query": request.query ?: @"", @"none": NSNull.null }];
    }];
    _folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:_folder withIntermediateDirectories:YES attributes:nil error:nil];
    _cache = [HJNetworkCache cacheWithPath:[_folder stringByAppendingPathComponent:@"cache"]];
}

- (void)tearDown {
    [_cache removeAllObjects];
    [_echo stop];
    // The simulator clears the temporary directory after SQLite releases its files.
    [super tearDown];
}

- (HJStateRequest *)echo:(NSString *)path {
    HJStateRequest *request = [HJStateRequest requestWithUrl:path];
    request.base = _echo.baseUrl;
    request.cache = _cache;
    return request;
}

/// Returns the error, or nil after a success
- (NSError *)run:(HJCoreRequest *)request {
    __block BOOL done = NO;
    void (^block)(HJCoreRequest *) = ^(HJCoreRequest *r) { done = YES; };
    [request startWithCompletionBlockWithSuccess:block failure:block];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    return request.error;
}

#pragma mark - Cache key

/// Before: the same path on two servers shared one cache entry
- (void)testCacheKeepsServersApart {
    HJStateRequest *first = [self echo:@"/same"];
    first.cacheTime = 60;
    XCTAssertNil([self run:first]);
    
    HJStateRequest *other = [self echo:@"/same"];
    other.cacheTime = 60;
    other.base = self.server.baseUrl;
    XCTAssertNil([self run:other]);
    XCTAssertFalse(other.isDataFromCache);
    XCTAssertEqualObjects(other.responseJSONObject, @{ @"ok": @1 });
    
    HJStateRequest *cdn = [self echo:@"same"];
    cdn.cacheTime = 60;
    cdn.cdnEnabled = YES;
    cdn.cdn = [_echo.baseUrl stringByAppendingString:@"/cdn/"];
    XCTAssertNil([self run:cdn]);
    XCTAssertFalse(cdn.isDataFromCache);
    XCTAssertEqualObjects(cdn.responseJSONObject[@"path"], @"/cdn/same");
    
    HJStateRequest *again = [self echo:@"/same"];
    again.cacheTime = 60;
    XCTAssertNil([self run:again]);
    XCTAssertTrue(again.isDataFromCache);
}

/// Before: a request that was used again got the answer for its former arguments
- (void)testCacheFollowsChangedArguments {
    HJStateRequest *request = [self echo:@"/page"];
    request.cacheTime = 60;
    for (NSString *page in @[@"1", @"2", @"1"]) {
        BOOL known = _echo.requests.count == 2;
        request.argument = @{ @"p": page };
        XCTAssertNil([self run:request]);
        XCTAssertEqualObjects(request.responseJSONObject[@"query"], [@"p=" stringByAppendingString:page]);
        XCTAssertEqual(request.isDataFromCache, known);
    }
    XCTAssertEqual(_echo.requests.count, 2);
}

/// The answer belongs to the arguments that were sent
- (void)testArgumentsChangedWhileRunning {
    HJStateRequest *request = [self echo:@"/page"];
    request.cacheTime = 60;
    request.argument = @{ @"p": @"1" };
    __block BOOL done = NO;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { done = YES; } failure:nil];
    request.argument = @{ @"p": @"2" };
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    
    XCTAssertFalse([request loadCacheWithError:nil]);
    request.argument = @{ @"p": @"1" };
    XCTAssertTrue([request loadCacheWithError:nil]);
}

#pragma mark - DNS

/// Before: asked twice, the URL and the Host header could come from different nodes
- (void)testURLAndHostComeFromTheSameNode {
    __block int asked = 0;
    NSString *base = _echo.baseUrl;
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        asked++;
        HJDNSNode *node = [HJDNSNode new];
        node.url = [base stringByAppendingFormat:@"/node%d", asked];
        node.host = [NSString stringWithFormat:@"node%d.test", asked];
        return node;
    };
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:config];
    HJStateRequest *request = [self echo:@"/x"];
    request.dnsEnabled = YES;
    __block BOOL done = NO;
    [request setCompletionBlockWithSuccess:^(HJCoreRequest *r) { done = YES; } failure:nil];
    [agent addRequest:request];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertEqual(asked, 1);
    XCTAssertEqualObjects(_echo.requests.lastObject.path, @"/node1");
    XCTAssertEqualObjects(_echo.requests.lastObject.headers[@"host"], @"node1.test");
}

#pragma mark - Null values

/// Before: one serializer for all, a request could get the setting of another one
- (void)testNullValuesPerRequest {
    NSMutableArray *wrong = [NSMutableArray array];
    __block int finished = 0;
    for (int i = 0; i < 200; i++) {
        HJStateRequest *request = [self echo:@"/null"];
        request.dropsNull = i % 2;
        [request startWithCompletionBlockWithSuccess:^(HJStateRequest *r) {
            finished++;
            if ((r.responseJSONObject[@"none"] == nil) != r.dropsNull) [wrong addObject:@(i)];
        } failure:^(HJCoreRequest *r) { finished++; XCTFail(@"%@", r.error); }];
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(finished == 200); }]);
    XCTAssertEqualObjects(wrong, @[]);
}

/// Before: only the content types set before the first answer counted
- (void)testContentTypesSetLater {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"a": @1 }];
        response.headers = @{ @"Content-Type": @"application/odd" };
        return response;
    }];
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:[HJNetworkConfig config]];
    for (int round = 0; round < 2; round++) {
        if (round == 1) agent.config.jsonResponseContentTypes = @[@"application/odd"];
        HJTestRequest *request = [HJTestRequest requestWithUrl:server.baseUrl];
        __block BOOL done = NO;
        void (^block)(HJCoreRequest *) = ^(HJCoreRequest *r) { done = YES; };
        [request setCompletionBlockWithSuccess:block failure:block];
        [agent addRequest:request];
        XCTAssertTrue([self waitUntil:^{ return done; }]);
        XCTAssertEqual(request.error == nil, round == 1);
    }
    [server stop];
}

#pragma mark - Stop

/// Before: the accessories were told twice
- (void)testStopTellsAccessoriesOnce {
    HJTestObserver *observer = [HJTestObserver new];
    HJTestRequest *request = [self request:@"/slow"];
    [request addAccessory:observer];
    __block int failures = 0;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(); } failure:^(HJCoreRequest *r) {
        failures++;
        XCTAssertEqual(r.error.code, NSURLErrorCancelled);
        [r stop];
    }];
    [request stop];
    NSArray *expected = @[@"willStart", @"willStop", @"didStop"];
    XCTAssertEqualObjects(observer.events, expected, @"right away");
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(failures == 1); }]);
    [request stop];
    [self waitFor:0.05];
    XCTAssertEqualObjects(observer.events, expected);
    XCTAssertEqual(failures, 1);
    
    // and everything works again afterwards
    [observer.events removeAllObjects];
    request.url = [self.server.baseUrl stringByAppendingString:@"/ok"];
    XCTAssertNil([self run:request]);
    [self waitFor:0.05];
    XCTAssertEqualObjects(observer.events, expected);
}

/// Before: `stop` was ignored there, the request was sent and the success block called
- (void)testStoppingWhileItStarts {
    for (int cached = 0; cached < 2; cached++) {
        HJTestObserver *observer = [HJTestObserver new];
        HJStateRequest *request = [self echo:@"/early"];
        request.cacheTime = cached ? 60 : -1;
        [request addAccessory:observer];
        __weak HJTestRequest *weakRequest = request;
        observer.onEvent = ^(NSString *event) { if ([event isEqualToString:@"willStart"]) [weakRequest stop]; };
        __block int failures = 0;
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(); } failure:^(HJCoreRequest *r) {
            failures++;
            XCTAssertEqual(r.error.code, NSURLErrorCancelled);
        }];
        XCTAssertFalse(request.isExecuting);
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(failures == 1); }]);
        [self waitFor:0.1];
        XCTAssertEqual(failures, 1);
        NSArray *expected = @[@"willStart", @"willStop", @"didStop"];
        XCTAssertEqualObjects(observer.events, expected);
    }
}

/// The inner start counts, the outer one ends without another request
- (void)testStartingAgainWhileItStarts {
    HJTestObserver *observer = [HJTestObserver new];
    HJStateRequest *request = [self echo:@"/twice"];
    [request addAccessory:observer];
    __weak HJTestRequest *weakRequest = request;
    __block int starts = 0;
    observer.onEvent = ^(NSString *event) { if ([event isEqualToString:@"willStart"] && starts++ == 0) [weakRequest start]; };
    __block int answers = 0;
    void (^block)(HJCoreRequest *) = ^(HJCoreRequest *r) { answers++; };
    [request startWithCompletionBlockWithSuccess:block failure:block];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(answers == 1); }]);
    [self waitFor:0.1];
    XCTAssertEqual(answers, 1);
    XCTAssertNil(request.error);
    XCTAssertEqual(_echo.requests.count, 1);
}

/// Before: endless recursion
- (void)testStoppingFromAnAccessory {
    HJTestObserver *observer = [HJTestObserver new];
    HJTestRequest *request = [self request:@"/slow"];
    [request addAccessory:observer];
    __block int failures = 0;
    __weak HJTestRequest *weakRequest = request;
    __block int stops = 0;
    observer.onEvent = ^(NSString *event) { if (![event isEqualToString:@"willStart"] && stops++ < 20) [weakRequest stop]; };
    [request startWithCompletionBlockWithSuccess:nil failure:^(HJCoreRequest *r) { failures++; }];
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(failures == 1); }]);
    XCTAssertEqual(stops, 2);
}

/// Before: the success block was called although the request had been stopped
- (void)testStopBeforeACachedAnswerIsDelivered {
    HJStateRequest *saved = [self echo:@"/c"];
    saved.cacheTime = 60;
    XCTAssertNil([self run:saved]);
    
    HJStateRequest *request = [self echo:@"/c"];
    request.cacheTime = 60;
    __block int failures = 0;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(); } failure:^(HJCoreRequest *r) {
        XCTAssertEqual(r.error.code, NSURLErrorCancelled);
        failures++;
    }];
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(failures == 1); }]);
}

- (void)testStoppingFinishedGroupsIsSilent {
    for (int kind = 0; kind < 2; kind++) {
        HJTestObserver *observer = [HJTestObserver new];
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"]]];
        HJChainRequest *chain = [HJChainRequest new];
        [chain addRequest:[self request:@"/ok"] callback:nil];
        id group = kind == 0 ? batch : chain;
        [(HJBatchRequest *)group setDelegate:observer];
        [(HJBatchRequest *)group addAccessory:observer];
        __weak id weakGroup = group;
        observer.onEvent = ^(NSString *event) { if ([event isEqualToString:@"finished"]) [(HJBatchRequest *)weakGroup stop]; };
        [(HJBatchRequest *)group start];
        XCTAssertTrue([self waitUntil:^{ return [observer.events containsObject:@"didStop"]; }]);
        [(HJBatchRequest *)group stop];
        NSArray *expected = @[@"willStart", @"willStop", @"finished", @"didStop"];
        XCTAssertEqualObjects(observer.events, expected);
    }
}

#pragma mark - Resumed downloads

/// Serves 400 KB of the letter; the first answer for each path breaks off in the middle
- (HJTestServer *)brokenServer {
    NSMutableSet *seen = [NSMutableSet set];
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        NSMutableData *body = [NSMutableData dataWithLength:400000];
        memset(body.mutableBytes, [request.path characterAtIndex:1], body.length);
        NSMutableDictionary *headers = [@{ @"Content-Type": @"application/octet-stream", @"Accept-Ranges": @"bytes",
                                           @"ETag": @"\"1\"", @"Last-Modified": @"Tue, 01 Dec 2026 00:00:00 GMT" } mutableCopy];
        NSString *range = request.headers[@"range"];
        if (range) {
            NSInteger start = [range substringFromIndex:@"bytes=".length].integerValue;
            headers[@"Content-Range"] = [NSString stringWithFormat:@"bytes %ld-399999/400000", (long)start];
            HJTestServerResponse *response = [HJTestServerResponse status:206 body:[body subdataWithRange:NSMakeRange(start, 400000 - start)]];
            response.headers = headers;
            return response;
        }
        HJTestServerResponse *response = [HJTestServerResponse status:200 body:body];
        response.headers = headers;
        if (![seen containsObject:request.path]) {
            [seen addObject:request.path];
            response.truncateAt = 200000;
        }
        return response;
    }];
}

- (NSArray *)resumeFiles {
    NSString *folder = [[HJNetworkAgent sharedAgent] incompleteDownloadTempCacheFolder];
    return [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil];
}

/// Before: the resume data stayed after the download and was used for the next one
- (void)testDownloadIsResumedOnce {
    HJTestServer *server = [self brokenServer];
    NSUInteger files = [self resumeFiles].count;
    NSString *path = [_folder stringByAppendingPathComponent:@"file"];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/a"]];
    request.resumableDownloadPath = path;
    XCTAssertNotNil([self run:request]);
    XCTAssertEqual([self resumeFiles].count, files + 1);
    
    XCTAssertNil([self run:request]);
    XCTAssertNotNil(server.requests.lastObject.headers[@"range"], @"resumed");
    NSData *data = [NSData dataWithContentsOfFile:path];
    XCTAssertEqual(data.length, 400000);
    XCTAssertEqual([self resumeFiles].count, files, @"used up");
    
    XCTAssertNil([self run:request]);
    XCTAssertNil(server.requests.lastObject.headers[@"range"], @"a new download");
    XCTAssertEqual([NSData dataWithContentsOfFile:path].length, 400000);
    [server stop];
}

/// Stopped while the data arrives, then started again
- (void)testStoppedDownloadContinues {
    NSUInteger length = 2000000;
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        NSUInteger from = (NSUInteger)[[request.headers[@"range"] stringByReplacingOccurrencesOfString:@"bytes=" withString:@""] longLongValue];
        HJTestServerResponse *response = [HJTestServerResponse status:from > 0 ? 206 : 200 body:[NSMutableData dataWithLength:length - from]];
        NSMutableDictionary *headers = [@{ @"Accept-Ranges": @"bytes", @"ETag": @"\"1\"" } mutableCopy];
        if (from > 0) headers[@"Content-Range"] = [NSString stringWithFormat:@"bytes %lu-%lu/%lu", (unsigned long)from, (unsigned long)length - 1, (unsigned long)length];
        response.headers = headers;
        response.duration = 2.0 * (length - from) / length;
        return response;
    }];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/file"]];
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"stopped"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [request stop]; });
    XCTAssertEqual([self run:request].code, NSURLErrorCancelled);
    [self waitFor:0.3];
    
    XCTAssertNil([self run:request]);
    XCTAssertNotNil(server.requests.lastObject.headers[@"range"], @"%@", server.requests.lastObject.headers);
    XCTAssertEqual([NSData dataWithContentsOfFile:request.resumableDownloadPath].length, length);
    [server stop];
}

/// Before: resume data was stored by path only, the second file continued the first one
- (void)testTwoDownloadsIntoOneFolder {
    HJTestServer *server = [self brokenServer];
    for (int round = 0; round < 2; round++) {
        for (NSString *name in @[@"a", @"b"]) {
            HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingFormat:@"/%@", name]];
            request.resumableDownloadPath = _folder;
            NSError *error = [self run:request];
            XCTAssertEqual(error == nil, round == 1, @"%@", error);
        }
    }
    for (NSString *name in @[@"a", @"b"]) {
        NSData *data = [NSData dataWithContentsOfFile:[_folder stringByAppendingPathComponent:name]];
        XCTAssertEqual(data.length, 400000);
        char first = 0;
        if (data.length) [data getBytes:&first length:1];
        XCTAssertEqual(first, [name characterAtIndex:0]);
    }
    [server stop];
}

- (void)testIgnoringResumeData {
    HJTestServer *server = [self brokenServer];
    NSUInteger files = [self resumeFiles].count;
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/a"]];
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    request.ignoreResumableData = YES;
    XCTAssertNotNil([self run:request]);
    XCTAssertEqual([self resumeFiles].count, files);
    XCTAssertNil([self run:request]);
    XCTAssertNil(server.requests.lastObject.headers[@"range"]);
    [server stop];
}

/// A damaged file must not block the download forever
- (void)testDamagedResumeData {
    HJTestServer *server = [self brokenServer];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/a"]];
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    NSSet *before = [NSSet setWithArray:[self resumeFiles]];
    XCTAssertNotNil([self run:request]);
    NSMutableSet *added = [NSMutableSet setWithArray:[self resumeFiles]];
    [added minusSet:before];
    XCTAssertEqual(added.count, 1);
    NSString *folder = [[HJNetworkAgent sharedAgent] incompleteDownloadTempCacheFolder];
    NSData *damaged = [NSPropertyListSerialization dataWithPropertyList:@{ @"a": @1 } format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    [damaged writeToFile:[folder stringByAppendingPathComponent:added.anyObject] atomically:YES];
    
    NSError *error = [self run:request];
    if (error) error = [self run:request];
    XCTAssertNil(error);
    [server stop];
}

- (void)testStoppedDownloadCanStartAgain {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:@"x"];
        response.delay = 0.3;
        return response;
    }];
    HJTestRequest *request = [HJTestRequest requestWithUrl:server.baseUrl];
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    __block int failures = 0;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(); } failure:^(HJCoreRequest *r) { failures++; }];
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(failures == 1); }]);
    XCTAssertNil([self run:request]);
    XCTAssertEqualObjects([NSString stringWithContentsOfFile:request.resumableDownloadPath encoding:NSUTF8StringEncoding error:nil], @"x");
    [server stop];
}

@end
