//
//  HJBaseRequestCacheTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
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
@end

@implementation HJCachedRequest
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
- (id<HJNetworkCacheStorage>)networkCache { return self.storage ?: HJTestCache ?: [super networkCache]; }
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
        request.headers = @{@"Authorization": @"Bearer user-2"};
        [self load:request expectingValue:@"ok" cached:i == 1];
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

@end
