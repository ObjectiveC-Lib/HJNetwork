//
//  HJDownloadTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJDownload.h>
#import <sys/resource.h>
#import "HJTestServer.h"
#import "HJTestURLCache.h"
#import "../../HJNetwork/Common/Internal/HJDownloadFileReservation.h"  // internal
#import "HJTestConcurrency.h"
#import <objc/runtime.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <sys/file.h>

@interface HJDownloadResult : NSObject
@property (nonatomic, strong) NSURLResponse *response;
@property (nonatomic, strong) id object;
@property (nonatomic, strong) NSError *error;
@property (nonatomic, strong) HJDownloadSessionTask *task;
@end
@implementation HJDownloadResult
@end

@interface HJDownloadSessionTask (Tests)
- (instancetype)initPrivate;
- (BOOL)prepareForResponse:(NSURLResponse *)response;
- (BOOL)writeData:(NSData *)data;
- (NSError *)finishWithError:(NSError *)error;
- (BOOL)replaceTarget:(NSString *)targetPath withFile:(NSString *)path error:(NSError **)error;
- (NSURLRequest *)requestForRedirect:(NSURLRequest *)request;
@property (nonatomic, copy, readonly) NSString *resource;
@end

@interface NSObject (HJDownloadFileReservation)
- (void)releaseFiles;
@end

/// Fails to create a task for a reason of its own
@interface HJThrowingDownloadManager : HJDownloadSessionManager
@property (nonatomic, copy) NSString *exceptionName;
@end
@implementation HJThrowingDownloadManager
- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                               uploadProgress:(void (^)(NSProgress *))uploadProgress
                             downloadProgress:(void (^)(NSProgress *))downloadProgress
                            completionHandler:(void (^)(NSURLResponse *, id, NSError *))completionHandler {
    [NSException raise:self.exceptionName format:@"the caller's fault"];
    return nil;
}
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
    NSData *_errorBody;
    NSUInteger _truncateAt;
    BOOL _ignoresRange;
    BOOL _omitsContentRange;
    BOOL _endsRangeEarly;
    BOOL _omitsValidator;
    NSString *_lastModified;
    NSString *_date;
    NSString *_location;        // of /redirect
    NSUInteger _redirects;
    NSTimeInterval _delay;
}

- (void)setUp {
    self.continueAfterFailure = NO;
    _folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:_folder withIntermediateDirectories:YES attributes:nil error:nil];
    _folder = _folder.stringByStandardizingPath;    // on a device, without /private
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
    _manager.signedRedirectDomains = @[@"127.0.0.1"];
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
        HJTestServerResponse *response = [HJTestServerResponse status:_status body:_errorBody ?: [@"error page" dataUsingEncoding:NSUTF8StringEncoding]];
        response.headers = @{ @"Content-Type": @"text/html" };
        return response;
    }
    if ([request.path isEqualToString:@"/signed"]) {
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{ @"Location": [NSString stringWithFormat:@"/file.bin?OSSAccessKeyId=a&Expires=%lu&Signature=b", (unsigned long)_redirects++] };
        return response;
    }
    if ([request.path isEqualToString:@"/redirect"]) {
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{ @"Location": _location };
        return response;
    }
    NSMutableDictionary *headers = [@{ @"Content-Type": @"application/octet-stream", @"Accept-Ranges": @"bytes" } mutableCopy];
    headers[@"ETag"] = _etag;
    headers[@"Last-Modified"] = _lastModified;
    headers[@"Date"] = _date;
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

- (void)testResponseCancellationKeepsPartialFile {
    [self interruptAt:10000];
    NSData *partial = [NSData dataWithContentsOfFile:_cache];
    _ignoresRange = YES;
    [_manager setDataTaskDidReceiveResponseBlock:^NSURLSessionResponseDisposition(NSURLSession *session, NSURLSessionDataTask *task, NSURLResponse *response) {
        return NSURLSessionResponseCancel;
    }];
    HJDownloadResult *result = [self load];
    XCTAssertEqualObjects(result.error.domain, NSURLErrorDomain);
    XCTAssertEqual(result.error.code, NSURLErrorCancelled);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_cache], partial);
    XCTAssertEqual(_manager.afDownloadTasks.count, 0);
}

- (void)testTaskConversionFailsAndReleasesFiles {
    [_manager setDataTaskDidReceiveResponseBlock:^NSURLSessionResponseDisposition(NSURLSession *session, NSURLSessionDataTask *task, NSURLResponse *response) {
        return NSURLSessionResponseBecomeDownload;
    }];
    HJDownloadResult *result = [self load];
    XCTAssertNil(result.object);
    XCTAssertEqualObjects(result.error.domain, HJDownloadErrorDomain);
    XCTAssertEqual(result.error.code, HJDownloadSessionTaskErrorOther);
    XCTAssertFalse([self exists:_target]);
    XCTAssertEqual(_manager.afDownloadTasks.count, 0);

    [_manager setDataTaskDidReceiveResponseBlock:nil];
    HJDownloadResult *retry = [self load];
    XCTAssertNil(retry.error);
    XCTAssertEqualObjects(retry.task.cachePath, _cache);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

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
    _date = @"Wed, 16 Dec 2026 08:00:01 GMT";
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

/// Without a strong ETag only the same request is continued, and Cache-Control is a part of it
- (void)testCacheControlWithADateOrATag {
    NSMutableURLRequest *request = [[self request:@"/file.bin"] mutableCopy];
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [request setValue:@"max-age=60" forHTTPHeaderField:@"Cache-Control"];
    NSMutableURLRequest *other = [request mutableCopy];
    [other setValue:@"max-age=120" forHTTPHeaderField:@"Cache-Control"];
    XCTAssertTrue([self continues:request as:other]);
    _etag = nil;
    _lastModified = @"Wed, 16 Dec 2026 08:00:00 GMT";
    _date = @"Wed, 16 Dec 2026 09:00:00 GMT";
    XCTAssertTrue([self continues:request as:request]);
    XCTAssertFalse([self continues:request as:other]);
}

/// It could be a part of another file: not every server compares If-Range
- (void)testPartWithoutValidator {
    [self interruptAt:100000];
    _omitsValidator = YES;
    XCTAssertNotNil([self load].error);
    XCTAssertFalse([self exists:_target]);
    XCTAssertFalse([self exists:_cache]);
    XCTAssertNil([self load].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

/// A server that has compared the date can leave it out. Before: an error, each time
- (void)testPartWithoutTheDate {
    NSMutableURLRequest *request = [[self request:@"/file.bin"] mutableCopy];
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    _etag = nil;
    _lastModified = @"Wed, 16 Dec 2026 08:00:00 GMT";
    _date = @"Wed, 16 Dec 2026 09:00:00 GMT";
    _omitsValidator = YES;
    XCTAssertTrue([self continues:request as:request]);

    // Another length, another date or an ETag show that it is another file. This server does not compare If-Range.
    for (int i = 0; i < 3; i++) {
        __block BOOL hasChanged = NO;
        HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *received) {
            NSUInteger start = hasChanged && received.headers[@"range"] ? 99999 : 0, length = hasChanged && i == 0 ? 300001 : 300000;
            HJTestServerResponse *response = [HJTestServerResponse status:start ? 206 : 200 body:[NSMutableData dataWithLength:length - start]];
            NSMutableDictionary *headers = [@{ @"Content-Type": @"application/octet-stream", @"Date": @"Wed, 16 Dec 2026 09:00:00 GMT" } mutableCopy];
            if (!start) headers[@"Last-Modified"] = @"Wed, 16 Dec 2026 08:00:00 GMT";
            if (start && i == 1) headers[@"Last-Modified"] = @"Wed, 16 Dec 2026 08:30:00 GMT";
            if (start && i == 2) headers[@"ETag"] = @"\"new\"";
            if (start) headers[@"Content-Range"] = [NSString stringWithFormat:@"bytes %lu-%lu/%lu", (unsigned long)start, (unsigned long)length - 1, (unsigned long)length];
            response.headers = headers;
            if (!hasChanged) response.truncateAt = 100000;
            return response;
        }];
        NSMutableURLRequest *other = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:@"/file.bin"]]];
        other.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
        XCTAssertNotNil([self load:other target:_target cache:_cache resume:YES setup:nil].error);
        hasChanged = YES;
        XCTAssertNotNil([self load:other target:_target cache:_cache resume:YES setup:nil].error, @"%d", i);
        XCTAssertNotNil(server.requests.lastObject.headers[@"range"]);
        XCTAssertFalse([self exists:_target]);
        XCTAssertFalse([self exists:_cache]);
        [server stop];
    }
}

/// The same ETag, but the length shows that it is another file
- (void)testPartOfAFileWithAnotherLength {
    [self interruptAt:100000];
    _file = [self dataWithSeed:2 length:300001];
    XCTAssertNotNil([self load].error);
    XCTAssertFalse([self exists:_target]);
    XCTAssertNil([self load].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

/// Interrupts a download that is redirected to `first`, and loads it again when it is redirected to `second`.
/// The content is other then, the ETag is not: YES if the download has started from the beginning.
- (BOOL)restartsFrom:(NSString *)first to:(NSString *)second {
    [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    [NSFileManager.defaultManager removeItemAtPath:_cache error:nil];
    _file = [self dataWithSeed:1 length:300000];
    NSURLRequest *request = [self request:@"/redirect"];
    _location = first;
    _truncateAt = 100000;
    XCTAssertNotNil([self load:request target:_target cache:_cache resume:YES setup:nil].error);
    _truncateAt = NSUIntegerMax;
    _location = second;
    NSData *old = _file;
    _file = [self dataWithSeed:2 length:300000];
    HJDownloadResult *result = [self load:request target:_target cache:_cache resume:YES setup:nil];
    XCTAssertNil(result.error);
    HJTestServerRequest *last = _server.requests.lastObject;
    XCTAssertEqual(last.headers[@"range"] == nil, last.headers[@"if-range"] == nil);
    BOOL isRestarted = last.headers[@"range"] == nil;
    XCTAssertEqual(result.task.offsetContentLength, isRestarted ? 0 : 99999);
    NSMutableData *expected = [NSMutableData data];
    if (!isRestarted) [expected appendData:[old subdataWithRange:NSMakeRange(0, 99999)]];
    [expected appendData:[_file subdataWithRange:NSMakeRange(expected.length, _file.length - expected.length)]];
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], expected);
    return isRestarted;
}

/// Before: half of one file and half of the other, and a success
- (void)testRestartsWhenTheRedirectLeadsToAnotherResource {
    XCTAssertTrue([self restartsFrom:@"/v1.bin" to:@"/v2.bin"]);
    XCTAssertTrue([self restartsFrom:@"/file?id=1&OSSAccessKeyId=a&Expires=1&Signature=a" to:@"/file?id=2&OSSAccessKeyId=a&Expires=1&Signature=a"]);
    XCTAssertTrue([self restartsFrom:@"/file?x-oss-process=a&OSSAccessKeyId=a&Expires=1&Signature=a"
                                  to:@"/file?x-oss-process=b&OSSAccessKeyId=a&Expires=1&Signature=a"]);
    // Without all the others these names can mean anything
    for (NSString *name in @[@"policy", @"signature", @"expires", @"sv", @"X-Amz-Date", @"q-ak"]) {
        XCTAssertTrue(([self restartsFrom:[NSString stringWithFormat:@"/file?%@=1", name] to:[NSString stringWithFormat:@"/file?%@=2", name]]), @"%@", name);
    }
    XCTAssertTrue([self restartsFrom:@"/file?Expires=1&Signature=a" to:@"/file?Expires=1&Signature=b"]);
    // Of another format than the signature
    XCTAssertTrue([self restartsFrom:@"/file?policy=1&OSSAccessKeyId=a&Expires=1&Signature=a" to:@"/file?policy=2&OSSAccessKeyId=a&Expires=1&Signature=a"]);
    // Through another address
    XCTAssertTrue([self restartsFrom:@"/signed" to:@"/v2.bin"]);
}

/// Only the clouds themselves and the registered domains. Before: any server with these names
- (void)testSignatureOfAnUnknownServer {
    NSString *first = @"/f?OSSAccessKeyId=a&Expires=1&Signature=a", *second = @"/f?OSSAccessKeyId=b&Expires=2&Signature=b";
    for (NSArray *domains in @[@[], @[@"example.com"], @[@"", @"7.0.0.1"]]) {
        _manager.signedRedirectDomains = domains.count > 0 ? domains : nil;
        XCTAssertTrue([self restartsFrom:first to:second], @"%@", domains);
    }
    _manager.signedRedirectDomains = @[@"127.0.0.1"];
    XCTAssertFalse([self restartsFrom:first to:second]);
    XCTAssertEqualObjects(((HJDownloadSessionManager *)[_manager copy]).signedRedirectDomains, @[@"127.0.0.1"]);
}

/// The addresses of the clouds can't be reached in a test
- (void)testSignatureOfTheClouds {
    NSString *oss = @"OSSAccessKeyId=%d&Expires=%d&Signature=%d", *amazon = @"AWSAccessKeyId=%d&Expires=%d&Signature=%d";
    for (NSArray *item in @[@[@"https://b.oss-cn-hangzhou.aliyuncs.com/f?", oss, @YES], @[@"https://b.S3.amazonaws.com/f?", amazon, @YES],
                            @[@"https://b.s3.amazonaws.com/f?", oss, @NO], @[@"https://b.oss-cn-hangzhou.aliyuncs.com/f?", amazon, @NO],
                            @[@"https://notaliyuncs.com/f?", oss, @NO], @[@"https://aliyuncs.com.example.com/f?", oss, @NO]]) {
        NSString *(^identity)(int) = ^(int i) {
            NSString *query = [NSString stringWithFormat:item[1], i, i, i];
            HJDownloadSessionTask *task = [[HJDownloadSessionTask alloc] initPrivate];
            NSURL *url = [NSURL URLWithString:[item[0] stringByAppendingString:query]];
            [task requestForRedirect:[NSURLRequest requestWithURL:url]];
            return task.resource;
        };
        XCTAssertNotNil(identity(1));
        XCTAssertEqual([identity(1) isEqualToString:identity(2)], [item[2] boolValue], @"%@", item);
    }
}

- (void)testContinuesWithEverySignature {
    for (NSArray<NSString *> *pair in @[
        @[@"/f?id=1", @"/f?id=1"],
        @[@"/f?id=1&X-Amz-Algorithm=A&X-Amz-Credential=c&X-Amz-Date=1&X-Amz-Expires=9&X-Amz-SignedHeaders=host&X-Amz-Signature=a",
          @"/f?id=1&X-Amz-Algorithm=A&X-Amz-Credential=d&X-Amz-Date=2&X-Amz-Expires=9&X-Amz-SignedHeaders=host&X-Amz-Signature=b&X-Amz-Security-Token=t"],
        @[@"/f?AWSAccessKeyId=a&Expires=1&Signature=a", @"/f?AWSAccessKeyId=a&Expires=2&Signature=b"],
        @[@"/f?Expires=1&Signature=a&Key-Pair-Id=k", @"/f?Expires=2&Signature=b&Key-Pair-Id=k"],
        @[@"/f?Policy=1&Signature=a&Key-Pair-Id=k", @"/f?Policy=2&Signature=b&Key-Pair-Id=k"],
        @[@"/f?X-Goog-Algorithm=A&X-Goog-Credential=c&X-Goog-Date=1&X-Goog-Expires=9&X-Goog-SignedHeaders=host&X-Goog-Signature=a",
          @"/f?X-Goog-Algorithm=A&X-Goog-Credential=c&X-Goog-Date=2&X-Goog-Expires=9&X-Goog-SignedHeaders=host&X-Goog-Signature=b"],
        @[@"/f?GoogleAccessId=a&Expires=1&Signature=a", @"/f?GoogleAccessId=a&Expires=2&Signature=b"],
        @[@"/f?x-oss-signature-version=4&x-oss-credential=c&x-oss-date=1&x-oss-expires=9&x-oss-signature=a",
          @"/f?x-oss-signature-version=4&x-oss-credential=c&x-oss-date=2&x-oss-expires=9&x-oss-signature=b"],
        @[@"/f?Expires=1&OSSAccessKeyId=a&Signature=a%2Bb", @"/f?Expires=2&OSSAccessKeyId=b&Signature=c%2Bd&security-token=t"],
        @[@"/f?q-sign-algorithm=sha1&q-ak=a&q-sign-time=1&q-key-time=1&q-header-list=host&q-url-param-list=&q-signature=a",
          @"/f?q-sign-algorithm=sha1&q-ak=a&q-sign-time=2&q-key-time=2&q-header-list=host&q-url-param-list=&q-signature=b"],
        @[@"/f?sv=1&sr=b&sp=r&se=1&sig=a", @"/f?sv=1&sr=b&sp=r&se=2&sig=b"],
        @[@"/signed", @"/signed"],
    ]) {
        XCTAssertFalse([self restartsFrom:pair[0] to:pair[1]], @"%@", pair);
    }
}

/// The address itself has the file now, or has no longer
- (void)testRestartsWhenARedirectAppearsOrDisappears {
    _location = @"/file.bin";
    __block BOOL isRedirected = NO;
    __weak typeof(self) weakSelf = self;
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        if (!isRedirected || ![request.path isEqualToString:@"/start"]) return [weakSelf answer:request];
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{ @"Location": @"/file.bin" };
        return response;
    }];
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:@"/start"]]];
    for (NSNumber *value in @[@YES, @NO]) {
        [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
        isRedirected = !value.boolValue;
        _truncateAt = 100000;
        XCTAssertNotNil([self load:request target:_target cache:_cache resume:YES setup:nil].error);
        _truncateAt = NSUIntegerMax;
        isRedirected = value.boolValue;
        XCTAssertNil([self load:request target:_target cache:_cache resume:YES setup:nil].error);
        XCTAssertNil(server.requests.lastObject.headers[@"range"]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    }
    [server stop];
}

/// The block of AFNetworking is still asked, and can stop the redirect
- (void)testRedirectBlock {
    _location = @"/file.bin";
    __block int count = 0;
    [_manager setTaskWillPerformHTTPRedirectionBlock:^NSURLRequest *(NSURLSession *session, NSURLSessionTask *task, NSURLResponse *response, NSURLRequest *request) {
        return ++count == 1 ? request : nil;
    }];
    XCTAssertNil([self load:[self request:@"/redirect"] target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    XCTAssertNotNil([self load:[self request:@"/redirect"] target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertEqual(count, 2);
    XCTAssertFalse([self exists:_target]);
}

/// The file can change twice within a second, and a weak ETag says that the bytes can be different
- (void)testDateThatDoesNotIdentifyTheContent {
    NSString *modified = @"Wed, 16 Dec 2026 08:00:00 GMT", *later = @"Wed, 16 Dec 2026 09:00:00 GMT";
    NSMutableURLRequest *request = [[self request:@"/file.bin"] mutableCopy];
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    for (NSArray *values in @[@[modified, NSNull.null], @[NSNull.null, NSNull.null], @[@"not a date", NSNull.null], @[later, @"W/\"weak\""]]) {
        _lastModified = modified;
        _date = values[0] == NSNull.null ? nil : values[0];
        _etag = values[1] == NSNull.null ? nil : values[1];
        XCTAssertFalse([self continues:request as:request], @"%@", values);
    }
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

- (void)testErrorStatusKeepsOnlyTheFirst64KiB {
    _status = 503;
    _errorBody = [self dataWithSeed:1 length:128 * 1024];
    HJDownloadResult *result = [self load];
    XCTAssertEqual(((NSHTTPURLResponse *)result.response).statusCode, 503);
    XCTAssertNotNil(result.error);
    XCTAssertNil(result.object);
    XCTAssertEqualObjects(result.error.userInfo[AFNetworkingOperationFailingURLResponseDataErrorKey],
                          [_errorBody subdataWithRange:NSMakeRange(0, 64 * 1024)]);
    XCTAssertFalse([self exists:_target]);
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

#pragma mark - The same incomplete file

/// Two downloads that are created before the file exists, and get their answers at the same time
- (void)checkDownloadsWithFiles:(NSArray<NSString *> *)files {
    NSURL *url = [NSURL URLWithString:@"http://127.0.0.1/file"];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/1.1"
                                                            headerFields:@{ @"Content-Length": @"1000" }];
    NSMutableArray<HJDownloadSessionTask *> *tasks = [NSMutableArray array];
    for (int i = 0; i < 2; i++) {
        NSString *target = [_folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        [tasks addObject:[_manager downloadTaskBreakPointsWithRequest:[NSURLRequest requestWithURL:url] targetPath:target
                                                            cachePath:files[i] shouldResume:NO completionHandler:nil]];
    }
    NSData *first = [self dataWithSeed:1 length:1000], *second = [self dataWithSeed:2 length:1000];
    XCTAssertTrue([tasks[0] prepareForResponse:response]);
    XCTAssertTrue([tasks[0] writeData:[first subdataWithRange:NSMakeRange(0, 500)]]);
    XCTAssertTrue([tasks[1] deleteTempFileWithError:nil]);
    XCTAssertTrue([self exists:files[0]], @"the file of the first one");
    XCTAssertTrue([tasks[1] prepareForResponse:response], @"%@ %@", files, [tasks[1] valueForKey:@"fileError"]);
    XCTAssertTrue([tasks[0] writeData:[first subdataWithRange:NSMakeRange(500, 500)]]);
    XCTAssertNil([tasks[0] finishWithError:nil]);
    XCTAssertTrue([tasks[1] writeData:second]);
    XCTAssertNil([tasks[1] finishWithError:nil]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:tasks[0].targetPath], first);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:tasks[1].targetPath], second);
    for (HJDownloadSessionTask *task in tasks) [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

- (BOOL)waitUntilNoDownloads {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10];
    while (_manager.afDownloadTasks.count > 0 && limit.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return _manager.afDownloadTasks.count == 0;
}

/// Before: the second download wrote into the finished file of the first one
- (void)testOneIncompleteFileWithSeveralPaths {
    NSMutableArray<NSString *> *folders = [NSMutableArray array];
    for (NSString *name in @[@"real", @"link", @"link 2"]) [folders addObject:[_folder stringByAppendingPathComponent:name]];
    XCTAssertTrue([NSFileManager.defaultManager createDirectoryAtPath:folders[0] withIntermediateDirectories:YES attributes:nil error:nil]);
    for (int i = 1; i < 3; i++) XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:folders[i] withDestinationPath:folders[0] error:nil]);
    NSString *(^file)(int) = ^(int i) { return [folders[i] stringByAppendingPathComponent:@"cache.tmp"]; };

    [self checkDownloadsWithFiles:@[file(1), file(2)]];
    [self checkDownloadsWithFiles:@[file(0), file(1)]];
    [self checkDownloadsWithFiles:@[file(0), file(0)]];
    NSString *upper = [folders[0] stringByAppendingPathComponent:@"CACHE.TMP"];
    // The same file on most Macs. In the simulator it can't be opened with the other name, but not created either.
    [self checkDownloadsWithFiles:@[file(0), upper]];
    XCTAssertEqualObjects([NSFileManager.defaultManager contentsOfDirectoryAtPath:folders[0] error:nil], @[]);
}

/// The one that continues the file keeps it, the other one starts from the beginning. Afterwards the file is free again.
- (void)testAnExistingIncompleteFileWithSeveralPaths {
    [self interruptAt:1000];
    NSString *link = [_folder stringByAppendingPathComponent:@"link"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:_folder error:nil]);
    NSString *other = [link stringByAppendingPathComponent:_cache.lastPathComponent];
    XCTestExpectation *done = [self expectationWithDescription:@"cancelled"];
    HJDownloadSessionTask *waiting = [_manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"] targetPath:[_folder stringByAppendingString:@"/b"]
        cachePath:_cache shouldResume:YES completionHandler:^(NSURLResponse *response, id object, NSError *error) { [done fulfill]; }];
    HJDownloadResult *result = [self load:[self request:@"/file.bin"] target:_target cache:other resume:YES setup:nil];
    XCTAssertNil(result.error);
    XCTAssertEqual(result.task.offsetContentLength, 0);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    XCTAssertEqual([NSData dataWithContentsOfFile:_cache].length, 1000);

    [waiting.task cancel];
    [self waitForExpectations:@[done] timeout:30];
    [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    result = [self load:[self request:@"/file.bin"] target:_target cache:other resume:YES setup:nil];
    XCTAssertNil(result.error);
    XCTAssertEqual(result.task.offsetContentLength, 999);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

/// Before: only copied for a manager with a config
- (void)testCopyKeepsTheSignedDomains {
    HJDownloadSessionManager *manager = [[HJDownloadSessionManager alloc] initWithBaseURL:nil sessionConfiguration:nil];
    manager.signedRedirectDomains = @[@"cdn.example.com"];
    HJDownloadSessionManager *copy = [manager copy];
    XCTAssertEqualObjects(copy.signedRedirectDomains, @[@"cdn.example.com"]);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    [copy invalidateSessionCancelingTasks:YES resetSession:NO];
}

#pragma mark - A target that is the incomplete file of another download

- (HJDownloadSessionTask *)taskWithTarget:(NSString *)target cache:(NSString *)cache {
    return [self taskWithTarget:target cache:cache resume:NO];
}

- (HJDownloadSessionTask *)taskWithTarget:(NSString *)target cache:(NSString *)cache resume:(BOOL)resume {
    HJDownloadSessionTask *task = [_manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"] targetPath:target cachePath:cache
                                                                  shouldResume:resume completionHandler:nil];
    task.shouldOverwrite = YES;
    return task;
}

/// Before: both succeeded, the second one with the content of the first one, whose file was gone
- (void)testTargetIsTheIncompleteFileOfAnotherDownload {
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:_server.baseUrl] statusCode:200
                                                             HTTPVersion:@"HTTP/1.1" headerFields:@{ @"Content-Length": @"1000" }];
    NSData *first = [self dataWithSeed:1 length:1000], *second = [self dataWithSeed:2 length:1000];
    NSString *link = [_folder stringByAppendingPathComponent:@"link"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:_folder error:nil]);
    for (NSString *folder in @[_folder, link]) {
        NSString *shared = [_folder stringByAppendingPathComponent:@"shared"], *other = [_folder stringByAppendingPathComponent:@"other"];
        HJDownloadSessionTask *writing = [self taskWithTarget:other cache:shared];
        HJDownloadSessionTask *task = [self taskWithTarget:[folder stringByAppendingPathComponent:@"shared"] cache:_cache];
        XCTAssertTrue([writing prepareForResponse:response]);
        XCTAssertTrue([writing writeData:[second subdataWithRange:NSMakeRange(0, 400)]]);
        XCTAssertTrue([task prepareForResponse:response]);
        XCTAssertTrue([task writeData:first]);
        XCTAssertEqualObjects([task finishWithError:nil].domain, HJDownloadErrorDomain);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_cache], first);
        XCTAssertTrue([writing writeData:[second subdataWithRange:NSMakeRange(400, 600)]]);
        XCTAssertNil([writing finishWithError:nil]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:other], second);
        for (HJDownloadSessionTask *each in @[writing, task]) [each.task cancel];
        XCTAssertTrue([self waitUntilNoDownloads]);
        for (NSString *path in @[other, _cache]) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}

/// Before: the download that was created earlier emptied, or deleted, the finished file of another one at its path
- (void)testFinishedFileAtThePathOfAWaitingDownload {
    NSString *link = [_folder stringByAppendingPathComponent:@"link"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:_folder error:nil]);
    for (NSNumber *cancels in @[@NO, @YES]) {
        NSString *other = [_folder stringByAppendingFormat:@"/other %@", cancels];
        HJDownloadSessionTask *waiting = [self taskWithTarget:other cache:[link stringByAppendingPathComponent:_target.lastPathComponent]];
        waiting.deleteTempFileOnCancel = YES;
        // Its incomplete file, through a link
        XCTAssertEqualObjects([self load].error.domain, HJDownloadErrorDomain);
        XCTAssertFalse([self exists:_target]);
        // A finished file that is moved there
        NSString *finished = [_folder stringByAppendingPathComponent:@"finished"];
        XCTAssertNil([self load:[self request:@"/file.bin"] target:finished cache:_cache resume:YES setup:nil].error);
        XCTAssertTrue([NSFileManager.defaultManager moveItemAtPath:finished toPath:_target error:nil]);
        cancels.boolValue ? [waiting.task cancel] : [waiting resume];
        XCTAssertTrue([self waitUntilNoDownloads]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
        XCTAssertEqual([[NSData dataWithContentsOfFile:other] isEqual:_file], !cancels.boolValue);
        [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    }
}

/// Before: the download failed. The file is open, so nothing is lost.
- (void)testIncompleteFileReplacedWhileItIsWritten {
    NSData *data = [self dataWithSeed:1 length:1000], *replacement = [self dataWithSeed:2 length:1000];
    for (NSNumber *isRemoved in @[@NO, @YES]) {
        HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
        XCTAssertTrue([task prepareForResponse:[self responseOfLength:1000]]);
        XCTAssertTrue([task writeData:data]);
        if (isRemoved.boolValue) {
            XCTAssertTrue([NSFileManager.defaultManager removeItemAtPath:_cache error:nil]);
        } else {
            XCTAssertTrue([replacement writeToFile:_cache options:NSDataWritingAtomic error:nil]);
        }
        XCTAssertNil([task finishWithError:nil]);
        XCTAssertTrue([task deleteTempFileWithError:nil]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_cache], isRemoved.boolValue ? nil : replacement);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], data);
        XCTAssertEqual([self filesInFolder].count, isRemoved.boolValue ? 1 : 2);
        [task.task cancel];
        XCTAssertTrue([self waitUntilNoDownloads]);
        for (NSString *path in @[_target, _cache]) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}

/// A copy that can't be moved to the target is not left behind
- (void)testReplacedFileThatCannotBeMoved {
    NSData *data = [self dataWithSeed:1 length:1000], *replacement = [self dataWithSeed:2 length:1000];
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
    task.shouldOverwrite = NO;
    XCTAssertTrue([replacement writeToFile:_target atomically:NO]);
    XCTAssertTrue([task prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([task writeData:data]);
    XCTAssertTrue([replacement writeToFile:_cache options:NSDataWritingAtomic error:nil]);
    XCTAssertNotNil([task finishWithError:nil]);
    for (NSString *path in @[_target, _cache]) XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], replacement);
    XCTAssertEqual([self filesInFolder].count, 2);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

#pragma mark - Another process

/// Another process doesn't see which files are in use here
- (void)forgetFilesOf:(HJDownloadSessionTask *)task {
    [[task valueForKey:@"reservation"] releaseFiles];
}

/// Before: both wrote to one file, or the first one failed
- (void)testAnotherProcessStartsFromTheBeginning {
    NSData *one = [self dataWithSeed:1 length:1000], *two = [self dataWithSeed:2 length:1000];
    NSRange start = NSMakeRange(0, 500), end = NSMakeRange(500, 500);
    HJDownloadSessionTask *first = [self taskWithTarget:_target cache:_cache];
    XCTAssertTrue([first prepareForResponse:[self responseOfLength:1000]]);
    [self forgetFilesOf:first];
    XCTAssertTrue([first writeData:[one subdataWithRange:start]]);
    HJDownloadSessionTask *second = [self taskWithTarget:[_folder stringByAppendingPathComponent:@"second"] cache:_cache];
    XCTAssertEqualObjects([second valueForKey:@"tempPath"], _cache);
    XCTAssertTrue([second prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([second writeData:[two subdataWithRange:start]]);
    XCTAssertTrue([first writeData:[one subdataWithRange:end]]);
    XCTAssertNil([first finishWithError:nil]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], one);
    XCTAssertTrue([second writeData:[two subdataWithRange:end]]);
    XCTAssertNil([second finishWithError:nil]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:second.targetPath], two);
    for (HJDownloadSessionTask *task in @[first, second]) [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

/// Before: the second one failed if the other had written meanwhile, and both wrote to one file otherwise, also when it was
/// the finished file of the first one already
- (void)testTwoProcessesContinueOneFile {
    for (NSNumber *isCreatedLater in @[@NO, @YES]) {
        [self interruptAt:100000];
        NSUInteger start = 99999, length = _file.length;
        HJDownloadSessionTask *first = [self taskWithTarget:_target cache:_cache resume:YES];
        [self forgetFilesOf:first];
        NSString *target = [_folder stringByAppendingPathComponent:@"second"];
        HJDownloadSessionTask *second = isCreatedLater.boolValue ? nil : [self taskWithTarget:target cache:_cache resume:YES];
        XCTAssertTrue([first prepareForResponse:[self responseFrom:start]]);
        XCTAssertTrue([first writeData:[_file subdataWithRange:NSMakeRange(start, 50000)]]);   // up to 149999
        [self forgetFilesOf:first];
        if (!second) {
            second = [self taskWithTarget:target cache:_cache resume:YES];
            XCTAssertEqualObjects([second valueForKey:@"tempPath"], _cache);
            start += 50000 - 1;
        }
        XCTAssertTrue([second prepareForResponse:[self responseFrom:start]]);
        XCTAssertTrue([second writeData:[_file subdataWithRange:NSMakeRange(start, 1000)]]);
        XCTAssertTrue([first writeData:[_file subdataWithRange:NSMakeRange(149999, length - 149999)]]);
        XCTAssertNil([first finishWithError:nil]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);

        // Now the file of the app, which the second one must not write to
        NSData *edited = [self dataWithSeed:9 length:length];
        XCTAssertTrue([edited writeToFile:_target atomically:NO]);
        XCTAssertTrue([second writeData:[_file subdataWithRange:NSMakeRange(start + 1000, length - start - 1000)]]);
        XCTAssertNil([second finishWithError:nil]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:second.targetPath], _file);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], edited);
        XCTAssertEqual([self filesInFolder].count, 2, @"%@", [self filesInFolder]);
        for (HJDownloadSessionTask *task in @[first, second]) [task.task cancel];
        XCTAssertTrue([self waitUntilNoDownloads]);
        for (NSString *path in @[_target, second.targetPath]) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}

/// The answer to a download that continues at `offset`
- (NSHTTPURLResponse *)responseFrom:(NSUInteger)offset {
    NSDictionary *headers = @{ @"ETag": _etag, @"Content-Length": @(_file.length - offset).stringValue,
                               @"Content-Range": [NSString stringWithFormat:@"bytes %lu-%lu/%lu", (unsigned long)offset,
                                                  (unsigned long)_file.length - 1, (unsigned long)_file.length] };
    return [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:_server.baseUrl] statusCode:206 HTTPVersion:@"HTTP/1.1" headerFields:headers];
}

/// Before: the file that another process was writing was deleted, or cut off, or the download failed
- (void)testAnotherProcessWritesTheFileThatIsContinued {
    NSString *cache = _cache;
    for (NSString *name in @[@"openResumedFileOfLength:", @"useFile:atOffset:resumeInfo:"]) {
        BOOL isOpen = [name hasPrefix:@"useFile"];
        [self interruptAt:100000];
        NSData *next = [_file subdataWithRange:NSMakeRange(100000, 50000)];
        void (^write)(void) = ^{
            NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:cache];
            [file seekToEndOfFile];
            [file writeData:next];
            [file closeFile];
        };
        __block unsigned long long size = 0;
        SEL selector = NSSelectorFromString(name);
        Method method = class_getInstanceMethod(HJDownloadSessionTask.class, selector);
        IMP original = method_getImplementation(method);
        IMP replacement = isOpen ? imp_implementationWithBlock(^BOOL(id task, int file, unsigned long long offset, id info) {
            write();
            BOOL result = ((BOOL (*)(id, SEL, int, unsigned long long, id))original)(task, selector, file, offset, info);
            size = [NSFileManager.defaultManager attributesOfItemAtPath:cache error:nil].fileSize;
            return result;
        }) : imp_implementationWithBlock(^int(id task, unsigned long long length) {
            write();
            return ((int (*)(id, SEL, unsigned long long))original)(task, selector, length);
        });
        method_setImplementation(method, replacement);
        HJDownloadResult *result = [self load];
        method_setImplementation(method, original);
        if (isOpen) {
            XCTAssertEqual(size, 150000);
        }
        XCTAssertNil(result.error);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
        [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    }
}

- (NSArray<NSString *> *)filesInFolder {
    return [NSFileManager.defaultManager contentsOfDirectoryAtPath:_folder error:nil];
}

/// Before: the file was locked while it was moved, and the system ends an app that is suspended with a lock on a file of
/// an app group. Another process that starts a new file at this moment keeps it, whether the move works or not.
- (void)testAnotherProcessStartsAFileWhileOneIsMoved {
    NSData *data = [self dataWithSeed:1 length:1000], *other = [self dataWithSeed:2 length:300];
    NSString *folder = _folder, *cache = _cache;
    for (NSNumber *works in @[@YES, @NO]) {
        HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
        XCTAssertTrue([task prepareForResponse:[self responseOfLength:1000]]);
        XCTAssertTrue([task writeData:data]);
        __block BOOL isCalled = NO;
        [self callBefore:@"replaceTarget:withFile:error:" block:^(id task, id path) {
            isCalled = YES;
            for (NSString *name in [self filesInFolder]) {
                int file = open([folder stringByAppendingPathComponent:name].fileSystemRepresentation, O_RDONLY);
                XCTAssertEqual(flock(file, LOCK_EX | LOCK_NB), 0, @"%@", name);
                close(file);
            }
            XCTAssertFalse([self exists:cache]);
            XCTAssertTrue([other writeToFile:cache atomically:NO]);
        }];
        // Fails if there is a file at the target
        if (!works.boolValue) task.shouldOverwrite = NO;
        XCTAssertEqual([task finishWithError:nil] == nil, works.boolValue);
        XCTAssertTrue(isCalled);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], data);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_cache], other);
        XCTAssertEqual([self filesInFolder].count, 2);
        [task.task cancel];
        XCTAssertTrue([self waitUntilNoDownloads]);
        [NSFileManager.defaultManager removeItemAtPath:_cache error:nil];
    }
}

/// The file can be continued after a move that failed
- (void)testFileIsPutBackWhenItCannotBeMoved {
    NSData *data = [self dataWithSeed:1 length:1000];
    XCTAssertTrue([data writeToFile:_target atomically:NO]);
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
    task.shouldOverwrite = NO;
    XCTAssertTrue([task prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([task writeData:data]);
    XCTAssertNotNil([task finishWithError:nil]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_cache], data);
    XCTAssertEqual([self filesInFolder].count, 2);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

#pragma mark - Between two steps

/// Calls the block once, before the method `name` of the next download that has these arguments
static NSMutableDictionary<NSString *, void (^)(id task, id argument)> *HJBeforeMethods;

static void HJCallBefore(SEL selector, id task, id argument) {
    void (^block)(id, id) = nil;
    @synchronized (HJBeforeMethods) {
        NSString *name = NSStringFromSelector(selector);
        block = HJBeforeMethods[name];
        BOOL matches = block && [argument isKindOfClass:[name isEqualToString:@"claimFile:"] ? NSArray.class : NSString.class];
        if (matches) HJBeforeMethods[name] = nil; else block = nil;
    }
    if (block) block(task, argument);
}

- (void)callBefore:(NSString *)name block:(void (^)(id task, id argument))block {
    static NSMutableDictionary<NSString *, NSValue *> *originals = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        HJBeforeMethods = [NSMutableDictionary dictionary];
        originals = [NSMutableDictionary dictionary];
    });
    @synchronized (HJBeforeMethods) {
        if (!originals[name]) {
            SEL selector = NSSelectorFromString(name);
            Method method = class_getInstanceMethod(HJDownloadSessionTask.class, selector);
            // Both methods return BOOL, with one object and maybe pointers
            BOOL (*original)(id, SEL, id, void *, void *) = (void *)method_getImplementation(method);
            originals[name] = [NSValue valueWithPointer:original];
            IMP replacement = imp_implementationWithBlock(^BOOL(id task, id argument, void *first, void *second) {
                HJCallBefore(selector, task, argument);
                return original(task, selector, argument, first, second);
            });
            method_setImplementation(method, replacement);
        }
        HJBeforeMethods[name] = block;
    }
}

- (NSHTTPURLResponse *)responseOfLength:(NSUInteger)length {
    return [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:_server.baseUrl] statusCode:200 HTTPVersion:@"HTTP/1.1"
                                     headerFields:@{ @"Content-Length": [NSString stringWithFormat:@"%lu", (unsigned long)length] }];
}

/// Before: a download created through a link, between the creation of the file and its claim, used the same file
- (void)testDownloadCreatedWhileTheIncompleteFileIsCreated {
    NSString *link = [_folder stringByAppendingPathComponent:@"link"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:_folder error:nil]);
    NSString *alias = [link stringByAppendingPathComponent:_cache.lastPathComponent];
    HJDownloadSessionTask *first = [self taskWithTarget:_target cache:_cache];
    __block HJDownloadSessionTask *second = nil;
    [self callBefore:@"claimFile:" block:^(id task, id file) {
        // On another thread: the lock can be held by this one
        dispatch_sync(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            second = [self taskWithTarget:[self->_folder stringByAppendingPathComponent:@"second"] cache:alias];
        });
    }];
    NSData *one = [self dataWithSeed:1 length:1000], *two = [self dataWithSeed:2 length:1000];
    XCTAssertTrue([first prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertNotNil(second);
    XCTAssertTrue([second prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([first writeData:one]);
    XCTAssertTrue([second writeData:two]);
    XCTAssertNil([first finishWithError:nil]);
    XCTAssertNil([second finishWithError:nil]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:first.targetPath], one);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:second.targetPath], two);
    for (HJDownloadSessionTask *task in @[first, second]) [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

/// Before: a download that started to use the target after the check lost its data when the target was replaced
- (void)testDownloadStartedWhileTheTargetIsReplaced {
    NSString *link = [_folder stringByAppendingPathComponent:@"link"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:_folder error:nil]);
    NSData *one = [self dataWithSeed:1 length:1000], *two = [self dataWithSeed:2 length:1000];
    for (NSString *folder in @[_folder, link]) {
        NSString *shared = [_folder stringByAppendingPathComponent:@"shared"];
        HJDownloadSessionTask *first = [self taskWithTarget:shared cache:_cache];
        XCTAssertTrue([first prepareForResponse:[self responseOfLength:1000]]);
        XCTAssertTrue([first writeData:one]);
        __block HJDownloadSessionTask *second = nil;
        [self callBefore:@"replaceTarget:withFile:error:" block:^(id task, id path) {
            second = [self taskWithTarget:[self->_folder stringByAppendingPathComponent:@"second"]
                                    cache:[folder stringByAppendingPathComponent:@"shared"]];
            XCTAssertTrue([second prepareForResponse:[self responseOfLength:1000]]);
            XCTAssertTrue([second writeData:[two subdataWithRange:NSMakeRange(0, 500)]]);
        }];
        XCTAssertNil([first finishWithError:nil]);
        XCTAssertNotNil(second);
        XCTAssertTrue([second writeData:[two subdataWithRange:NSMakeRange(500, 500)]]);
        XCTAssertNil([second finishWithError:nil]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:shared], one);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:second.targetPath], two);
        for (HJDownloadSessionTask *task in @[first, second]) [task.task cancel];
        XCTAssertTrue([self waitUntilNoDownloads]);
        for (NSString *path in @[shared, second.targetPath]) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}

/// Before: a new file was made, and filled with zeros up to the offset
- (void)testIncompleteFileRemovedBeforeItIsOpened {
    for (NSNumber *replaces in @[@NO, @YES]) {
        [self interruptAt:100000];
        __block BOOL isChanged = NO;
        Method method = class_getInstanceMethod(HJDownloadSessionTask.class, NSSelectorFromString(@"openResumedFileOfLength:"));
        int (*original)(id, SEL, unsigned long long) = (void *)method_getImplementation(method);
        SEL selector = method_getName(method);
        NSString *cache = _cache;
        NSData *file = _file;
        IMP replacement = imp_implementationWithBlock(^int(id task, unsigned long long length) {
            [NSFileManager.defaultManager removeItemAtPath:cache error:nil];
            // The same length, but another file
            if (replaces.boolValue) [[file subdataWithRange:NSMakeRange(0, (NSUInteger)length)] writeToFile:cache atomically:NO];
            isChanged = YES;
            return original(task, selector, length);
        });
        IMP old = method_setImplementation(method, replacement);
        HJDownloadResult *result = [self load];
        method_setImplementation(method, old);
        XCTAssertTrue(isChanged);
        XCTAssertEqualObjects(result.error.domain, HJDownloadErrorDomain);
        XCTAssertFalse([self exists:_target]);
        XCTAssertEqual([self exists:_cache], replaces.boolValue, @"only its own file is deleted");
        [NSFileManager.defaultManager removeItemAtPath:_cache error:nil];
        // And the next one starts from the beginning
        NSUInteger count = _server.requests.count;
        XCTAssertNil([self load].error);
        XCTAssertGreaterThan(_server.requests.count, count);
        XCTAssertNil(_server.requests.lastObject.headers[@"range"]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
        [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
    }
}

/// Before: on a volume that ignores the case of the letters, the target replaced the incomplete file of another download
- (void)testTargetThatOnlyDiffersInItsCase {
    long caseSensitive = pathconf(_folder.fileSystemRepresentation, _PC_CASE_SENSITIVE);
    NSData *one = [self dataWithSeed:1 length:1000], *two = [self dataWithSeed:2 length:1000];
    NSString *shared = [_folder stringByAppendingPathComponent:@"Shared"];
    HJDownloadSessionTask *first = [self taskWithTarget:shared cache:_cache];
    first.shouldOverwrite = YES;
    XCTAssertTrue([first prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([first writeData:one]);
    __block HJDownloadSessionTask *second = nil;
    [self callBefore:@"replaceTarget:withFile:error:" block:^(id task, id path) {
        second = [self taskWithTarget:[self->_folder stringByAppendingPathComponent:@"second"]
                                cache:[self->_folder stringByAppendingPathComponent:@"shared"]];
        XCTAssertTrue([second prepareForResponse:[self responseOfLength:1000]]);
        XCTAssertTrue([second writeData:[two subdataWithRange:NSMakeRange(0, 500)]]);
    }];
    XCTAssertNil([first finishWithError:nil]);
    XCTAssertTrue([second writeData:[two subdataWithRange:NSMakeRange(500, 500)]]);
    XCTAssertNil([second finishWithError:nil]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:shared], one);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:second.targetPath], two);
    if (caseSensitive == 0) XCTAssertNotEqualObjects([second valueForKey:@"tempPath"], [self->_folder stringByAppendingPathComponent:@"shared"]);
    for (HJDownloadSessionTask *task in @[first, second]) [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

/// Before: while the folder didn't exist the paths were compared as they were written, and the target replaced the
/// incomplete file of the other download once it was made
- (void)testIncompleteFileInAFolderThatIsMadeLater {
    long caseSensitive = pathconf(_folder.fileSystemRepresentation, _PC_CASE_SENSITIVE);
    NSData *one = [self dataWithSeed:1 length:1000], *two = [self dataWithSeed:2 length:1000];
    NSString *link = [_folder stringByAppendingPathComponent:@"link"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:_folder error:nil]);
    for (NSString *name in @[@"shared", @"Shared"]) {
        if (caseSensitive != 0 && ![name isEqualToString:@"shared"]) continue;
        // Folders that differ only in their case confuse the file system of the simulator
        NSString *missing = [NSString stringWithFormat:@"missing %@/deeper", [name isEqualToString:@"shared"] ? @"one" : @"two"];
        NSString *target = [[_folder stringByAppendingPathComponent:missing] stringByAppendingPathComponent:name];
        HJDownloadSessionTask *second = [self taskWithTarget:[_folder stringByAppendingPathComponent:@"second"]
                                                       cache:[[link stringByAppendingPathComponent:missing] stringByAppendingPathComponent:@"shared"]];
        HJDownloadSessionTask *first = [self taskWithTarget:target cache:_cache];
        first.shouldOverwrite = YES;
        XCTAssertTrue([first prepareForResponse:[self responseOfLength:1000]]);
        XCTAssertTrue([first writeData:one]);
        // The target is the incomplete file of the other one, as soon as the folder is made
        XCTAssertEqualObjects([first finishWithError:nil].domain, HJDownloadErrorDomain, @"%@", name);
        XCTAssertTrue([second prepareForResponse:[self responseOfLength:1000]]);
        XCTAssertTrue([second writeData:two]);
        XCTAssertNil([second finishWithError:nil], @"%@", name);
        XCTAssertFalse([self exists:target]);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:second.targetPath], two, @"%@", name);
        for (HJDownloadSessionTask *task in @[first, second]) [task.task cancel];
        XCTAssertTrue([self waitUntilNoDownloads]);
        [NSFileManager.defaultManager removeItemAtPath:second.targetPath error:nil];
    }
}

/// Before: the incomplete file could be read at the target, and stayed there after a cancel
- (void)testCachePathThatOnlyDiffersInItsCase {
    long caseSensitive = pathconf(_folder.fileSystemRepresentation, _PC_CASE_SENSITIVE);
    NSString *target = [_folder stringByAppendingPathComponent:@"Case.bin"], *cache = [_folder stringByAppendingPathComponent:@"case.bin"];
    HJDownloadSessionTask *task = [self taskWithTarget:target cache:cache];
    XCTAssertTrue([task prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([task writeData:[self dataWithSeed:1 length:500]]);
    if (caseSensitive == 0) XCTAssertFalse([self exists:target]);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
    if (caseSensitive == 0) XCTAssertFalse([self exists:target]);
    XCTAssertNil([self load:[self request:@"/file.bin"] target:target cache:cache resume:YES setup:nil].error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:target], _file);
}

- (void)testTargetChangedToCachePathBeforeOpeningIt {
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
    task.targetPath = _cache;
    XCTAssertTrue([task prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([task writeData:[self dataWithSeed:1 length:500]]);
    XCTAssertFalse([self exists:_cache]);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
    XCTAssertFalse([self exists:_cache]);

    HJDownloadResult *result = [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:NO
                                   setup:^(HJDownloadSessionTask *download) { download.targetPath = self->_cache; }];
    XCTAssertNil(result.error);
    XCTAssertEqualObjects(result.object, _cache);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_cache], _file);
}

- (void)testTargetChangedToCachePathAfterOpeningIt {
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
    NSData *data = [self dataWithSeed:1 length:1000];
    XCTAssertTrue([task prepareForResponse:[self responseOfLength:data.length]]);
    task.targetPath = _cache;
    XCTAssertEqualObjects(task.targetPath, _target);
    XCTAssertTrue([task writeData:data]);
    XCTAssertNil([task finishWithError:nil]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], data);
    XCTAssertFalse([self exists:_cache]);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

- (void)testChangingCacheReleasesTheOriginalPathBeforeTheDownloadEnds {
    HJDownloadSessionTask *first = [self taskWithTarget:_target cache:_cache];
    first.targetPath = _cache;
    XCTAssertTrue([first prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([first writeData:[self dataWithSeed:1 length:500]]);
    XCTAssertFalse([self exists:_cache]);

    NSString *otherCache = [_folder stringByAppendingPathComponent:@"other-cache"];
    HJDownloadSessionTask *second = [self taskWithTarget:_cache cache:otherCache];
    NSData *data = [self dataWithSeed:2 length:1000];
    XCTAssertTrue([second prepareForResponse:[self responseOfLength:data.length]]);
    XCTAssertTrue([second writeData:data]);
    XCTAssertNil([second finishWithError:nil]);

    [first.task cancel];
    [second.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_cache], data);
}

- (void)testTargetChangedToDanglingLinkToCachePath {
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
    NSString *link = [_folder stringByAppendingPathComponent:@"link"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:link withDestinationPath:_cache.lastPathComponent error:nil]);
    task.targetPath = link;
    XCTAssertTrue([task prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([task writeData:[self dataWithSeed:1 length:500]]);
    XCTAssertFalse([self exists:_cache]);
    XCTAssertNil([NSData dataWithContentsOfFile:link]);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

- (void)testTargetChangedToCachePathBeforeResuming {
    [self interruptAt:1000];
    HJDownloadResult *result = [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:YES
                                   setup:^(HJDownloadSessionTask *download) { download.targetPath = self->_cache; }];
    XCTAssertNil(result.error);
    XCTAssertEqualObjects(result.object, _target);
    XCTAssertEqual(result.task.offsetContentLength, 999);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    XCTAssertFalse([self exists:_cache]);
}

/// Before: the new targetPath was reported, but the file was at the old one
- (void)testTargetPathChangedAfterTheFileWasMoved {
    NSString *other = [_folder stringByAppendingPathComponent:@"other.bin"];
    __block BOOL isChanged = NO;
    [self callBefore:@"replaceTarget:withFile:error:" block:^(id task, id path) {
        [task setTargetPath:other];
        isChanged = YES;
    }];
    HJDownloadResult *result = [self load];
    XCTAssertTrue(isChanged);
    XCTAssertNil(result.error);
    XCTAssertEqualObjects(result.object, _target);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    XCTAssertFalse([self exists:other]);
}

/// Before: opening a FIFO without a reader blocked the delegate queue of the session
- (void)testCachePathIsAFIFO {
    for (NSNumber *hasReader in @[@NO, @YES]) {
        XCTAssertEqual(mkfifo(_cache.fileSystemRepresentation, 0666), 0);
        int reader = hasReader.boolValue ? open(_cache.fileSystemRepresentation, O_RDONLY | O_NONBLOCK) : -1;
        XCTestExpectation *done = [self expectationWithDescription:@"completion"];
        __block NSError *error = nil;
        __block id object = nil;
        HJDownloadSessionTask *task = [_manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"] targetPath:_target
                                                                         cachePath:_cache shouldResume:YES
                                                                 completionHandler:^(NSURLResponse *response, id o, NSError *e) {
            object = o;
            error = e;
            [done fulfill];
        }];
        [task resume];
        if ([XCTWaiter waitForExpectations:@[done] timeout:10] != XCTWaiterResultCompleted) {
            // Lets the queue go on
            int unblock = open(_cache.fileSystemRepresentation, O_RDONLY | O_NONBLOCK);
            BOOL drained = [self waitUntilNoDownloads];
            if (unblock >= 0) close(unblock);
            XCTFail(@"blocked, %@ (drained after unblocking: %d)", hasReader, drained);
        }
        if (reader >= 0) close(reader);
        XCTAssertNil(error);
        XCTAssertEqualObjects(object, _target);
        XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
        struct stat info;
        XCTAssertEqual(lstat(_cache.fileSystemRepresentation, &info), 0);
        XCTAssertTrue(S_ISFIFO(info.st_mode), @"it is not touched");
        for (NSString *path in @[_cache, _target]) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}

/// The FIFO is made after the download was created
- (void)testFIFOMadeBeforeTheFileIsOpened {
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
    XCTAssertEqual(mkfifo(_cache.fileSystemRepresentation, 0666), 0);
    XCTAssertTrue([task prepareForResponse:[self responseOfLength:1000]], @"another file is used");
    XCTAssertNotEqualObjects([task valueForKey:@"tempPath"], _cache);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

/// Before: they were next to the cache file or the target, and stayed there forever if the app was ended meanwhile
- (void)testFilesThatCantBeFoundAgainAreInTheTemporaryDirectory {
    HJDownloadSessionTask *first = [self taskWithTarget:_target cache:_cache];
    XCTAssertTrue([first prepareForResponse:[self responseOfLength:1000]]);
    HJDownloadSessionTask *second = [self taskWithTarget:[_target stringByAppendingString:@"2"] cache:_cache];
    XCTAssertTrue([second prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertEqualObjects([self filesInFolder], @[_cache.lastPathComponent]);
    HJDownloadSessionTask *third = [self taskWithTarget:_target cache:_target];
    XCTAssertTrue([third prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertEqualObjects([self filesInFolder], @[_cache.lastPathComponent]);
    // Made by somebody else after the download was created
    HJDownloadSessionTask *fourth = [self taskWithTarget:_target cache:[_folder stringByAppendingPathComponent:@"other"]];
    [NSData.data writeToFile:[_folder stringByAppendingPathComponent:@"other"] atomically:NO];
    XCTAssertTrue([fourth prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertEqual([self filesInFolder].count, 2);
    for (HJDownloadSessionTask *task in @[second, third, fourth]) {
        NSString *path = [task valueForKey:@"tempPath"];
        XCTAssertTrue([path hasPrefix:NSTemporaryDirectory().stringByStandardizingPath] || [path hasPrefix:NSTemporaryDirectory()], @"%@", path);
        XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:path]);
    }
    for (HJDownloadSessionTask *task in @[first, second, third, fourth]) [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
    for (HJDownloadSessionTask *task in @[second, third, fourth]) {
        XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[task valueForKey:@"tempPath"]]);
    }
}

/// Before: the download waited while the app held a lock on the task
- (void)testTaskLockedByTheApp {
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:_cache];
    dispatch_semaphore_t locked = dispatch_semaphore_create(0), unlock = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @synchronized (task) {
            dispatch_semaphore_signal(locked);
            dispatch_semaphore_wait(unlock, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
        }
    });
    dispatch_semaphore_wait(locked, DISPATCH_TIME_FOREVER);
    __block BOOL isOpened = NO;
    dispatch_semaphore_t opened = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        task.targetPath = self->_target;
        isOpened = [task prepareForResponse:[self responseOfLength:1000]];
        dispatch_semaphore_signal(opened);
    });
    BOOL isInTime = dispatch_semaphore_wait(opened, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0;
    dispatch_semaphore_signal(unlock);
    if (!isInTime) dispatch_semaphore_wait(opened, DISPATCH_TIME_FOREVER);
    XCTAssertTrue(isInTime, @"it waited for the lock of the app");
    XCTAssertTrue(isOpened);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}
/// Before: the other server got the Host header of the first one
- (void)testRedirectDropsTheHostOfTheNode {
    NSString *host = [NSString stringWithFormat:@"localhost:%d", _server.port];
    HJTestServer *first = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{ @"Location": [NSString stringWithFormat:@"http://%@/file.bin", host] };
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
    XCTAssertNil([self load:[NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/f"]] target:_target cache:_cache resume:YES setup:nil].error);
    XCTAssertEqualObjects(first.requests.lastObject.headers[@"host"], @"a.test");
    XCTAssertEqualObjects(_server.requests.lastObject.headers[@"host"], host);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

/// [M4] Invalidated session returning nil task must release file reservation immediately and report an error.
- (void)testInvalidatedSessionReleasesFileReservation {
    HJDownloadSessionManager *dead = [HJDownloadSessionManager manager:[HJNetworkConfig config]];
    [dead invalidateSessionCancelingTasks:YES resetSession:NO];

    XCTestExpectation *failed = [self expectationWithDescription:@"invalidated error"];
    HJDownloadSessionTask *deadTask = [dead downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"]
                                                                    targetPath:_target
                                                                     cachePath:_cache
                                                                  shouldResume:YES
                                                             completionHandler:^(NSURLResponse *response, id responseObject, NSError *error) {
        XCTAssertNotNil(error);
        XCTAssertNil(responseObject);
        [failed fulfill];
    }];
    XCTAssertNil(deadTask.task);
    XCTAssertEqual(dead.afDownloadTasks.count, 0U);
    [self waitForExpectations:@[failed] timeout:10];

    // The cachePath reservation must have been released so a live manager can claim and resume on it.
    [self interruptAt:1000];
    XCTAssertTrue([self exists:_cache]);
    HJDownloadResult *resumed = [self load];
    XCTAssertNil(resumed.error);
    XCTAssertEqual(resumed.task.offsetContentLength, 999);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
}

/// [M12] A bad DNS node must not stop the download, nor inject node.host as Host header.
- (void)testInvalidDNSNodeDoesNotInjectHostHeader {
    _config.useDNS = YES;
    for (NSString *address in @[@"http://[", @"", @"127.0.0.1", @"not a url", @"http://bad host/x", @"ftp://127.0.0.1/file.bin", @"http:///file.bin"]) {
        _config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            HJDNSNode *node = [HJDNSNode new];
            node.url = address;
            node.host = @"spoofed.test";
            return node;
        };
        [NSFileManager.defaultManager removeItemAtPath:_target error:nil];
        XCTAssertNil([self load].error, @"%@", address);
        XCTAssertNotEqualObjects(_server.requests.lastObject.headers[@"host"], @"spoofed.test", @"%@", address);
    }
}

/// Before: b.test got what the URL cache had for a.test, as both have the same node
- (void)testURLCacheKeepsDomainsApart {
    for (NSNumber *cookies in @[@YES, @NO]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.sessionConfiguration = HJTestCachingConfiguration();
        config.useDNS = YES;
        [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
        _manager = [HJDownloadSessionManager manager:config];
        NSArray *problems = HJTestURLCacheProblems(config.sessionConfiguration.URLCache, YES, ^(NSString *baseUrl) {
            config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
                NSURLComponents *components = [NSURLComponents componentsWithString:url];
                if (![components.host hasSuffix:@".test"]) return nil;
                HJDNSNode *node = [HJDNSNode new];
                node.host = components.host;
                node.url = [baseUrl stringByAppendingFormat:@"%@%@", components.path, components.query ? [@"?" stringByAppendingString:components.query] : @""];
                return node;
            };
        }, ^NSDictionary *(NSString *url) {
            NSString *target = [self->_folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
            request.HTTPShouldHandleCookies = cookies.boolValue;
            NSError *error = [self load:request target:target cache:nil resume:YES setup:nil].error;
            if (error) return @{ @"error": error.description };
            return [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:target] options:0 error:nil];
        });
        XCTAssertEqualObjects(problems, @[]);
    }
}

/// Before: the answers of a node were not stored, so nothing was found
- (void)testURLCacheOfTheDomain {
    for (NSNumber *cookies in @[@YES, @NO]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.sessionConfiguration = HJTestCachingConfiguration();
        config.useDNS = YES;
        [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
        _manager = [HJDownloadSessionManager manager:config];
        __block BOOL isRefused = NO;
        [_manager setDataTaskWillCacheResponseBlock:^NSCachedURLResponse *(NSURLSession *session, NSURLSessionDataTask *task, NSCachedURLResponse *response) {
            return isRefused ? nil : response;
        }];
        HJTestURLCacheLoad load = ^NSDictionary *(NSString *url, NSURLRequestCachePolicy policy, NSDictionary *headers) {
            NSString *target = [self->_folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
            request.HTTPShouldHandleCookies = cookies.boolValue;
            request.cachePolicy = policy;
            request.allHTTPHeaderFields = headers;
            NSError *error = [self load:request target:target cache:nil resume:YES setup:nil].error;
            if (error) return @{ @"code": @(error.code) };
            return [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:target] options:0 error:nil];
        };
        void (^useNode)(NSString *) = ^(NSString *baseUrl) {
            config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
                NSURLComponents *components = [NSURLComponents componentsWithString:url];
                if (![components.host hasSuffix:@".test"]) return nil;
                HJDNSNode *node = [HJDNSNode new];
                node.host = components.port ? [NSString stringWithFormat:@"%@:%@", components.host, components.port] : components.host;
                node.url = [baseUrl stringByAppendingFormat:@"%@%@", components.path, components.query ? [@"?" stringByAppendingString:components.query] : @""];
                return node;
            };
        };
        XCTAssertEqualObjects(HJTestURLCacheOfDomainProblems(useNode, load), @[]);
        
        isRefused = YES;
        useNode(_server.baseUrl);
        NSString *url = @"http://a.test:9/file.bin";
        NSUInteger count = _server.requests.count;
        load(url, NSURLRequestUseProtocolCachePolicy, @{});
        XCTAssertEqual(_server.requests.count, count + 1);
        XCTAssertEqualObjects(load(url, NSURLRequestReturnCacheDataDontLoad, @{}), @{ @"code": @(NSURLErrorResourceUnavailable) });
    }
}

/// Before: b.test got the answer of a.test, as http://a.test@ip/path and http://b.test@ip/path are sent to the same URL
- (void)testURLCacheOfTheHostInTheURL {
    for (NSNumber *cookies in @[@YES, @NO]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.sessionConfiguration = HJTestCachingConfiguration();
        config.useDNS = YES;
        config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            NSString *host = nil;
            HJDNSNode *node = [HJDNSNode new];
            node.url = HJTestNodeOfHostInURL(url, &host);
            node.host = host;
            return node;
        };
        [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
        _manager = [HJDownloadSessionManager manager:config];
        NSArray *problems = HJTestURLCacheOfHostInURLProblems(config.sessionConfiguration.URLCache, nil, ^NSDictionary *(NSString *url, NSURLRequestCachePolicy policy, NSDictionary *headers) {
            NSString *target = [self->_folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
            request.HTTPShouldHandleCookies = cookies.boolValue;
            request.cachePolicy = policy;
            request.allHTTPHeaderFields = headers;
            NSError *error = [self load:request target:target cache:nil resume:YES setup:nil].error;
            if (error) return @{ @"code": @(error.code) };
            return [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:target] options:0 error:nil];
        });
        XCTAssertEqualObjects(problems, @[]);
    }
}

/// Before: b.test got the file of a.test when the app returned a new request in its block for redirects
- (void)testNewRequestOfTheAppForARedirectKeepsDomainsApart {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:request.headers[@"host"] ?: @""];
        response.headers = @{ @"Content-Type": @"text/plain", @"Cache-Control": @"max-age=600", @"Location": @"/file" };
        if ([request.path isEqualToString:@"/move"]) response.statusCode = 302;
        return response;
    }];
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.sessionConfiguration = HJTestCachingConfiguration();
    config.useDNS = YES;
    NSString *address = [server.baseUrl stringByAppendingString:@"/move"];
    config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.host = [NSURL URLWithString:url].host;
        node.url = address;
        return node;
    };
    [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
    _manager = [HJDownloadSessionManager manager:config];
    [_manager setTaskWillPerformHTTPRedirectionBlock:^NSURLRequest *(NSURLSession *session, NSURLSessionTask *task, NSURLResponse *response, NSURLRequest *request) {
        NSMutableURLRequest *new = [NSMutableURLRequest requestWithURL:request.URL];
        new.allHTTPHeaderFields = request.allHTTPHeaderFields;
        return new;
    }];
    for (NSString *host in @[@"a.test", @"b.test", @"a.test"]) {
        NSString *target = [_folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://%@/move", host]]];
        XCTAssertNil([self load:request target:target cache:nil resume:YES setup:nil].error);
        XCTAssertEqualObjects([NSString stringWithContentsOfFile:target encoding:NSUTF8StringEncoding error:nil], host);
        [NSThread sleepForTimeInterval:0.3];
    }
    XCTAssertEqual(server.requests.count, 6);
    [server stop];
}

/// Nothing may be sent, neither to the node nor to the domain
- (void)testNoNodeWithoutLoading {
    for (NSNumber *bySession in @[@NO, @YES]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.sessionConfiguration = HJTestCachingConfiguration();
        if (bySession.boolValue) config.sessionConfiguration.requestCachePolicy = NSURLRequestReturnCacheDataDontLoad;
        config.useDNS = YES;
        NSString *address = [_server.baseUrl stringByAppendingString:@"/file.bin"];
        config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            HJDNSNode *node = [HJDNSNode new];
            node.url = address;
            return node;
        };
        [_manager invalidateSessionCancelingTasks:YES resetSession:NO];
        _manager = [HJDownloadSessionManager manager:config];
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/file.bin"]];
        if (!bySession.boolValue) request.cachePolicy = NSURLRequestReturnCacheDataDontLoad;
        XCTAssertNotNil([self load:request target:_target cache:_cache resume:YES setup:nil].error);
        XCTAssertEqual(_server.requests.count, 0);
    }
}

#pragma mark - Another sandbox

- (void)testPathInSandbox {
    NSString *home = @"/var/mobile/Containers/Data/Application/ONE";
    NSString *file = HJPathInSandbox([home stringByAppendingString:@"/Library/a.bin"], home);
    XCTAssertNotNil(file);
    // Moved by an update, and the other name of the same folder
    XCTAssertEqualObjects(HJPathInSandbox(@"/var/mobile/Containers/Data/Application/TWO/Library/a.bin", @"/var/mobile/Containers/Data/Application/TWO"), file);
    XCTAssertEqualObjects(HJPathInSandbox([@"/private" stringByAppendingFormat:@"%@/Library/a.bin", home], home), file);
    XCTAssertEqualObjects(HJPathInSandbox([home stringByAppendingString:@"/Library/a.bin"], [@"/private" stringByAppendingString:home]), file);
    XCTAssertNotEqualObjects(HJPathInSandbox([home stringByAppendingString:@"/Library/b.bin"], home), file);
    // Not in it
    XCTAssertNil(HJPathInSandbox(@"/var/mobile/Containers/Shared/AppGroup/ONE/a.bin", home));
    XCTAssertNil(HJPathInSandbox([home stringByAppendingString:@"2/a.bin"], home));
    XCTAssertNil(HJPathInSandbox([home stringByAppendingString:@"/../TWO/a.bin"], home));
    XCTAssertNil(HJPathInSandbox(home, home));
    XCTAssertNil(HJPathInSandbox(@"", home));
    XCTAssertNil(HJPathInSandbox(@"/a.bin", @"/"));
}

- (NSString *)incompleteFileNamed:(NSString *)name {
    return [HJIncompleteFilesFolder() stringByAppendingPathComponent:HJNetworkMD5String(name)];
}

/// Before: the name was made from the whole path, which changes when the system moves the sandbox
- (void)testNameOfTheIncompleteFile {
    XCTAssertTrue([_target hasPrefix:NSHomeDirectory()], @"%@", _target);
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:nil];
    XCTAssertEqualObjects([[task valueForKey:@"tempPath"] lastPathComponent],
                          [self incompleteFileNamed:HJPathInSandbox(_target, NSHomeDirectory())].lastPathComponent);
    [task.task cancel];
    // Somewhere else it stays as it was
    NSString *outside = [@"/tmp" stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    task = [self taskWithTarget:outside cache:nil];
    XCTAssertEqualObjects([[task valueForKey:@"tempPath"] lastPathComponent], [self incompleteFileNamed:outside].lastPathComponent);
    [task.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
}

/// The file an earlier version has left is continued under its new name
- (void)testContinuesTheIncompleteFileOfAnEarlierVersion {
    [self interruptAt:1000];
    NSString *old = [self incompleteFileNamed:_target];
    [NSFileManager.defaultManager createDirectoryAtPath:HJIncompleteFilesFolder() withIntermediateDirectories:YES attributes:nil error:nil];
    // With its extended attributes
    XCTAssertTrue([NSFileManager.defaultManager moveItemAtPath:_cache toPath:old error:nil]);
    HJDownloadResult *result = [self load:[self request:@"/file.bin"] target:_target cache:nil resume:YES setup:nil];
    XCTAssertNil(result.error);
    XCTAssertEqual(result.task.offsetContentLength, 999);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    XCTAssertFalse([self exists:old]);
}

/// ... but not if another download has it as its cachePath
- (void)testIncompleteFileOfAnEarlierVersionThatIsInUse {
    NSString *old = [self incompleteFileNamed:_target];
    [NSFileManager.defaultManager createDirectoryAtPath:HJIncompleteFilesFolder() withIntermediateDirectories:YES attributes:nil error:nil];
    HJDownloadSessionTask *other = [self taskWithTarget:[_target stringByAppendingString:@"2"] cache:old];
    XCTAssertTrue([other prepareForResponse:[self responseOfLength:1000]]);
    XCTAssertTrue([self exists:old]);
    HJDownloadSessionTask *task = [self taskWithTarget:_target cache:nil];
    XCTAssertTrue([self exists:old]);
    [task.task cancel];
    [other.task cancel];
    XCTAssertTrue([self waitUntilNoDownloads]);
    [NSFileManager.defaultManager removeItemAtPath:old error:nil];
}

/// [H3] HTTPDNS IP rewrite in HJDownloadSessionManager must isolate cookies by logical domain and disable resume on logical cookies.
- (void)testHTTPDNSCookieIsolationAndResumeLinkage {
    NSData *payload = [self dataWithSeed:7 length:1024];
    NSMutableArray<NSString *> *seenCookies = [NSMutableArray array];
    HJTestServer *cookieServer = [HJTestServer serverWithHandler:^HJTestServerResponse *(HJTestServerRequest *request) {
        @synchronized (seenCookies) { [seenCookies addObject:request.headers[@"cookie"] ?: @""]; }
        HJTestServerResponse *resp = [HJTestServerResponse status:200 body:payload];
        NSMutableDictionary *headers = [NSMutableDictionary dictionaryWithDictionary:@{ @"ETag": @"\"v1\"" }];
        if ([request.path isEqualToString:@"/alpha"]) {
            headers[@"Set-Cookie"] = @"dl=alphaSecret; Path=/";
        }
        resp.headers = headers;
        return resp;
    }];
    HJNetworkConfig *cfg = [HJNetworkConfig config];
    cfg.sessionConfiguration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    cfg.useDNS = YES;
    NSString *base = cookieServer.baseUrl;
    cfg.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSURL *u = [NSURL URLWithString:url];
        if (![u.host isEqualToString:@"alpha.test"] && ![u.host isEqualToString:@"beta.test"]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"http://%@", u.host] withString:base];
        node.host = u.host;
        return node;
    };
    HJDownloadSessionManager *mgr = [HJDownloadSessionManager manager:cfg];
    NSString *t1 = [_folder stringByAppendingPathComponent:@"t1.bin"];
    NSString *t2 = [_folder stringByAppendingPathComponent:@"t2.bin"];
    NSString *t3 = [_folder stringByAppendingPathComponent:@"t3.bin"];

    void (^download)(NSString *, NSString *) = ^(NSString *urlStr, NSString *target) {
        XCTestExpectation *done = [self expectationWithDescription:urlStr];
        HJDownloadSessionTask *t = [mgr downloadTaskBreakPointsWithRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:urlStr]]
                                                                targetPath:target cachePath:nil shouldResume:YES
                                                         completionHandler:^(NSURLResponse *response, id responseObject, NSError *error) {
            XCTAssertNil(error);
            [done fulfill];
        }];
        [t resume];
        [self waitForExpectations:@[done] timeout:15];
    };

    download(@"http://alpha.test/alpha", t1);
    download(@"http://alpha.test/check", t2);
    download(@"http://beta.test/check", t3);

    XCTAssertTrue([seenCookies[1] containsString:@"dl=alphaSecret"], @"alpha.test must receive its own cookie");
    XCTAssertFalse([seenCookies[2] containsString:@"dl=alphaSecret"], @"beta.test must not receive alpha.test cookie");
    XCTAssertEqual([mgr.session.configuration.HTTPCookieStorage cookiesForURL:[NSURL URLWithString:base]].count, 0U);
    [mgr invalidateSessionCancelingTasks:YES resetSession:NO];
    [cookieServer stop];
}

/// [N-L6] replaceTarget:withFile:error: must overwrite a dangling symlink when shouldOverwrite is YES, and fail when NO.
- (void)testDownloadOverwritesDanglingSymlinkWhenShouldOverwriteIsYes {
    NSString *missingTarget = [_folder stringByAppendingPathComponent:@"does-not-exist"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:_target withDestinationPath:missingTarget error:nil]);

    HJDownloadResult *overwriteResult = [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:NO setup:^(HJDownloadSessionTask *task) {
        task.shouldOverwrite = YES;
    }];
    XCTAssertNil(overwriteResult.error, @"%@", overwriteResult.error);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:_target], _file);
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:_target error:nil];
    XCTAssertEqualObjects(attrs[NSFileType], NSFileTypeRegular);

    // When shouldOverwrite is NO, dangling symlink must not be overwritten
    XCTAssertTrue([NSFileManager.defaultManager removeItemAtPath:_target error:nil]);
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtPath:_target withDestinationPath:missingTarget error:nil]);
    HJDownloadResult *noOverwriteResult = [self load:[self request:@"/file.bin"] target:_target cache:_cache resume:NO setup:^(HJDownloadSessionTask *task) {
        task.shouldOverwrite = NO;
    }];
    XCTAssertNotNil(noOverwriteResult.error);
}

/// Before: every exception was reported as an invalidated session
- (void)testExceptionsOfTheCallerAreNotCaught {
    HJThrowingDownloadManager *manager = [HJThrowingDownloadManager manager:_config];
    manager.exceptionName = NSInvalidArgumentException;
    XCTAssertThrowsSpecificNamed([manager downloadTaskBreakPointsWithRequest:[self request:@"/file.bin"] targetPath:_target cachePath:_cache
                                                                shouldResume:YES completionHandler:nil],
                                 NSException, NSInvalidArgumentException);
    XCTAssertEqual(manager.afDownloadTasks.count, 0);
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    // The files are free again: another download uses this cache file, and leaves it when it is interrupted
    [self interruptAt:1000];
    XCTAssertTrue([self exists:_cache]);
}

/// A Secure cookie must not go over http because the address was https before DNS. The rest is as without DNS.
- (void)testCookiesFollowTheSchemeThatIsUsedWithDNS {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:@"file"];
        if ([request.path isEqualToString:@"/set"]) response.headers = @{ @"Set-Cookie": @"new=1; Path=/, newsafe=1; Path=/; Secure" };
        return response;
    }];
    NSURL *https = [NSURL URLWithString:@"https://alpha.test/"];
    NSMutableArray<NSSet *> *stored = [NSMutableArray array];
    for (NSString *base in @[@"https://alpha.test", server.baseUrl]) {
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.sessionConfiguration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.useDNS = YES;
        config.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            if (![url hasPrefix:@"https://alpha.test"]) return nil;
            HJDNSNode *node = [HJDNSNode new];
            node.url = [url stringByReplacingOccurrencesOfString:@"https://alpha.test" withString:server.baseUrl];
            node.host = @"alpha.test";
            return node;
        };
        NSURL *own = [NSURL URLWithString:base];
        NSHTTPCookieStorage *jar = config.sessionConfiguration.HTTPCookieStorage;
        [jar setCookies:[NSHTTPCookie cookiesWithResponseHeaderFields:@{ @"Set-Cookie": @"safe=1; Path=/; Secure, plain=1; Path=/" } forURL:https]
                 forURL:https mainDocumentURL:nil];
        HJDownloadSessionManager *manager = [HJDownloadSessionManager manager:config];
        for (NSString *path in @[@"/check", @"/set"]) {
            XCTestExpectation *done = [self expectationWithDescription:path];
            NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:path]]];
            [[manager downloadTaskBreakPointsWithRequest:request targetPath:[_folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
                                               cachePath:nil shouldResume:YES completionHandler:^(NSURLResponse *response, id object, NSError *error) {
                XCTAssertNil(error);
                [done fulfill];
            }] resume];
            [self waitForExpectations:@[done] timeout:15];
        }
        if (own.host.length && [own.host isEqualToString:@"alpha.test"]) {
            XCTAssertEqualObjects(server.requests[0].headers[@"cookie"], @"plain=1");
        }
        NSMutableSet *names = [NSMutableSet set];
        for (NSHTTPCookie *cookie in manager.session.configuration.HTTPCookieStorage.cookies) {
            if ([cookie.domain isEqualToString:own.host] && [cookie.name hasPrefix:@"new"]) [names addObject:cookie.name];
        }
        [stored addObject:names];
        [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    }
    XCTAssertEqualObjects(stored[0], stored[1]);
    XCTAssertTrue([stored[0] containsObject:@"new"]);
    [server stop];
}

@end
