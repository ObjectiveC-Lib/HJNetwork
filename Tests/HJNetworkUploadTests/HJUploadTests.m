//
//  HJUploadTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import "AFNetworking.h"
#import <HJNetwork/HJNetworkCommon.h>
#import <HJNetwork/HJUpload.h>
#import <HJTask/HJTask.h>
#import <stdatomic.h>
#import "HJTestConcurrency.h"
#import "HJTestServer.h"

/// Sends a fragment; the query has its index
@interface HJUploadTestRequest : HJBaseRequest
@property (nonatomic, copy) NSString *url;
@property (nonatomic, strong) HJUploadFileFragment *fragment;
@end

@implementation HJUploadTestRequest
- (NSString *)requestUrl { return [self.url stringByAppendingFormat:@"/upload?%lu", (unsigned long)self.fragment.index]; }
- (NSInteger)cacheTimeInSeconds { return -1; }
- (HJRequestMethod)requestMethod { return HJRequestMethodPOST; }
- (AFConstructingBlock)constructingBodyBlock {
    NSData *data = [self.fragment fetchData];
    return ^(id<AFMultipartFormData> form) {
        [form appendPartWithFormData:data name:@"file"];
    };
}
@end

/// Sends nothing: the test reports the progress and the result
@interface HJUploadFakeRequest : HJCoreRequest
/// With a lock: whoever sees YES also has to see the blocks that were set before
@property (nonatomic, assign, readonly) BOOL isStarted;
@property (nonatomic, assign) BOOL isStopped;
@end

@implementation HJUploadFakeRequest {
    BOOL _isStarted;
}
- (void)start { @synchronized (self) { _isStarted = YES; } }
- (BOOL)isStarted { @synchronized (self) { return _isStarted; } }
- (void)stop { self.isStopped = YES; }
- (void)send:(int64_t)bytes of:(int64_t)total {
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:total];
    progress.completedUnitCount = bytes;
    self.uploadProgressBlock(progress);
}
@end

/// The size of the encrypted data is not the sum of those of its parts
@interface HJUploadRoundingConfig : HJUploadConfig
@end

@implementation HJUploadRoundingConfig
- (unsigned long long)cryptoDataSize:(unsigned long long)size { return size / 16 * 16; }
@end

@interface HJUploadManager (Testing)
- (HJTaskManager *)taskManagerWithLimit:(NSInteger)limit;
@end

@interface HJUploadTests : XCTestCase
@end

@implementation HJUploadTests {
    HJTestServer *_server;
    HJUploadConfig *_config;
    NSString *_path;
    NSData *_data;
    HJUploadPreprocessBlock _preprocess;
    atomic_int _failures;       ///< This many answers have the status _status, then they are good
    atomic_int _status;
    atomic_int _delay;          ///< Milliseconds
    
    // Of the last upload
    NSInteger _completions;
    HJUploadStatus _result;
    HJUploadKey _resultKey;
    id _info;
    NSError *_error;
    NSMutableArray<NSNumber *> *_progress;
    int64_t _total;
}

- (void)setUp {
    _status = 503;
    __weak typeof(self) weakSelf = self;
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"index": request.query ?: @"" }];
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return response;
        if (atomic_fetch_sub(&self->_failures, 1) > 0) response.statusCode = atomic_load(&self->_status);
        response.delay = atomic_load(&self->_delay) / 1000.0;
        return response;
    }];
    XCTAssertNotNil(_server);
    _config = [HJUploadConfig defaultConfig];
    _config.retryInterval = 0;
    _progress = [NSMutableArray array];
    _path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".bin"]];
    [self writeFile:1000];
}

- (void)tearDown {
    [_server stop];
    _server = nil;
    _preprocess = nil;
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
}

#pragma mark - Helpers

- (void)writeFile:(NSUInteger)length {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    uint8_t *bytes = data.mutableBytes;
    for (NSUInteger i = 0; i < length; i++) bytes[i] = 'a' + (i * 7 + i / 26) % 26;
    _data = data;
    XCTAssertTrue([data writeToFile:_path atomically:NO]);
}

- (void)useFragments:(NSUInteger)size {
    _config.fragmentEnable = YES;
    _config.fragmentSize = size;
}

- (void)useRetries:(NSUInteger)count {
    _config.retryEnable = YES;
    _config.retryCount = count;
}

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

- (HJUploadTestRequest *)requestFor:(HJUploadFileFragment *)fragment {
    HJUploadTestRequest *request = [HJUploadTestRequest new];
    request.url = _server.baseUrl;
    request.fragment = fragment;
    return request;
}

- (HJUploadKey)start:(HJUploadRequestBlock)request {
    _completions = 0;
    [_progress removeAllObjects];
    HJUploadPreprocessBlock preprocess = _preprocess ?: ^NSDictionary *(HJUploadFileBlock *block) { return nil; };
    return [HJUploadManager uploadWithFilePath:_path url:nil config:_config preprocess:preprocess uploadRequest:request uploadProgress:^(NSProgress *progress) {
        XCTAssertTrue(NSThread.isMainThread);
        [self->_progress addObject:@(progress.completedUnitCount)];
        self->_total = progress.totalUnitCount;
    } uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id info, NSError *error) {
        XCTAssertTrue(NSThread.isMainThread);
        self->_completions++;
        self->_result = status;
        self->_resultKey = key;
        self->_info = info;
        self->_error = error;
    }];
}

- (HJUploadKey)start {
    return [self start:^HJCoreRequest *(HJUploadFileFragment *fragment) { return [self requestFor:fragment]; }];
}

- (void)waitForCompletion {
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_completions > 0); }], @"no completion");
    [self waitFor:0.1];
    XCTAssertEqual(_completions, 1);
}

- (void)run {
    [self start];
    [self waitForCompletion];
}

/// Puts the fragments the server has received together
- (void)checkReceivedFragments:(NSUInteger)count {
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    XCTAssertNil(_error);
    XCTAssertEqual(_server.requests.count, count);
    XCTAssertEqual([_info count], count);
    NSArray *requests = [_server.requests sortedArrayUsingComparator:^(HJTestServerRequest *a, HJTestServerRequest *b) {
        return [@(a.query.integerValue) compare:@(b.query.integerValue)];
    }];
    NSMutableData *received = [NSMutableData data];
    NSData *separator = [@"\r\n\r\n" dataUsingEncoding:NSUTF8StringEncoding], *end = [@"\r\n--" dataUsingEncoding:NSUTF8StringEncoding];
    for (HJTestServerRequest *request in requests) {
        NSData *body = request.body;
        NSUInteger from = NSMaxRange([body rangeOfData:separator options:0 range:NSMakeRange(0, body.length)]);
        NSUInteger to = [body rangeOfData:end options:0 range:NSMakeRange(from, body.length - from)].location;
        XCTAssertNotEqual(to, NSNotFound);
        if (to != NSNotFound) [received appendData:[body subdataWithRange:NSMakeRange(from, to - from)]];
    }
    XCTAssertEqualObjects(received, _data);
}

/// Goes up to the size of the file, and never back
- (void)checkProgress {
    XCTAssertEqualObjects(_progress, [_progress sortedArrayUsingSelector:@selector(compare:)]);
    XCTAssertEqualObjects(_progress.lastObject, @(_data.length));
    XCTAssertEqual(_total, (int64_t)_data.length);
}

#pragma mark - Files

- (void)testSingleFile {
    HJUploadKey key = [self start];
    XCTAssertGreaterThan(key.length, 0);
    [self waitForCompletion];
    XCTAssertEqualObjects(_resultKey, key);
    [self checkReceivedFragments:1];
    [self checkProgress];
}

- (void)testFragments {
    [self useFragments:300];
    [self run];
    [self checkReceivedFragments:4];
    [self checkProgress];
}

- (void)testFragmentSizes {
    for (NSArray<NSNumber *> *sizes in @[@[@250, @4], @[@999, @2], @[@1000, @1], @[@5000, @1], @[@1, @30]]) {
        [_server stop];
        [self setUp];
        if (sizes[0].integerValue == 1) [self writeFile:30];
        [self useFragments:sizes[0].unsignedIntegerValue];
        [self run];
        [self checkReceivedFragments:sizes[1].unsignedIntegerValue];
        [self checkProgress];
    }
}

/// The same as without fragments
- (void)testFragmentSizeZero {
    [self useFragments:0];
    [self run];
    [self checkReceivedFragments:1];
}

- (void)testLargeFile {
    [self writeFile:5000000];
    [self useFragments:1000000];
    [self run];
    [self checkReceivedFragments:5];
    [self checkProgress];
}

- (void)testEmptyFile {
    [self writeFile:0];
    [self run];
    [self checkReceivedFragments:1];
}

- (void)testEmptyFileWithFragments {
    [self writeFile:0];
    [self useFragments:100];
    [self run];
    [self checkReceivedFragments:1];
}

- (void)checkFailureWithoutRequest {
    XCTAssertEqual(_result, HJUploadStatusFailure);
    XCTAssertNotNil(_error);
    XCTAssertEqual(_server.requests.count, 0);
}

- (void)testMissingFile {
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
    [self useRetries:3];
    HJUploadKey key = [self start];
    XCTAssertNotNil(key);
    [self waitForCompletion];
    XCTAssertEqualObjects(_resultKey, key);
    [self checkFailureWithoutRequest];
}

- (void)testDirectory {
    _path = NSTemporaryDirectory();
    [self start];
    _path = @"";
    [self waitForCompletion];
    [self checkFailureWithoutRequest];
}

- (void)testEmptyPath {
    _path = @"";
    [self run];
    [self checkFailureWithoutRequest];
}

/// On a device, the home folder itself can't be written to
- (NSString *)pathOutsideOfTemporaryDirectory {
    NSString *folder = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    return [folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
}

/// For example in the container of an app group
- (void)testFileInAnotherFolder {
    _path = [self pathOutsideOfTemporaryDirectory];
    [self writeFile:500];
    [self run];
    [self checkReceivedFragments:1];
}

/// The path has the temporary directory in it, but not at its beginning, like /private/var/... on a device
- (void)testFileInSimilarFolder {
    NSString *folder = [self pathOutsideOfTemporaryDirectory];
    _path = [[folder stringByAppendingPathComponent:NSTemporaryDirectory()] stringByAppendingPathComponent:@"file"];
    [NSFileManager.defaultManager createDirectoryAtPath:_path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [self writeFile:500];
    [self run];
    [self checkReceivedFragments:1];
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}

- (void)testPathsOfTheBlock {
    _path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"文件 1#50%.PNG"];
    [self writeFile:500];
    __block NSString *path = nil, *name = nil;
    __block NSURL *url = nil;
    __block HJFileType type = HJFileTypeUnknown;
    _preprocess = ^NSDictionary *(HJUploadFileBlock *block) {
        path = block.absolutePath;
        name = block.name;
        url = block.absolutePathURL;
        type = block.fileType;
        return nil;
    };
    [self run];
    [self checkReceivedFragments:1];
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path ?: @""], _data);
    XCTAssertEqualObjects([NSData dataWithContentsOfURL:url ?: [NSURL fileURLWithPath:@"/none"]], _data);
    XCTAssertEqualObjects(name, _path.lastPathComponent);
    XCTAssertEqual(type, HJFileTypeImage);
}

- (void)testNoConfig {
    _config = nil;
    [self run];
    [self checkReceivedFragments:1];
}

- (void)testEncryptedSizes {
    _config = [HJUploadRoundingConfig new];
    _config.cryptoEnable = YES;
    [self useFragments:300];
    [self run];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 4);
}

#pragma mark - Progress

- (NSMutableArray<HJUploadFakeRequest *> *)startFakes {
    NSMutableArray *requests = [NSMutableArray array];
    [self start:^HJCoreRequest *(HJUploadFileFragment *fragment) {
        HJUploadFakeRequest *request = [HJUploadFakeRequest new];
        @synchronized (requests) {
            [requests addObject:request];
        }
        return request;
    }];
    NSUInteger count = _config.fragmentEnable ? (_data.length - 1) / _config.fragmentSize + 1 : 1;
    XCTAssertTrue([self waitUntil:^BOOL{
        @synchronized (requests) {
            return requests.count == count && [[requests valueForKey:@"isStarted"] indexOfObject:@NO] == NSNotFound;
        }
    }]);
    return requests;
}

/// The requests also count the bytes around the data of the file
- (void)testProgressOfOneRequest {
    HJUploadFakeRequest *request = [self startFakes].firstObject;
    for (int i = 1; i <= 10; i++) {
        [request send:i * 200 of:2000];
        [self waitFor:0.02];
    }
    XCTAssertEqualObjects(_progress, (@[@100, @200, @300, @400, @500, @600, @700, @800, @900]), @"the end only with the answer");
    XCTAssertEqual(_total, 1000);
    request.successCompletionBlock(request);
    [self waitForCompletion];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    [self checkProgress];
}

- (void)testProgressOfFragments {
    [self useFragments:250];
    NSArray<HJUploadFakeRequest *> *requests = [self startFakes];
    int step = 0;
    for (NSNumber *half in @[@100, @200]) {
        for (HJUploadFakeRequest *request in requests) {
            [request send:half.intValue of:200];
            [self waitFor:0.02];
            XCTAssertEqualObjects(_progress.lastObject, @(MIN(++step, 7) * 125));
        }
    }
    for (HJUploadFakeRequest *request in requests) request.successCompletionBlock(request);
    [self waitForCompletion];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    [self checkProgress];
}

- (void)testProgressWithRetry {
    [self writeFile:3000000];
    _failures = 1;
    [self useRetries:3];
    [self run];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 2);
    [self checkProgress];
}

/// The app's own block is called, too
- (void)testProgressBlockOfTheRequest {
    __block int64_t sent = 0;
    [self start:^HJCoreRequest *(HJUploadFileFragment *fragment) {
        HJUploadTestRequest *request = [self requestFor:fragment];
        request.uploadProgressBlock = ^(NSProgress *progress) { sent = progress.completedUnitCount; };
        return request;
    }];
    [self waitForCompletion];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    [self checkProgress];
    XCTAssertGreaterThan(sent, 1000);
}

#pragma mark - Requests

- (void)testNoRequest {
    [self useFragments:300];
    [self start:^HJCoreRequest *(HJUploadFileFragment *fragment) { return nil; }];
    [self waitForCompletion];
    [self checkFailureWithoutRequest];
}

- (void)testPreprocess {
    __block NSInteger calls = 0;
    HJTestServer *server = _server;
    _preprocess = ^NSDictionary *(HJUploadFileBlock *block) {
        XCTAssertEqual(block.fragments.count, 4);
        XCTAssertEqual(server.requests.count, 0);
        calls++;
        return nil;
    };
    [self useFragments:300];
    [self run];
    XCTAssertEqual(calls, 1);
    [self checkReceivedFragments:4];
}

- (void)testPreprocessStopsTheUpload {
    [self useRetries:3];
    for (NSErrorDomain domain in @[@"app", NSURLErrorDomain]) {
        _preprocess = ^NSDictionary *(HJUploadFileBlock *block) {
            block.error = [NSError errorWithDomain:domain code:NSURLErrorTimedOut userInfo:nil];
            return @{ @"reason": @"no" };
        };
        [self run];
        [self checkFailureWithoutRequest];
        XCTAssertEqualObjects(_error.domain, domain);
        XCTAssertEqualObjects(_info, @{ @"reason": @"no" });
    }
}

/// Fragments that were uploaded before
- (void)testPreprocessSkipsFragments {
    [self useFragments:300];
    _preprocess = ^NSDictionary *(HJUploadFileBlock *block) {
        block.fragments[0].status = HJUploadStatusSuccess;
        block.fragments[2].status = HJUploadStatusSuccess;
        return nil;
    };
    [self run];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 2);
    [self checkProgress];
    
    _preprocess = ^NSDictionary *(HJUploadFileBlock *block) {
        for (HJUploadFileFragment *fragment in block.fragments) fragment.status = HJUploadStatusSuccess;
        return nil;
    };
    [self run];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 2);
}

#pragma mark - Failures

- (void)testRetriesOnlyFailedFragments {
    _failures = 2;
    [self useFragments:300];
    [self useRetries:3];
    [self run];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    XCTAssertNil(_error);
    XCTAssertEqual(_server.requests.count, 6);
    XCTAssertEqual([_info count], 4);
    [self checkProgress];
}

- (void)testGivesUp {
    _failures = 100;
    [self useRetries:2];
    [self run];
    XCTAssertEqual(_result, HJUploadStatusFailure);
    XCTAssertNotNil(_error);
    XCTAssertEqual(_server.requests.count, 3);
}

- (void)testNoRetryByDefault {
    _failures = 100;
    [self run];
    XCTAssertEqual(_result, HJUploadStatusFailure);
    XCTAssertEqual(_server.requests.count, 1);
}

- (void)testNoRetryForClientErrors {
    _failures = 100;
    [self useRetries:3];
    for (NSNumber *status in @[@400, @401, @403, @413]) {
        _status = status.intValue;
        NSUInteger count = _server.requests.count;
        [self run];
        XCTAssertEqual(_result, HJUploadStatusFailure);
        XCTAssertEqual(_server.requests.count - count, 1, @"%@", status);
    }
}

- (void)testShouldRetryBlock {
    _failures = 2;
    _status = 404;
    [self useRetries:3];
    _config.shouldRetryBlock = ^BOOL(HJCoreRequest *request, NSError *error) {
        XCTAssertNotNil(error);
        return request.response.statusCode == 404;
    };
    [self run];
    XCTAssertEqual(_result, HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 3);
    
    _failures = 100;
    _status = 503;
    [self run];
    XCTAssertEqual(_result, HJUploadStatusFailure);
    XCTAssertEqual(_server.requests.count, 4);
}

- (void)testNoCallbacks {
    [HJUploadManager uploadWithFilePath:_path url:nil config:nil preprocess:nil uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
        return [self requestFor:fragment];
    } uploadProgress:nil uploadCompletion:nil];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 1); }]);
    [self waitFor:0.1];
}

/// Several files in a task manager of the app. Only what is missing is sent again.
- (void)testSourceRunsAgain {
    NSString *other = [_path stringByAppendingString:@"2"];
    [_data writeToFile:other atomically:NO];
    [self useFragments:600];
    _failures = 1;
    [self useRetries:0];
    HJUploadFileSource *source = [[HJUploadFileSource alloc] initWithFilePaths:@[_path, other] urls:@[@"url"] config:_config];
    source.request = ^HJCoreRequest *(HJUploadFileFragment *fragment) { return [self requestFor:fragment]; };
    XCTAssertEqual(source.size, 2000);
    XCTAssertEqualObjects(source.blocks[0].fragments[1].requestUrl, @"url");
    XCTAssertNil(source.blocks[1].requestUrl);
    
    HJTaskManager *manager = [HJTaskManager new];
    manager.qualityOfService = NSQualityOfServiceUserInitiated;
    for (NSNumber *count in @[@4, @5]) {
        __block BOOL done = NO;
        __block int64_t bytes = 0;
        [manager runTask:source progress:^(HJTaskKey key, NSProgress *progress) {
            bytes = progress.completedUnitCount;
        } completion:^(HJTaskKey key, HJTaskStage stage, id info, NSError *error) {
            done = YES;
        }];
        XCTAssertTrue([self waitUntil:^{ return done; }]);
        XCTAssertEqual(_server.requests.count, count.unsignedIntegerValue);
        XCTAssertEqual(source.status, count.intValue == 4 ? HJUploadStatusFailure : HJUploadStatusSuccess);
        XCTAssertEqual(source.error == nil, count.intValue == 5);
        if (count.intValue == 5) XCTAssertEqual(bytes, 2000);
    }
    XCTAssertEqual(source.blocks[0].status, HJUploadStatusSuccess);
    XCTAssertEqual(source.blocks[1].status, HJUploadStatusSuccess);
    [NSFileManager.defaultManager removeItemAtPath:other error:nil];
}

- (void)testFailureCancelsFilesStillWaitingForTheirFirstFragment {
    NSString *other = [_path stringByAppendingString:@"2"];
    [_data writeToFile:other atomically:NO];
    [self useFragments:600];
    _config.retryEnable = NO;
    _config.maxConcurrentFragmentCount = 1;
    _failures = 1;
    _status = 400;
    HJUploadFileSource *source = [[HJUploadFileSource alloc] initWithFilePaths:@[_path, other] urls:nil config:_config];
    source.request = ^HJCoreRequest *(HJUploadFileFragment *fragment) { return [self requestFor:fragment]; };
    HJTaskManager *manager = [HJTaskManager new];
    manager.qualityOfService = NSQualityOfServiceUserInitiated;
    for (int attempt = 0; attempt < 2; attempt++) {
        XCTestExpectation *done = [self expectationWithDescription:@"upload finished"];
        [manager runTask:source progress:nil completion:^(HJTaskKey key, HJTaskStage stage, id info, NSError *error) {
            [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:10];
        XCTAssertEqual(_server.requests.count, attempt ? 5 : 1);
        XCTAssertEqual(source.status, attempt ? HJUploadStatusSuccess : HJUploadStatusFailure);
        XCTAssertEqual(source.blocks[0].status, attempt ? HJUploadStatusSuccess : HJUploadStatusFailure);
        XCTAssertEqual(source.blocks[1].status, attempt ? HJUploadStatusSuccess : HJUploadStatusCancel);
        for (HJUploadFileFragment *fragment in source.blocks[1].fragments) {
            XCTAssertEqual(fragment.status, attempt ? HJUploadStatusSuccess : HJUploadStatusCancel);
        }
    }
    [NSFileManager.defaultManager removeItemAtPath:other error:nil];
}

/// The others would be useless
- (void)testFailureStopsTheOtherFragments {
    [self useFragments:300];
    NSArray<HJUploadFakeRequest *> *requests = [self startFakes];
    requests[1].failureCompletionBlock(requests[1]);
    [self waitForCompletion];
    XCTAssertEqual(_result, HJUploadStatusFailure);
    XCTAssertNotNil(_error);
    XCTAssertTrue(requests[0].isStopped);
    XCTAssertTrue(requests[2].isStopped);
    XCTAssertTrue(requests[3].isStopped);
}

#pragma mark - Cancel

- (void)testCancelWhileRunning {
    _delay = 20000;
    [self useFragments:300];
    NSHashTable *requests = [NSHashTable weakObjectsHashTable];
    HJUploadKey key = [self start:^HJCoreRequest *(HJUploadFileFragment *fragment) {
        HJCoreRequest *request = [self requestFor:fragment];
        @synchronized (requests) {
            [requests addObject:request];
        }
        return request;
    }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 4); }]);
    [HJUploadManager cancelUpload:key];
    [self waitForCompletion];
    XCTAssertEqual(_result, HJUploadStatusCancel);
    XCTAssertTrue([self waitUntil:^BOOL{
        @synchronized (requests) {
            return requests.allObjects.count == 0;
        }
    }], @"not stopped");
}

/// No progress yet
- (void)testCancelBeforeProgress {
    [self useFragments:300];
    NSArray<HJUploadFakeRequest *> *requests = [self startFakes];
    [HJUploadManager cancelAllUpload];
    [self waitForCompletion];
    XCTAssertEqual(_result, HJUploadStatusCancel);
    for (HJUploadFakeRequest *request in requests) XCTAssertTrue(request.isStopped);
}

- (void)testCancelWhileWaiting {
    _failures = 100;
    [self useRetries:3];
    _config.retryInterval = 1;
    NSObject *object = [NSObject new];
    __weak NSObject *weakObject = object;
    HJUploadKey key = nil;
    @autoreleasepool {
        key = [self start:^HJCoreRequest *(HJUploadFileFragment *fragment) {
            [object self];
            return [self requestFor:fragment];
        }];
        object = nil;
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(self->_server.requests.count == 1); }]);
    [self waitFor:0.3];
    [HJUploadManager cancelUpload:key];
    [self waitForCompletion];
    XCTAssertEqual(_result, HJUploadStatusCancel);
    [self waitFor:1.2];
    XCTAssertEqual(_server.requests.count, 1);
    XCTAssertNil(weakObject, @"kept after the cancel");
}

- (void)testCancelWhilePreprocessing {
    __block atomic_int state = 0;
    _preprocess = ^NSDictionary *(HJUploadFileBlock *block) {
        atomic_store(&state, 1);
        while (atomic_load(&state) == 1) usleep(1000);
        return nil;
    };
    HJUploadKey key = [self start];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(atomic_load(&state) == 1); }]);
    [HJUploadManager cancelUpload:key];
    [self waitForCompletion];
    XCTAssertEqual(_result, HJUploadStatusCancel);
    atomic_store(&state, 2);
    [self waitFor:0.3];
    XCTAssertEqual(_server.requests.count, 0);
}

- (void)testCancelUnknownKey {
    [HJUploadManager cancelUpload:nil];
    [HJUploadManager cancelUpload:@"unknown"];
}

#pragma mark - Managers

/// Starts an upload that waits for the test
- (HJUploadKey)startIdleIn:(HJUploadManager *)manager requests:(NSMutableArray<HJUploadFakeRequest *> *)requests completion:(void (^)(HJUploadStatus status))completion {
    return [manager uploadWithFilePath:_path url:nil config:_config preprocess:nil uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
        HJUploadFakeRequest *request = [HJUploadFakeRequest new];
        @synchronized (requests) {
            [requests addObject:request];
        }
        return request;
    } uploadProgress:nil uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id info, NSError *error) {
        completion(status);
    }];
}

- (BOOL)wait:(NSArray<HJUploadFakeRequest *> *)requests count:(NSUInteger)count {
    return [self waitUntil:^BOOL{
        @synchronized (requests) {
            return requests.count == count && [[requests valueForKey:@"isStarted"] indexOfObject:@NO] == NSNotFound;
        }
    }];
}

/// Each has its own limits
- (void)testManagersHaveTheirOwnLimits {
    _config.maxConcurrentCount = 1;
    HJUploadManager *first = [HJUploadManager new], *second = [HJUploadManager new];
    NSMutableArray *firstRequests = [NSMutableArray array], *secondRequests = [NSMutableArray array];
    __block NSInteger ended = 0;
    for (int i = 0; i < 2; i++) {
        [self startIdleIn:first requests:firstRequests completion:^(HJUploadStatus status) { ended++; }];
        [self startIdleIn:second requests:secondRequests completion:^(HJUploadStatus status) { ended++; }];
    }
    XCTAssertTrue([self wait:firstRequests count:1]);
    XCTAssertTrue([self wait:secondRequests count:1]);
    [self waitFor:0.1];
    XCTAssertTrue([self wait:firstRequests count:1]);
    XCTAssertTrue([self wait:secondRequests count:1]);
    [first cancelAllUpload];
    [second cancelAllUpload];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(ended == 4); }]);
}

- (void)testManagersCancelOnlyTheirUploads {
    HJUploadManager *first = [HJUploadManager new], *second = [HJUploadManager new];
    NSMutableArray<HJUploadFakeRequest *> *requests = [NSMutableArray array], *otherRequests = [NSMutableArray array];
    __block NSInteger cancelled = 0, otherEnded = 0;
    HJUploadKey key = [self startIdleIn:first requests:requests completion:^(HJUploadStatus status) {
        if (status == HJUploadStatusCancel) cancelled++;
    }];
    [self startIdleIn:first requests:requests completion:^(HJUploadStatus status) {
        if (status == HJUploadStatusCancel) cancelled++;
    }];
    XCTAssertTrue([self wait:requests count:2]);
    [second cancelUpload:key];
    [second cancelAllUpload];
    [HJUploadManager cancelUpload:key];
    [HJUploadManager cancelAllUpload];
    [self waitFor:0.1];
    XCTAssertEqual(cancelled, 0);
    
    HJUploadKey otherKey = [self startIdleIn:second requests:otherRequests completion:^(HJUploadStatus status) { otherEnded++; }];
    XCTAssertTrue([self wait:otherRequests count:1]);
    [first cancelUpload:key];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(cancelled == 1); }]);
    [first cancelAllUpload];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(cancelled == 2); }]);
    [self waitFor:0.1];
    XCTAssertEqual(otherEnded, 0);
    XCTAssertFalse(otherRequests[0].isStopped);
    [second cancelUpload:otherKey];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(otherEnded == 1); }]);
}

/// Its uploads are cancelled, and the app is told
- (void)testManagerIsReleased {
    NSMutableArray<HJUploadFakeRequest *> *requests = [NSMutableArray array];
    __block HJUploadStatus result = HJUploadStatusWaiting;
    __weak HJUploadManager *weakManager = nil;
    @autoreleasepool {
        HJUploadManager *manager = [HJUploadManager new];
        weakManager = manager;
        [self startIdleIn:manager requests:requests completion:^(HJUploadStatus status) { result = status; }];
        XCTAssertTrue([self wait:requests count:1]);
        XCTAssertEqual(result, HJUploadStatusWaiting);
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakManager == nil && result != HJUploadStatusWaiting); }]);
    XCTAssertEqual(result, HJUploadStatusCancel);
    XCTAssertTrue(requests[0].isStopped);
}

- (void)testCallbackQueue {
    static int queueKey;
    dispatch_queue_t queue = dispatch_queue_create("upload", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_set_specific(queue, &queueKey, &queueKey, NULL);
    HJUploadManager *manager = [HJUploadManager new];
    XCTAssertEqual(manager.callbackQueue, dispatch_get_main_queue());
    for (NSNumber *isOwn in @[@NO, @YES, @NO]) {
        manager.callbackQueue = isOwn.boolValue ? queue : nil;
        XCTAssertEqual(manager.callbackQueue, isOwn.boolValue ? queue : dispatch_get_main_queue());
        __block atomic_int wrong = 0, calls = 0, ended = 0;
        void (^check)(void) = ^{
            atomic_fetch_add(&calls, 1);
            BOOL isRight = isOwn.boolValue ? dispatch_get_specific(&queueKey) != NULL : NSThread.isMainThread;
            if (!isRight) atomic_fetch_add(&wrong, 1);
        };
        [manager uploadWithFilePath:_path url:nil config:_config preprocess:nil uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
            return [self requestFor:fragment];
        } uploadProgress:^(NSProgress *progress) {
            check();
        } uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id info, NSError *error) {
            check();
            atomic_store(&ended, 1);
        }];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(atomic_load(&ended) == 1); }]);
        XCTAssertEqual(atomic_load(&wrong), 0);
        XCTAssertGreaterThan(atomic_load(&calls), 1);
    }
}

/// Before: below everything else, so that an upload could start seconds later on a busy device
- (void)testPriority {
    HJUploadManager *manager = [HJUploadManager new];
    XCTAssertEqual([manager taskManagerWithLimit:0].qualityOfService, NSQualityOfServiceUserInitiated);
    XCTAssertEqual([manager taskManagerWithLimit:2].qualityOfService, NSQualityOfServiceUserInitiated);
}

#pragma mark - Memory and threads

- (void)testRelease {
    [self useFragments:300];
    [self useRetries:1];
    for (NSNumber *failures in @[@0, @1, @100]) {
        _failures = failures.intValue;
        NSObject *object = [NSObject new];
        __weak NSObject *weakObject = object;
        __weak __block HJUploadFileFragment *weakFragment = nil;
        @autoreleasepool {
            [self start:^HJCoreRequest *(HJUploadFileFragment *fragment) {
                [object self];
                if (fragment.index == 0) weakFragment = fragment;
                return [self requestFor:fragment];
            }];
            object = nil;
            [self waitForCompletion];
        }
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakObject == nil && weakFragment == nil); }], @"%@", failures);
    }
}

- (void)testConcurrentUploads {
    _failures = 10;
    [self useFragments:250];
    [self useRetries:20];
    __block NSInteger succeeded = 0, ended = 0;
    HJUploadConfig *config = _config;
    NSMutableSet *keys = [NSMutableSet set];
    HJTestConcurrently(30, ^(size_t i) {
        HJUploadKey key = [HJUploadManager uploadWithFilePath:self->_path url:nil config:config preprocess:^NSDictionary *(HJUploadFileBlock *block) {
            return nil;
        } uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
            return [self requestFor:fragment];
        } uploadProgress:^(NSProgress *progress) {
        } uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id info, NSError *error) {
            ended++;
            if (status == HJUploadStatusSuccess) succeeded++;
        }];
        @synchronized (keys) {
            [keys addObject:key];
        }
        if (i % 3 == 0) [HJUploadManager cancelUpload:key];
    });
    XCTAssertEqual(keys.count, 30);
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(ended == 30); }]);
    [self waitFor:0.2];
    XCTAssertEqual(ended, 30);
    XCTAssertEqual(succeeded, 20);
}

/// The same file many times: two uploads with the same key would cancel each other
- (void)testKeysAreUnique {
    NSMutableSet *keys = [NSMutableSet set];
    for (int i = 0; i < 2000; i++) {
        @autoreleasepool {
            [keys addObject:[[HJUploadFileSource alloc] initWithFilePaths:@[_path] urls:@[] config:_config].sourceId];
        }
    }
    XCTAssertEqual(keys.count, 2000);
}

@end
