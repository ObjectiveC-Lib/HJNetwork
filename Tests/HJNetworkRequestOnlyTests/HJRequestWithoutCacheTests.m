//
//  HJRequestWithoutCacheTests.m
//  HJNetwork
//
//  This target does not contain the module Cache
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJRequest.h>
#import <HJNetwork/HJNetworkCacheStorage.h>
#import <HJNetwork/HJNetworkLog.h>
#import "HJTestServer.h"

@interface HJMemoryStorage : NSObject <HJNetworkCacheStorage>
@property (nonatomic, strong, readonly) NSCache<NSString *, HJNetworkCacheItem *> *items;
@end
@implementation HJMemoryStorage
- (instancetype)init {
    self = [super init];
    if (self) _items = [NSCache new];
    return self;
}
- (HJNetworkCacheItem *)itemForKey:(NSString *)key { return [self.items objectForKey:key]; }
- (void)setItem:(HJNetworkCacheItem *)item forKey:(NSString *)key { [self.items setObject:item forKey:key]; }
@end

@interface HJPlainRequest : HJBaseRequest
@end
@implementation HJPlainRequest
- (NSString *)requestUrl { return @"/plain"; }
- (NSInteger)cacheTimeInSeconds { return 60; }
@end

@interface HJRequestWithoutCacheTests : XCTestCase
@end

@implementation HJRequestWithoutCacheTests {
    HJTestServer *_server;
    HJNetworkAgent *_agent;
}

- (void)setUp {
    _server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) { return [HJTestServerResponse JSON:@{ @"ok": @1 }]; }];
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.baseUrl = _server.baseUrl;
    _agent = [HJNetworkAgent agentWithConfig:config];
}

- (void)tearDown {
    [_server stop];
}

- (HJPlainRequest *)run {
    HJPlainRequest *request = [HJPlainRequest new];
    request.networkAgent = _agent;
    XCTestExpectation *done = [self expectationWithDescription:@"done"];
    [request startWithCompletionBlockWithSuccess:^(HJCoreRequest *r) { [done fulfill]; } failure:^(HJCoreRequest *r) {
        XCTFail(@"%@", r.error);
        [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:30];
    return request;
}

- (void)testWithoutAnyCache {
    XCTAssertNil(NSClassFromString(@"HJNetworkCache"), @"this target is meant to be without it");
    
    NSMutableArray *messages = [NSMutableArray array];
    BOOL enabled = HJNetworkLog.enabled;
    HJNetworkLog.enabled = YES;
    HJNetworkLog.handler = ^(NSString *message) { @synchronized (messages) { [messages addObject:message]; } };
    for (int round = 0; round < 2; round++) {
        XCTAssertFalse([self run].isDataFromCache);
    }
    HJNetworkLog.handler = nil;
    HJNetworkLog.enabled = enabled;
    
    XCTAssertEqual(_server.requests.count, 2);
    XCTAssertTrue([[messages componentsJoinedByString:@"\n"] containsString:@"HJNetwork/Cache"], @"says why nothing is cached");
    HJPlainRequest *request = [HJPlainRequest new];
    XCTAssertNil([request networkCache]);
    NSError *error = nil;
    XCTAssertFalse([request loadCacheWithError:&error]);
    XCTAssertEqual(error.code, HJRequestCacheErrorInvalidMetadata);
}

- (void)testStorageOfTheConfig {
    _agent.config.cacheStorage = [HJMemoryStorage new];
    XCTAssertFalse([self run].isDataFromCache);
    HJPlainRequest *second = [self run];
    XCTAssertTrue(second.isDataFromCache);
    XCTAssertEqualObjects(second.responseJSONObject, @{ @"ok": @1 });
    XCTAssertEqual(_server.requests.count, 1);
}

@end
