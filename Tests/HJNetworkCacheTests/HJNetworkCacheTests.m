//
//  HJNetworkCacheTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#if __has_include(<HJCache/HJCache.h>)
#import <HJCache/HJCache.h>
#else
#import "HJCache.h"
#endif
#import <HJNetwork/HJNetworkCache.h>
#import <HJNetwork/HJNetworkLog.h>
#import "HJTestConcurrency.h"

/// Not public
@interface HJNetworkCache (HJTest)
@property (nonatomic, strong, readonly) HJMemoryCache *memoryCache;
@property (nonatomic, strong, readonly) HJDiskCache *diskCache;
@end

/// Its write takes until `gate` is open
@interface HJSlowObject : NSObject <NSCoding>
@property (nonatomic, strong) dispatch_semaphore_t gate;
@end
@implementation HJSlowObject
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
- (void)encodeWithCoder:(NSCoder *)coder { dispatch_semaphore_wait(self.gate, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)); }
@end

@interface HJInsecureExtendedObject : NSObject <NSCoding>
@property (nonatomic, copy) NSString *value;
@end
@implementation HJInsecureExtendedObject
- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super init];
    if (self) _value = [coder decodeObjectForKey:@"value"];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:self.value forKey:@"value"];
}
@end

@interface HJNetworkCacheTests : XCTestCase
@end

@implementation HJNetworkCacheTests {
    NSString *_path;
    HJNetworkCache *_cache;
}

- (void)setUp {
    _path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    _cache = [HJNetworkCache cacheWithPath:_path];
    XCTAssertNotNil(_cache);
}

- (void)tearDown {
    [_cache removeAllObjects];
    _cache = nil;
    // Leave the temporary directory for the OS while SQLite may still hold open files.
}

static NSData *HJData(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

/// Waits until everything written so far is on disk
- (void)waitForDisk {
    [_cache setObject:HJData(@"last") forKey:@"last" withExtendedData:@1];
    // Waits for the changes before it and raises their priority meanwhile, polling would leave it low
    [_cache removeObjectForKey:@"none"];
    XCTAssertTrue([_cache.diskCache containsObjectForKey:@"last"]);
}

#pragma mark - Read and write

- (void)testReadsBackFromMemoryAndDisk {
    NSDictionary *extended = @{ @"version": @3, @"date": [NSDate dateWithTimeIntervalSince1970:1] };
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:extended];
    for (int round = 0; round < 2; round++) {
        XCTAssertTrue([_cache containsObjectForKey:@"key"]);
        XCTAssertEqualObjects([_cache objectForKey:@"key"], HJData(@"value"));
        XCTAssertEqualObjects([_cache extendedDataForKey:@"key"], extended);
        [self waitForDisk];
        [_cache.memoryCache removeAllObjects];
    }
    XCTAssertFalse([_cache containsObjectForKey:@"missing"]);
    XCTAssertNil([_cache objectForKey:@"missing"]);
    XCTAssertNil([_cache extendedDataForKey:@"missing"]);
    XCTAssertGreaterThan(_cache.totalCost, 0);
}

/// Before: the write happened later on a background queue
- (void)testReadsRightAfterWriting {
    for (int i = 0; i < 200; i++) {
        NSString *key = [NSString stringWithFormat:@"%d", i % 10];
        NSData *value = HJData([NSString stringWithFormat:@"value %d", i]);
        [_cache setObject:value forKey:key withExtendedData:@(i)];
        XCTAssertEqualObjects([_cache objectForKey:key], value);
        XCTAssertEqualObjects([_cache extendedDataForKey:key], @(i));
    }
}

/// The memory cache is emptied in the background or on a memory warning, maybe before the disk write is done
- (void)testReadsAfterWritingWhenMemoryIsEmptied {
    for (int i = 0; i < 50; i++) {
        NSData *value = HJData([NSString stringWithFormat:@"value %d", i]);
        [_cache setObject:value forKey:@"key" withExtendedData:@(i)];
        [_cache.memoryCache removeAllObjects];
        XCTAssertTrue([_cache containsObjectForKey:@"key"]);
        XCTAssertEqualObjects([_cache objectForKey:@"key"], value);
        XCTAssertEqualObjects([_cache extendedDataForKey:@"key"], @(i));
    }
}

/// Before: a write still waiting in the queue came back after the removal, e.g. after logging out
- (void)testRemovedObjectsStayRemoved {
    for (int i = 0; i < 100; i++) [_cache setObject:HJData(@"secret") forKey:[NSString stringWithFormat:@"%d", i] withExtendedData:@(i)];
    [_cache removeObjectForKey:@"99"];
    XCTAssertFalse([_cache containsObjectForKey:@"99"]);
    [_cache removeAllObjects];
    XCTAssertEqual(_cache.diskCache.totalCount, 0);
    [self waitForDisk];
    XCTAssertEqual(_cache.diskCache.totalCount, 1);
    XCTAssertNil([_cache objectForKey:@"99"]);
    XCTAssertNil([_cache objectForKey:@"1"]);
}

/// Before: the extended data was attached to the object itself. Empty NSData is one shared object.
- (void)testSameObjectForSeveralKeys {
    NSData *shared = HJData(@"same");
    for (NSData *value in @[shared, [NSData data]]) {
        [_cache setObject:value forKey:@"a" withExtendedData:@"A"];
        [_cache setObject:value forKey:@"b" withExtendedData:@"B"];
        [self waitForDisk];
        for (int round = 0; round < 2; round++) {
            XCTAssertEqualObjects([_cache extendedDataForKey:@"a"], @"A");
            XCTAssertEqualObjects([_cache extendedDataForKey:@"b"], @"B");
            [_cache.memoryCache removeAllObjects];
        }
        XCTAssertNil([HJDiskCache getExtendedDataFromObject:value], @"the caller's object is left alone");
    }
}

- (void)testLaterChangesToTheValueAreNotStored {
    NSMutableData *value = [HJData(@"before") mutableCopy];
    [_cache setObject:value forKey:@"key" withExtendedData:@1];
    [value setData:HJData(@"after")];
    XCTAssertEqualObjects([_cache objectForKey:@"key"], HJData(@"before"));
    [self waitForDisk];
    [_cache.memoryCache removeAllObjects];
    XCTAssertEqualObjects([_cache objectForKey:@"key"], HJData(@"before"));
}

- (void)testIgnoresIncompleteInput {
    NSString *none = nil;
    id nothing = nil;
    [_cache setObject:HJData(@"a") forKey:none withExtendedData:@1];
    [_cache setObject:nil forKey:@"key" withExtendedData:@1];
    [_cache setObject:HJData(@"a") forKey:@"key" withExtendedData:nothing];
    XCTAssertFalse([_cache containsObjectForKey:@"key"]);
    XCTAssertFalse([_cache containsObjectForKey:none]);
    XCTAssertNil([_cache objectForKey:none]);
    XCTAssertNil([_cache extendedDataForKey:none]);
    XCTAssertNoThrow([_cache removeObjectForKey:none]);
}

#pragma mark - Extended data

/// Before: threw an exception, the app crashed
- (void)testDamagedExtendedDataIsIgnored {
    NSData *value = HJData(@"value");
    [HJDiskCache setExtendedData:HJData(@"not an archive") toObject:value];
    [_cache.diskCache setObject:value forKey:@"key"];
    XCTAssertNil([_cache extendedDataForKey:@"key"]);
    XCTAssertEqualObjects([_cache objectForKey:@"key"], value);
}

/// Entries written by earlier versions of the library
- (void)testReadsTheFormerFormat {
    NSData *value = HJData(@"value");
    NSDictionary *extended = @{ @"a": @1 };
    [HJDiskCache setExtendedData:[NSKeyedArchiver archivedDataWithRootObject:extended requiringSecureCoding:YES error:nil] toObject:value];
    [_cache.diskCache setObject:value forKey:@"key"];
    XCTAssertEqualObjects([_cache objectForKey:@"key"], value);
    XCTAssertEqualObjects([_cache extendedDataForKey:@"key"], extended);
}

/// What cannot be archived is not stored at all, a value without its metadata would be useless
- (void)testExtendedDataNeedsSecureCoding {
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:[NSObject new]];
    XCTAssertFalse([_cache containsObjectForKey:@"key"]);
}

- (void)testExtendedDataOfClass {
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:@5];
    XCTAssertEqualObjects([_cache extendedDataOfClass:NSNumber.class forKey:@"key"], @5);
    XCTAssertNil([_cache extendedDataOfClass:NSDate.class forKey:@"key"]);
    XCTAssertNil([_cache extendedDataOfClass:NSNumber.class forKey:@"missing"]);
}

/// [M9] extendedDataForKey: must require NSSecureCoding and reject non-NSSecureCoding payloads.
- (void)testExtendedDataForKeyRequiresSecureCoding {
    HJInsecureExtendedObject *insecure = [HJInsecureExtendedObject new];
    insecure.value = @"secret";
    NSData *archived = [NSKeyedArchiver archivedDataWithRootObject:insecure requiringSecureCoding:NO error:nil];
    XCTAssertNotNil(archived);
    NSData *value = HJData(@"value");
    [HJDiskCache setExtendedData:archived toObject:value];
    [_cache.diskCache setObject:value forKey:@"insecureKey"];
    XCTAssertNil([_cache extendedDataForKey:@"insecureKey"]);
}

/// [M9] Mutable strings and nested mutable collections must be immutably copied on setObject:.
- (void)testMutableCollectionsAreCopiedBeforeAsyncWrite {
    NSMutableString *text = [@"before" mutableCopy];
    NSMutableArray *inner = [@[@"a"] mutableCopy];
    NSMutableDictionary *dict = [@{ @"text": text, @"list": inner } mutableCopy];
    [_cache setObject:dict forKey:@"nested" withExtendedData:@1];
    [text appendString:@"-mutated"];
    [inner addObject:@"b"];
    dict[@"extra"] = @"c";
    NSDictionary *expected = @{ @"text": @"before", @"list": @[@"a"] };
    XCTAssertEqualObjects([_cache objectForKey:@"nested"], expected);
    [self waitForDisk];
    [_cache.memoryCache removeAllObjects];
    XCTAssertEqualObjects([_cache objectForKey:@"nested"], expected);
}

#pragma mark - HJNetworkCacheStorage

- (void)testItems {
    NSMutableData *data = [HJData(@"value") mutableCopy], *metadata = [HJData(@"meta") mutableCopy];
    [_cache setItem:[[HJNetworkCacheItem alloc] initWithData:data metadata:metadata] forKey:@"key"];
    [data setLength:0];
    [metadata setLength:0];
    for (int round = 0; round < 2; round++) {
        XCTAssertEqualObjects([_cache itemForKey:@"key"].data, HJData(@"value"));
        XCTAssertEqualObjects([_cache itemForKey:@"key"].metadata, HJData(@"meta"));
        [self waitForDisk];
        [_cache.memoryCache removeAllObjects];
    }
    // empty answers are stored as well
    [_cache setItem:[[HJNetworkCacheItem alloc] initWithData:[NSData data] metadata:HJData(@"meta")] forKey:@"key"];
    XCTAssertEqualObjects([_cache itemForKey:@"key"].data, [NSData data]);

    NSString *none = nil;
    HJNetworkCacheItem *nothing = nil;
    XCTAssertNil([_cache itemForKey:@"missing"]);
    XCTAssertNil([_cache itemForKey:none]);
    XCTAssertNoThrow([_cache setItem:nothing forKey:@"other"]);
    XCTAssertNoThrow([_cache setItem:[_cache itemForKey:@"key"] forKey:none]);
    XCTAssertFalse([_cache containsObjectForKey:@"other"]);
    // not a response
    [_cache setObject:@"text" forKey:@"text" withExtendedData:@1];
    XCTAssertNil([_cache itemForKey:@"text"]);
    XCTAssertEqualObjects([_cache objectForKey:@"text"], @"text");
}

/// A file that cannot be read is removed, or it would stay forever
- (void)testDamagedFileIsRemoved {
    _cache.diskCache.customArchiveBlock = ^NSData *(id object) { return HJData(@"not an archive"); };
    [_cache.diskCache setObject:HJData(@"value") forKey:@"key"];
    XCTAssertNil([_cache objectForKey:@"key"]);
    // Not waitForDisk: its change could come first, and then the file stays until the next read
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while ([_cache containsObjectForKey:@"key"] && limit.timeIntervalSinceNow > 0) usleep(1000);
    XCTAssertFalse([_cache containsObjectForKey:@"key"]);
}

/// The files can be read by HJDiskCache alone, as those of earlier versions
- (void)testWritesTheFormerFormat {
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:@{ @"a": @1 }];
    [_cache totalCost];
    _cache.diskCache.customUnarchiveBlock = nil;
    id object = [_cache.diskCache objectForKey:@"key"];
    XCTAssertEqualObjects(object, HJData(@"value"));
    XCTAssertNotNil([HJDiskCache getExtendedDataFromObject:object]);
}

- (void)testLogsThroughHJNetworkLog {
    NSMutableArray *messages = [NSMutableArray array];
    BOOL enabled = HJNetworkLog.enabled;
    HJNetworkLog.enabled = YES;
    HJNetworkLog.handler = ^(NSString *message) { @synchronized (messages) { [messages addObject:message]; } };
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:[NSObject new]];
    HJNetworkLog.handler = nil;
    HJNetworkLog.enabled = enabled;
    XCTAssertEqual(messages.count, 1);
}

#pragma mark - With blocks

- (void)testBlocks {
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:@1];
    for (int round = 0; round < 2; round++) {
        XCTestExpectation *read = [self expectationWithDescription:@"read"], *contains = [self expectationWithDescription:@"contains"];
        [_cache objectForKey:@"key" withBlock:^(NSString *key, id object) {
            XCTAssertTrue(NSThread.isMainThread);
            XCTAssertEqualObjects(key, @"key");
            XCTAssertEqualObjects(object, HJData(@"value"));
            [read fulfill];
        }];
        [_cache containsObjectForKey:@"key" withBlock:^(NSString *key, BOOL found) {
            XCTAssertTrue(found);
            [contains fulfill];
        }];
        [self waitForExpectations:@[read, contains] timeout:30];
        [self waitForDisk];
        [_cache.memoryCache removeAllObjects];
    }

    XCTestExpectation *missing = [self expectationWithDescription:@"missing"], *removed = [self expectationWithDescription:@"removed"];
    [_cache objectForKey:@"missing" withBlock:^(NSString *key, id object) {
        XCTAssertNil(object);
        [missing fulfill];
    }];
    HJNetworkCache *cache = _cache;
    [_cache removeObjectForKey:@"key" withBlock:^(NSString *key) {
        XCTAssertEqualObjects(key, @"key");
        XCTAssertFalse([cache containsObjectForKey:key], @"the cache can be used inside the block");
        [removed fulfill];
    }];
    [self waitForExpectations:@[missing, removed] timeout:30];
}

- (void)testRemoveAllWithBlocks {
    HJNetworkCache *cache = _cache;
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:@1];
    XCTestExpectation *removed = [self expectationWithDescription:@"removed"];
    [_cache removeAllObjectsWithBlock:^{
        XCTAssertFalse([cache containsObjectForKey:@"key"]);
        [removed fulfill];
    }];
    [self waitForExpectations:@[removed] timeout:30];

    for (int i = 0; i < 20; i++) [_cache setObject:HJData(@"value") forKey:[NSString stringWithFormat:@"%d", i] withExtendedData:@1];
    XCTestExpectation *end = [self expectationWithDescription:@"end"];
    __block int last = 0;
    [_cache removeAllObjectsWithProgressBlock:^(int removedCount, int totalCount) {
        XCTAssertGreaterThanOrEqual(removedCount, last);
        last = removedCount;
        XCTAssertFalse([cache containsObjectForKey:@"1"] && removedCount == totalCount);
    } endBlock:^(BOOL error) {
        XCTAssertFalse(error);
        [end fulfill];
    }];
    // asked for after the removal
    [_cache setObject:HJData(@"new") forKey:@"new" withExtendedData:@1];
    [self waitForExpectations:@[end] timeout:30];
    [self waitForDisk];
    [_cache.memoryCache removeAllObjects];
    XCTAssertEqualObjects([_cache objectForKey:@"new"], HJData(@"new"));
    XCTAssertNil([_cache objectForKey:@"1"]);
    XCTAssertEqual(last, 20);
}

#pragma mark - Instances and lifetime

- (void)testSharedCache {
    XCTAssertEqual([HJNetworkCache sharedCache], [HJNetworkCache sharedCache]);
    XCTAssertEqualObjects([HJNetworkCache sharedCache].name, @"HJNetworkCache");
    XCTAssertTrue([[HJNetworkCache sharedCache].diskCache.path hasSuffix:@"/Library/Caches/HJNetworkCache"]);
    XCTAssertTrue([_cache.description containsString:_path.lastPathComponent]);
    XCTAssertNil([HJNetworkCache cacheWithPath:@""]);
}

- (void)testCacheIsReleasedAndPendingWritesAreKept {
    __weak HJNetworkCache *weakCache = nil;
    NSString *path = [_path stringByAppendingString:@"-2"];
    @autoreleasepool {
        HJNetworkCache *cache = [HJNetworkCache cacheWithPath:path];
        weakCache = cache;
        [cache setObject:[NSMutableData dataWithLength:1 << 20] forKey:@"key" withExtendedData:@1];
    }
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while (weakCache && limit.timeIntervalSinceNow > 0) usleep(1000);
    XCTAssertNil(weakCache);

    HJNetworkCache *reopened = [HJNetworkCache cacheWithPath:path];
    XCTAssertEqual([(NSData *)[reopened objectForKey:@"key"] length], 1 << 20);
    [reopened removeAllObjects];
}

/// Before: no limit, every response stayed in memory for up to 12 hours
- (void)testMemoryIsLimited {
    XCTAssertEqual(_cache.memoryCostLimit, 20 << 20);
    XCTAssertEqual(_cache.memoryCountLimit, 1000);
    XCTAssertEqual(_cache.diskCostLimit, NSUIntegerMax);
    for (int i = 0; i < 60; i++) {
        @autoreleasepool {
            [_cache setObject:[NSMutableData dataWithLength:1 << 20] forKey:[NSString stringWithFormat:@"%d", i] withExtendedData:@1];
        }
    }
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while (_cache.memoryCache.totalCost > _cache.memoryCache.costLimit && limit.timeIntervalSinceNow > 0) usleep(1000);
    XCTAssertLessThan(_cache.memoryCache.totalCount, 60);
    XCTAssertEqual([(NSData *)[_cache objectForKey:@"0"] length], 1 << 20, @"still on disk");
}

- (void)testChangedLimits {
    _cache.memoryCountLimit = 5;
    _cache.memoryCostLimit = 1 << 20;
    _cache.diskCostLimit = 100 << 10;
    XCTAssertEqual(_cache.memoryCache.countLimit, 5);
    XCTAssertEqual(_cache.memoryCache.costLimit, 1 << 20);
    XCTAssertEqual(_cache.diskCostLimit, 100 << 10);
    for (int i = 0; i < 40; i++) [_cache setObject:[NSMutableData dataWithLength:10 << 10] forKey:[NSString stringWithFormat:@"%d", i] withExtendedData:@1];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:30];
    while ((_cache.totalCost > _cache.diskCostLimit || _cache.memoryCache.totalCount > 5) && limit.timeIntervalSinceNow > 0) usleep(1000);
    XCTAssertLessThanOrEqual(_cache.totalCost, _cache.diskCostLimit);
    XCTAssertLessThanOrEqual(_cache.memoryCache.totalCount, 5);
    XCTAssertEqual([(NSData *)[_cache objectForKey:@"39"] length], 10 << 10, @"the latest stays");
}

/// Before: another one. On a device, the path of an app group starts with /private/var.
- (void)testOneCacheForAllPathsToAFolder {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *folder = [_path stringByAppendingString:@"-folder"], *link = [_path stringByAppendingString:@"-link"];
    XCTAssertTrue([manager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertTrue([manager createSymbolicLinkAtPath:link withDestinationPath:folder error:nil]);
    char real[PATH_MAX];
    XCTAssertTrue(realpath(folder.fileSystemRepresentation, real));
    // The folder of the cache doesn't exist yet
    HJNetworkCache *cache = [HJNetworkCache cacheWithPath:[@(real) stringByAppendingPathComponent:@"cache"]];
    XCTAssertNotNil(cache);
    for (NSString *path in @[@(real), folder, link]) {
        XCTAssertEqual([HJNetworkCache cacheWithPath:[path stringByAppendingPathComponent:@"cache"]], cache, @"%@", path);
    }
    [cache removeAllObjects];
    for (NSString *path in @[link, folder]) [manager removeItemAtPath:path error:nil];
}

- (void)testCachesAreSeparateAndOnePerPath {
    NSString *path = [_path stringByAppendingString:@"-user"];
    HJNetworkCache *user = [HJNetworkCache cacheWithPath:path];
    XCTAssertEqual([HJNetworkCache cacheWithPath:[path stringByAppendingString:@"/"]], user);
    XCTAssertNotEqual(user, _cache);

    [user setObject:HJData(@"user") forKey:@"key" withExtendedData:@1];
    [_cache setObject:HJData(@"common") forKey:@"key" withExtendedData:@1];
    [user removeAllObjects];
    XCTAssertNil([user objectForKey:@"key"]);
    XCTAssertEqualObjects([_cache objectForKey:@"key"], HJData(@"common"));
}

/// Before: one disk queue for all caches, a read waited for the writes of the others
- (void)testCachesDoNotWaitForEachOther {
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:@1];
    [_cache totalCost]; // written
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidReceiveMemoryWarningNotification object:nil];

    NSString *path = [_path stringByAppendingString:@"-slow"];
    HJNetworkCache *slow = [HJNetworkCache cacheWithPath:path];
    HJSlowObject *object = [HJSlowObject new];
    object.gate = dispatch_semaphore_create(0);
    [slow setObject:object forKey:@"slow" withExtendedData:@1];

    HJNetworkCache *cache = _cache;
    XCTestExpectation *read = [self expectationWithDescription:@"read"];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        XCTAssertEqualObjects([cache objectForKey:@"key"], HJData(@"value"));
        [read fulfill];
    });
    [self waitForExpectations:@[read] timeout:30];
    dispatch_semaphore_signal(object.gate);
    XCTAssertTrue([slow containsObjectForKey:@"slow"]);
    [slow removeAllObjects];
}

/// Before: a read waited for all writes asked for earlier
- (void)testReadsDoNotWaitForWrites {
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:@1];
    [self waitForDisk];
    HJSlowObject *object = [HJSlowObject new];
    object.gate = dispatch_semaphore_create(0);
    [_cache setObject:object forKey:@"slow" withExtendedData:@1];
    [_cache setObject:HJData(@"waiting") forKey:@"waiting" withExtendedData:@1];
    [_cache.memoryCache removeAllObjects];

    HJNetworkCache *cache = _cache;
    XCTestExpectation *read = [self expectationWithDescription:@"read"];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        XCTAssertEqualObjects([cache objectForKey:@"key"], HJData(@"value"));
        XCTAssertTrue([cache containsObjectForKey:@"key"]);
        XCTAssertNil([cache objectForKey:@"missing"]);
        // not on the disk yet
        XCTAssertEqualObjects([cache objectForKey:@"waiting"], HJData(@"waiting"));
        XCTAssertTrue([cache containsObjectForKey:@"waiting"]);
        XCTAssertEqual([cache objectForKey:@"slow"], object);
        [read fulfill];
    });
    [self waitForExpectations:@[read] timeout:30];
    dispatch_semaphore_signal(object.gate);
}

/// While the disk is behind, reads follow the changes asked for, not the files
- (void)testReadsFollowTheOrderOfChanges {
    for (NSString *key in @[@"a", @"b", @"c"]) [_cache setObject:HJData(@"old") forKey:key withExtendedData:@1];
    [self waitForDisk];
    HJSlowObject *object = [HJSlowObject new];
    object.gate = dispatch_semaphore_create(0);
    [_cache setObject:object forKey:@"slow" withExtendedData:@1];

    HJNetworkCache *cache = _cache;
    void (^check)(void) = ^{
        XCTAssertNil([cache objectForKey:@"a"]);
        XCTAssertFalse([cache containsObjectForKey:@"a"]);
        XCTAssertEqualObjects([cache objectForKey:@"b"], HJData(@"new"));
        XCTAssertEqualObjects([cache extendedDataForKey:@"b"], @2);
        XCTAssertNil([cache objectForKey:@"c"]);
        XCTAssertNil([cache objectForKey:@"slow"]);
    };
    XCTestExpectation *read = [self expectationWithDescription:@"read"];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [cache removeObjectForKey:@"a" withBlock:nil];
        [cache.memoryCache removeAllObjects];
        XCTAssertNil([cache objectForKey:@"a"]);
        XCTAssertFalse([cache containsObjectForKey:@"a"]);
        XCTAssertEqualObjects([cache objectForKey:@"b"], HJData(@"old"));

        [cache setObject:HJData(@"lost") forKey:@"a" withExtendedData:@1];
        [cache removeAllObjectsWithBlock:nil];
        [cache setObject:HJData(@"new") forKey:@"b" withExtendedData:@2];
        [cache.memoryCache removeAllObjects];
        check();
        [read fulfill];
    });
    [self waitForExpectations:@[read] timeout:30];
    dispatch_semaphore_signal(object.gate);
    [self waitForDisk];
    [cache.memoryCache removeAllObjects];
    check();
}

/// Every thread sees its own last change, also when the memory is emptied all the time
- (void)testEachThreadSeesItsOwnChanges {
    HJNetworkCache *cache = _cache;
    HJTestConcurrently(8, ^(size_t thread) {
        NSString *key = @(thread).stringValue;
        for (int i = 0; i < 200; i++) @autoreleasepool {
            NSData *value = HJData([NSString stringWithFormat:@"%zu-%d", thread, i]);
            [cache setObject:value forKey:key withExtendedData:@(i)];
            if (i % 3 == 0) [cache.memoryCache removeAllObjects];
            XCTAssertEqualObjects([cache objectForKey:key], value);
            if (i % 5 == 0) {
                [cache removeObjectForKey:key withBlock:nil];
                XCTAssertNil([cache objectForKey:key]);
            }
        }
    });
    [self waitForDisk];
    [cache.memoryCache removeAllObjects];
    for (int thread = 0; thread < 8; thread++) {
        XCTAssertEqualObjects([cache objectForKey:@(thread).stringValue], HJData(([NSString stringWithFormat:@"%d-199", thread])));
    }
}

- (void)testPathThatCannotBeUsed {
    NSString *file = [_path stringByAppendingString:@"-file"];
    [HJData(@"a") writeToFile:file atomically:YES];
    XCTAssertNil([HJNetworkCache cacheWithPath:[file stringByAppendingPathComponent:@"dir"]]);
    [[NSFileManager defaultManager] removeItemAtPath:file error:nil];
}

- (void)testEmptiedOnMemoryWarning {
    [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:@1];
    [self waitForDisk];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidReceiveMemoryWarningNotification object:nil];
    XCTAssertEqual(_cache.memoryCache.totalCount, 0);
    XCTAssertEqualObjects([_cache objectForKey:@"key"], HJData(@"value"));
}

#pragma mark - Several processes

// A storage of its own on the same directory stands for the other process, as in the tests of HJCache. The ObjC example
// has an extension.

- (HJKVStorage *)otherProcessAtPath:(NSString *)path {
    HJKVStorage *other = [[HJKVStorage alloc] initWithPath:path type:HJKVStorageTypeFile multiProcess:YES];
    XCTAssertNotNil(other);
    return other;
}

- (void)storeItem:(NSString *)text forKey:(NSString *)key in:(HJKVStorage *)storage {
    NSData *value = [NSKeyedArchiver archivedDataWithRootObject:HJData(text) requiringSecureCoding:NO error:nil];
    XCTAssertTrue([storage saveItemWithKey:key value:value filename:key extendedData:HJData([text stringByAppendingString:@" meta"])]);
}

/// Before: a response in memory stayed after another process had changed or removed it, e.g. after logging out
- (void)testFollowsTheOtherProcess {
    NSString *path = [_path stringByAppendingString:@"-shared"];
    HJNetworkCache *cache = [HJNetworkCache cacheWithPath:path multiProcess:YES];
    HJKVStorage *other = [self otherProcessAtPath:path];
    HJNetworkCacheItem *(^item)(NSString *) = ^(NSString *text) {
        return [[HJNetworkCacheItem alloc] initWithData:HJData(text) metadata:HJData([text stringByAppendingString:@" meta"])];
    };
    [cache setItem:item(@"old") forKey:@"key"];
    [cache setItem:item(@"mine") forKey:@"mine"];
    XCTAssertGreaterThan(cache.totalCost, 0);  // written
    XCTAssertEqualObjects([cache itemForKey:@"key"].data, HJData(@"old"));
    XCTAssertEqual([other getItemsCount], 2);

    [self storeItem:@"new" forKey:@"key" in:other];
    XCTAssertEqualObjects([cache itemForKey:@"key"].data, HJData(@"new"));
    XCTAssertEqualObjects([cache itemForKey:@"key"].metadata, HJData(@"new meta"));
    XCTAssertTrue([other removeItemForKey:@"key"]);
    XCTAssertFalse([cache containsObjectForKey:@"key"]);
    XCTAssertNil([cache itemForKey:@"key"]);
    XCTAssertEqualObjects([cache itemForKey:@"mine"].data, HJData(@"mine"));
    XCTAssertTrue([other removeAllItems]);
    XCTAssertNil([cache itemForKey:@"mine"]);
    XCTAssertEqual(cache.totalCost, 0);

    // and the other way round
    [cache setItem:item(@"again") forKey:@"key"];
    XCTAssertGreaterThan(cache.totalCost, 0);
    XCTAssertEqualObjects([other getItemExtendedDataForKey:@"key"], HJData(@"again meta"));
    [cache removeAllObjects];
    XCTAssertEqual([other getItemsCount], 0);
}

/// Both write, read and clear all the time: value and metadata belong together, and what is left is the same for both
- (void)testConcurrentUseByTwoProcesses {
    NSString *path = [_path stringByAppendingString:@"-shared"];
    HJNetworkCache *cache = [HJNetworkCache cacheWithPath:path multiProcess:YES];
    HJKVStorage *other = [self otherProcessAtPath:path];
    HJTestConcurrently(1500, ^(size_t i) {
        @autoreleasepool {
            NSString *key = [NSString stringWithFormat:@"%zu", i % 5], *text = [NSString stringWithFormat:@"%zu", i];
            switch (i % 7) {
                case 0: case 1:
                    [cache setItem:[[HJNetworkCacheItem alloc] initWithData:HJData(text) metadata:HJData([text stringByAppendingString:@" meta"])] forKey:key];
                    break;
                case 2: case 3: [self storeItem:text forKey:key in:other]; break;
                case 4: if (i % 49 == 4) [cache removeAllObjects]; else [other removeItemForKey:key]; break;
                default: {
                    HJNetworkCacheItem *item = [cache itemForKey:key];
                    if (!item) break;
                    NSString *value = [[NSString alloc] initWithData:item.data encoding:NSUTF8StringEncoding];
                    XCTAssertEqualObjects(item.metadata, HJData([value stringByAppendingString:@" meta"]));
                }
            }
        }
    });
    (void)cache.totalCost;
    for (int i = 0; i < 5; i++) {
        NSString *key = @(i).stringValue;
        HJNetworkCacheItem *item = [cache itemForKey:key];
        XCTAssertEqualObjects(item.metadata, [other getItemExtendedDataForKey:key]);
        [cache.memoryCache removeAllObjects];
        XCTAssertEqualObjects([cache itemForKey:key].data, item.data, @"memory and disk differ");
    }
}

- (void)testModeOfAPath {
    XCTAssertNil([HJNetworkCache cacheWithPath:_path multiProcess:YES], @"open for one process");
    NSString *path = [_path stringByAppendingString:@"-shared"];
    HJNetworkCache *cache = [HJNetworkCache cacheWithPath:path multiProcess:YES];
    XCTAssertTrue(cache.diskCache.multiProcess);
    XCTAssertEqual([HJNetworkCache cacheWithPath:path multiProcess:YES], cache);
    XCTAssertEqual([HJNetworkCache cacheWithPath:path], cache, @"works for one process too");
    XCTAssertFalse(_cache.diskCache.multiProcess);
}

#pragma mark - Threads

/// Whatever the order, value and extended data belong together and memory agrees with the disk at the end
- (void)testConcurrentUse {
    HJNetworkCache *cache = _cache;
    HJTestConcurrently(4000, ^(size_t i) {
        @autoreleasepool {
            NSString *key = [NSString stringWithFormat:@"%zu", i % 7];
            switch (i % 9) {
                case 0: case 1: case 2: {
                    NSString *value = [NSString stringWithFormat:@"%zu", i];
                    [cache setObject:HJData(value) forKey:key withExtendedData:value];
                    break;
                }
                case 3: if (i % 5 == 0) [cache removeObjectForKey:key]; break;
                case 4: if (i % 20 == 0) [cache.memoryCache removeAllObjects]; break;
                case 5: if (i % 100 == 0) [cache removeAllObjects]; break;
                case 6: (void)[cache extendedDataForKey:key]; break;
                default: (void)[cache objectForKey:key]; break;
            }
        }
    });
    [self waitForDisk];
    for (int i = 0; i < 7; i++) {
        NSString *key = [NSString stringWithFormat:@"%d", i];
        NSData *value = (NSData *)[cache objectForKey:key];
        NSString *extended = [cache extendedDataForKey:key];
        XCTAssertEqualObjects(value, HJData(extended));
        [cache.memoryCache removeObjectForKey:key];
        XCTAssertEqualObjects([cache objectForKey:key], value, @"memory and disk differ");
        XCTAssertEqualObjects([cache extendedDataForKey:key], extended);
    }
}

/// The classes that the header lists
- (void)testExtendedDataOfAllListedClasses {
    NSMutableAttributedString *styled = [[NSMutableAttributedString alloc] initWithString:@"styled"];
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.lineSpacing = 3;
    [styled addAttributes:@{ NSFontAttributeName: [UIFont boldSystemFontOfSize:17], NSForegroundColorAttributeName: UIColor.redColor,
                             NSParagraphStyleAttributeName: paragraph, NSLinkAttributeName: [NSURL URLWithString:@"https://a.test"] }
                    range:NSMakeRange(0, 3)];
    NSArray *values = @[
        @{ @"a": @1 }, @[@"a"], [NSSet setWithObject:@"a"], [NSOrderedSet orderedSetWithObject:@"a"], @"text", @1.5,
        [NSDate dateWithTimeIntervalSince1970:5], HJData(@"data"), [NSURL URLWithString:@"https://a.test"], NSUUID.UUID, NSNull.null,
        [NSError errorWithDomain:@"app" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"text" }],
        [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(3, 4)], [NSValue valueWithRange:NSMakeRange(1, 2)],
        [NSValue valueWithCGRect:CGRectMake(1, 2, 3, 4)], [NSLocale localeWithLocaleIdentifier:@"de_AT"],
        [[NSAttributedString alloc] initWithString:@"plain"], styled];
    for (id value in values) {
        [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:value];
        XCTAssertEqualObjects([_cache extendedDataForKey:@"key"], value, @"%@", [value class]);
        NSDictionary *nested = @{ @"list": @[value] };
        [_cache setObject:HJData(@"value") forKey:@"key" withExtendedData:nested];
        XCTAssertEqualObjects([_cache extendedDataForKey:@"key"], nested, @"%@", [value class]);
    }
}

- (void)testUnreadableExtendedDataIsLogged {
    NSMutableArray<NSString *> *messages = [NSMutableArray array];
    BOOL enabled = HJNetworkLog.enabled;
    HJNetworkLog.enabled = YES;
    HJNetworkLog.handler = ^(NSString *message) { @synchronized (messages) { [messages addObject:message]; } };
    // Can be archived, but is not one of the listed classes
    [_cache setObject:HJData(@"value") forKey:@"unlisted" withExtendedData:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://a.test"]]];
    XCTAssertNil([_cache extendedDataForKey:@"unlisted"]);
    XCTAssertNil([_cache extendedDataForKey:@"missing"]);
    HJNetworkLog.handler = nil;
    HJNetworkLog.enabled = enabled;
    XCTAssertEqual(messages.count, 1);
    XCTAssertTrue([messages.firstObject containsString:@"unlisted"], @"%@", messages);
}

@end
