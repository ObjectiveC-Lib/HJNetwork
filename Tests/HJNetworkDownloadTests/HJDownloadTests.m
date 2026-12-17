//
//  HJDownloadTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJDownload.h>
#import <sys/resource.h>
#import "HJTestServer.h"
#import "HJTestConcurrency.h"

@interface HJDownloadResult : NSObject
@property (nonatomic, strong) NSURLResponse *response;
@property (nonatomic, strong) id object;
@property (nonatomic, strong) NSError *error;
@property (nonatomic, strong) HJDownloadSessionTask *task;
@end
@implementation HJDownloadResult
@end

@interface HJDownloadTests : XCTestCase
@end

@implementation HJDownloadTests {
    HJTestServer *_server;
    HJNetworkConfig *_config;
    HJDownloadSessionManager *_manager;
    NSString *_folder;
    NSString *_target;
    NSString *_cache;
    // What the server does, changed between the requests only
    NSData *_file;
    NSString *_etag;
    NSInteger _status;          // 0: normal
    NSUInteger _truncateAt;
    BOOL _ignoresRange;
    BOOL _omitsContentRange;
    BOOL _endsRangeEarly;
    BOOL _omitsValidator;
    NSString *_lastModified;
    NSUInteger _redirects;
    NSTimeInterval _delay;
}

- (void)setUp {
    self.continueAfterFailure = NO;
    _folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:_folder withIntermediateDirectories:YES attributes:nil error:nil];
    _target = [_folder stringByAppendingPathComponent:@"target.bin"];
    _cache = [_folder stringByAppendingPathComponent:@"cache.tmp"];
    _file = [self dataWithSeed:1 length:300000];
    _etag = @"\"one\"";
    _truncateAt = NSUIntegerMax;
    
    __weak typeof(self) weakSelf = self;
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [weakSelf answer:request];
    }];
    _config = [HJNetworkConfig config];
    _config.baseUrl = _server.baseUrl;
    _manager = [HJDownloadSessionManager manager:_config];
}

- (void)tearDown {
    [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
    [NSFileManager.defaultManager removeItemAtPath:_folder error:nil];
}

- (NSData *)dataWithSeed:(uint32_t)seed length:(NSUInteger)length {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    uint8_t *bytes = data.mutableBytes;
    for (NSUInteger i = 0; i < length; i++) bytes[i] = (uint8_t)((i * 31 + i / 251 + seed * 97) & 0xff);
    return data;
}

- (HJTestServerResponse *)answer:(HJTestServerRequest *)request {
    if ([request.path isEqualToString:@"/json"]) return [HJTestServerResponse JSON:@{ @"ok": @1 }];
    if (_status) {
        HJTestServerResponse *response = [HJTestServerResponse status:_status body:[@"error page" dataUsingEncoding:NSUTF8StringEncoding]];
        response.headers = @{ @"Content-Type": @"text/html" };
        return response;
    }
    if ([request.path isEqualToString:@"/signed"]) {
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{ @"Location": [NSString stringWithFormat:@"/file.bin?signature=%lu", (unsigned long)_redirects++] };
        return response;
    }
    NSMutableDictionary *headers = [@{ @"Content-Type": @"application/octet-stream", @"Accept-Ranges": @"bytes" } mutableCopy];
    headers[@"ETag"] = _etag;
    headers[@"Last-Modified"] = _lastModified;
    NSData *body = _file;
    NSInteger status = 200;
    NSString *range = request.headers[@"range"], *condition = request.headers[@"if-range"];
    if (range && !_ignoresRange && (!condition || [condition isEqualToString:_etag ?: _lastModified])) {
        if (_omitsValidator) headers[@"ETag"] = headers[@"Last-Modified"] = nil;
        NSArray *parts = [[range substringFromIndex:6] componentsSeparatedByString:@"-"];
        NSUInteger start = [parts[0] integerValue];
        if (start >= _file.length) return [HJTestServerResponse status:416 body:nil];
        NSUInteger end = [parts[1] length] ? [parts[1] integerValue] : _file.length - 1;
        if (_endsRangeEarly) end--;
        body = [_file subdataWithRange:NSMakeRange(start, end - start + 1)];
        status = 206;
        if (!_omitsContentRange) headers[@"Content-Range"] = [NSString stringWithFormat:@"bytes %lu-%lu/%lu", start, end, _file.length];
    }
    HJTestServerResponse *response = [HJTestServerResponse status:status body:body];
    response.headers = headers;
    response.truncateAt = _truncateAt;
    response.delay = _delay;
    return response;
}

- (NSURLRequest *)request:(NSString *)path {
    return [NSURLRequest requestWithURL:[NSURL URLWithString:[_server.baseUrl stringByAppendingString:path]]];
}

- (HJDownloadResult *)load:(NSURLRequest *)request target:(NSString *)target cache:(NSString *)cache resume:(BOOL)resume
                     setup:(void (^)(HJDownloadSessionTask *task))setup {
    HJDownloadResult *result = [HJDownloadResult new];
    XCTestExpectation *done = [self expectationWithDescription:@"completion, once"];
    result.task = [_manager downloadTaskBreakPointsWithRequest:request targetPath:target cachePath:cache shouldResume:resume
                                             completionHandler:^(NSURLResponse *response, id object, NSError *error) {
        result.response = response;
        result.object = object;
        result.error = error;
        [done fulfill];
    }];
    if (setup) setup(result.task);
    [result.task resume];
    [self waitForExpectations:@[done] timeout:30];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]]; // a second call fails the test
    return result;
}

- (HJDownloadResult *)load {
    return [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:YES setup:nil];
}

- (BOOL)exists:(NSString *)path {
    return [NSFileManager.defaultManager fileExistsAtPath:path];
}

/// Leaves the first `length` bytes in the cache file
- (void)interruptAt:(NSUInteger)length {
    [NSFileManager.defaultManager removeItemAtPath:_cache error:nil];
    _truncateAt = length;
    HJDownloadResult *result = [self load];
    XCTAssertNotNil(result.error);
    XCTAssertFalse([self exists:_target]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_cache], [_file subdataWithRange:NSMakeRange(0, length)]);
    _truncateAt = NSUIntegerMax;
}

#pragma mark - Download

- (void)testDownload {
    HJDownloadResult *result = [self load];
    XCTAssertNil(result.error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    XCTAssertEqualObjects(result.object, _target);
    XCTAssertFalse([self exists:_cache]);
    XCTAssertEqual(result.task.totalContentLength, 300000);
    XCTAssertEqual(result.task.offsetContentLength, 0);
    XCTAssertEqual(_manager.afDownloadTasks.count, 0);
}

- (void)testDefaultCachePath {
    _truncateAt = 1000;
    XCTAssertNotNil([self load:[self request:@"/file.bin"] target:_target cache:nil resume:YES setup:nil].error);
    _truncateAt = NSUIntegerMax;
    HJDownloadResult *result = [self load:[self request:@"/file.bin"] target:_target cache:nil resume:YES setup:nil];
    XCTAssertEqual(result.task.offsetContentLength, 999);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

- (void)testEmptyFile {
    _file = [NSData data];
    XCTAssertNil([self load].error);
    XCTAssertEqual([NSData dataWithContentsOfFile:_target].length, 0);
    XCTAssertTrue([self exists:_target]);
}

- (void)testDirectoryAsTarget {
    HJDownloadResult *result = [self load:[self request:@"/a/name.zip?x=1"] target:_folder cache:_cache resume:YES setup:nil];
    XCTAssertEqualObjects(result.task.targetPath, [_folder stringByAppendingPathComponent:@"name.zip"]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:result.task.targetPath], _file);
}

/// The URL has no file name: the directory itself must not be replaced
- (void)testDirectoryIsNeverOverwritten {
    NSString *other = [_folder stringByAppendingPathComponent:@"other.txt"];
    [@"keep" writeToFile:other atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *cache = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    for (NSString *path in @[@"/", @""]) {
        [self load:[self request:path] target:_folder cache:cache resume:YES setup:^(HJDownloadSessionTask *task) {
            task.shouldOverwrite = YES;
        }];
        XCTAssertTrue([self exists:other]);
    }
    // the target became a directory while the download was running
    [NSFileManager.defaultManager createDirectoryAtPath:_target withIntermediateDirectories:YES attributes:nil error:nil];
    HJDownloadResult *result = [self load:[self request:@"/x"] target:_folder cache:cache resume:YES setup:^(HJDownloadSessionTask *task) {
        task.targetPath = self->_target;
        task.shouldOverwrite = YES;
    }];
    XCTAssertNotNil(result.error);
    BOOL isDirectory = NO;
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:_target isDirectory:&isDirectory] && isDirectory);
}

- (void)testOverwrite {
    [@"old" writeToFile:_target atomically:YES encoding:NSUTF8StringEncoding error:nil];
    XCTAssertNotNil([self load].error);
    XCTAssertEqualObjects([NSString stringWithContentsOfFile:_target encoding:NSUTF8StringEncoding error:nil], @"old");
    HJDownloadResult *result = [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:YES setup:^(HJDownloadSessionTask *task) {
        task.shouldOverwrite = YES;
    }];
    XCTAssertNil(result.error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

- (void)testMissingTargetDirectory {
    _target = [_folder stringByAppendingPathComponent:@"missing/target.bin"];
    XCTAssertNotNil([self load].error);
}

#pragma mark - Resume

- (void)testResume {
    [self interruptAt:100000];
    HJDownloadResult *result = [self load];
    XCTAssertNil(result.error);
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"range"], @"bytes=99999-");
    XCTAssertEqual(result.task.offsetContentLength, 99999);
    XCTAssertEqual(result.task.totalContentLength, 300000);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    
    // Range counts the bytes that are sent, the file has the decoded ones: no compression
    XCTAssertEqualObjects(_server.requests[0].headers[@"accept-encoding"], @"identity");
}

- (void)testNoResume {
    [self interruptAt:100000];
    HJDownloadResult *result = [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:NO setup:nil];
    XCTAssertNil(_server.requests.lastObject.headers[@"range"]);
    XCTAssertEqual(result.task.offsetContentLength, 0);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

- (void)testServerIgnoresTheRange {
    [self interruptAt:100000];
    _ignoresRange = YES;
    XCTAssertNil([self load].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

/// Half of the old file and half of the new one would be a broken file
- (void)testFileChangedOnTheServer {
    [self interruptAt:100000];
    _file = [self dataWithSeed:2 length:300000];
    _etag = @"\"two\"";
    XCTAssertNil([self load].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

- (void)testRestartsWithoutAStrongValidator {
    _etag = nil;
    [self interruptAt:100000];
    _file = [self dataWithSeed:3 length:500];
    XCTAssertNil([self load].error);
    XCTAssertNil(_server.requests.lastObject.headers[@"range"]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

/// Interrupts the download of `request` and loads it again as `next`. Returns whether the second one continued the file.
- (BOOL)continues:(NSURLRequest *)request as:(NSURLRequest *)next {
    [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    _truncateAt = 100000;
    XCTAssertNotNil([self load:request target:_target cache:_cache resume:YES setup:nil].error);
    _truncateAt = NSUIntegerMax;
    XCTAssertNil([self load:next target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    return _server.requests.lastObject.headers[@"range"] != nil;
}

/// Before: another address after the redirect was an error, and the file was deleted
- (void)testContinuesAfterASignedRedirect {
    XCTAssertTrue([self continues:[self request:@"/signed"] as:[self request:@"/signed"]]);
    XCTAssertEqual(_redirects, 2);
}

/// Before: started from the beginning
- (void)testContinuesWithAnotherDNSNode {
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.useDNS = YES;
    __block NSString *address = _server.baseUrl;
    config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = [address stringByAppendingString:@"/file.bin"];
        node.host = @"files.example.com";
        address = [address stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
        return node;
    };
    [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
    _manager = [HJDownloadSessionManager manager:config];
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://files.example.com/file.bin"]];
    XCTAssertTrue([self continues:request as:request]);
}

- (void)testContinuesWithADateForTheSameRequestOnly {
    _etag = nil;
    _lastModified = @"Wed, 16 Dec 2026 08:00:00 GMT";
    // With a date the URL cache of the system would answer the next download
    NSMutableURLRequest *request = [[self request:@"/file.bin"] mutableCopy];
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    XCTAssertTrue([self continues:request as:request]);
    
    NSMutableURLRequest *other = [request mutableCopy];
    [other setValue:@"Bearer other" forHTTPHeaderField:@"Authorization"];
    XCTAssertFalse([self continues:request as:other]);
    
    [self setCookie:YES];
    XCTAssertFalse([self continues:request as:request]);
    [self setCookie:NO];
}

/// A strong ETag is enough. Before: a cookie or another header started from the beginning
- (void)testContinuesWithAnETagWhateverTheHeaders {
    NSURLRequest *request = [self request:@"/file.bin"];
    NSMutableURLRequest *other = [request mutableCopy];
    [other setValue:@"Bearer new token" forHTTPHeaderField:@"Authorization"];
    XCTAssertTrue([self continues:request as:other]);
    [self setCookie:YES];
    XCTAssertTrue([self continues:request as:request]);
    [self setCookie:NO];
}

/// Servers can leave it out of the answer to If-Range
- (void)testPartWithoutValidator {
    _omitsValidator = YES;
    XCTAssertTrue([self continues:[self request:@"/file.bin"] as:[self request:@"/file.bin"]]);
}

- (void)setCookie:(BOOL)exists {
    NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"session", NSHTTPCookieValue: @"1",
                                                                NSHTTPCookieDomain: @"127.0.0.1", NSHTTPCookiePath: @"/"}];
    NSHTTPCookieStorage *storage = NSHTTPCookieStorage.sharedHTTPCookieStorage;
    exists ? [storage setCookie:cookie] : [storage deleteCookie:cookie];
}

- (void)testRestartsWhenTheSourceChangesEvenWithTheSameETag {
    [self interruptAt:100000];
    _file = [self dataWithSeed:3 length:300000];
    XCTAssertNil([self load:[self request:@"/different.bin"] target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertNil(_server.requests.lastObject.headers[@"range"]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

- (void)testResumedResponseMustReachTheEndOfTheFile {
    [self interruptAt:100000];
    _endsRangeEarly = YES;
    XCTAssertNotNil([self load].error);
    XCTAssertFalse([self exists:_target]);
    XCTAssertFalse([self exists:_cache]);
}

- (void)testPartWithoutContentRange {
    [self interruptAt:100000];
    _omitsContentRange = YES;
    XCTAssertNotNil([self load].error);
    XCTAssertFalse([self exists:_target]);
    XCTAssertNil([self load].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

/// The caller asks for a part: that is what the file gets
- (void)testRangeOfTheCaller {
    NSMutableURLRequest *request = [[self request:@"/file.bin"] mutableCopy];
    [request setValue:@"bytes=100-199" forHTTPHeaderField:@"Range"];
    XCTAssertNil([self load:request target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], [_file subdataWithRange:NSMakeRange(100, 100)]);
}

#pragma mark - Errors

- (void)testErrorStatus {
    _status = 404;
    HJDownloadResult *result = [self load];
    XCTAssertNotNil(result.error);
    XCTAssertNil(result.object);
    XCTAssertEqual(((NSHTTPURLResponse *)result.response).statusCode, 404);
    XCTAssertFalse([self exists:_target]);
    XCTAssertEqualObjects(result.error.userInfo[AFNetworkingOperationFailingURLResponseDataErrorKey], [@"error page" dataUsingEncoding:NSUTF8StringEncoding]);
    
    // a server error in between does not cost the part that is there already
    _status = 0;
    [self interruptAt:100000];
    _status = 503;
    XCTAssertNotNil([self load].error);
    _status = 0;
    result = [self load];
    XCTAssertEqual(result.task.offsetContentLength, 99999);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

- (void)testWriteFailure {
    signal(SIGXFSZ, SIG_IGN);
    struct rlimit old, small;
    getrlimit(RLIMIT_FSIZE, &old);
    small = old;
    small.rlim_cur = 50000;
    setrlimit(RLIMIT_FSIZE, &small);
    HJDownloadResult *result = [self load];
    setrlimit(RLIMIT_FSIZE, &old);
    XCTAssertNotNil(result.error);
    XCTAssertNotEqual(result.error.code, NSURLErrorCancelled, @"the reason, not the cancelled request");
    XCTAssertNil(result.object);
    XCTAssertFalse([self exists:_target]);
    XCTAssertNil([self load].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

- (void)testUnusableCachePath {
    XCTAssertNotNil([self load:[self request:@"/file.bin"] target:_target cache:@"/does/not/exist" resume:YES setup:nil].error);
    XCTAssertFalse([self exists:_target]);
}

- (void)testNoConnection {
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://127.0.0.1:1/x"]];
    XCTAssertEqual([self load:request target:_target cache:_cache resume:YES setup:nil].error.code, NSURLErrorCannotConnectToHost);
    XCTAssertFalse([self exists:_target]);
}

/// The answer is not a NSHTTPURLResponse
- (void)testFileURL {
    NSString *source = [_folder stringByAppendingPathComponent:@"source.bin"];
    [_file writeToFile:source atomically:YES];
    XCTAssertNil([self load:[NSURLRequest requestWithURL:[NSURL fileURLWithPath:source]] target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

#pragma mark - Task

/// -[HJDownloadSessionTask resume] was not called
- (void)testResumingTheSessionTask {
    XCTestExpectation *done = [self expectationWithDescription:@"done"];
    HJDownloadSessionTask *task = [_manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"] targetPath:_target cachePath:_cache
                                                                  shouldResume:YES completionHandler:^(NSURLResponse *response, id object, NSError *error) {
        XCTAssertNil(error);
        [done fulfill];
    }];
    XCTAssertEqualObjects([_manager.afDownloadTasks valueForKey:@"targetPath"], @[_target]);
    [task.task resume];
    [self waitForExpectations:@[done] timeout:30];
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

- (void)testCancel {
    for (NSNumber *deletes in @[@NO, @YES]) {
        [self interruptAt:1000];
        _delay = 0.5;
        HJDownloadResult *result = [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:YES setup:^(HJDownloadSessionTask *task) {
            task.deleteTempFileOnCancel = deletes.boolValue;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{ [task.task cancel]; });
        }];
        _delay = 0;
        XCTAssertEqual(result.error.code, NSURLErrorCancelled);
        XCTAssertEqual([self exists:_cache], !deletes.boolValue);
        XCTAssertFalse([self exists:_target]);
    }
}

- (void)testProgress {
    [self interruptAt:100000];
    __weak id weakObject = nil;
    NSMutableArray<NSArray *> *calls = [NSMutableArray array];
    static char key;
    @autoreleasepool {
        NSObject *object = [NSObject new];
        weakObject = object;
        [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:YES setup:^(HJDownloadSessionTask *task) {
            // only the task keeps the queue
            dispatch_queue_t queue = dispatch_queue_create("progress", DISPATCH_QUEUE_SERIAL);
            dispatch_queue_set_specific(queue, &key, &key, NULL);
            task.progressiveDownloadCallbackQueue = queue;
            [task setProgressiveDownloadProgressBlock:^(HJDownloadSessionTask *same, NSInteger bytes, long long total, long long expected, long long totalForFile, long long expectedForFile) {
                (void)object;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-retain-cycles" // on purpose: the download has to end it
                (void)task;
#pragma clang diagnostic pop
                @synchronized (calls) {
                    [calls addObject:@[@(dispatch_get_specific(&key) != NULL), @(bytes), @(total), @(expected), @(totalForFile), @(expectedForFile)]];
                }
            }];
        }];
    }
    for (int i = 0; i < 40 && weakObject; i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    XCTAssertNil(weakObject);
    long long sum = 0;
    @synchronized (calls) {
        XCTAssertGreaterThan(calls.count, 0);
        for (NSArray<NSNumber *> *call in calls) {
            sum += call[1].longLongValue;
            XCTAssertEqualObjects(call, (@[@YES, call[1], @(sum), @200001, @(sum + 99999), @300000]));
        }
    }
    XCTAssertEqual(sum, 200001);
}

#pragma mark - Manager

/// Requests that are not downloads
- (void)testPlainRequest {
    XCTestExpectation *done = [self expectationWithDescription:@"done"];
    [_manager GET:@"/json" parameters:nil headers:nil progress:nil success:^(NSURLSessionDataTask *task, id object) {
        XCTAssertEqualObjects(object, @{ @"ok": @1 });
        [done fulfill];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        XCTFail(@"%@", error);
        [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:30];
}

- (void)testOtherWaysToCreateAManager {
    _config.securityPolicy = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModePublicKey withPinnedCertificates:[NSSet set]];
    for (HJDownloadSessionManager *(^create)(void) in @[^{ return [HJDownloadSessionManager manager]; },
                                                        ^{ return [HJDownloadSessionManager manager:nil]; },
                                                        ^{ return [HJDownloadSessionManager manager:self->_config]; },
                                                        ^{ return [self->_manager copy]; }]) {
        [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
        XCTAssertNoThrow(self->_manager = create());
        XCTAssertNotNil(_manager.securityPolicy);
        XCTAssertNil([self load].error);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
        [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    }
}

/// The new session counts its tasks from 1 again
- (void)testResetSession {
    _delay = 0.4;
    for (NSNumber *cancel in @[@YES, @NO]) {
        NSMutableArray *order = [NSMutableArray array], *paths = [NSMutableArray array];
        NSMutableDictionary *errors = [NSMutableDictionary dictionary]; // on the main thread
        XCTestExpectation *done = [self expectationWithDescription:@"each download, once"];
        done.expectedFulfillmentCount = 4;
        for (int i = 0; i < 4; i++) {
            if (i == 2) [_manager invalidateSessionCancelingTasks:cancel.boolValue resetSession:YES];
            NSString *path = [_folder stringByAppendingFormat:@"/%@-%d", cancel, i];
            HJDownloadSessionTask *task = [_manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"] targetPath:path cachePath:nil shouldResume:NO
                                                                     completionHandler:^(NSURLResponse *response, id object, NSError *error) {
                XCTAssertNil(errors[path]);
                errors[path] = error ?: (id)object;
                [done fulfill];
            }];
            [order addObject:task];
            [paths addObject:path];
            [task resume];
        }
        if (!cancel.boolValue) XCTAssertEqualObjects(_manager.afDownloadTasks, order, @"in the order of their creation");
        [self waitForExpectations:@[done] timeout:30];
        for (int i = 0; i < 4; i++) {
            if (i < 2 && cancel.boolValue) {
                XCTAssertEqual([errors[paths[i]] code], NSURLErrorCancelled);
                XCTAssertFalse([self exists:paths[i]]);
            } else {
                XCTAssertEqualObjects(errors[paths[i]], paths[i]);
                XCTAssertEqualObjects([NSData dataWithContentsOfFile:paths[i]], _file);
            }
        }
        XCTAssertEqual(_manager.afDownloadTasks.count, 0);
    }
}

- (void)testResetSessionWhileOtherThreadsStartDownloads {
    _file = [self dataWithSeed:2 length:1000];
    HJDownloadSessionManager *manager = _manager;
    NSURLRequest *request = [self request:@"/file.bin"];
    NSString *folder = _folder;
    dispatch_group_t group = dispatch_group_create();
    HJTestConcurrently(200, ^(size_t i) {
        if (i % 4 == 0) {
            [manager invalidateSessionCancelingTasks:i % 8 == 0 resetSession:YES];
            return;
        }
        dispatch_group_enter(group);
        NSString *path = [folder stringByAppendingFormat:@"/%zu", i];
        [[manager downloadTaskBreakPointsWithRequest:request targetPath:path cachePath:nil shouldResume:NO
                                   completionHandler:^(NSURLResponse *response, id object, NSError *error) {
            if (error.code != NSURLErrorCancelled) XCTAssertEqualObjects(object, path, @"%@", error);
            dispatch_group_leave(group);
        }] resume];
    });
    XCTestExpectation *done = [self expectationWithDescription:@"every download ends"];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{ [done fulfill]; });
    [self waitForExpectations:@[done] timeout:30];
    XCTAssertEqual(manager.afDownloadTasks.count, 0);
}

/// A download that is never started keeps its file until it is cancelled
- (void)testCancelBeforeStart {
    XCTestExpectation *done = [self expectationWithDescription:@"cancelled, once"];
    HJDownloadSessionTask *task = [_manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"] targetPath:_target cachePath:_cache shouldResume:YES
                                                             completionHandler:^(NSURLResponse *response, id object, NSError *error) {
        XCTAssertEqual(error.code, NSURLErrorCancelled);
        XCTAssertNil(object);
        [done fulfill];
    }];
    XCTAssertEqualObjects(_manager.afDownloadTasks, @[task]);
    [task.task cancel];
    [self waitForExpectations:@[done] timeout:30];
    XCTAssertEqual(_manager.afDownloadTasks.count, 0);
    
    [self interruptAt:1000]; // the next one uses cachePath again
    XCTAssertTrue([self exists:_cache]);
}

- (void)testDNS {
    NSString *base = _server.baseUrl;
    __block NSString *address = nil;
    _config.useDNS = YES;
    _config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = address ?: [url stringByReplacingOccurrencesOfString:@"http://a.test" withString:base];
        node.host = @"a.test";
        return node;
    };
    XCTAssertNil([self load:[NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/f"]] target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"a.test");
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    
    // The Host header of the caller wins, as in the other managers
    NSMutableURLRequest *own = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/f"]];
    [own setValue:@"own.test" forHTTPHeaderField:@"Host"];
    [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    XCTAssertNil([self load:own target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], @"own.test");
    
    address = @"http://["; // unusable: the original URL is used
    [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    XCTAssertNil([self load].error);
}

/// Two downloads must not write to the same cache file
- (void)testSameTargetTwice {
    _delay = 0.2;
    NSMutableArray *all = [NSMutableArray array];
    for (int i = 0; i < 3; i++) {
        XCTestExpectation *done = [self expectationWithDescription:@"done"];
        [all addObject:done];
        HJDownloadSessionTask *task = [_manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"] targetPath:_target cachePath:_cache
                                                                      shouldResume:YES completionHandler:^(NSURLResponse *response, id object, NSError *error) {
            XCTAssertNil(error);
            XCTAssertEqualObjects([NSData dataWithContentsOfFile:self->_target], self->_file);
            [done fulfill];
        }];
        task.shouldOverwrite = YES;
        [task resume];
    }
    [self waitForExpectations:all timeout:30];
    XCTAssertEqualObjects([NSFileManager.defaultManager contentsOfDirectoryAtPath:_folder error:nil], @[@"target.bin"]);
}

- (void)testConcurrentDownloads {
    _file = [self dataWithSeed:5 length:20000];
    HJDownloadSessionManager *manager = _manager;
    dispatch_group_t group = dispatch_group_create();
    HJTestConcurrently(60, ^(size_t i) {
        dispatch_group_enter(group);
        NSString *name = [NSString stringWithFormat:@"%zu", i];
        HJDownloadSessionTask *task = [manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"]
                                                                       targetPath:[self->_folder stringByAppendingPathComponent:name]
                                                                        cachePath:nil shouldResume:YES
                                                                completionHandler:^(NSURLResponse *response, id object, NSError *error) {
            XCTAssertEqual(error.code, i % 5 ? 0 : NSURLErrorCancelled);
            dispatch_group_leave(group);
        }];
        (void)manager.afDownloadTasks.count;
        [task resume];
        if (i % 5 == 0) [task.task cancel];
    });
    XCTestExpectation *done = [self expectationWithDescription:@"all"];
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{ [done fulfill]; });
    [self waitForExpectations:@[done] timeout:30];
    XCTAssertEqual(manager.afDownloadTasks.count, 0);
    for (int i = 0; i < 60; i++) {
        NSData *data = [NSData dataWithContentsOfFile:[_folder stringByAppendingPathComponent:@(i).stringValue]];
        XCTAssertEqualObjects(data, i % 5 ? _file : nil);
    }
}

- (void)testRelease {
    __weak HJDownloadSessionManager *weakManager = nil;
    __weak HJDownloadSessionTask *weakTask = nil;
    @autoreleasepool {
        _manager = [HJDownloadSessionManager manager:_config];
        HJDownloadResult *result = [self load];
        weakManager = _manager;
        weakTask = result.task;
        [_manager invalidateSessionCancelingTasks:NO resetSession:NO];
        _manager = nil;
    }
    for (int i = 0; i < 60 && (weakManager || weakTask); i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    XCTAssertNil(weakManager);
    XCTAssertNil(weakTask);
}

@end
