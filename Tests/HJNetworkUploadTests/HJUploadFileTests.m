//
//  HJUploadFileTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import "AFNetworking.h"
#import <HJNetwork/HJNetworkCommon.h>
#import <HJNetwork/HJUpload.h>
#import <HJTask/HJTask.h>
#import <fcntl.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <sys/param.h>
#import <unistd.h>
#import "HJTestConcurrency.h"
#import "HJTestServer.h"

/// Inverts the bytes, and puts 16 bytes before each piece of bufferSize
@interface HJUploadCryptoConfig : HJUploadConfig
@end

@implementation HJUploadCryptoConfig
- (unsigned long long)cryptoDataSize:(unsigned long long)size {
    return size + (size + self.bufferSize - 1) / self.bufferSize * 16;
}
- (NSData *)cryptoData:(NSData *)data {
    NSMutableData *result = [NSMutableData dataWithLength:16];
    [result appendData:data];
    uint8_t *bytes = result.mutableBytes;
    for (NSUInteger i = 0; i < result.length; i++) bytes[i] = ~bytes[i];
    return result;
}
@end

/// Everything in HJUploadConfig is optional
@interface HJUploadMinimalConfig : NSObject <HJUploadConfig>
@end

@implementation HJUploadMinimalConfig
@synthesize fragmentEnable, fragmentSize;
@end

/// Sends the fragment with a stream: as a part of a form, or as the body itself
@interface HJUploadStreamRequest : HJBaseRequest
@property (nonatomic, copy) NSString *url;
@property (nonatomic, strong) HJUploadFileFragment *fragment;
@property (nonatomic, assign) BOOL isRaw;
@end

@implementation HJUploadStreamRequest
- (NSString *)requestUrl { return [self.url stringByAppendingFormat:@"/upload?%lu", (unsigned long)self.fragment.index]; }
- (NSInteger)cacheTimeInSeconds { return -1; }
- (HJRequestMethod)requestMethod { return HJRequestMethodPOST; }
- (unsigned long long)length { return self.fragment.cryptoEnable ? self.fragment.cryptoSize : self.fragment.size; }
- (AFConstructingBlock)constructingBodyBlock {
    if (self.isRaw) return nil;
    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:self.fragment];
    int64_t length = (int64_t)self.length;
    return ^(id<AFMultipartFormData> form) {
        [form appendPartWithInputStream:stream name:@"file" fileName:@"file" length:length mimeType:@"application/octet-stream"];
    };
}
- (NSURLRequest *)buildCustomUrlRequest {
    if (!self.isRaw) return nil;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:self.requestUrl]];
    request.HTTPMethod = @"PUT";
    request.HTTPBodyStream = [[HJUploadInputStream alloc] initWithFragment:self.fragment];
    [request setValue:@(self.length).stringValue forHTTPHeaderField:@"Content-Length"];
    return request;
}
@end

/// Sends nothing
@interface HJUploadIdleRequest : HJCoreRequest
@property (nonatomic, strong) HJUploadFileFragment *fragment;
@property (nonatomic, assign) BOOL isStarted;
@end

@implementation HJUploadIdleRequest
- (void)start { self.isStarted = YES; }
- (void)stop {}
@end

#import <fcntl.h>
#import <sys/stat.h>

@interface HJUploadFileTests : XCTestCase
@end

@implementation HJUploadFileTests {
    NSString *_path;
    NSData *_data;
    HJUploadConfig *_config;
    HJTestServer *_server;
}

- (void)setUp {
    _config = [HJUploadConfig defaultConfig];
    _config.retryInterval = 0;
    _path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [self writeFile:100000];
}

- (void)tearDown {
    [_server stop];
    _server = nil;
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
}

#pragma mark - Helpers

- (void)writeFile:(NSUInteger)length {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    uint8_t *bytes = data.mutableBytes;
    for (NSUInteger i = 0; i < length; i++) bytes[i] = (uint8_t)(i * 31 + i / 251);
    _data = data;
    XCTAssertTrue([data writeToFile:_path atomically:NO]);
}

- (void)startServerWithFailures:(NSInteger)failures {
    __block NSInteger count = failures;
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{ @"index": request.query ?: @"" }];
        if (count-- > 0) response.statusCode = 503;
        return response;
    }];
    XCTAssertNotNil(_server);
}

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while (YES) {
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

- (void)useFragments:(NSUInteger)size {
    _config.fragmentEnable = YES;
    _config.fragmentSize = size;
}

- (HJUploadFileSource *)source {
    HJUploadFileSource *source = [[HJUploadFileSource alloc] initWithFilePaths:@[_path] urls:@[@"url"] config:_config];
    source.request = ^HJCoreRequest *(HJUploadFileFragment *fragment) { return [self requestFor:fragment]; };
    return source;
}

- (HJUploadStreamRequest *)requestFor:(HJUploadFileFragment *)fragment {
    HJUploadStreamRequest *request = [HJUploadStreamRequest new];
    request.url = _server.baseUrl;
    request.fragment = fragment;
    return request;
}

- (HJUploadStatus)run:(HJUploadFileSource *)source {
    HJTaskManager *manager = [HJTaskManager new];
    manager.qualityOfService = NSQualityOfServiceUserInitiated;
    __block BOOL done = NO;
    [manager runTask:source progress:nil completion:^(HJTaskKey key, HJTaskStage stage, id info, NSError *error) {
        XCTAssertEqual(stage, HJTaskStageFinished);
        done = YES;
    }];
    XCTAssertTrue([self waitUntil:^{ return done; }], @"no completion");
    return source.status;
}

/// Before: the request waited for the timeout, because the stream was read already
- (void)testStreamIsSentAgain {
    NSMutableData *content = [NSMutableData dataWithLength:HJTestLength(300 * 1024, 50000)];
    arc4random_buf(content.mutableBytes, content.length);
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([content writeToFile:path atomically:YES]);
    
    for (NSNumber *isLogin in @[@NO, @YES]) {
        for (NSNumber *isRaw in @[@NO, @YES]) {
            __block BOOL isRight = NO;
            HJTestServer *server = [HJTestServer serverWithHandler:^HJTestServerResponse *(HJTestServerRequest *request) {
                BOOL isFirst = isLogin.boolValue ? !request.headers[@"authorization"] : [request.path hasPrefix:@"/upload"];
                if (isFirst) {
                    HJTestServerResponse *response = [HJTestServerResponse status:isLogin.boolValue ? 401 : 307 body:nil];
                    response.headers = isLogin.boolValue ? @{ @"WWW-Authenticate": @"Basic realm=\"a\"" } : @{ @"Location": @"/other" };
                    return response;
                }
                isRight = [request.body rangeOfData:content options:0 range:NSMakeRange(0, request.body.length)].location != NSNotFound;
                return [HJTestServerResponse JSON:@{}];
            }];
            NSURLProtectionSpace *space = [[NSURLProtectionSpace alloc] initWithHost:@"127.0.0.1" port:server.port protocol:@"http" realm:@"a"
                                                                authenticationMethod:NSURLAuthenticationMethodHTTPBasic];
            NSURLCredential *credential = [NSURLCredential credentialWithUser:@"u" password:@"p" persistence:NSURLCredentialPersistenceForSession];
            if (isLogin.boolValue) [NSURLCredentialStorage.sharedCredentialStorage setDefaultCredential:credential forProtectionSpace:space];
            
            HJUploadConfig *config = [HJUploadConfig defaultConfig];
            config.retryEnable = NO;
            XCTestExpectation *ended = [self expectationWithDescription:@"ended"];
            [HJUploadManager uploadWithFilePath:path url:nil config:config preprocess:nil uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
                HJUploadStreamRequest *request = [HJUploadStreamRequest new];
                request.url = server.baseUrl;
                request.fragment = fragment;
                request.isRaw = isRaw.boolValue;
                return request;
            } uploadProgress:nil uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id info, NSError *error) {
                XCTAssertEqual(status, HJUploadStatusSuccess, @"login %@, raw %@: %@", isLogin, isRaw, error);
                [ended fulfill];
            }];
            [self waitForExpectations:@[ended] timeout:90];
            XCTAssertTrue(isRight, @"login %@, raw %@", isLogin, isRaw);
            [NSURLCredentialStorage.sharedCredentialStorage removeCredential:credential forProtectionSpace:space];
        }
    }
    [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
}

- (NSData *)read:(NSInputStream *)stream pieces:(NSUInteger)length {
    NSMutableData *result = [NSMutableData data];
    NSMutableData *buffer = [NSMutableData dataWithLength:length];
    while (YES) {
        NSInteger count = [stream read:buffer.mutableBytes maxLength:length];
        if (count < 0) return nil;
        if (count == 0) return result;
        [result appendBytes:buffer.bytes length:(NSUInteger)count];
    }
}

/// The encrypted fragment
- (NSData *)encrypt:(NSData *)data {
    NSMutableData *result = [NSMutableData data];
    for (NSUInteger i = 0; i < data.length; i += _config.bufferSize) {
        [result appendData:[_config cryptoData:[data subdataWithRange:NSMakeRange(i, MIN(_config.bufferSize, data.length - i))]]];
    }
    return result;
}

- (NSInteger)openFileCount {
    NSInteger count = 0;
    for (int i = 0; i < getdtablesize() && i < 10240; i++) {
        if (fcntl(i, F_GETFD) != -1) count++;
    }
    return count;
}

#pragma mark - Data

- (void)testDataIsNotKept {
    HJUploadFileFragment *fragment = [self source].blocks[0].fragments[0];
    XCTAssertNotNil(fragment);
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    __weak NSData *weakData = nil;
    @autoreleasepool {
        NSData *data = [block.fragments[0] fetchData];
        XCTAssertEqualObjects(data, _data);
        weakData = data;
    }
    XCTAssertNil(weakData);
}

/// An app can have only 256 open files
- (void)testOpenFiles {
    [self useFragments:250];
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    XCTAssertEqual(block.fragments.count, 400);
    NSInteger count = [self openFileCount];
    NSMutableData *data = [NSMutableData data];
    for (HJUploadFileFragment *fragment in block.fragments) {
        @autoreleasepool {
            NSData *part = [fragment fetchData];
            if (part) [data appendData:part];
        }
    }
    XCTAssertEqualObjects(data, _data);
    XCTAssertLessThan([self openFileCount] - count, 10);
}

- (void)testFetchDataConcurrently {
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    HJUploadFileFragment *fragment = block.fragments[0];
    __block atomic_int wrong = 0;
    NSData *expected = _data;
    HJTestConcurrently(800, ^(size_t i) {
        NSData *data = [fragment fetchData:100 offset:i * 100];
        if (![data isEqualToData:[expected subdataWithRange:NSMakeRange(i * 100, 100)]]) atomic_fetch_add(&wrong, 1);
    });
    XCTAssertEqual(atomic_load(&wrong), 0);
}

/// Better no data than half of it
- (void)testFileGetsShorter {
    [self useFragments:60000];
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    [self writeFile:70000];
    XCTAssertEqual([block.fragments[0] fetchData].length, 60000);
    XCTAssertNil([block.fragments[1] fetchData]);
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
    XCTAssertNil([block.fragments[0] fetchData]);
}

- (void)testMD5 {
    for (NSNumber *bufferSize in @[@8192, @0, @50000000]) {
        _config.bufferSize = bufferSize.unsignedLongLongValue;
        [self useFragments:60000];
        HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
        XCTAssertEqualObjects(block.MD5, HJNetworkMD5Data(_data), @"%@", bufferSize);
        XCTAssertEqualObjects(block.fragments[0].MD5, HJNetworkMD5Data([_data subdataWithRange:NSMakeRange(0, 60000)]));
        XCTAssertEqualObjects(block.fragments[1].MD5, HJNetworkMD5Data([_data subdataWithRange:NSMakeRange(60000, 40000)]));
    }
    XCTAssertNil(HJFileMD5String(@"/none", 8192));
    XCTAssertNil(HJFileMD5String(nil, 8192));
}

#pragma mark - Stream

- (void)testStream {
    [self useFragments:60000];
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    HJUploadFileFragment *fragment = block.fragments[1];
    NSData *expected = [_data subdataWithRange:NSMakeRange(60000, 40000)];
    for (NSNumber *length in @[@1000, @8192, @12345, @100000]) {
        HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:fragment];
        XCTAssertEqual(stream.streamStatus, NSStreamStatusNotOpen);
        [stream open];
        XCTAssertEqual(stream.streamStatus, NSStreamStatusOpen);
        XCTAssertTrue(stream.hasBytesAvailable);
        XCTAssertEqualObjects([self read:stream pieces:length.unsignedIntegerValue], expected);
        XCTAssertEqual(stream.streamStatus, NSStreamStatusAtEnd);
        XCTAssertFalse(stream.hasBytesAvailable);
        [stream close];
        XCTAssertEqual(stream.streamStatus, NSStreamStatusClosed);
        XCTAssertNil(stream.streamError);
    }
    XCTAssertEqualObjects(fragment.MD5, HJNetworkMD5Data(expected));
}

- (void)testEncryptedStream {
    _config = [HJUploadCryptoConfig new];
    _config.cryptoEnable = YES;
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    NSData *expected = [self encrypt:_data];
    XCTAssertEqual(block.cryptoSize, expected.length);
    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:block.fragments[0]];
    [stream open];
    XCTAssertEqualObjects([self read:stream pieces:5000], expected);
    [stream close];
    XCTAssertEqualObjects(block.fragments[0].cryptoMD5, HJNetworkMD5Data(expected));
    XCTAssertEqualObjects(block.cryptoMD5, HJNetworkMD5Data(expected));
    XCTAssertEqualObjects(block.MD5, HJNetworkMD5Data(_data));
}

/// All that was read can be asked for, also if the file is at its end
- (void)testBytesAvailableWithRest {
    _config = [HJUploadCryptoConfig new];
    _config.cryptoEnable = YES;
    [self writeFile:100];
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:block.fragments[0]];
    [stream open];
    uint8_t buffer[10];
    XCTAssertEqual([stream read:buffer maxLength:10], 10);
    XCTAssertTrue(stream.hasBytesAvailable);
}

/// [M16] Reading exact fragment length then closing without extra 0-byte read must finalize knownMD5.
- (void)testStreamExactReadThenClosePopulatesMD5 {
    [self useFragments:60000];
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    HJUploadFileFragment *fragment = block.fragments[1];
    NSData *expected = [_data subdataWithRange:NSMakeRange(60000, 40000)];
    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:fragment];
    [stream open];
    NSMutableData *buf = [NSMutableData dataWithLength:40000];
    NSUInteger total = 0;
    while (total < 40000) {
        NSInteger n = [stream read:(uint8_t *)buf.mutableBytes + total maxLength:40000 - total];
        XCTAssertGreaterThan(n, 0);
        total += (NSUInteger)n;
    }
    // Close immediately without calling read: again for 0 bytes
    [stream close];
    // Closing a second time must not corrupt knownMD5
    [stream close];
    // Remove file so .MD5 can only come from knownMD5 populated by stream close
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
    XCTAssertEqualObjects(fragment.MD5, HJNetworkMD5Data(expected));

    // Partial read followed by close must NOT populate knownMD5
    [self writeFile:100000];
    HJUploadFileBlock *block2 = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    HJUploadFileFragment *frag2 = block2.fragments[1];
    HJUploadInputStream *partialStream = [[HJUploadInputStream alloc] initWithFragment:frag2];
    [partialStream open];
    uint8_t smallBuf[100];
    XCTAssertEqual([partialStream read:smallBuf maxLength:sizeof(smallBuf)], 100);
    [partialStream close];
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
    XCTAssertNil(frag2.MD5);
}

/// [M17] fetchData:offset: must reject offset > size and clamp reads to fragment boundary; streaming MD5 handles >64 KiB fragments and truncated files.
- (void)testFetchDataClampsAndRejectsOutOfBoundsOffset {
    [self writeFile:250000];
    [self useFragments:150000];
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    HJUploadFileFragment *first = block.fragments[0];
    XCTAssertNil([first fetchData:10 offset:first.size + 1]);
    NSData *tail = [first fetchData:50000 offset:140000];
    XCTAssertEqual(tail.length, 10000U);
    XCTAssertEqualObjects(tail, [_data subdataWithRange:NSMakeRange(140000, 10000)]);

    // Multi-fragment streaming MD5 (> 64 KiB chunk size)
    XCTAssertEqualObjects(first.MD5, HJNetworkMD5Data([_data subdataWithRange:NSMakeRange(0, 150000)]));
    XCTAssertEqualObjects(block.fragments[1].MD5, HJNetworkMD5Data([_data subdataWithRange:NSMakeRange(150000, 100000)]));

    // Truncated file returns nil for streaming MD5 on uncached fragment
    HJUploadFileBlock *block2 = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    [self writeFile:160000];
    XCTAssertNil(block2.fragments[1].MD5);
}

/// A body is sent again from its beginning, for example after a redirect
- (void)testStreamOpenedAgain {
    _config = [HJUploadCryptoConfig new];
    _config.cryptoEnable = YES;
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:block.fragments[0]];
    [stream open];
    uint8_t buffer[10000];
    XCTAssertEqual([stream read:buffer maxLength:10000], 10000);
    [stream close];
    [stream open];
    XCTAssertEqualObjects([self read:stream pieces:10000], [self encrypt:_data]);
}

- (void)testStreamOfMissingFile {
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:block.fragments[0]];
    [stream open];
    uint8_t buffer[10];
    XCTAssertEqual([stream read:buffer maxLength:10], -1);
    XCTAssertEqual(stream.streamStatus, NSStreamStatusError);
    XCTAssertNotNil(stream.streamError);
}

- (void)testStreamWithoutFragment {
    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:nil];
    [stream open];
    uint8_t buffer[10];
    XCTAssertEqual([stream read:buffer maxLength:10], -1);
    [stream close];
}

/// The upload was cancelled, but the request is still reading
- (void)testStreamKeepsWhatItReads {
    HJUploadInputStream *stream = nil;
    @autoreleasepool {
        HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
        stream = [[HJUploadInputStream alloc] initWithFragment:block.fragments[0]];
        block = nil;
    }
    [stream open];
    XCTAssertEqualObjects([self read:stream pieces:8192], _data);
}

- (void)testStreamEvent {
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:block.fragments[0]];
    id<NSStreamDelegate> delegate = stream.delegate;
    if ([delegate respondsToSelector:@selector(stream:handleEvent:)]) {
        [delegate stream:stream handleEvent:NSStreamEventHasBytesAvailable];
    }
}

- (void)checkUploadRaw:(BOOL)isRaw {
    [self startServerWithFailures:1];
    _config.retryEnable = YES;
    HJUploadFileSource *source = [self source];
    source.request = ^HJCoreRequest *(HJUploadFileFragment *fragment) {
        HJUploadStreamRequest *request = [self requestFor:fragment];
        request.isRaw = isRaw;
        return request;
    };
    XCTAssertEqual([self run:source], HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 2);
    NSData *expected = _config.cryptoEnable ? [self encrypt:_data] : _data;
    for (HJTestServerRequest *request in _server.requests) {
        if (isRaw) XCTAssertEqualObjects(request.body, expected);
        XCTAssertNotEqual([request.body rangeOfData:expected options:0 range:NSMakeRange(0, request.body.length)].location, NSNotFound);
    }
}

- (void)testUploadWithStream { [self checkUploadRaw:NO]; }
- (void)testUploadWithStreamAsBody { [self checkUploadRaw:YES]; }
- (void)testUploadWithEncryptedStream {
    _config = [HJUploadCryptoConfig new];
    _config.cryptoEnable = YES;
    _config.retryInterval = 0;
    [self checkUploadRaw:NO];
}

- (void)testUploadOfEmptyFileWithStream {
    [self writeFile:0];
    [self startServerWithFailures:0];
    XCTAssertEqual([self run:[self source]], HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 1);
}

#pragma mark - Limits

/// Not the whole file at once
- (void)testFragmentsAtTheSameTime {
    [self useFragments:5000];
    NSMutableArray<HJUploadIdleRequest *> *requests = [NSMutableArray array];
    HJUploadFileSource *source = [self source];
    source.request = ^HJCoreRequest *(HJUploadFileFragment *fragment) {
        HJUploadIdleRequest *request = [HJUploadIdleRequest new];
        request.fragment = fragment;
        @synchronized (requests) {
            [requests addObject:request];
        }
        return request;
    };
    HJTaskManager *manager = [HJTaskManager new];
    manager.qualityOfService = NSQualityOfServiceUserInitiated;
    __block BOOL done = NO;
    [manager runTask:source progress:nil completion:^(HJTaskKey key, HJTaskStage stage, id info, NSError *error) {
        XCTAssertNil(error);
        done = YES;
    }];
    for (NSUInteger ended = 0; ended < 20; ended++) {
        NSUInteger expected = MIN(ended + 6, 20);
        XCTAssertTrue([self waitUntil:^BOOL{
            @synchronized (requests) {
                return requests.count >= expected && requests[ended].isStarted;
            }
        }]);
        [self waitFor:0.02];
        HJUploadIdleRequest *request = nil;
        @synchronized (requests) {
            XCTAssertEqual(requests.count, expected);
            request = requests[ended];
        }
        XCTAssertEqual(request.fragment.index, ended);
        request.successCompletionBlock(request);
    }
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    XCTAssertEqual(source.status, HJUploadStatusSuccess);
}

/// The limit of one upload is not the limit of all others
- (void)testMaxConcurrentCount {
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    NSMutableArray *keys = [NSMutableArray array];
    __block NSInteger cancelled = 0;
    for (NSString *name in @[@"one", @"one", @"one", @"all", @"all", @"all"]) {
        HJUploadConfig *config = [HJUploadConfig defaultConfig];
        config.maxConcurrentCount = [name isEqualToString:@"one"] ? 1 : -1;
        [keys addObject:[HJUploadManager uploadWithFilePath:_path url:nil config:config preprocess:nil uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
            @synchronized (counts) {
                counts[name] = @(counts[name].integerValue + 1);
            }
            return [HJUploadIdleRequest new];
        } uploadProgress:nil uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id info, NSError *error) {
            if (status == HJUploadStatusCancel) cancelled++;
        }]];
    }
    BOOL (^waitForCounts)(NSDictionary *) = ^(NSDictionary *expected) {
        return [self waitUntil:^BOOL{
            @synchronized (counts) { return [counts isEqualToDictionary:expected]; }
        }];
    };
    XCTAssertTrue(waitForCounts(@{ @"one": @1, @"all": @3 }), @"%@", counts);
    [self waitFor:0.1];
    XCTAssertTrue(waitForCounts(@{ @"one": @1, @"all": @3 }), @"more than one at a time");
    [HJUploadManager cancelUpload:keys[0]];
    [HJUploadManager cancelUpload:keys[3]];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(cancelled == 2); }]);
    XCTAssertTrue(waitForCounts(@{ @"one": @2, @"all": @3 }), @"%@", counts);
    [HJUploadManager cancelAllUpload];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(cancelled == 6); }]);
}

#pragma mark - Config

- (void)testConfigWithoutOptionalMethods {
    [self startServerWithFailures:0];
    HJUploadMinimalConfig *config = [HJUploadMinimalConfig new];
    config.fragmentEnable = YES;
    config.fragmentSize = 60000;
    __block HJUploadStatus result = HJUploadStatusWaiting;
    [HJUploadManager uploadWithFilePath:_path url:nil config:config preprocess:nil uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
        XCTAssertEqual(fragment.block.config, config);
        return [self requestFor:fragment];
    } uploadProgress:nil uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id info, NSError *error) {
        result = status;
    }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(result != HJUploadStatusWaiting); }]);
    XCTAssertEqual(result, HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 2);
}

/// The config is read when the upload is made. What the app does with it later is for the next one.
- (void)testConfigChangedLater {
    [self startServerWithFailures:100];
    [self useFragments:60000];
    _config.retryEnable = YES;
    _config.retryCount = 1;
    _config.shouldRetryBlock = ^BOOL(HJCoreRequest *request, NSError *error) { return YES; };
    HJUploadFileSource *source = [self source];
    __block atomic_int wrongCalls = 0;
    _config.retryCount = 9;
    _config.maxConcurrentFragmentCount = 1;
    _config.shouldRetryBlock = ^BOOL(HJCoreRequest *request, NSError *error) {
        atomic_fetch_add(&wrongCalls, 1);
        return YES;
    };
    XCTAssertEqual([self run:source], HJUploadStatusFailure);
    XCTAssertEqual(_server.requests.count, 4, @"two fragments, one retry");
    XCTAssertEqual(atomic_load(&wrongCalls), 0);
}

/// What a subclass adds to the config, like a key, has to stay
- (void)testConfigWithState {
    _config = [HJUploadCryptoConfig new];
    _config.cryptoEnable = YES;
    _config.payload[@"key"] = @"value";
    HJUploadFileSource *source = [self source];
    HJUploadFileFragment *fragment = source.blocks[0].fragments[0];
    XCTAssertEqual(source.config, _config);
    XCTAssertEqual(fragment.block.config, _config);
    XCTAssertEqualObjects(fragment.block.config.payload[@"key"], @"value");
    NSData *piece = [_data subdataWithRange:NSMakeRange(0, 100)];
    XCTAssertEqualObjects([fragment cryptoData:piece], [_config cryptoData:piece]);
}

#pragma mark - Copy and archive

/// A large file would be read twice, for an MD5 that nobody has asked for
- (void)testCopyAndArchiveDoNotReadTheFile {
    [self useFragments:60000];
    HJUploadFileSource *source = [self source];
    HJUploadFileSource *copy = [source copy];
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:source requiringSecureCoding:YES error:nil];
    HJUploadFileSource *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:HJUploadFileSource.class fromData:archive error:nil];
    XCTAssertNotNil(decoded);
    NSString *md5 = source.blocks[0].MD5, *partMD5 = source.blocks[0].fragments[1].MD5;
    HJUploadFileSource *knowing = [source copy];
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
    for (HJUploadFileSource *other in @[copy, decoded]) {
        XCTAssertNil(other.blocks[0].MD5);
        XCTAssertNil(other.blocks[0].fragments[1].MD5);
    }
    // What is known is kept
    XCTAssertEqualObjects(knowing.blocks[0].MD5, md5);
    XCTAssertEqualObjects(knowing.blocks[0].fragments[1].MD5, partMD5);
}

- (void)testMD5Concurrently {
    for (int round = 0; round < 20; round++) {
        HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
        NSString *expected = HJNetworkMD5Data(_data);
        __block atomic_int wrong = 0;
        HJTestConcurrently(16, ^(size_t i) {
            NSString *md5 = i % 2 ? block.MD5 : block.fragments[0].MD5;
            if (![md5 isEqualToString:expected]) atomic_fetch_add(&wrong, 1);
        });
        XCTAssertEqual(atomic_load(&wrong), 0);
    }
}

/// Both can run at the same time
- (void)testCopy {
    [self startServerWithFailures:0];
    [self useFragments:60000];
    HJUploadFileSource *source = [self source];
    HJUploadFileSource *copy = [source copy];
    XCTAssertNotEqualObjects(copy.sourceId, source.sourceId);
    XCTAssertEqual(copy.size, source.size);
    XCTAssertNotEqual(copy.blocks[0], source.blocks[0]);
    XCTAssertEqual(copy.blocks[0].source, copy);
    XCTAssertEqual(source.blocks[0].source, source);
    XCTAssertEqual(copy.blocks[0].config, _config);
    XCTAssertEqualObjects(copy.blocks[0].name, source.blocks[0].name);
    XCTAssertEqualObjects(copy.blocks[0].requestUrl, @"url");
    XCTAssertEqual(copy.blocks[0].fragments[1].block, copy.blocks[0]);
    
    XCTAssertEqual([self run:source], HJUploadStatusSuccess);
    XCTAssertEqual(copy.blocks[0].fragments[0].status, HJUploadStatusWaiting);
    source = nil;
    XCTAssertEqual([self run:copy], HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 4);
}

/// Continues an upload after the app was started again
- (void)testArchive {
    [self startServerWithFailures:1];
    [self useFragments:30000];
    _config.retryEnable = YES;
    _config.retryCount = 0;
    HJUploadFileSource *source = [self source];
    XCTAssertEqual([self run:source], HJUploadStatusFailure);
    XCTAssertEqual(_server.requests.count, 4);
    
    NSError *error = nil;
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:source requiringSecureCoding:YES error:&error];
    XCTAssertNil(error);
    HJUploadFileSource *decoded = archive ? [NSKeyedUnarchiver unarchivedObjectOfClass:HJUploadFileSource.class fromData:archive error:&error] : nil;
    XCTAssertNil(error);
    XCTAssertNotNil(decoded);
    XCTAssertEqualObjects(decoded.sourceId, source.sourceId);
    XCTAssertEqualObjects(decoded.taskKey, source.sourceId);
    XCTAssertEqual(decoded.status, HJUploadStatusFailure);
    XCTAssertEqualObjects(decoded.error.domain, source.error.domain);
    XCTAssertEqual(decoded.error.code, source.error.code);
    XCTAssertEqualObjects(decoded.callbackInfo, source.callbackInfo);
    XCTAssertEqual(decoded.blocks[0].source, decoded);
    XCTAssertEqual(decoded.blocks[0].fragments[3].block, decoded.blocks[0]);
    XCTAssertEqualObjects(decoded.blocks[0].absolutePath, source.blocks[0].absolutePath);
    XCTAssertEqualObjects(decoded.blocks[0].requestUrl, @"url");
    XCTAssertEqual(decoded.blocks[0].fragments[3].offset, 90000);
    
    if (!decoded) return;
    decoded.config = _config;
    XCTAssertEqual(decoded.blocks[0].config, _config);
    decoded.request = source.request;
    source = nil;
    XCTAssertEqual([self run:decoded], HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 5);
    XCTAssertEqual([decoded.callbackInfo count], 4);
}

/// Anything can be the answer of the server, for example an NSXMLParser
- (void)testArchiveOfOtherAnswers {
    HJUploadFileSource *source = [self source];
    source.blocks[0].fragments[0].callbackInfo = [[NSXMLParser alloc] initWithData:NSData.data];
    source.blocks[0].fragments[0].error = [NSError errorWithDomain:@"test" code:7 userInfo:@{ @"object": [NSObject new], NSLocalizedDescriptionKey: @"text" }];
    source.blocks[0].fragments[0].status = HJUploadStatusProcessing;
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:source requiringSecureCoding:YES error:nil];
    HJUploadFileSource *decoded = archive ? [NSKeyedUnarchiver unarchivedObjectOfClass:HJUploadFileSource.class fromData:archive error:nil] : nil;
    HJUploadFileFragment *fragment = decoded.blocks[0].fragments[0];
    XCTAssertNotNil(fragment);
    XCTAssertNil(fragment.callbackInfo);
    XCTAssertEqual(fragment.error.code, 7);
    XCTAssertEqualObjects(fragment.error.localizedDescription, @"text");
    XCTAssertEqual(fragment.status, HJUploadStatusWaiting, @"nothing is running");
}

/// The rest of another file must not be added to what is on the server
- (void)testFileChangedBeforeItContinues {
    [self startServerWithFailures:0];
    HJUploadFileSource *source = [self source];
    [self writeFile:500];
    XCTAssertEqual([self run:source], HJUploadStatusFailure);
    XCTAssertNotNil(source.error);
    [NSFileManager.defaultManager removeItemAtPath:_path error:nil];
    XCTAssertEqual([self run:source], HJUploadStatusFailure);
    XCTAssertEqual(source.error.code, NSFileReadNoSuchFileError);
    XCTAssertEqual(_server.requests.count, 0);
}

/// Uploads the first of two fragments, and returns the upload as it is after the app was started again
- (HJUploadFileSource *)interruptedSourceWithBodies:(NSMutableDictionary<NSString *, NSData *> *)bodies {
    [self useFragments:50000];
    _config.maxConcurrentFragmentCount = 1;
    __block BOOL hasFailed = NO;
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{}];
        if (!hasFailed && [request.query isEqual:@"1"]) {
            hasFailed = YES;
            response.statusCode = 400;
        } else {
            @synchronized (bodies) { bodies[request.query] = request.body; }
        }
        return response;
    }];
    HJUploadFileSource *source = [self source];
    source.request = ^HJCoreRequest *(HJUploadFileFragment *fragment) {
        HJUploadStreamRequest *request = [self requestFor:fragment];
        request.isRaw = YES;
        return request;
    };
    XCTAssertEqual([self run:source], HJUploadStatusFailure);
    XCTAssertEqual(source.blocks[0].fragments[0].status, HJUploadStatusSuccess);
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:source requiringSecureCoding:YES error:nil];
    HJUploadFileSource *decoded = archive ? [NSKeyedUnarchiver unarchivedObjectOfClass:HJUploadFileSource.class fromData:archive error:nil] : nil;
    XCTAssertNotNil(decoded);
    decoded.config = _config;
    decoded.request = source.request;
    return decoded;
}

/// Other content of the same size. Before: half of the old file and half of the new one, and a success
- (void)testFileReplacedBeforeItContinues {
    NSMutableData *other = [NSMutableData dataWithLength:_data.length];
    for (NSNumber *atomically in @[@YES, @NO]) {
        [self writeFile:100000];
        NSMutableDictionary *bodies = [NSMutableDictionary dictionary];
        HJUploadFileSource *source = [self interruptedSourceWithBodies:bodies];
        HJUploadFileSource *copy = [source copy];
        NSUInteger count = _server.requests.count;
        XCTAssertTrue([other writeToFile:_path atomically:atomically.boolValue]);
        for (HJUploadFileSource *each in @[source, copy]) {
            XCTAssertEqual([self run:each], HJUploadStatusFailure);
            XCTAssertEqual(each.error.code, NSFileReadCorruptFileError);
        }
        XCTAssertEqual(_server.requests.count, count);
        [_server stop];
    }
}

- (void)testSameFileContinues {
    NSMutableDictionary *bodies = [NSMutableDictionary dictionary];
    HJUploadFileSource *source = [self interruptedSourceWithBodies:bodies];
    XCTAssertEqual([self run:source], HJUploadStatusSuccess);
    XCTAssertEqual(_server.requests.count, 3);
    NSMutableData *received = [bodies[@"0"] mutableCopy];
    [received appendData:bodies[@"1"]];
    XCTAssertEqualObjects(received, _data);
}

/// The first fragment has the old content, the second would have the new one
- (void)testFileReplacedDuringTheUpload {
    [self useFragments:50000];
    _config.maxConcurrentFragmentCount = 1;
    NSString *path = _path;
    NSData *other = [NSMutableData dataWithLength:_data.length];
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        [other writeToFile:path atomically:YES];
        return [HJTestServerResponse JSON:@{}];
    }];
    HJUploadFileSource *source = [self source];
    XCTAssertEqual([self run:source], HJUploadStatusFailure);
    XCTAssertEqual(source.blocks[0].error.code, NSFileReadCorruptFileError);
    XCTAssertEqual(_server.requests.count, 1);
}

/// All fragments of the first file were sent, the second one is still being sent
- (void)testFinishedFileReplacedDuringTheUpload {
    NSString *path = _path, *second = [_path stringByAppendingString:@"-2"];
    XCTAssertTrue([_data writeToFile:second atomically:YES]);
    _config.maxConcurrentFragmentCount = 1;
    __block NSInteger count = 0;
    NSData *other = [NSMutableData dataWithLength:_data.length];
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        if (++count == 2) [other writeToFile:path atomically:YES];
        return [HJTestServerResponse JSON:@{}];
    }];
    HJUploadFileSource *source = [[HJUploadFileSource alloc] initWithFilePaths:@[path, second] urls:@[@"1", @"2"] config:_config];
    source.request = ^HJCoreRequest *(HJUploadFileFragment *fragment) { return [self requestFor:fragment]; };
    XCTAssertEqual([self run:source], HJUploadStatusFailure);
    XCTAssertEqual(_server.requests.count, 2);
    XCTAssertNotNil(source.error);
    XCTAssertEqual(source.blocks[0].status, HJUploadStatusFailure);
    XCTAssertEqual(source.blocks[0].error.code, NSFileReadCorruptFileError);
    XCTAssertEqual(source.blocks[1].status, HJUploadStatusSuccess);
    [NSFileManager.defaultManager removeItemAtPath:second error:nil];
}

#pragma mark - Config and types

- (void)testConfigValues {
    HJUploadConfig *config = [HJUploadConfig defaultConfig];
    XCTAssertFalse(config.fragmentEnable);
    XCTAssertFalse(config.retryEnable);
    XCTAssertFalse(config.allowBackground);
    XCTAssertFalse(config.cryptoEnable);
    XCTAssertEqual(config.maxConcurrentCount, -1);
    XCTAssertEqual(config.maxConcurrentFragmentCount, 6);
    XCTAssertEqual(config.formType, HJUploadFormTypeData);
    XCTAssertEqual(config.bufferSize, 8 * 1024);
    XCTAssertNotNil(config.payload);
    // 0 as long as they are off
    XCTAssertEqual(config.fragmentSize, 0);
    XCTAssertEqual(config.retryCount, 0);
    XCTAssertEqual(config.retryInterval, 0);
    XCTAssertEqual([config cryptoDataSize:10], 0);
    XCTAssertNil([config cryptoData:_data]);
    
    config.fragmentEnable = config.retryEnable = config.cryptoEnable = config.allowBackground = YES;
    XCTAssertEqual(config.fragmentSize, 2 * 1024 * 1024);
    XCTAssertEqual(config.retryCount, 3);
    XCTAssertEqual(config.retryInterval, 1);
    XCTAssertEqual([config cryptoDataSize:10], 10);
    XCTAssertEqualObjects([config cryptoData:_data], _data);
    
    config.fragmentSize = 5;
    config.retryCount = 6;
    config.retryInterval = 7;
    config.bufferSize = 8;
    config.maxConcurrentCount = 9;
    config.formType = HJUploadFormTypeStream;
    config.payload = nil;
    XCTAssertTrue(config.allowBackground);
    XCTAssertEqual(config.fragmentSize, 5);
    XCTAssertEqual(config.retryCount, 6);
    XCTAssertEqual(config.retryInterval, 7);
    XCTAssertEqual(config.bufferSize, 8);
    XCTAssertEqual(config.maxConcurrentCount, 9);
    XCTAssertEqual(config.formType, HJUploadFormTypeStream);
    XCTAssertNil(config.payload);
}

/// Also for a class of the app
- (void)testDefaultConfigOfSubclass {
    XCTAssertEqual([HJUploadCryptoConfig defaultConfig].class, HJUploadCryptoConfig.class);
}

- (void)testFileTypes {
    NSDictionary<NSString *, NSNumber *> *types = @{ @"HEIC": @(HJFileTypeImage), @"jpg": @(HJFileTypeImage), @"tif": @(HJFileTypeImage),
                                                     @"m4v": @(HJFileTypeVideo), @"mov": @(HJFileTypeVideo), @"mkv": @(HJFileTypeVideo), @"mp4": @(HJFileTypeVideo), @"avi": @(HJFileTypeVideo),
                                                     @"wmv": @(HJFileTypeVideo), @"flv": @(HJFileTypeVideo), @"webm": @(HJFileTypeVideo),
                                                     @"m4a": @(HJFileTypeAudio), @"aac": @(HJFileTypeAudio), @"mp3": @(HJFileTypeAudio), @"wav": @(HJFileTypeAudio), @"flac": @(HJFileTypeAudio),
                                                     @"amr": @(HJFileTypeAudio), @"ogg": @(HJFileTypeAudio), @"aiff": @(HJFileTypeAudio), @"alac": @(HJFileTypeAudio),
                                                     @"png": @(HJFileTypeImage), @"gif": @(HJFileTypeImage), @"webp": @(HJFileTypeImage), @"bmp": @(HJFileTypeImage), @"heif": @(HJFileTypeImage),
                                                     @"txt": @(HJFileTypeUnknown), @"": @(HJFileTypeUnknown) };
    for (NSString *extension in types) {
        NSString *path = [_path stringByAppendingFormat:@"-type%@%@", extension.length ? @"." : @"", extension];
        [_data writeToFile:path atomically:NO];
        HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:path url:nil config:_config];
        XCTAssertEqual(block.fileType, types[extension].integerValue, @"%@", extension);
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}

- (void)testContentTypes {
    XCTAssertEqualObjects(HJUploadContentTypeForPathExtension(@"jpg"), @"image/jpeg");
    XCTAssertEqualObjects(HJUploadContentTypeForPathExtension(@"PNG"), @"image/png");
    XCTAssertEqualObjects(HJUploadContentTypeForPathExtension(@"mp4"), @"video/mp4");
    XCTAssertEqualObjects(HJUploadContentTypeForPathExtension(@"json"), @"application/json");
    for (NSString *unknown in @[@"", @"hjunknown", @"/tmp/a.jpg"]) {
        XCTAssertEqualObjects(HJUploadContentTypeForPathExtension(unknown), @"application/octet-stream", @"%@", unknown);
    }
    XCTAssertEqualObjects(HJUploadContentTypeForPathExtension(nil), @"application/octet-stream");
}

/// Before: a file of the same size whose modification date was set back was uploaded as a mix of both contents
- (void)testChangedFileWithTheOldModificationDate {
    NSMutableDictionary *bodies = [NSMutableDictionary dictionary];
    HJUploadFileSource *source = [self interruptedSourceWithBodies:bodies];
    struct stat before, after;
    XCTAssertEqual(stat(_path.fileSystemRepresentation, &before), 0);
    XCTAssertTrue([[NSMutableData dataWithLength:_data.length] writeToFile:_path atomically:NO]);
    struct timespec times[2] = { before.st_atimespec, before.st_mtimespec };
    XCTAssertEqual(utimensat(AT_FDCWD, _path.fileSystemRepresentation, times, 0), 0);
    XCTAssertEqual(stat(_path.fileSystemRepresentation, &after), 0);
    XCTAssertEqual(before.st_mtimespec.tv_nsec, after.st_mtimespec.tv_nsec);
    XCTAssertEqual(before.st_ino, after.st_ino);
    XCTAssertEqual([self run:source], HJUploadStatusFailure);
}

/// Helper: counts open file descriptors in this process whose resolved path matches `resolvedPath`.
- (NSInteger)openDescriptorCountForResolvedPath:(NSString *)resolvedPath {
    NSInteger count = 0;
    int limit = MIN(getdtablesize(), 10240);
    for (int fd = 0; fd < limit; fd++) {
        char pathBuf[MAXPATHLEN];
        if (fcntl(fd, F_GETPATH, pathBuf) == 0) {
            if ([[NSString stringWithUTF8String:pathBuf] isEqualToString:resolvedPath]) {
                count++;
            }
        }
    }
    return count;
}

/// [N-L18] failWithError: must close _file and release _rest immediately without waiting for close/dealloc.
- (void)testInputStreamClosesFileImmediatelyOnFailure {
    HJUploadFileBlock *block = [[HJUploadFileBlock alloc] initWithFilePath:_path url:@"" config:_config];
    char real[PATH_MAX];    // like F_GETPATH; stringByResolvingSymlinksInPath removes the /private of a device
    XCTAssertTrue(realpath(_path.fileSystemRepresentation, real));
    NSString *resolved = @(real);
    XCTAssertEqual([self openDescriptorCountForResolvedPath:resolved], 0);

    HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:block.fragments[0]];
    [stream open];
    XCTAssertEqual(stream.streamStatus, NSStreamStatusOpen);
    XCTAssertEqual([self openDescriptorCountForResolvedPath:resolved], 1);

    // Truncate file after open so readPiece fails and calls failWithError:
    XCTAssertEqual(truncate(_path.fileSystemRepresentation, 0), 0);
    uint8_t buf[64];
    XCTAssertEqual([stream read:buf maxLength:sizeof(buf)], -1);
    XCTAssertEqual(stream.streamStatus, NSStreamStatusError);
    XCTAssertNotNil(stream.streamError);
    // File descriptor must already be closed BEFORE calling [stream close]
    XCTAssertEqual([self openDescriptorCountForResolvedPath:resolved], 0);
    [stream close];
}

/// [N-L19] TOCTOU between errorOfFile: and HJStampOfFile must fail with NSFileReadNoSuchFileError and zero fragments.
- (void)testBlockFailsWhenFileDisappearsBetweenCheckAndStat {
    NSString *toctouPath = [_path stringByAppendingString:@".toctou"];
    XCTAssertTrue([_data writeToFile:toctouPath atomically:NO]);

    // Subclass that removes the file right after errorOfFile: passes, simulating a TOCTOU race before stat().
    Class subClass = NSClassFromString(@"HJTOCTOUUploadFileBlock");
    if (!subClass) {
        subClass = objc_allocateClassPair(HJUploadFileBlock.class, "HJTOCTOUUploadFileBlock", 0);
        SEL sel = NSSelectorFromString(@"errorOfFile:");
        Method superMethod = class_getInstanceMethod(HJUploadFileBlock.class, sel);
        IMP superIMP = method_getImplementation(superMethod);
        IMP overrideIMP = imp_implementationWithBlock(^NSError *(id selfObj, NSString *path) {
            NSError *err = ((NSError *(*)(id, SEL, NSString *))superIMP)(selfObj, sel, path);
            if (!err && path.length > 0) {
                [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            }
            return err;
        });
        class_addMethod(subClass, sel, overrideIMP, method_getTypeEncoding(superMethod));
        objc_registerClassPair(subClass);
    }

    HJUploadFileBlock *block = [[subClass alloc] initWithFilePath:toctouPath url:@"https://upload.test" config:_config];
    XCTAssertEqual(block.status, HJUploadStatusFailure);
    XCTAssertEqualObjects(block.error.domain, NSCocoaErrorDomain);
    XCTAssertEqual(block.error.code, NSFileReadNoSuchFileError);
    XCTAssertEqual(block.fragments.count, 0U);
}

@end
