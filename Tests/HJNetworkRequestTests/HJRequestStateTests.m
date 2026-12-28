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
#import "../../HJNetwork/Common/Internal/HJDownloadFileReservation.h"  // internal

@interface HJHeaderDownloadRequest : HJTestRequest
@property (nonatomic, copy) NSDictionary *downloadHeaders;
@property (nonatomic, copy) NSString *nodeUrl;      ///< Of a DNS node for a.test, nil: none
@end

@implementation HJHeaderDownloadRequest
- (NSDictionary *)requestHeaderFieldValueDictionary { return self.downloadHeaders; }
- (BOOL)useDNS { return self.nodeUrl != nil; }
- (HJDNSNode *)dnsNode {
    HJDNSNode *node = [HJDNSNode new];
    node.url = self.nodeUrl;
    node.host = @"a.test";
    return node;
}
@end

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

@interface HJTimedRequest : HJTestRequest
@property (nonatomic, assign) NSTimeInterval timeout;
@end
@implementation HJTimedRequest
- (NSTimeInterval)requestTimeoutInterval { return self.timeout; }
@end

@interface HJStateDownloadAgent : HJNetworkAgent
@property (nonatomic, copy) NSString *resumeFolder;
@property (atomic, copy) NSString *source;          ///< What the name of the last resume data was made from
@end
@interface HJNetworkAgent (Tests)
- (NSURL *)resumeDataUrlForDownloadPath:(NSString *)downloadPath source:(NSString *)source;
@end
@implementation HJStateDownloadAgent
- (NSURL *)resumeDataUrlForDownloadPath:(NSString *)downloadPath source:(NSString *)source {
    self.source = source;
    return [super resumeDataUrlForDownloadPath:downloadPath source:source];
}
- (NSString *)incompleteDownloadTempCacheFolder { return self.resumeFolder; }
@end

/// The priority is asked when the task has been made
@interface HJStoppedWithTaskRequest : HJTestRequest
@property (nonatomic, assign) BOOL stopsWithTask;
@end
@implementation HJStoppedWithTaskRequest
- (HJRequestPriority)requestPriority {
    if (self.stopsWithTask) {
        self.stopsWithTask = NO;
        [self stop];
    }
    return [super requestPriority];
}
@end

/// HJResumeRecord is private to HJNetworkAgent.m
@interface NSObject (HJResumeRecord)
- (instancetype)initWithURL:(NSURL *)URL oldURL:(NSURL *)oldURL;
- (NSData *)takeDataForURL:(NSURL *)requestURL;
@end

@interface HJRequestStateTests : HJRequestTestCase
@end

@implementation HJRequestStateTests {
    HJStateDownloadAgent *_downloadAgent;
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
    _downloadAgent = [HJStateDownloadAgent agentWithConfig:nil];
    _downloadAgent.resumeFolder = [_folder stringByAppendingPathComponent:@"resume"];
    [NSFileManager.defaultManager createDirectoryAtPath:_downloadAgent.resumeFolder withIntermediateDirectories:YES attributes:nil error:nil];
    _cache = [HJNetworkCache cacheWithPath:[_folder stringByAppendingPathComponent:@"cache"]];
}

- (void)tearDown {
    [_cache removeAllObjects];
    [_echo stop];
    [NSFileManager.defaultManager removeItemAtPath:_downloadAgent.resumeFolder error:nil];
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
    NSString *folder = _downloadAgent.resumeFolder;
    return [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil];
}

/// Different accounts can have files with the same length and Last-Modified.
- (void)testSessionCookiesPreventCrossAccountResume {
    NSString *modified = @"Tue, 01 Dec 2026 00:00:00 GMT";
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        BOOL first = [request.headers[@"cookie"] containsString:@"hjAccount=one"];
        NSMutableData *body = [NSMutableData dataWithLength:400000];
        memset(body.mutableBytes, first ? 'A' : 'B', body.length);
        NSMutableDictionary *headers = [@{@"Content-Type": @"application/octet-stream", @"Accept-Ranges": @"bytes",
                                          @"Last-Modified": modified, @"Vary": @"Cookie"} mutableCopy];
        BOOL resumes = [request.headers[@"range"] isEqual:@"bytes=200000-"] && [request.headers[@"if-range"] isEqual:modified];
        if (resumes) headers[@"Content-Range"] = @"bytes 200000-399999/400000";
        HJTestServerResponse *response = [HJTestServerResponse status:resumes ? 206 : 200
                                                               body:resumes ? [body subdataWithRange:NSMakeRange(200000, 200000)] : body];
        response.headers = headers;
        if (first) response.truncateAt = 200000;
        return response;
    }];
    NSString *path = [_folder stringByAppendingPathComponent:@"file"];
    NSHTTPCookieStorage *jar = NSHTTPCookieStorage.sharedHTTPCookieStorage;
    NSArray *before = [self resumeFiles];
    for (NSString *user in @[@"one", @"two"]) {
        NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"hjAccount", NSHTTPCookieValue: user,
                                                                    NSHTTPCookieDomain: @"127.0.0.1", NSHTTPCookiePath: @"/account"}];
        [jar setCookie:cookie];
        HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/account"]];
        request.networkAgent = _downloadAgent;
        request.resumableDownloadPath = path;
        NSError *error = [self run:request];
        [jar deleteCookie:cookie];
        XCTAssertTrue([server.requests.lastObject.headers[@"cookie"] containsString:user]);
        XCTAssertNil(server.requests.lastObject.headers[@"range"]);
        if ([user isEqual:@"one"]) {
            XCTAssertNotNil(error);
            XCTAssertEqualObjects([NSSet setWithArray:[self resumeFiles]], [NSSet setWithArray:before]);
        } else {
            XCTAssertNil(error);
        }
    }
    NSMutableData *expected = [NSMutableData dataWithLength:400000];
    memset(expected.mutableBytes, 'B', expected.length);
    XCTAssertTrue([[NSData dataWithContentsOfFile:path] isEqualToData:expected]);
    [server stop];
}

- (void)testCookieDependentResponseDoesNotProduceAnonymousResumeData {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:200 body:[NSMutableData dataWithLength:400000]];
        response.headers = @{@"Content-Type": @"application/octet-stream", @"Accept-Ranges": @"bytes",
                             @"ETag": @"\"first\"", @"Vary": @"Accept, Cookie"};
        response.truncateAt = 200000;
        return response;
    }];
    NSSet *before = [NSSet setWithArray:[self resumeFiles]];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/account"]];
    request.networkAgent = _downloadAgent;
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    XCTAssertNotNil([self run:request]);
    XCTAssertEqualObjects([NSSet setWithArray:[self resumeFiles]], before);
    [server stop];
}

- (void)testAddingCookieSkipsExistingResumeData {
    HJTestServer *server = [self brokenServer];
    NSSet *before = [NSSet setWithArray:[self resumeFiles]];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/account"]];
    request.networkAgent = _downloadAgent;
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    XCTAssertNotNil([self run:request]);
    XCTAssertEqual([self resumeFiles].count, before.count + 1);
    NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"hjAccount", NSHTTPCookieValue: @"two",
                                                                NSHTTPCookieDomain: @"127.0.0.1", NSHTTPCookiePath: @"/account"}];
    [NSHTTPCookieStorage.sharedHTTPCookieStorage setCookie:cookie];
    NSError *error = [self run:request];
    [NSHTTPCookieStorage.sharedHTTPCookieStorage deleteCookie:cookie];
    XCTAssertNil(error);
    XCTAssertNil(server.requests.lastObject.headers[@"range"]);
    // The anonymous download can still finish with its own data after sign-out.
    XCTAssertNil([self run:request]);
    XCTAssertNotNil(server.requests.lastObject.headers[@"range"]);
    XCTAssertEqualObjects([NSSet setWithArray:[self resumeFiles]], before);
    [server stop];
}

/// A file of 400000 bytes, which differ. `change` gets the number of the answer, from 0.
- (HJTestServer *)serverWithParts:(void (^)(int index, HJTestServerResponse *response))change {
    __block int count = 0;
    NSData *file = [self numberedFile];
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        NSInteger from = [[request.headers[@"range"] stringByReplacingOccurrencesOfString:@"bytes=" withString:@""] integerValue];
        NSData *part = [file subdataWithRange:NSMakeRange((NSUInteger)from, (NSUInteger)(400000 - from))];
        HJTestServerResponse *response = [HJTestServerResponse status:from > 0 ? 206 : 200 body:part];
        NSMutableDictionary *headers = [@{@"Content-Type": @"application/octet-stream", @"Accept-Ranges": @"bytes", @"ETag": @"\"1\""} mutableCopy];
        if (from > 0) headers[@"Content-Range"] = [NSString stringWithFormat:@"bytes %ld-399999/400000", (long)from];
        response.headers = headers;
        change(count++, response);
        return response;
    }];
}

- (NSData *)numberedFile {
    NSMutableData *data = [NSMutableData dataWithLength:400000];
    uint32_t *numbers = data.mutableBytes;
    for (uint32_t i = 0; i < 100000; i++) numbers[i] = i;
    return data;
}

- (NSHTTPCookie *)accountCookie {
    return [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"hjAccount", NSHTTPCookieValue: @"one",
                                                NSHTTPCookieDomain: @"127.0.0.1", NSHTTPCookiePath: @"/account"}];
}

- (HJHeaderDownloadRequest *)downloadFrom:(HJTestServer *)server {
    HJHeaderDownloadRequest *request = [HJHeaderDownloadRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/file"]];
    request.networkAgent = _downloadAgent;
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    return request;
}

- (void)testPartialResponseRequiresRequestedRange {
    NSData *part = [[self numberedFile] subdataWithRange:NSMakeRange(100, 100)];
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *incoming) {
        HJTestServerResponse *response = [HJTestServerResponse status:206 body:part];
        response.headers = @{@"Content-Type": @"application/octet-stream", @"Content-Range": @"bytes 100-199/400000"};
        return response;
    }];
    HJHeaderDownloadRequest *request = [self downloadFrom:server];
    NSData *old = [@"previous" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([old writeToFile:request.resumableDownloadPath atomically:YES]);
    XCTAssertEqual([self run:request].code, NSURLErrorBadServerResponse);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:request.resumableDownloadPath], old);

    request.downloadHeaders = @{@"Range": @"bytes=100-199"};
    XCTAssertNil([self run:request]);
    XCTAssertEqualObjects(server.requests.lastObject.headers[@"range"], @"bytes=100-199");
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:request.resumableDownloadPath], part);
    [server stop];
}

- (void)testResumeEndingBeforeLastBytePreservesDestination {
    HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) {
        if (!index) {
            response.truncateAt = 200000;
        } else {
            NSMutableDictionary *headers = response.headers.mutableCopy;
            headers[@"Content-Range"] = @"bytes 200000-299999/400000";
            response.headers = headers;
            response.body = [response.body subdataWithRange:NSMakeRange(0, 100000)];
        }
    }];
    HJTestRequest *request = [self downloadFrom:server];
    NSData *old = [@"previous" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([old writeToFile:request.resumableDownloadPath atomically:YES]);
    XCTAssertNotNil([self run:request]);
    XCTAssertEqual([self run:request].code, NSURLErrorBadServerResponse);
    XCTAssertEqualObjects(server.requests.lastObject.headers[@"range"], @"bytes=200000-");
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:request.resumableDownloadPath], old);
    [server stop];
}

/// The key has all headers of the app. Before: Accept-Encoding, which the system adds, or another absent field prevented it.
- (void)testVaryAndResumeData {
    NSArray *scenarios = @[@[@"Cache-Control", @{@"Cache-Control": @"max-age=60"}, @{@"Cache-Control": @"max-age=60"}, @YES],
                           @[@"Cache-Control", @{@"Cache-Control": @"max-age=60"}, @{@"Cache-Control": @"max-age=120"}, @NO],
                           @[@"Accept-Encoding", @{}, @{}, @YES],
                           @[@"Origin, Access-Control-Request-Headers", @{}, @{}, @YES],
                           @[@"Accept", @{}, @{}, @YES],
                           // Not there, there but empty, and with a value
                           @[@"X-Language", @{}, @{@"X-Language": @""}, @NO],
                           @[@"X-Language", @{}, @{@"X-Language": @"fr"}, @NO],
                           @[@"X-Language", @{@"X-Language": @"fr"}, @{}, @NO],
                           @[@"Accept-Encoding, *", @{}, @{}, @NO],
                           @[@"Accept-Encoding, Cookie", @{}, @{}, @NO]];
    for (NSArray *scenario in scenarios) {
        HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) {
            NSMutableDictionary *headers = response.headers.mutableCopy;
            headers[@"Vary"] = scenario[0];
            response.headers = headers;
            if (!index) response.truncateAt = 200000;
        }];
        HJHeaderDownloadRequest *request = [self downloadFrom:server];
        request.downloadHeaders = scenario[1];
        XCTAssertNotNil([self run:request]);
        request.downloadHeaders = scenario[2];
        XCTAssertNil([self run:request]);
        NSDictionary *sent = server.requests.lastObject.headers;
        XCTAssertEqualObjects(sent[@"range"], [scenario[3] boolValue] ? @"bytes=200000-" : nil, @"%@", scenario);
        for (NSString *name in scenario[2]) XCTAssertEqualObjects(sent[name.lowercaseString], scenario[2][name]);
        XCTAssertTrue([[NSData dataWithContentsOfFile:request.resumableDownloadPath] isEqualToData:[self numberedFile]]);
        [server stop];
    }
}

/// The user signs in while a download continues, so what it adds is not saved.
/// Before: the used resume data stayed. The file had grown since then, and the next download got a part twice.
- (void)testResumeDataIsNotUsedTwice {
    NSHTTPCookieStorage *jar = NSHTTPCookieStorage.sharedHTTPCookieStorage;
    NSHTTPCookie *cookie = [self accountCookie];
    for (int stops = 0; stops < 2; stops++) {
        HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) {
            if (index == 0) response.truncateAt = 200000;
            if (index != 1) return;
            [jar setCookie:cookie];
            if (stops) response.duration = 2;
            else response.truncateAt = 100000;
        }];
        NSUInteger files = [self resumeFiles].count;
        HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/account"]];
        request.networkAgent = _downloadAgent;
        request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"twice"];
        XCTAssertNotNil([self run:request]);
        XCTAssertEqual([self resumeFiles].count, files + 1);

        if (stops) {
            __weak HJTestRequest *weakRequest = request;
            request.resumableDownloadProgressBlock = ^(NSProgress *progress) {
                if (progress.completedUnitCount > 250000) dispatch_async(dispatch_get_main_queue(), ^{ [weakRequest stop]; });
            };
        }
        XCTAssertNotNil([self run:request]);
        XCTAssertNotNil(server.requests.lastObject.headers[@"range"]);
        request.resumableDownloadProgressBlock = nil;
        [self waitFor:0.3];
        [jar deleteCookie:cookie];
        XCTAssertEqual([self resumeFiles].count, files);

        XCTAssertNil([self run:request]);
        XCTAssertNil(server.requests.lastObject.headers[@"range"]);
        XCTAssertTrue([[NSData dataWithContentsOfFile:request.resumableDownloadPath] isEqualToData:[self numberedFile]]);
        [NSFileManager.defaultManager removeItemAtPath:request.resumableDownloadPath error:nil];
        [server stop];
    }
}

/// Nothing arrived, so the resume data is as good as before, whoever has signed in
- (void)testResumeDataSurvivesAnAttemptWithoutAnswer {
    NSHTTPCookieStorage *jar = NSHTTPCookieStorage.sharedHTTPCookieStorage;
    NSHTTPCookie *cookie = [self accountCookie];
    for (int mode = 0; mode < 4; mode++) {
        BOOL stops = mode % 2, signsIn = mode / 2;
        HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) {
            if (index == 0) response.truncateAt = 200000;
            if (index != 1) return;
            if (signsIn) [jar setCookie:cookie];
            response.delay = 3;
        }];
        HJTimedRequest *request = [HJTimedRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/account"]];
        request.networkAgent = _downloadAgent;
        request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"survives"];
        request.timeout = 2;
        XCTAssertNotNil([self run:request]);

        if (stops) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [request stop]; });
        XCTAssertEqual([self run:request].code, stops ? NSURLErrorCancelled : NSURLErrorTimedOut);
        [self waitFor:0.3];
        [jar deleteCookie:cookie];

        XCTAssertNil([self run:request]);
        XCTAssertEqualObjects(server.requests.lastObject.headers[@"range"], @"bytes=200000-", @"mode %d", mode);
        XCTAssertTrue([[NSData dataWithContentsOfFile:request.resumableDownloadPath] isEqualToData:[self numberedFile]]);
        [NSFileManager.defaultManager removeItemAtPath:request.resumableDownloadPath error:nil];
        [server stop];
    }
}

- (void)testOlderDownloadCannotChangeNewerResumeData {
    // Older download ends with HTTP error, success, an interrupted body, or explicit cancellation.
    for (int mode = 0; mode < 4; mode++) {
        XCTestExpectation *arrived = [self expectationWithDescription:@"first download sent"];
        XCTestExpectation *done = [self expectationWithDescription:@"first download finished"];
        HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) {
            if (index == 0) {
                [arrived fulfill];
                if (mode == 3) response.duration = 4;
                else response.delay = 1;
                if (mode == 0) response.statusCode = 500;
                if (mode == 2) response.truncateAt = 100000;
            } else if (index == 1) {
                response.truncateAt = 200000;
            }
        }];
        NSString *url = [server.baseUrl stringByAppendingString:@"/same"];
        HJTestRequest *older = [HJTestRequest requestWithUrl:url];
        HJTestRequest *newer = [HJTestRequest requestWithUrl:url];
        older.networkAgent = newer.networkAgent = _downloadAgent;
        older.resumableDownloadPath = newer.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"same"];
        void (^finish)(HJCoreRequest *) = ^(HJCoreRequest *r) { [done fulfill]; };
        [older startWithCompletionBlockWithSuccess:finish failure:finish];
        [self waitForExpectations:@[arrived] timeout:5];
        XCTAssertNotNil([self run:newer]);
        XCTAssertEqual([self resumeFiles].count, 1);
        if (mode == 3) [older stop];
        [self waitForExpectations:@[done] timeout:5];
        if (mode == 3) {
            XCTAssertEqual(older.error.code, NSURLErrorCancelled);
            [self waitFor:0.3];
        }
        XCTAssertEqual(older.error == nil, mode == 1);
        XCTAssertEqual([self resumeFiles].count, 1);
        XCTAssertNil([self run:newer]);
        XCTAssertEqualObjects(server.requests.lastObject.headers[@"range"], @"bytes=200000-");
        XCTAssertTrue([[NSData dataWithContentsOfFile:newer.resumableDownloadPath] isEqualToData:[self numberedFile]]);
        [server stop];
    }
}

/// Before: a download that never got an answer kept an older one from saving what it had
- (void)testNewerDownloadWithoutAnswerKeepsOlderProgress {
    // The same request is started again at once, or another one starts and ends meanwhile, without an answer or with an error
    for (int mode = 0; mode < 3; mode++) {
        HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) {
            if (index == 0) response.duration = 4;
            if (index == 1 && mode < 2) response.delay = 5;
            if (index == 1 && mode == 2) response.statusCode = 503;
        }];
        NSString *url = [server.baseUrl stringByAppendingString:@"/same"];
        HJTestRequest *older = [HJTestRequest requestWithUrl:url];
        HJTestRequest *newer = mode == 0 ? older : [HJTestRequest requestWithUrl:url];
        older.networkAgent = newer.networkAgent = _downloadAgent;
        older.resumableDownloadPath = newer.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"kept"];
        XCTestExpectation *received = [self expectationWithDescription:@"a part has arrived"];
        received.assertForOverFulfill = NO;
        older.resumableDownloadProgressBlock = ^(NSProgress *progress) {
            if (progress.completedUnitCount > 100000) [received fulfill];
        };
        [older startWithCompletionBlockWithSuccess:nil failure:nil];
        [self waitForExpectations:@[received] timeout:10];

        if (mode == 0) [older stop];
        if (mode < 2) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [newer stop]; });
        NSError *error = [self run:newer];
        XCTAssertEqual(error.code, mode < 2 ? NSURLErrorCancelled : HJRequestValidationErrorInvalidStatusCode);
        if (mode > 0) [older stop];
        [self waitFor:0.3];
        XCTAssertEqual([self resumeFiles].count, 1, @"mode %d", mode);

        XCTAssertNil([self run:newer]);
        XCTAssertGreaterThan([[server.requests.lastObject.headers[@"range"] substringFromIndex:6] integerValue], 100000, @"mode %d", mode);
        XCTAssertTrue([[NSData dataWithContentsOfFile:newer.resumableDownloadPath] isEqualToData:[self numberedFile]]);
        XCTAssertEqual([self resumeFiles].count, 0);
        [server stop];
    }
}

/// A finished download leaves nothing to continue, also when an older one is stopped after it
- (void)testOlderDownloadSavesNothingAfterNewerOneFinished {
    HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) {
        if (index == 0) response.duration = 4;
    }];
    NSString *url = [server.baseUrl stringByAppendingString:@"/same"];
    HJTestRequest *older = [HJTestRequest requestWithUrl:url];
    HJTestRequest *newer = [HJTestRequest requestWithUrl:url];
    older.networkAgent = newer.networkAgent = _downloadAgent;
    older.resumableDownloadPath = newer.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"finished"];
    XCTestExpectation *received = [self expectationWithDescription:@"a part has arrived"];
    received.assertForOverFulfill = NO;
    older.resumableDownloadProgressBlock = ^(NSProgress *progress) {
        if (progress.completedUnitCount > 100000) [received fulfill];
    };
    [older startWithCompletionBlockWithSuccess:nil failure:nil];
    [self waitForExpectations:@[received] timeout:10];
    XCTAssertNil([self run:newer]);
    [older stop];
    [self waitFor:0.3];
    XCTAssertEqual([self resumeFiles].count, 0);
    XCTAssertTrue([[NSData dataWithContentsOfFile:newer.resumableDownloadPath] isEqualToData:[self numberedFile]]);
    [server stop];
}

/// Before: the resume data stayed after the download and was used for the next one
- (void)testDownloadIsResumedOnce {
    HJTestServer *server = [self brokenServer];
    NSUInteger files = [self resumeFiles].count;
    NSString *path = [_folder stringByAppendingPathComponent:@"file"];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/a"]];
    request.networkAgent = _downloadAgent;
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
    request.networkAgent = _downloadAgent;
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
            request.networkAgent = _downloadAgent;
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
    request.networkAgent = _downloadAgent;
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
    request.networkAgent = _downloadAgent;
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    NSSet *before = [NSSet setWithArray:[self resumeFiles]];
    XCTAssertNotNil([self run:request]);
    NSMutableSet *added = [NSMutableSet setWithArray:[self resumeFiles]];
    [added minusSet:before];
    XCTAssertEqual(added.count, 1);
    NSString *folder = _downloadAgent.resumeFolder;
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
    request.networkAgent = _downloadAgent;
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    __block int failures = 0;
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { XCTFail(); } failure:^(HJCoreRequest *r) { failures++; }];
    [request stop];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(failures == 1); }]);
    XCTAssertNil([self run:request]);
    XCTAssertEqualObjects([NSString stringWithContentsOfFile:request.resumableDownloadPath encoding:NSUTF8StringEncoding error:nil], @"x");
    [server stop];
}

/// [M11] Stopped after its task was made from the resume data, but before it was started: the data stays for the next one.
- (void)testDownloadStoppedBeforeItsTaskStartsKeepsTheResumeData {
    HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) {
        if (index == 0) response.truncateAt = 200000;
    }];
    HJStoppedWithTaskRequest *request = [HJStoppedWithTaskRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/file"]];
    request.networkAgent = _downloadAgent;
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    NSUInteger files = [self resumeFiles].count;
    XCTAssertNotNil([self run:request]);
    XCTAssertEqual([self resumeFiles].count, files + 1);

    request.stopsWithTask = YES;
    XCTAssertEqual([self run:request].code, NSURLErrorCancelled);
    XCTAssertFalse(request.stopsWithTask, @"asked once the task was there");
    XCTAssertTrue([self waitUntil:^{ return (BOOL)([self resumeFiles].count == files + 1); }]);
    XCTAssertEqual(server.requests.count, 1);

    XCTAssertNil([self run:request]);
    XCTAssertNotNil(server.requests.lastObject.headers[@"range"]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:request.resumableDownloadPath], [self numberedFile]);
    [server stop];
}

#pragma mark - Resume data and DNS nodes

- (HJHeaderDownloadRequest *)downloadFromNode:(HJTestServer *)server {
    HJHeaderDownloadRequest *request = [HJHeaderDownloadRequest requestWithUrl:@"http://a.test/file"];
    request.networkAgent = _downloadAgent;
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    request.nodeUrl = [server.baseUrl stringByAppendingString:@"/file"];
    return request;
}

/// Replaces the saved file with the one an earlier version would have left: its name has the whole path, and it has the data
/// of the system only
- (void)saveResumeDataLikeAnEarlierVersion:(NSString *)downloadPath {
    XCTAssertEqual([self resumeFiles].count, 1);
    NSString *path = [_downloadAgent.resumeFolder stringByAppendingPathComponent:[self resumeFiles].firstObject];
    NSDictionary *saved = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:path] options:0 format:NULL error:nil];
    XCTAssertTrue([saved[@"data"] isKindOfClass:NSData.class], @"%@", saved);
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    NSString *name = HJNetworkMD5String([NSString stringWithFormat:@"v3\n%@\n%@", downloadPath, _downloadAgent.source]);
    XCTAssertTrue([saved[@"data"] writeToFile:[_downloadAgent.resumeFolder stringByAppendingPathComponent:name] atomically:YES]);
}

/// Before: the system went on with the old node, and failed as long as that was not there
- (void)testResumeDataBelongsToItsNode {
    for (NSNumber *isOldFormat in @[@NO, @YES]) {
        for (NSNumber *isSameNode in @[@YES, @NO]) {
            void (^breakOff)(int, HJTestServerResponse *) = ^(int index, HJTestServerResponse *response) {
                if (index == 0) response.truncateAt = 200000;
            };
            HJTestServer *first = [self serverWithParts:breakOff];
            HJTestServer *second = [self serverWithParts:^(int index, HJTestServerResponse *response) { }];
            HJHeaderDownloadRequest *request = [self downloadFromNode:first];
            XCTAssertNotNil([self run:request]);
            XCTAssertEqual([self resumeFiles].count, 1);
            if (isOldFormat.boolValue) [self saveResumeDataLikeAnEarlierVersion:request.resumableDownloadPath];
            
            HJTestServer *next = isSameNode.boolValue ? first : second;
            if (!isSameNode.boolValue) [first stop];
            request = [self downloadFromNode:next];
            NSString *name = [NSString stringWithFormat:@"old format %@, same node %@", isOldFormat, isSameNode];
            XCTAssertNil([self run:request], @"%@", name);
            XCTAssertEqualObjects(next.requests.lastObject.headers[@"range"], isSameNode.boolValue ? @"bytes=200000-" : nil, @"%@", name);
            XCTAssertEqualObjects(next.requests.lastObject.headers[@"host"], @"a.test", @"%@", name);
            XCTAssertTrue([[NSData dataWithContentsOfFile:request.resumableDownloadPath] isEqualToData:[self numberedFile]], @"%@", name);
            XCTAssertEqual([self resumeFiles].count, 0, @"%@", name);
            [NSFileManager.defaultManager removeItemAtPath:request.resumableDownloadPath error:nil];
            [first stop];
            [second stop];
        }
    }
}

/// Before: the app crashed, and again with each start of the download, as the file was still there
- (void)testDamagedResumeDataOfAnEarlierVersion {
    HJTestServer *server = [self serverWithParts:^(int index, HJTestServerResponse *response) { }];
    HJTestRequest *request = [HJTestRequest requestWithUrl:[server.baseUrl stringByAppendingString:@"/file"]];
    request.networkAgent = _downloadAgent;
    request.resumableDownloadPath = [_folder stringByAppendingPathComponent:@"file"];
    XCTAssertNil([self run:request]);   // the agent keeps the source, which is a part of the name
    XCTAssertNotNil(_downloadAgent.source);
    NSString *name = HJNetworkMD5String([NSString stringWithFormat:@"v3\n%@\n%@", request.resumableDownloadPath, _downloadAgent.source]);
    NSString *path = [_downloadAgent.resumeFolder stringByAppendingPathComponent:name];
    for (id top in @[@"x", @[@1], @1, @{}]) {
        NSDictionary *archive = @{ @"$archiver": @"NSKeyedArchiver", @"$top": top, @"$objects": @[], @"$version": @100000 };
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:archive format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        XCTAssertTrue([data writeToFile:path atomically:YES]);
        // Without an address the data is tried once, and the system can refuse it
        [NSFileManager.defaultManager removeItemAtPath:request.resumableDownloadPath error:nil];
        if ([self run:request]) XCTAssertNil([self run:request], @"%@", top);
        XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:path], @"%@", top);
        XCTAssertTrue([[NSData dataWithContentsOfFile:request.resumableDownloadPath] isEqualToData:[self numberedFile]], @"%@", top);
    }
    [server stop];
}

/// The system can throw for a damaged archive as well, whatever its policy for failures is
- (void)testChangedBytesInResumeDataOfAnEarlierVersion {
    NSDictionary *info = @{ @"NSURLSessionDownloadURL": @"http://1.2.3.4/f", @"NSURLSessionResumeBytesReceived": @10,
                            @"date": [NSDate dateWithTimeIntervalSince1970:1], @"array": @[@1, @"b"] };
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:info requiringSecureCoding:YES error:nil];
    NSURL *file = [NSURL fileURLWithPath:[_folder stringByAppendingPathComponent:@"new"]], *oldFile = [NSURL fileURLWithPath:[_folder stringByAppendingPathComponent:@"old"]];
    NSData *(^take)(NSData *) = ^(NSData *data) {
        [data writeToURL:oldFile atomically:NO];
        return [[[NSClassFromString(@"HJResumeRecord") alloc] initWithURL:file oldURL:oldFile] takeDataForURL:[NSURL URLWithString:@"http://1.2.3.4/f"]];
    };
    XCTAssertEqualObjects(take(archive), archive);
    
    // The first key of the dictionary, object 2, becomes object 1: the dictionary itself. The system asks it for its hash
    // before it is complete.
    NSMutableData *cycle = [archive mutableCopy];
    NSRange key = [archive rangeOfData:[NSData dataWithBytes:(uint8_t[]){ 0x80, 2 } length:2] options:0 range:NSMakeRange(0, archive.length)];
    XCTAssertNotEqual(key.location, NSNotFound);
    if (key.location == NSNotFound) return;
    [cycle replaceBytesInRange:key withBytes:(uint8_t[]){ 0x80, 1 }];
    XCTAssertNoThrow(take(cycle));
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:oldFile.path]);
    
    uint32_t seed = 7;
    for (int i = 0; i < 6000; i++) {
        @autoreleasepool {
            NSMutableData *changed = [archive mutableCopy];
            for (int count = i % 3; count >= 0; count--) {
                seed = seed * 1664525 + 1013904223;
                uint32_t position = (seed >> 8) % changed.length;
                seed = seed * 1664525 + 1013904223;
                ((uint8_t *)changed.mutableBytes)[position] = (uint8_t)(seed >> 16);
            }
            XCTAssertNoThrow(take(changed), @"%d", i);
            XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:oldFile.path], @"%d", i);
        }
    }
}

/// Before: the name was made from the whole path, which changes when the system moves the sandbox
- (void)testNameOfTheResumeData {
    NSString *inside = [_folder stringByAppendingPathComponent:@"file"], *outside = @"/tmp/hjnetwork/file";
    NSString *(^nameOf)(NSString *) = ^(NSString *path) { return [self->_downloadAgent resumeDataUrlForDownloadPath:path source:@"s"].lastPathComponent; };
    // On a device, the temporary directory starts with /private/var and the home directory with /var
    char folder[PATH_MAX], home[PATH_MAX];
    XCTAssertTrue(realpath(_folder.fileSystemRepresentation, folder) && realpath(NSHomeDirectory().fileSystemRepresentation, home));
    XCTAssertTrue([@(folder) hasPrefix:[@(home) stringByAppendingString:@"/"]], @"%s is not in %s", folder, home);
    XCTAssertEqualObjects(nameOf(inside), HJNetworkMD5String([NSString stringWithFormat:@"v4\n%@\ns", HJPathInSandbox(inside, NSHomeDirectory())]));
    XCTAssertEqualObjects(nameOf(outside), HJNetworkMD5String([NSString stringWithFormat:@"v4\n%@\ns", outside]));
    XCTAssertNotEqualObjects(nameOf(inside), nameOf([inside stringByAppendingString:@"2"]));
}

@end
