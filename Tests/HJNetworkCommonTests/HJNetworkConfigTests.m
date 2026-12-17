//
//  HJNetworkConfigTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import <HJNetwork/HJNetworkCommon.h>
#import "HJTestServer.h"
#import "HJTestConcurrency.h"

@interface HJTestConfig : HJNetworkConfig
@end

@implementation HJTestConfig
@end

/// The system creates its metrics only for real requests, and the test server closes each connection
@interface HJTestTaskMetrics : NSObject
@property (nonatomic, copy) NSArray *transactionMetrics;
@end
@implementation HJTestTaskMetrics
@end

@interface HJTestTransaction : NSObject
- (instancetype)initWithValues:(NSDictionary *)values;
@end
@implementation HJTestTransaction {
    NSDictionary *_values;
}
- (instancetype)initWithValues:(NSDictionary *)values {
    self = [super init];
    if (self) _values = values;
    return self;
}
- (NSURLSessionTaskMetricsResourceFetchType)resourceFetchType { return NSURLSessionTaskMetricsResourceFetchTypeNetworkLoad; }
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [super methodSignatureForSelector:selector] ?: [NSURLSessionTaskTransactionMetrics instanceMethodSignatureForSelector:selector]
        ?: [NSMethodSignature signatureWithObjCTypes:"@@:"];
}
/// What is not in the values is nil or 0
- (void)forwardInvocation:(NSInvocation *)invocation {
    __unsafe_unretained id value = _values[NSStringFromSelector(invocation.selector)];
    int64_t zero = 0;
    if (value) [invocation setReturnValue:&value];
    else [invocation setReturnValue:&zero];
}
@end

@interface HJNetworkConfigTests : XCTestCase <NSURLSessionDataDelegate>
@end

@implementation HJNetworkConfigTests {
    HJNetworkMetrics *_metrics;
    XCTestExpectation *_collected;
}

#pragma mark - HJNetworkConfig

- (void)testDefaults {
    HJNetworkConfig *config = [HJNetworkConfig config];
    XCTAssertTrue([config isMemberOfClass:HJNetworkConfig.class]);
    XCTAssertTrue([[HJTestConfig config] isMemberOfClass:HJTestConfig.class]);
    XCTAssertNotEqual([HJNetworkConfig config], config);
    XCTAssertEqual(config.securityPolicy.SSLPinningMode, AFSSLPinningModeNone);
    XCTAssertNotNil(config.sessionConfiguration);
    XCTAssertNotNil(config.sessionAuthenticationChallengeHandler);
    XCTAssertNotNil(config.collectingMetricsBlock);
    XCTAssertFalse(config.useDNS);
    XCTAssertFalse(config.debugLogEnabled);
}

- (void)testDescription {
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.baseUrl = @"https://a.com";
    config.cdnUrl = @"https://cdn.com";
    XCTAssertTrue([config.description containsString:@"https://a.com"]);
    XCTAssertTrue([config.description containsString:@"https://cdn.com"]);
}

/// Before: collectingMetricsBlock retained the config
- (void)testConfigIsReleased {
    __weak HJNetworkConfig *weakConfig = nil;
    @autoreleasepool {
        HJNetworkConfig *config = [HJNetworkConfig config];
        weakConfig = config;
        XCTAssertNotNil(weakConfig);
    }
    XCTAssertNil(weakConfig);
}

/// The default handler keeps enforcing the policy when only the handler is left
- (void)testHandlerAppliesThePolicyAfterTheConfigIsGone {
    __weak HJNetworkConfig *weakConfig = nil;
    __weak AFSecurityPolicy *weakPolicy = nil;
    HJURLSessionTaskAuthenticationChallengeBlock handler = nil;
    @autoreleasepool {
        HJNetworkConfig *config = [HJNetworkConfig config];
        weakConfig = config;
        config.securityPolicy = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModeNone];
        weakPolicy = config.securityPolicy;
        handler = config.sessionAuthenticationChallengeHandler;
    }
    XCTAssertNil(weakConfig);
    XCTAssertNotNil(weakPolicy);
    handler = nil;
}

- (void)testDNSNode {
    HJDNSNode *node = [HJDNSNode new];
    XCTAssertNil(node.host);
    XCTAssertNil(node.url);
    node.url = @"https://1.2.3.4/a";
    node.host = @"a.com";
    XCTAssertEqualObjects(node.url, @"https://1.2.3.4/a");
    // kept as it was when it was set
    NSMutableString *url = [@"https://1.2.3.4" mutableCopy];
    node.url = url;
    [url appendString:@"/b"];
    XCTAssertEqualObjects(node.url, @"https://1.2.3.4");
    XCTAssertEqualObjects(node.host, @"a.com");
}

#pragma mark - HJNetworkMetrics

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)metrics {
    _metrics = [[HJNetworkMetrics alloc] initWithMetrics:metrics session:session task:task];
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.debugLogEnabled = YES;
    config.collectingMetricsBlock(session, task, metrics);
    [_collected fulfill];
}

- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    completionHandler(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust]);
}

- (HJNetworkMetrics *)metricsForRequest:(NSURLRequest *)request {
    _metrics = nil;
    _collected = [self expectationWithDescription:@"metrics"];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                          delegate:self delegateQueue:nil];
    [[session dataTaskWithRequest:request] resume];
    [self waitForExpectations:@[_collected] timeout:30];
    [session finishTasksAndInvalidate];
    return _metrics;
}

- (void)testMetrics {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:201 body:[@"hello" dataUsingEncoding:NSUTF8StringEncoding]];
        response.headers = @{ @"X-Test": @"yes" };
        response.delay = 0.1;
        return response;
    }];
    NSString *url = [server.baseUrl stringByAppendingString:@"/path?a=1&b=2"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [@"body" dataUsingEncoding:NSUTF8StringEncoding];
    
    HJNetworkMetrics *metrics = [self metricsForRequest:request];
    XCTAssertEqualObjects(metrics.http_method, @"POST");
    XCTAssertEqualObjects(metrics.protocol_name, @"http/1.1");
    XCTAssertEqual(metrics.status_code, 201);
    XCTAssertEqualObjects(metrics.req_url, url);
    // Before: always nil
    XCTAssertEqualObjects(metrics.req_params, @"a=1&b=2");
    XCTAssertEqual(metrics.req_body_byte, 4);
    XCTAssertGreaterThan(metrics.req_header_byte, 0);
    XCTAssertEqual(metrics.res_body_byte, 5);
    XCTAssertGreaterThan(metrics.res_header_byte, 0);
    XCTAssertEqualObjects(metrics.res_headers[@"X-Test"], @"yes");
    XCTAssertNotNil(metrics.req_headers);
    XCTAssertEqualObjects(metrics.remote_ip, @"127.0.0.1");
    XCTAssertEqual(metrics.remote_port, server.port);
    XCTAssertEqualObjects(metrics.local_ip, @"127.0.0.1");
    XCTAssertGreaterThan(metrics.local_port, 0);
    XCTAssertFalse(metrics.cellular);
    XCTAssertFalse(metrics.proxy_connection);
    XCTAssertGreaterThanOrEqual(metrics.req_total_time, 100);
    XCTAssertEqual(metrics.ssl_time, 0);
    XCTAssertTrue([metrics.description containsString:url]);
}

- (void)testMetricsWithoutAQuery {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse text:@"hello"];
    }];
    HJNetworkMetrics *metrics = [self metricsForRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]]];
    XCTAssertNil(metrics.req_params);
    XCTAssertEqual(metrics.status_code, 200);
}

- (void)testMetricsOfATLSConnection {
    HJTestServer *server = [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse text:@"hello"];
    }];
    HJNetworkMetrics *metrics = [self metricsForRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]]];
    XCTAssertEqual(metrics.status_code, 200);
    XCTAssertGreaterThan(metrics.ssl_time, 0);
}

/// Before: with a connection that was used before, these times were those of the request before the redirect
- (void)testMetricsOfAReusedConnection {
    NSDate *start = [NSDate dateWithTimeIntervalSince1970:1000];
    NSArray *steps = @[@"domainLookup", @"connect", @"secureConnection", @"request", @"response", @"fetch"];
    NSMutableDictionary *first = [NSMutableDictionary dictionary], *second = [NSMutableDictionary dictionary];
    for (NSString *step in steps) {
        first[[step stringByAppendingString:@"StartDate"]] = start;
        first[[step stringByAppendingString:@"EndDate"]] = [start dateByAddingTimeInterval:1];
    }
    first[@"request"] = [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/1"]];
    first[@"response"] = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"http://a.test/1"] statusCode:302 HTTPVersion:nil headerFields:@{ @"Location": @"/2" }];
    for (NSString *step in @[@"request", @"response", @"fetch"]) {
        second[[step stringByAppendingString:@"StartDate"]] = start;
        second[[step stringByAppendingString:@"EndDate"]] = [start dateByAddingTimeInterval:0.25];
    }
    second[@"request"] = [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/2"]];
    HJTestTaskMetrics *all = [HJTestTaskMetrics new];
    all.transactionMetrics = @[[[HJTestTransaction alloc] initWithValues:first], [[HJTestTransaction alloc] initWithValues:second]];
    HJNetworkMetrics *metrics = [[HJNetworkMetrics alloc] initWithMetrics:(id)all session:NSURLSession.sharedSession task:[NSURLSessionTask alloc]];
    XCTAssertEqualObjects(metrics.req_url, @"http://a.test/2");
    XCTAssertEqual(metrics.dns_time, 0);
    XCTAssertEqual(metrics.tcp_time, 0);
    XCTAssertEqual(metrics.ssl_time, 0);
    XCTAssertEqual(metrics.req_time, 250);
    XCTAssertEqual(metrics.res_time, 250);
    XCTAssertEqual(metrics.req_total_time, 250);
    // The second one failed without a response
    XCTAssertEqual(metrics.status_code, 0);
    XCTAssertNil(metrics.res_headers);
}

#pragma mark - Threads

/// Before: crashed, requests read the URLs while the app changed them
- (void)testChangesWhileRequestsReadTheConfig {
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJTestConcurrently(20000, ^(size_t i) {
        @autoreleasepool {
            if (i % 2) config.baseUrl = [NSString stringWithFormat:@"https://a%zu.example.com/", i];
            else (void)config.baseUrl.length;
        }
    });
}

/// Before: these were nonatomic, a session could be created with a setting that was just released
- (void)testSessionSettingsChangeWhileTheyAreRead {
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJTestConcurrently(4000, ^(size_t i) {
        @autoreleasepool {
            if (i % 2) {
                NSObject *captured = [NSObject new];
                config.sessionConfiguration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
                config.useDNS = i % 4 == 1;
                config.collectingMetricsBlock = ^(NSURLSession *session, NSURLSessionTask *task, NSURLSessionTaskMetrics *metrics) { (void)captured; };
                config.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge,
                                                                   void (^completionHandler)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) { return captured; };
            } else {
                (void)config.useDNS;
                XCTAssertNotNil([config.sessionConfiguration description]);
                XCTAssertNotNil([config.collectingMetricsBlock description]);
                XCTAssertNotNil([config.sessionAuthenticationChallengeHandler description]);
            }
        }
    });
}

@end
