//
//  HJBaseRequestCacheTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <stdatomic.h>
#import <HJNetwork/HJNetworkCache.h>
#import <HJNetwork/HJNetworkConfig.h>
#import <HJNetwork/HJNetworkAgent.h>
#import <HJNetwork/HJNetworkConfig+UrlFilter.h>
#import <HJNetwork/HJBaseRequest.h>
#import <HJNetwork/HJDNSNode.h>
#import "HJTestServer.h"

static HJNetworkCache *HJTestCache;

/// The least that a storage needs
@interface HJDictionaryCache : NSObject <HJNetworkCacheStorage>
@property (nonatomic, strong) NSMutableDictionary<NSString *, HJNetworkCacheItem *> *items;
@end
@implementation HJDictionaryCache
- (HJNetworkCacheItem *)itemForKey:(NSString *)key { return self.items[key]; }
- (void)setItem:(HJNetworkCacheItem *)item forKey:(NSString *)key { self.items[key] = item; }
@end

/// Simulate a legacy store whose queued writes only become visible after a flush.
@interface HJDeferredCache : HJDictionaryCache
@property (atomic, strong) HJNetworkCacheItem *queued;
@property (atomic, copy) NSString *queuedKey;
@end
@implementation HJDeferredCache
- (void)setItem:(HJNetworkCacheItem *)item forKey:(NSString *)key {
    self.queued = item;
    self.queuedKey = key;
}
- (void)flush {
    [super setItem:self.queued forKey:self.queuedKey];
}
@end

/// Only has the two original methods, and tells what is written
@interface HJObservedCache : HJDictionaryCache
@property (atomic, copy) void (^onWrite)(HJNetworkCacheItem *item);
@property (atomic, copy) dispatch_block_t afterWrite;
@end
@implementation HJObservedCache
- (HJNetworkCacheItem *)itemForKey:(NSString *)key {
    @synchronized (self) { return [super itemForKey:key]; }
}
- (void)setItem:(HJNetworkCacheItem *)item forKey:(NSString *)key {
    if (self.onWrite) self.onWrite(item);
    @synchronized (self) { [super setItem:item forKey:key]; }
    if (self.afterWrite) self.afterWrite();
}
@end

@interface HJCustomCacheRequest : HJBaseRequest
@property (nonatomic, strong) id<HJNetworkCacheStorage> cache;
@end
@implementation HJCustomCacheRequest
- (NSString *)requestUrl { return @"/custom"; }
- (NSInteger)cacheTimeInSeconds { return 60; }
- (id<HJNetworkCacheStorage>)networkCache { return self.cache; }
@end

@interface HJCachedRequest : HJBaseRequest
@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) NSInteger cacheTime;
@property (nonatomic, assign) long long version;
@property (nonatomic, strong) id sensitiveData;
@property (nonatomic, strong) NSNumber *readerType;
@property (nonatomic, assign) BOOL stripNulls;
@property (nonatomic, copy) NSURLRequest *customRequest;
@property (nonatomic, strong) id<HJNetworkCacheStorage> storage;
@property (nonatomic, copy) NSString *base;
@property (nonatomic, copy) NSString *nodeUrl;
@property (nonatomic, copy) NSDictionary *headers;
@property (nonatomic, copy) NSString *ignoredHeader;
@property (nonatomic, strong) id argument;
@property (nonatomic, assign) BOOL postsJSON;
@property (nonatomic, copy) NSData *replacement;
@property (atomic, assign) int saves;
@property (nonatomic, strong) id format;
/// Content that customErrorValidator: rejects
@property (nonatomic, copy) NSString *rejectedValue;
@property (atomic, assign) int validations;
@property (atomic, assign) BOOL hasValidatedCache;
@end

@implementation HJCachedRequest
- (HJResponseSerializerType)responseSerializerType {
    return self.readerType ? self.readerType.integerValue : [super responseSerializerType];
}
- (NSString *)baseUrl { return self.base ?: [super baseUrl]; }
- (BOOL)useDNS { return self.nodeUrl != nil; }
- (HJDNSNode *)dnsNode {
    HJDNSNode *node = [HJDNSNode new];
    node.url = self.nodeUrl;
    node.host = [NSURL URLWithString:self.base].host;
    return self.nodeUrl ? node : nil;
}
- (NSDictionary<NSString *, NSString *> *)requestHeaderFieldValueDictionary { return self.headers; }
- (NSDictionary<NSString *, NSString *> *)cacheFileNameFilterForRequestHeaders:(NSDictionary<NSString *, NSString *> *)headers {
    NSMutableDictionary *filtered = [headers mutableCopy];
    if (self.ignoredHeader) filtered[self.ignoredHeader] = nil;
    return filtered;
}
- (id)requestArgument { return self.argument; }
- (id)jsonValidator { return self.format; }
- (BOOL)customErrorValidator:(NSError **)error {
    self.validations += 1;
    if (self.isDataFromCache) self.hasValidatedCache = YES;
    if (![self.responseJSONObject[@"value"] isEqual:self.rejectedValue]) return NO;
    if (error) *error = [NSError errorWithDomain:@"test" code:5 userInfo:nil];
    return YES;
}
- (HJRequestMethod)requestMethod { return self.postsJSON ? HJRequestMethodPOST : HJRequestMethodGET; }
- (HJRequestSerializerType)requestSerializerType { return self.postsJSON ? HJRequestSerializerTypeJSON : HJRequestSerializerTypeHTTP; }
- (void)saveResponseDataToCacheFile:(NSData *)data {
    self.saves += 1;
    [super saveResponseDataToCacheFile:self.replacement ?: data];
}
- (NSString *)requestUrl { return self.path ?: @"/cached"; }
- (NSURLRequest *)buildCustomUrlRequest { return self.customRequest; }
- (NSInteger)cacheTimeInSeconds { return self.cacheTime; }
- (long long)cacheVersion { return self.version; }
- (id)cacheSensitiveData { return self.sensitiveData; }
- (BOOL)removesKeysWithNullValues { return self.stripNulls; }
- (id<HJNetworkCacheStorage>)networkCache { return self.storage ?: HJTestCache ?: [super networkCache]; }
@end

/// Stops at certain points, to let two runs overlap
@interface HJOverlappingRequest : HJCachedRequest
@property (atomic, copy) void (^onLog)(void);       ///< Asked as soon as an answer is there
@property (atomic, copy) void (^onValidation)(void);
@property (atomic, copy) void (^onSave)(NSData *data);
@property (atomic, copy) void (^afterWrite)(NSString *value);
@end
@implementation HJOverlappingRequest
- (void)requestCompletePreprocessor {
    [super requestCompletePreprocessor];
    if (self.afterWrite) self.afterWrite(self.responseJSONObject[@"value"]);
}
- (BOOL)debugLogEnabled {
    if (self.onLog) self.onLog();
    return NO;
}
- (BOOL)customErrorValidator:(NSError **)error {
    if (self.onValidation) self.onValidation();
    return [super customErrorValidator:error];
}
- (void)saveResponseDataToCacheFile:(NSData *)data {
    if (self.onSave) self.onSave(data);
    [super saveResponseDataToCacheFile:data];
}
@end

/// Lists its keys in a certain order, as the dictionaries of Swift do: theirs changes with every launch
@interface HJOrderedDictionary : NSDictionary
@property (nonatomic, copy) NSArray *orderedKeys;
@end
@implementation HJOrderedDictionary
- (instancetype)initWithObjects:(const id [])objects forKeys:(const id<NSCopying> [])keys count:(NSUInteger)count { return [super init]; }
- (NSUInteger)count { return self.orderedKeys.count; }
- (id)objectForKey:(id)key { return [self.orderedKeys containsObject:key] ? key : nil; }
- (NSEnumerator *)keyEnumerator { return self.orderedKeys.objectEnumerator; }
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

@interface HJCacheTestURLFilter : NSObject <HJUrlFilterProtocol>
@property (nonatomic, copy) NSString *path;
@end
@implementation HJCacheTestURLFilter
- (NSString *)filterUrl:(NSString *)original withRequest:(HJCoreRequest *)request { return self.path; }
@end

@interface HJSlowReadingCache : HJDictionaryCache
@property (atomic, copy) dispatch_block_t onRead;
@end

@implementation HJSlowReadingCache

- (HJNetworkCacheItem *)itemForKey:(NSString *)key {
    HJNetworkCacheItem *item = [super itemForKey:key];
    if (self.onRead) self.onRead();
    return item;
}

@end

@interface HJFallbackRequest : HJCachedRequest
@property (atomic, copy) dispatch_block_t onFailure;
@end

@implementation HJFallbackRequest
- (void)requestFailedPreprocessor { if (self.onFailure) self.onFailure(); }
@end

@interface HJBaseRequestCacheTests : XCTestCase
@end

@implementation HJBaseRequestCacheTests {
    NSString *_path;
}

- (void)setUp {
    _path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    HJTestCache = [HJNetworkCache cacheWithPath:_path];
}

- (void)tearDown {
    [HJTestCache removeAllObjects];
    HJTestCache = nil;
    // The disk cache can still be finishing SQLite work in the test process.
}

- (HJCachedRequest *)request {
    HJCachedRequest *request = [HJCachedRequest new];
    request.cacheTime = 60;
    return request;
}

static NSData *HJJSON(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

- (NSInteger)errorCodeLoading:(HJBaseRequest *)request {
    NSError *error = nil;
    if ([request loadCacheWithError:&error]) return 0;
    XCTAssertEqualObjects(error.domain, HJRequestCacheErrorDomain);
    return error.code;
}

- (void)testLoadsWhatAnotherRequestJustSaved {
    XCTAssertEqual([self errorCodeLoading:[self request]], HJRequestCacheErrorInvalidMetadata);
    [[self request] saveResponseDataToCacheFile:HJJSON(@"{\"a\":1}")];
    
    HJCachedRequest *request = [self request];
    XCTAssertTrue([request loadCacheWithError:nil]);
    XCTAssertEqualObjects(request.responseJSONObject, @{ @"a": @1 });
    XCTAssertEqualObjects(request.responseString, @"{\"a\":1}");
    XCTAssertEqualObjects(request.responseData, HJJSON(@"{\"a\":1}"));
    
    HJCachedRequest *other = [self request];
    other.path = @"/other";
    XCTAssertEqual([self errorCodeLoading:other], HJRequestCacheErrorInvalidMetadata);
}

- (void)testEachRequestUsesItsOwnCache {
    [[self request] saveResponseDataToCacheFile:HJJSON(@"{}")];
    HJNetworkCache *first = HJTestCache;
    XCTAssertEqual([self errorCodeLoading:[self request]], 0);
    
    NSString *path = [_path stringByAppendingString:@"-2"];
    HJTestCache = [HJNetworkCache cacheWithPath:path];
    XCTAssertEqual([self errorCodeLoading:[self request]], HJRequestCacheErrorInvalidMetadata);
    HJTestCache = first;
    XCTAssertEqual([self errorCodeLoading:[self request]], 0);
    
    XCTAssertEqual([HJBaseRequest new].networkCache, [HJNetworkCache sharedCache]);
}

/// For all requests of an agent, without a subclass
- (void)testStorageOfTheConfig {
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJBaseRequest *request = [HJBaseRequest new];
    request.networkAgent = [HJNetworkAgent agentWithConfig:config];
    XCTAssertEqual([request networkCache], [HJNetworkCache sharedCache]);
    config.cacheStorage = HJTestCache;
    XCTAssertEqual([request networkCache], HJTestCache);
    XCTAssertEqual([[HJBaseRequest new] networkCache], [HJNetworkCache sharedCache], @"other agents keep theirs");
}

- (void)testOwnStorage {
    HJDictionaryCache *cache = [HJDictionaryCache new];
    cache.items = [NSMutableDictionary dictionary];
    HJCustomCacheRequest *request = [HJCustomCacheRequest new];
    request.cache = cache;
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorInvalidMetadata);
    [request saveResponseDataToCacheFile:HJJSON(@"{\"a\":1}")];
    XCTAssertEqual(cache.items.count, 1);
    XCTAssertEqual([self errorCodeLoading:request], 0);
    XCTAssertEqualObjects(request.responseData, HJJSON(@"{\"a\":1}"));
    
    // what the storage returns is not trusted
    NSString *key = cache.items.allKeys.firstObject;
    cache.items[key] = [[HJNetworkCacheItem alloc] initWithData:HJJSON(@"{}") metadata:HJJSON(@"damaged")];
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorInvalidMetadata);
}

- (void)testWithoutStorage {
    HJCustomCacheRequest *request = [HJCustomCacheRequest new];
    XCTAssertNoThrow([request saveResponseDataToCacheFile:HJJSON(@"{}")]);
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorInvalidMetadata);
}

- (void)testAccountPartitionsPreserveTypes {
    HJCachedRequest *saved = [self request];
    HJCachedRequest *other = [self request];
    saved.sensitiveData = @1;
    [saved saveResponseDataToCacheFile:HJJSON(@"{}")];
    other.sensitiveData = @"1";
    XCTAssertEqual([self errorCodeLoading:other], HJRequestCacheErrorInvalidMetadata);
    other.sensitiveData = @1;
    XCTAssertEqual([self errorCodeLoading:other], 0);

    saved.sensitiveData = nil;
    [saved saveResponseDataToCacheFile:HJJSON(@"{}")];
    other.sensitiveData = @"(null)";
    XCTAssertEqual([self errorCodeLoading:other], HJRequestCacheErrorInvalidMetadata);
    other.sensitiveData = NSNull.null;
    XCTAssertEqual([self errorCodeLoading:other], HJRequestCacheErrorInvalidMetadata);

    saved.sensitiveData = @{@"id": @1, @"group": @[@"a", @2]};
    [saved saveResponseDataToCacheFile:HJJSON(@"{}")];
    other.sensitiveData = @{@"group": @[@"a", @2], @"id": @1};
    XCTAssertEqual([self errorCodeLoading:other], 0);
    other.sensitiveData = @{@"group": @[@"a", @"2"], @"id": @1};
    XCTAssertEqual([self errorCodeLoading:other], HJRequestCacheErrorInvalidMetadata);
}

- (void)testUnsupportedAccountIsLogged {
    NSMutableArray<NSString *> *logs = [NSMutableArray array];
    void (^handler)(NSString *) = HJNetworkLog.handler;
    BOOL enabled = HJNetworkLog.enabled;
    HJNetworkLog.enabled = YES; // off by default in Release
    HJNetworkLog.handler = ^(NSString *message) {
        @synchronized (logs) {
            if ([message containsString:@"cacheSensitiveData"]) [logs addObject:message];
        }
    };
    HJCachedRequest *request = [self request];
    NSUUID *secret = NSUUID.UUID;
    for (id account in @[[NSSet setWithObject:secret.UUIDString], @{@"id": secret}]) {
        [logs removeAllObjects];
        request.sensitiveData = account;
        XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorInvalidMetadata);
        XCTAssertEqual(logs.count, 1);
        XCTAssertTrue([logs.firstObject containsString:@"HJCachedRequest"]);
        XCTAssertFalse([logs.firstObject containsString:secret.UUIDString], @"the account stays private");
    }
    [logs removeAllObjects];
    for (id account in @[@"1", @{@"id": @1}, secret]) {
        request.sensitiveData = account;
        [self errorCodeLoading:request];
    }
    request.sensitiveData = nil;
    [self errorCodeLoading:request];
    XCTAssertEqualObjects(logs, @[]);
    HJNetworkLog.handler = handler;
    HJNetworkLog.enabled = enabled;
}

- (void)testValidation {
    HJCachedRequest *saved = [self request];
    saved.version = 2;
    saved.sensitiveData = @{ @"uid": @1 };
    [saved saveResponseDataToCacheFile:HJJSON(@"{}")];
    
    HJCachedRequest *request = [self request];
    request.version = 2;
    request.sensitiveData = @{ @"uid": @1 };
    XCTAssertEqual([self errorCodeLoading:request], 0);
    
    request.sensitiveData = @{ @"uid": @2 };
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorInvalidMetadata);
    request.sensitiveData = nil;
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorInvalidMetadata);
    request.sensitiveData = saved.sensitiveData;
    request.version = 3;
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorVersionMismatch);
    request.cacheTime = 0;
    usleep(1000);
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorExpired);
    request.cacheTime = -1;
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorInvalidCacheTime);
}

- (void)testDoesNotSaveWithoutACacheTime {
    HJCachedRequest *request = [self request];
    request.cacheTime = -1;
    [request saveResponseDataToCacheFile:HJJSON(@"{}")];
    XCTAssertEqual([self errorCodeLoading:[self request]], HJRequestCacheErrorInvalidMetadata);
}

/// Something else under the key, or a damaged file
- (void)testForeignEntriesAreNotUsed {
    HJDictionaryCache *storage = [HJDictionaryCache new];
    storage.items = [NSMutableDictionary dictionary];
    HJCachedRequest *request = [self request];
    request.storage = storage;
    [request saveResponseDataToCacheFile:HJJSON(@"{}")];
    NSString *key = storage.items.allKeys.firstObject;
    NSData *foreignMetadata = [NSKeyedArchiver archivedDataWithRootObject:@"not metadata" requiringSecureCoding:YES error:nil];
    storage.items[key] = [[HJNetworkCacheItem alloc] initWithData:HJJSON(@"{}") metadata:foreignMetadata];
    XCTAssertEqual([self errorCodeLoading:request], HJRequestCacheErrorInvalidMetadata);

    HJCachedRequest *damaged = [self request];
    damaged.path = @"/damaged";
    [damaged saveResponseDataToCacheFile:HJJSON(@"not json")];
    HJCachedRequest *loading = [self request];
    loading.path = @"/damaged";
    XCTAssertEqual([self errorCodeLoading:loading], HJRequestCacheErrorInvalidCacheData);
}

/// Start, answer from the server, start again: the second answer comes from the cache
- (void)testSecondRequestIsAnsweredFromTheCache {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{ @"path": request.path }];
    }];
    NSString *url = [server.baseUrl stringByAppendingString:@"/live"];
    for (int round = 0; round < 3; round++) {
        HJCachedRequest *request = [self request];
        request.path = url;
        request.ignoreCache = round == 2;
        XCTestExpectation *done = [self expectationWithDescription:@"done"];
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *finished) {
            XCTAssertEqualObjects(finished.responseJSONObject, @{ @"path": @"/live" });
            XCTAssertEqual([(HJBaseRequest *)finished isDataFromCache], round == 1);
            [done fulfill];
        } failure:^(HJCoreRequest *failed) {
            XCTFail(@"%@", failed.error);
            [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:30];
    }
    XCTAssertEqual(server.requests.count, 2);
}

- (void)load:(HJCachedRequest *)request expectingValue:(NSString *)value cached:(BOOL)cached {
    XCTestExpectation *done = [self expectationWithDescription:@"one response"];
    [request startWithCompletionBlockWithSuccess:^(HJCachedRequest *finished) {
        XCTAssertEqualObjects(finished.responseJSONObject[@"value"], value);
        XCTAssertEqual(finished.isDataFromCache, cached);
        [done fulfill];
    } failure:^(HJCoreRequest *failed) {
        XCTFail(@"%@", failed.error);
        [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:10];
}

- (void)testCachedResponseUsesReadersContentTypes {
    NSString *type = @"application/octet-stream";
    HJTestServer *server = [self serverWithHeaders:@{@"Content-Type": type}];
    HJCachedRequest *writer = [self requestTo:server];
    writer.readerType = @(HJResponseSerializerTypeHTTP);
    XCTestExpectation *saved = [self expectationWithDescription:@"raw response"];
    [writer startWithCompletionBlockWithSuccess:^(HJCoreRequest *request) {
        [saved fulfill];
    } failure:^(HJCoreRequest *request) {
        XCTFail(@"%@", request.error);
        [saved fulfill];
    }];
    [self waitForExpectations:@[saved] timeout:10];
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:config];
    HJCachedRequest *reader = [self requestTo:server];
    reader.networkAgent = agent;
    XCTAssertEqual([self errorCodeLoading:reader], HJRequestCacheErrorInvalidCacheData);
    config.jsonResponseContentTypes = @[type];
    [self load:reader expectingValue:@"ok" cached:YES];
    HJCachedRequest *xml = [self requestTo:server];
    xml.networkAgent = agent;
    xml.readerType = @(HJResponseSerializerTypeXMLParser);
    XCTAssertEqual([self errorCodeLoading:xml], HJRequestCacheErrorInvalidCacheData);
    config.xmlResponseContentTypes = @[type];
    XCTAssertEqual([self errorCodeLoading:xml], 0);
    XCTAssertEqual(server.requests.count, 1);

    config.jsonResponseContentTypes = nil;
    XCTestExpectation *failed = [self expectationWithDescription:@"cache miss and network rejection"];
    [reader startWithCompletionBlockWithSuccess:^(HJCoreRequest *request) {
        XCTFail(@"Unexpected success");
        [failed fulfill];
    } failure:^(HJCoreRequest *request) {
        XCTAssertEqual(request.error.code, NSURLErrorCannotDecodeContentData);
        [failed fulfill];
    }];
    [self waitForExpectations:@[failed] timeout:10];
    XCTAssertEqual(server.requests.count, 2);
    [server stop];
}

- (void)testCachedJSONUsesTheReadersNullPolicy {
    NSDictionary *raw = @{@"value": @"ok", @"x": NSNull.null, @"list": @[NSNull.null, @{@"y": NSNull.null}]};
    NSDictionary *filtered = @{@"value": @"ok", @"list": @[@{}]};
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:raw];
    }];
    for (int round = 0; round < 3; round++) {
        HJCachedRequest *request = [self requestTo:server];
        request.stripNulls = round != 2;
        [self load:request expectingValue:@"ok" cached:round != 0];
        XCTAssertEqualObjects(request.responseJSONObject, request.stripNulls ? filtered : raw);
        XCTAssertEqualObjects(request.responseObject, request.responseJSONObject);
        XCTAssertEqualObjects([NSJSONSerialization JSONObjectWithData:request.responseData options:0 error:nil], raw);
    }
    XCTAssertEqual(server.requests.count, 1);
    [server stop];
}

- (void)testCustomURLAndAuthorizationIdentifyTheCacheEntry {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{@"value": [request.path stringByAppendingString:request.headers[@"authorization"]]}];
    }];
    NSArray *paths = @[@"/one", @"/one", @"/two", @"/one"];
    NSArray *accounts = @[@"Bearer user-a", @"Bearer user-b", @"Bearer user-a", @"Bearer user-a"];
    for (NSUInteger i = 0; i < paths.count; i++) {
        HJCachedRequest *request = [self request];
        NSMutableURLRequest *custom = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:paths[i]]]];
        [custom setValue:accounts[i] forHTTPHeaderField:@"Authorization"];
        request.customRequest = custom;
        [self load:request expectingValue:[paths[i] stringByAppendingString:accounts[i]] cached:i == 3];
    }
    XCTAssertEqual(server.requests.count, 3);
}

- (void)testCacheUsesTheFilteredURL {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{@"value": request.path}];
    }];
    HJCacheTestURLFilter *filter = [HJCacheTestURLFilter new];
    HJNetworkConfig *configuration = [HJNetworkConfig config];
    configuration.baseUrl = server.baseUrl;
    [configuration addUrlFilter:filter];
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:configuration];

    NSArray<NSString *> *paths = @[@"/first", @"/second", @"/first"];
    for (NSUInteger i = 0; i < paths.count; i++) {
        filter.path = paths[i];
        HJCachedRequest *request = [self request];
        request.networkAgent = agent;
        [self load:request expectingValue:paths[i] cached:i == 2];
    }
    XCTAssertEqual(server.requests.count, 2);
}

- (void)testNoStoreOnRequestsAndResponses {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{@"value": request.path}];
        if ([request.path isEqualToString:@"/response"]) response.headers = @{@"Content-Type": @"application/json", @"Cache-Control": @"max-age=600, No-Store"};
        return response;
    }];
    for (NSString *path in @[@"/response", @"/response", @"/request", @"/request", @"/request", @"/request"]) {
        NSUInteger count = server.requests.count;
        HJCachedRequest *request = [self request];
        NSMutableURLRequest *custom = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:path]]];
        BOOL prohibit = count == 2 || count == 4;
        if (prohibit) [custom setValue:@"no-store" forHTTPHeaderField:@"Cache-Control"];
        request.customRequest = custom;
        [self load:request expectingValue:path cached:count == 5];
    }
    XCTAssertEqual(server.requests.count, 5);
}

#pragma mark - What tells entries apart

- (HJTestServer *)serverWithHeaders:(NSDictionary *)headers {
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{@"value": @"ok"}];
        NSMutableDictionary *all = [@{@"Content-Type": @"application/json"} mutableCopy];
        [all addEntriesFromDictionary:headers ?: @{}];
        response.headers = all;
        return response;
    }];
}

- (HJCachedRequest *)requestTo:(HJTestServer *)server {
    HJCachedRequest *request = [self request];
    request.base = server.baseUrl;
    return request;
}

/// Before: each DNS node had its own entries
- (void)testDNSNodeDoesNotIdentifyTheEntry {
    HJTestServer *server = [self serverWithHeaders:nil];
    NSString *other = [server.baseUrl stringByReplacingOccurrencesOfString:@"127.0.0.1" withString:@"localhost"];
    NSArray *nodes = @[server.baseUrl, other];
    for (NSUInteger i = 0; i < nodes.count; i++) {
        HJCachedRequest *request = [self request];
        request.base = @"http://api.example.com";
        request.nodeUrl = [nodes[i] stringByAppendingString:@"/cached"];
        request.argument = @{@"page": @1};
        [self load:request expectingValue:@"ok" cached:i == 1];
    }
    // another parameter, and another domain with the same address
    HJCachedRequest *page = [self request], *domain = [self request];
    page.base = @"http://api.example.com";
    domain.base = @"http://other.example.com";
    page.nodeUrl = domain.nodeUrl = [server.baseUrl stringByAppendingString:@"/cached"];
    page.argument = @{@"page": @2};
    domain.argument = @{@"page": @1};
    [self load:page expectingValue:@"ok" cached:NO];
    [self load:domain expectingValue:@"ok" cached:NO];
}

/// Before: any cookie turned the cache off, even if the account was known
- (void)testCookiesNeedAnAccount {
    HJTestServer *server = [self serverWithHeaders:@{@"Set-Cookie": @"visit=1; Path=/"}];
    NSHTTPCookieStorage *cookies = NSHTTPCookieStorage.sharedHTTPCookieStorage;
    NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"waf", NSHTTPCookieValue: @"1",
                                                                NSHTTPCookieDomain: @"127.0.0.1", NSHTTPCookiePath: @"/"}];
    [cookies setCookie:cookie];
    for (int i = 0; i < 2; i++) [self load:[self requestTo:server] expectingValue:@"ok" cached:NO];
    for (int i = 0; i < 2; i++) {
        HJCachedRequest *request = [self requestTo:server];
        request.sensitiveData = @"user-1";
        [self load:request expectingValue:@"ok" cached:i == 1];
    }
    for (int i = 0; i < 2; i++) {
        HJCachedRequest *request = [self requestTo:server];
        request.headers = @{@"Authorization": @"Bearer app"};
        [self load:request expectingValue:@"ok" cached:NO];
    }
    HJCachedRequest *other = [self requestTo:server];
    other.sensitiveData = @"user-3";
    [self load:other expectingValue:@"ok" cached:NO];
    for (NSHTTPCookie *each in [cookies cookiesForURL:[NSURL URLWithString:server.baseUrl]]) [cookies deleteCookie:each];
}

- (void)testHeadersThatChangeCanBeLeftOut {
    HJTestServer *server = [self serverWithHeaders:nil];
    for (int i = 0; i < 4; i++) {
        HJCachedRequest *request = [self requestTo:server];
        request.headers = @{@"X-Nonce": @(i).stringValue};
        if (i >= 2) request.ignoredHeader = @"x-nonce";
        [self load:request expectingValue:@"ok" cached:i == 3];
    }
}

/// Before: the body was used as it was sent
- (void)testOrderOfJSONKeysDoesNotMatter {
    HJTestServer *server = [self serverWithHeaders:nil];
    NSArray *orders = @[@[@"a", @"b", @"c"], @[@"c", @"a", @"b"], @[@"a", @"b"]];
    for (NSUInteger i = 0; i < orders.count; i++) {
        HJOrderedDictionary *argument = [HJOrderedDictionary new];
        argument.orderedKeys = orders[i];
        XCTAssertEqualObjects(argument.allKeys, orders[i]);
        HJCachedRequest *request = [self requestTo:server];
        request.postsJSON = YES;
        request.argument = @{@"nested": argument};
        [self load:request expectingValue:@"ok" cached:i == 1];
    }
    // The key is sorted, what is sent is not
    XCTAssertEqualObjects([[NSString alloc] initWithData:server.requests.firstObject.body encoding:NSUTF8StringEncoding],
                          @"{\"nested\":{\"a\":\"a\",\"b\":\"b\",\"c\":\"c\"}}");
    HJOrderedDictionary *reversed = [HJOrderedDictionary new];
    reversed.orderedKeys = orders[1];
    NSData *unsorted = [NSJSONSerialization dataWithJSONObject:reversed options:0 error:nil];
    XCTAssertEqualObjects([[NSString alloc] initWithData:unsorted encoding:NSUTF8StringEncoding], @"{\"c\":\"c\",\"a\":\"a\",\"b\":\"b\"}");
}

/// Before: `start` did not call it any more
- (void)testSubclassCanChangeWhatIsSaved {
    HJTestServer *server = [self serverWithHeaders:nil];
    HJCachedRequest *request = [self requestTo:server];
    request.replacement = HJJSON(@"{\"value\":\"changed\"}");
    [self load:request expectingValue:@"ok" cached:NO];
    XCTAssertEqual(request.saves, 1);
    HJCachedRequest *again = [self requestTo:server];
    [self load:again expectingValue:@"changed" cached:YES];
    XCTAssertEqual(again.saves, 0);
}

- (void)testResponsesThatAreNotSaved {
    for (NSDictionary *headers in @[@{@"Cache-Control": @"no-cache"}, @{@"Vary": @"*"}]) {
        HJTestServer *server = [self serverWithHeaders:headers];
        for (int i = 0; i < 2; i++) {
            HJCachedRequest *request = [self requestTo:server];
            [self load:request expectingValue:@"ok" cached:NO];
            XCTAssertEqual(request.saves, 0);
        }
    }
    HJTestServer *redirecting = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        if (![request.path isEqualToString:@"/cached"]) return [HJTestServerResponse JSON:@{@"value": @"ok"}];
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{@"Location": @"/other"};
        return response;
    }];
    for (int i = 0; i < 2; i++) [self load:[self requestTo:redirecting] expectingValue:@"ok" cached:NO];
}

/// All accounts of an app can send the same token. Before: the second one got the answer of the first
- (void)testSharedAuthorizationIsNotAnAccount {
    for (NSDictionary *extra in @[@{}, @{@"Vary": @"Cookie"}]) {
        HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
            HJTestServerResponse *response = [HJTestServerResponse JSON:@{@"value": request.headers[@"cookie"] ?: @"none"}];
            NSMutableDictionary *headers = [extra mutableCopy];
            headers[@"Content-Type"] = @"application/json";
            response.headers = headers;
            return response;
        }];
        NSHTTPCookieStorage *cookies = NSHTTPCookieStorage.sharedHTTPCookieStorage;
        for (NSNumber *hasAccount in @[@NO, @YES]) {
            for (NSString *user in @[@"a", @"b", @"a"]) {
                [cookies setCookie:[NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"uid", NSHTTPCookieValue: user,
                                                                        NSHTTPCookieDomain: @"127.0.0.1", NSHTTPCookiePath: @"/"}]];
                HJCachedRequest *request = [self requestTo:server];
                request.headers = @{@"Authorization": @"Bearer app"};
                if (hasAccount.boolValue) request.sensitiveData = user;
                BOOL isKnown = hasAccount.boolValue && server.requests.count == 5 && !extra[@"Vary"];
                [self load:request expectingValue:[@"uid=" stringByAppendingString:user] cached:isKnown];
            }
        }
        XCTAssertEqual(server.requests.count, extra[@"Vary"] ? 6 : 5);
        for (NSHTTPCookie *each in [cookies cookiesForURL:[NSURL URLWithString:server.baseUrl]]) [cookies deleteCookie:each];
    }
}

- (void)testVaryHeaderAddedAfterCachingAnAbsentField {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *incoming) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{@"value": incoming.headers[@"x-language"] ?: @"default"}];
        response.headers = @{@"Vary": @"Accept, X-Language", @"Content-Type": @"application/json"};
        return response;
    }];
    HJCachedRequest *first = [self requestTo:server];
    first.ignoredHeader = @"x-language";
    [self load:first expectingValue:@"default" cached:NO];
    [self load:[self requestTo:server] expectingValue:@"default" cached:YES];
    HJCachedRequest *reader = [self requestTo:server];
    reader.ignoredHeader = @"x-language";
    for (NSString *language in @[@"", @"fr"]) {
        reader.headers = @{@"X-Language": language};
        XCTAssertEqual([self errorCodeLoading:reader], HJRequestCacheErrorInvalidCacheData);
    }
    [self load:reader expectingValue:@"fr" cached:NO];
    XCTAssertEqual(server.requests.count, 2);
    [server stop];
}

- (void)testVaryNamesAHeaderThatIsLeftOut {
    HJTestServer *server = [self serverWithHeaders:@{@"Vary": @"Accept-Encoding, X-Language"}];
    for (int i = 0; i < 4; i++) {
        HJCachedRequest *request = [self requestTo:server];
        request.headers = @{@"X-Language": @"en"};
        if (i < 2) request.ignoredHeader = @"x-language";
        [self load:request expectingValue:@"ok" cached:i == 3];
    }
}

/// Before: what was in the cache was always a success
- (void)testValidatorsCheckTheCache {
    __block NSString *value = @"old";
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{@"value": value}];
    }];
    [self load:[self requestTo:server] expectingValue:@"old" cached:NO];

    HJCachedRequest *accepting = [self requestTo:server];
    accepting.format = @{@"value": NSString.class};
    [self load:accepting expectingValue:@"old" cached:YES];
    XCTAssertEqual(accepting.validations, 1);
    XCTAssertTrue(accepting.hasValidatedCache);

    // Another content comes from the server, and replaces the one in the cache
    value = @"new";
    HJCachedRequest *rejecting = [self requestTo:server];
    rejecting.rejectedValue = @"old";
    [self load:rejecting expectingValue:@"new" cached:NO];
    XCTAssertEqual(rejecting.validations, 2);
    [self load:[self requestTo:server] expectingValue:@"new" cached:YES];
    XCTAssertEqual(server.requests.count, 2);

    // The server sends the same again: a failure, once, with the answer of the server
    HJCachedRequest *failing = [self requestTo:server];
    failing.format = @{@"value": NSNumber.class};
    XCTestExpectation *done = [self expectationWithDescription:@"failure, once"];
    [failing startWithCompletionBlockWithSuccess:^(HJCoreRequest *request) {
        XCTFail(@"success");
    } failure:^(HJCachedRequest *request) {
        XCTAssertEqual(request.error.code, HJRequestValidationErrorInvalidJSONFormat);
        XCTAssertFalse(request.isDataFromCache);
        XCTAssertEqual(request.responseStatusCode, 200);
        [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:10];
    XCTAssertEqual(server.requests.count, 3);
}

- (void)testValidatorsCheckTheCacheThatIsLoadedManually {
    HJCachedRequest *saving = [self request];
    [saving saveResponseDataToCacheFile:HJJSON(@"{\"value\":\"ok\"}")];
    HJCachedRequest *accepting = [self request];
    XCTAssertTrue([accepting loadCacheWithError:nil]);
    XCTAssertEqualObjects(accepting.responseJSONObject[@"value"], @"ok");

    HJCachedRequest *rejecting = [self request];
    rejecting.rejectedValue = @"ok";
    NSError *error = nil;
    XCTAssertFalse([rejecting loadCacheWithError:&error]);
    XCTAssertEqualObjects(error.domain, HJRequestCacheErrorDomain);
    XCTAssertEqual(error.code, HJRequestCacheErrorInvalidCacheData);
    XCTAssertEqual([error.userInfo[NSUnderlyingErrorKey] code], 5);
    XCTAssertNil(rejecting.responseJSONObject);
    XCTAssertNil(rejecting.responseData);
    XCTAssertFalse(rejecting.isDataFromCache);
}

/// Started again while the validators look at the cache of the first run
- (void)testStartedAgainDuringTheValidation {
    HJTestServer *server = [self serverWithHeaders:nil];
    [self load:[self requestTo:server] expectingValue:@"ok" cached:NO];
    HJCachedRequest *request = [self requestTo:server];
    request.format = @{@"value": NSString.class};
    for (int i = 0; i < 50; i++) {
        [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *finished) {} failure:^(HJCoreRequest *failed) {}];
        (void)request.responseJSONObject;
    }
    [self load:request expectingValue:@"ok" cached:YES];
}

static BOOL HJWait(dispatch_semaphore_t semaphore) {
    return dispatch_semaphore_wait(semaphore, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) == 0;
}

/// Answers with the user it was asked by
- (HJTestServer *)userServer {
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse JSON:@{@"value": request.headers[@"x-user"]}];
    }];
}

- (void)setUser:(NSString *)user ofRequest:(HJCachedRequest *)request {
    request.sensitiveData = user;
    request.headers = @{@"X-User": user};
    request.ignoredHeader = @"x-user";
}

- (void)testOlderResponseCannotOverwriteOrInvalidateNewerCache {
    // Pause the first response inside the save hook, or before the decision to invalidate.
    for (int mode = 0; mode < 3; mode++) {
        BOOL invalidateFirst = mode == 1, invalidateSecond = mode == 2;
        __block atomic_int count = 0;
        HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *incoming) {
            BOOL first = atomic_fetch_add(&count, 1) == 0;
            HJTestServerResponse *response = [HJTestServerResponse JSON:@{@"value": first ? @"old" : @"new"}];
            if (first ? invalidateFirst : invalidateSecond) {
                response.headers = @{@"Content-Type": @"application/json", @"Cache-Control": @"no-cache"};
            }
            return response;
        }];
        HJOverlappingRequest *request = [HJOverlappingRequest new];
        request.base = server.baseUrl;
        request.cacheTime = 60;
        XCTestExpectation *paused = [self expectationWithDescription:@"old response paused"];
        XCTestExpectation *resume = [[XCTestExpectation alloc] initWithDescription:@"new response committed"];
        XCTestExpectation *finished = [self expectationWithDescription:@"old response processed"];
        dispatch_block_t pause = ^{
            [paused fulfill];
            XCTAssertEqual([XCTWaiter waitForExpectations:@[resume] timeout:10], XCTWaiterResultCompleted);
        };
        if (invalidateFirst) {
            __weak HJOverlappingRequest *weakRequest = request;
            request.onValidation = ^{
                if ([weakRequest.responseJSONObject[@"value"] isEqual:@"old"]) pause();
            };
        } else {
            request.onSave = ^(NSData *data) {
                if ([[NSJSONSerialization JSONObjectWithData:data options:0 error:nil][@"value"] isEqual:@"old"]) pause();
            };
        }
        request.afterWrite = ^(NSString *value) {
            if ([value isEqual:@"old"]) [finished fulfill];
        };
        [request start];
        [self waitForExpectations:@[paused] timeout:10];
        // Cover both restarting an instance and sharing the key between instances.
        [self load:mode == 0 ? request : [self requestTo:server] expectingValue:@"new" cached:NO];
        [resume fulfill];
        [self waitForExpectations:@[finished] timeout:10];
        [self load:[self requestTo:server] expectingValue:@"new" cached:!invalidateSecond];
        [server stop];
    }
}

/// Before: the main thread waited for the storage, which waited for the main thread
- (void)testStorageCanWaitForTheMainThreadWhileItSavesTheSameKey {
    HJTestServer *server = [self serverWithHeaders:@{}];
    HJObservedCache *storage = [HJObservedCache new];
    storage.items = [NSMutableDictionary dictionary];
    HJCachedRequest *manual = [self requestTo:server];
    manual.storage = storage;
    dispatch_semaphore_t writing = dispatch_semaphore_create(0), saving = dispatch_semaphore_create(0);
    NSMutableArray<NSString *> *written = [NSMutableArray array];
    __block BOOL mainAnswered = NO;
    __block atomic_int active = 0, overlaps = 0;
    storage.onWrite = ^(HJNetworkCacheItem *item) {
        if (atomic_fetch_add(&active, 1) > 0) atomic_fetch_add(&overlaps, 1);
        NSUInteger count = 0;
        @synchronized (written) {
            [written addObject:[NSJSONSerialization JSONObjectWithData:item.data options:0 error:nil][@"value"]];
            count = written.count;
        }
        if (count == 1) {
            dispatch_semaphore_signal(writing);
            dispatch_semaphore_wait(saving, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
            dispatch_semaphore_t answered = dispatch_semaphore_create(0);
            dispatch_async(dispatch_get_main_queue(), ^{ dispatch_semaphore_signal(answered); });
            mainAnswered = dispatch_semaphore_wait(answered, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) == 0;
        }
        atomic_fetch_sub(&active, 1);
    };
    XCTestExpectation *finished = [self expectationWithDescription:@"both are written"];
    finished.expectedFulfillmentCount = 2;
    storage.afterWrite = ^{ [finished fulfill]; };
    HJCachedRequest *request = [self requestTo:server];
    request.storage = storage;
    [request startWithCompletionBlockWithSuccess:nil failure:nil];
    XCTAssertEqual(dispatch_semaphore_wait(writing, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)), 0);
    dispatch_semaphore_signal(saving);
    [manual saveResponseDataToCacheFile:HJJSON(@"{\"value\":\"skipped\"}")];
    [manual saveResponseDataToCacheFile:HJJSON(@"{\"value\":\"manual\"}")];
    // Replaced before the writer got to it: "skipped" is never written
    [self waitForExpectations:@[finished] timeout:10];
    XCTAssertTrue(mainAnswered);
    XCTAssertEqual(atomic_load(&overlaps), 0, @"one write at a time");
    XCTAssertEqualObjects(written, (@[@"ok", @"manual"]));
    HJCachedRequest *reader = [self requestTo:server];
    reader.storage = storage;
    XCTAssertEqual([self errorCodeLoading:reader], 0);
    XCTAssertEqualObjects(reader.responseJSONObject[@"value"], @"manual");
    [server stop];
}

/// Before: each answer that can't be cached left an empty item in a storage with the original two methods
- (void)testNothingToInvalidateLeavesNoPlaceholder {
    HJTestServer *server = [self serverWithHeaders:@{@"Cache-Control": @"no-store"}];
    HJObservedCache *storage = [HJObservedCache new];
    storage.items = [NSMutableDictionary dictionary];
    __block atomic_int writes = 0;
    storage.onWrite = ^(HJNetworkCacheItem *item) { atomic_fetch_add(&writes, 1); };
    HJCachedRequest *request = [self requestTo:server];
    request.storage = storage;
    [self load:request expectingValue:@"ok" cached:NO];
    XCTAssertEqual(atomic_load(&writes), 0);

    [request saveResponseDataToCacheFile:HJJSON(@"{}")];
    XCTAssertEqual(atomic_load(&writes), 0, @"the response says no-store");
    [[self requestTo:server storage:storage] saveResponseDataToCacheFile:HJJSON(@"{\"value\":\"old\"}")];
    XCTAssertEqual(atomic_load(&writes), 1);
    for (int i = 0; i < 2; i++) {
        request.ignoreCache = YES;
        [self load:request expectingValue:@"ok" cached:NO];
        XCTAssertEqual(atomic_load(&writes), 2, @"one placeholder is enough");
    }
    XCTAssertEqual([self errorCodeLoading:[self requestTo:server storage:storage]], HJRequestCacheErrorInvalidMetadata);
    [server stop];
}

- (HJCachedRequest *)requestTo:(HJTestServer *)server storage:(id<HJNetworkCacheStorage>)storage {
    HJCachedRequest *request = [self requestTo:server];
    request.storage = storage;
    return request;
}

- (void)testInvalidationAfterTheWriterContextWasReleased {
    HJTestServer *server = [self serverWithHeaders:@{@"Cache-Control": @"no-cache"}];
    HJDeferredCache *storage = [HJDeferredCache new];
    storage.items = [NSMutableDictionary dictionary];
    @autoreleasepool {
        [[self requestTo:server storage:storage] saveResponseDataToCacheFile:HJJSON(@"{\"value\":\"old\"}")];
    }
    XCTAssertGreaterThan(storage.queued.data.length, 0);
    HJCachedRequest *refresh = [self requestTo:server storage:storage];
    refresh.ignoreCache = YES;
    [self load:refresh expectingValue:@"ok" cached:NO];
    [storage flush];
    XCTAssertEqual(storage.queued.metadata.length, 0);
    [self load:[self requestTo:server storage:storage] expectingValue:@"ok" cached:NO];
    [server stop];
}

- (void)testVaryCacheControlIsNotReusable {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *incoming) {
        NSString *value = incoming.headers[@"cache-control"] ?: @"absent";
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{@"value": value}];
        response.headers = @{@"Content-Type": @"application/json", @"Vary": @"Accept, CaChe-CoNtRoL"};
        return response;
    }];
    for (NSString *value in @[@"absent", @"max-age=60", @"max-age=120"]) {
        HJCachedRequest *request = [self requestTo:server];
        if (![value isEqual:@"absent"]) request.headers = @{@"Cache-Control": value};
        [self load:request expectingValue:value cached:NO];
        XCTAssertEqual(request.saves, 0);
    }
    XCTAssertEqual(server.requests.count, 3);
    [server stop];
}

/// A storage can write in the background: an item that can't be read yet can still be on its way
- (void)testInvalidationReplacesAnItemThatIsStillBeingWritten {
    __block atomic_int count = 0;
    XCTestExpectation *arrived = [self expectationWithDescription:@"the first one is sent"];
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *incoming) {
        int index = atomic_fetch_add(&count, 1);
        if (index == 0) [arrived fulfill];
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{@"value": @(index).stringValue}];
        if (index == 0) response.delay = 0.5;
        if (index == 2) response.headers = @{@"Content-Type": @"application/json", @"Cache-Control": @"no-cache"};
        return response;
    }];
    HJObservedCache *storage = [HJObservedCache new]; // without `items`, so nothing can be read
    NSMutableArray<NSNumber *> *isPlaceholder = [NSMutableArray array];
    storage.onWrite = ^(HJNetworkCacheItem *item) {
        @synchronized (isPlaceholder) { [isPlaceholder addObject:@(item.metadata.length == 0)]; }
    };
    // Runs during the other two
    XCTestExpectation *done = [self expectationWithDescription:@"the first one"];
    [[self requestTo:server storage:storage] startWithCompletionBlockWithSuccess:^(HJCoreRequest *request) { [done fulfill]; } failure:nil];
    [self waitForExpectations:@[arrived] timeout:10];
    [self load:[self requestTo:server storage:storage] expectingValue:@"1" cached:NO];
    [self load:[self requestTo:server storage:storage] expectingValue:@"2" cached:NO];
    [self waitForExpectations:@[done] timeout:10];
    XCTAssertEqualObjects(isPlaceholder, (@[@NO, @YES]));
    [server stop];
}

- (void)testRefreshInvalidatesPreviouslyCacheableResponse {
    for (NSDictionary *policy in @[@{@"Cache-Control": @"no-cache"}, @{@"Cache-Control": @"no-store"}, @{@"Vary": @"*"}]) {
        HJTestServer *server = [self serverWithHeaders:policy];
        HJDictionaryCache *legacy = [HJDictionaryCache new];
        legacy.items = [NSMutableDictionary dictionary];
        for (id<HJNetworkCacheStorage> storage in @[HJTestCache, legacy]) {
            HJCachedRequest *request = [self requestTo:server];
            request.storage = storage;
            [request saveResponseDataToCacheFile:HJJSON(@"{\"value\":\"old\"}")];
            [self load:request expectingValue:@"old" cached:YES];
            request.ignoreCache = YES;
            [self load:request expectingValue:@"ok" cached:NO];
            HJCachedRequest *reader = [self requestTo:server];
            reader.storage = storage;
            XCTAssertEqual([self errorCodeLoading:reader], HJRequestCacheErrorInvalidMetadata);
            [self load:reader expectingValue:@"ok" cached:NO];
        }
        [server stop];
    }
}

/// The answer of the first run is saved after the request was started for another account.
/// Before: it was saved for that account
- (void)testAnswerOfAnOldRunIsNotSavedForTheNewOne {
    HJTestServer *server = [self userServer];
    HJOverlappingRequest *request = [HJOverlappingRequest new];
    request.cacheTime = 60;
    request.base = server.baseUrl;
    dispatch_semaphore_t isSaving = dispatch_semaphore_create(0), goOn = dispatch_semaphore_create(0);
    NSData *first = HJJSON(@"{\"value\":\"a\"}");
    request.onSave = ^(NSData *data) {
        if (![[NSJSONSerialization JSONObjectWithData:data options:0 error:nil] isEqual:[NSJSONSerialization JSONObjectWithData:first options:0 error:nil]]) return;
        dispatch_semaphore_signal(isSaving);
        XCTAssertTrue(HJWait(goOn));
    };
    [self setUser:@"a" ofRequest:request];
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *finished) { XCTFail(@"an old run"); }
                                         failure:^(HJCoreRequest *failed) { XCTFail(@"an old run"); }];
    XCTAssertTrue(HJWait(isSaving));
    [self setUser:@"b" ofRequest:request];
    [self load:request expectingValue:@"b" cached:NO];
    dispatch_semaphore_signal(goOn);

    // Each has its own answer
    HJCachedRequest *a = [self requestTo:server];
    [self setUser:@"a" ofRequest:a];
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10];
    while (![a loadCacheWithError:nil] && limit.timeIntervalSinceNow > 0) usleep(10000);
    XCTAssertEqualObjects(a.responseJSONObject[@"value"], @"a");
    HJCachedRequest *b = [self requestTo:server];
    [self setUser:@"b" ofRequest:b];
    [self load:b expectingValue:@"b" cached:YES];
}

/// The answer of the first run is processed when the second one has already got its own.
/// Before: the callback of the second run had the answer of the first
- (void)testAnswerOfAnOldRunDoesNotReplaceTheNewOne {
    HJTestServer *server = [self userServer];
    HJOverlappingRequest *request = [HJOverlappingRequest new];
    request.cacheTime = -1;
    request.base = server.baseUrl;
    dispatch_semaphore_t hasAnswer = dispatch_semaphore_create(0), goOn = dispatch_semaphore_create(0);
    dispatch_semaphore_t firstValidated = dispatch_semaphore_create(0);
    __block atomic_int answers = 0;
    request.onLog = ^{
        if (NSThread.isMainThread || atomic_fetch_add(&answers, 1) > 0) return;
        dispatch_semaphore_signal(hasAnswer);
        XCTAssertTrue(HJWait(goOn));
    };
    __weak HJOverlappingRequest *weakRequest = request;
    request.onValidation = ^{
        // Each validation gets the answer of its own run
        NSString *value = weakRequest.responseJSONObject[@"value"];
        XCTAssertEqualObjects(value, [weakRequest.currentRequest valueForHTTPHeaderField:@"X-User"]);
        XCTAssertEqual(weakRequest.responseStatusCode, 200);
        if ([value isEqual:@"b"]) {
            dispatch_semaphore_signal(goOn);
            XCTAssertTrue(HJWait(firstValidated));
        } else {
            dispatch_semaphore_signal(firstValidated);
        }
    };
    [self setUser:@"a" ofRequest:request];
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *finished) { XCTFail(@"an old run"); }
                                         failure:^(HJCoreRequest *failed) { XCTFail(@"an old run"); }];
    XCTAssertTrue(HJWait(hasAnswer));
    [self setUser:@"b" ofRequest:request];
    [self load:request expectingValue:@"b" cached:NO];
    XCTAssertEqualObjects(request.responseString, @"{\"value\":\"b\"}");
    XCTAssertEqualObjects(request.responseObject, @{@"value": @"b"});
}

/// Before: the organisation in the cookie could change, and the answer stayed
- (void)testVaryCookieWithAnAccount {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse JSON:@{@"value": request.headers[@"cookie"] ?: @"none"}];
        response.headers = @{@"Content-Type": @"application/json", @"Vary": @"Accept, Cookie"};
        return response;
    }];
    NSHTTPCookieStorage *cookies = NSHTTPCookieStorage.sharedHTTPCookieStorage;
    for (NSString *organisation in @[@"", @"1", @"2"]) {
        if (organisation.length > 0) {
            [cookies setCookie:[NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName: @"org", NSHTTPCookieValue: organisation,
                                                                    NSHTTPCookieDomain: @"127.0.0.1", NSHTTPCookiePath: @"/"}]];
        }
        HJCachedRequest *request = [self requestTo:server];
        request.sensitiveData = @"me";
        [self load:request expectingValue:organisation.length > 0 ? [@"org=" stringByAppendingString:organisation] : @"none" cached:NO];
    }
    for (NSHTTPCookie *each in [cookies cookiesForURL:[NSURL URLWithString:server.baseUrl]]) [cookies deleteCookie:each];
    // Nobody is signed in: the same for all
    for (int i = 0; i < 2; i++) [self load:[self requestTo:server] expectingValue:@"none" cached:i == 1];
}

#pragma mark - Another session

/// Before: the answer for tenant b was saved as that of tenant a
- (void)testSessionReplacedWhileTheCacheIsRead {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *received) {
        return [HJTestServerResponse JSON:@{ @"value": received.headers[@"x-tenant"] ?: @"none" }];
    }];
    NSURLSessionConfiguration *a = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    a.HTTPAdditionalHeaders = @{ @"X-Tenant": @"a" };
    NSURLSessionConfiguration *b = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    b.HTTPAdditionalHeaders = @{ @"X-Tenant": @"b" };
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.baseUrl = server.baseUrl;
    config.sessionConfiguration = a;
    HJNetworkAgent *agent = [HJNetworkAgent agentWithConfig:config];
    HJSlowReadingCache *storage = [HJSlowReadingCache new];
    storage.items = [NSMutableDictionary dictionary];
    HJCachedRequest *(^request)(void) = ^{
        HJCachedRequest *request = [self request];
        request.networkAgent = agent;
        request.storage = storage;
        return request;
    };

    storage.onRead = ^{ [agent resetURLSessionManagerWithConfiguration:b]; };
    [self load:request() expectingValue:@"b" cached:NO];
    storage.onRead = nil;
    XCTAssertEqual(storage.items.count, 0);
    [self load:request() expectingValue:@"b" cached:NO];
    [self load:request() expectingValue:@"b" cached:YES];
    [agent resetURLSessionManagerWithConfiguration:a];
    [self load:request() expectingValue:@"a" cached:NO];
    [self load:request() expectingValue:@"a" cached:YES];
}

#pragma mark - After a failure

/// Before: the error was lost, and the content was not there yet in requestFailedPreprocessor
- (void)testLoadingTheCacheAfterAFailureKeepsTheError {
    for (int i = 0; i < 2; i++) {
        HJFallbackRequest *request = [HJFallbackRequest new];
        request.cacheTime = 60;
        request.ignoreCache = YES;
        request.base = @"http://127.0.0.1:1";
        request.storage = [HJSlowReadingCache new];
        ((HJSlowReadingCache *)request.storage).items = [NSMutableDictionary dictionary];
        [request saveResponseDataToCacheFile:HJJSON(@"{\"value\":\"ok\"}")];
        __weak HJFallbackRequest *weakRequest = request;
        if (i == 0) request.onFailure = ^{
            XCTAssertTrue([weakRequest loadCacheWithError:nil]);
            XCTAssertEqualObjects(weakRequest.responseJSONObject[@"value"], @"ok");
            XCTAssertNotNil(weakRequest.error);
        };
        XCTestExpectation *done = [self expectationWithDescription:@"failed"];
        [request startWithCompletionBlockWithSuccess:nil failure:^(HJCachedRequest *failed) {
            if (i == 1) XCTAssertTrue([failed loadCacheWithError:nil]);
            XCTAssertEqualObjects(failed.responseJSONObject[@"value"], @"ok");
            XCTAssertEqual(failed.error.code, NSURLErrorCannotConnectToHost);
            XCTAssertFalse(failed.isDataFromCache);
            [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:10];

        // The next one does not show it any more
        request.onFailure = nil;
        done = [self expectationWithDescription:@"failed again"];
        [request startWithCompletionBlockWithSuccess:nil failure:^(HJCachedRequest *failed) {
            XCTAssertNil(failed.responseJSONObject);
            XCTAssertNotNil(failed.error);
            [done fulfill];
        }];
        [self waitForExpectations:@[done] timeout:10];
    }
}

/// [N-L14] Metadata missing creationDate must return HJRequestCacheErrorInvalidMetadata, and 64-bit version / unsigned stringEncoding must round-trip.
- (void)testCacheMetadataMissingCreationDateAndCodingTypes {
    Class metaClass = NSClassFromString(@"HJCacheMetadata");
    XCTAssertNotNil(metaClass);

    // 1. Missing creationDate must be treated as invalid metadata (not age == 0 valid cache)
    id missingDateMeta = [metaClass new];
    [missingDateMeta setValue:@(0LL) forKey:@"version"];
    [missingDateMeta setValue:[NSBundle.mainBundle.infoDictionary objectForKey:@"CFBundleShortVersionString"] forKey:@"appVersionString"];
    [missingDateMeta setValue:@(NSUTF8StringEncoding) forKey:@"stringEncoding"];
    NSData *encodedMissing = [NSKeyedArchiver archivedDataWithRootObject:missingDateMeta requiringSecureCoding:YES error:nil];
    XCTAssertNotNil(encodedMissing);

    HJSlowReadingCache *storage = [HJSlowReadingCache new];
    storage.items = [NSMutableDictionary dictionary];
    HJCachedRequest *request = [self request];
    request.cacheTime = 60;
    request.storage = storage;
    [request saveResponseDataToCacheFile:HJJSON(@"{\"value\":\"ok\"}")];
    NSString *key = storage.items.allKeys.firstObject;
    XCTAssertNotNil(key);
    storage.items[key] = [[HJNetworkCacheItem alloc] initWithData:HJJSON(@"{\"value\":\"ok\"}") metadata:encodedMissing];

    NSError *error = nil;
    XCTAssertFalse([request loadCacheWithError:&error]);
    XCTAssertEqualObjects(error.domain, HJRequestCacheErrorDomain);
    XCTAssertEqual(error.code, HJRequestCacheErrorInvalidMetadata);

    // 2. 64-bit version and unsigned NSStringEncoding round-trip
    id typedMeta = [metaClass new];
    long long bigVersion = (1LL << 40) + 7;
    NSStringEncoding gbEncoding = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000);
    [typedMeta setValue:@(bigVersion) forKey:@"version"];
    [typedMeta setValue:[NSDate date] forKey:@"creationDate"];
    [typedMeta setValue:@(gbEncoding) forKey:@"stringEncoding"];
    NSData *encodedTyped = [NSKeyedArchiver archivedDataWithRootObject:typedMeta requiringSecureCoding:YES error:nil];
    id decodedTyped = [NSKeyedUnarchiver unarchivedObjectOfClass:metaClass fromData:encodedTyped error:nil];
    XCTAssertEqual([[decodedTyped valueForKey:@"version"] longLongValue], bigVersion);
    XCTAssertEqual([[decodedTyped valueForKey:@"stringEncoding"] unsignedIntegerValue], gbEncoding);
}

@end
