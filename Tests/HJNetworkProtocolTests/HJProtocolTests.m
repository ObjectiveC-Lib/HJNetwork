//
//  HJProtocolTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <stdatomic.h>
#import <HJNetwork/HJProtocol.h>
#import "../../HJNetwork/Protocol/HJCustomScheme.h"  // internal
#import "../../HJNetwork/Protocol/HJCanonicalRequest.h"  // internal
#import "../../HJNetwork/Protocol/HJCacheStoragePolicy.h"  // internal
#import <HJNetwork/HJNetworkCommon.h>
#import "HJTestServer.h"
#import "HJTestConcurrency.h"

@interface HJTestProtocol : HJURLProtocol
@end

static atomic_int HJTestLiveProtocols;

@implementation HJTestProtocol
- (instancetype)initWithRequest:(NSURLRequest *)request cachedResponse:(NSCachedURLResponse *)cachedResponse client:(id<NSURLProtocolClient>)client {
    self = [super initWithRequest:request cachedResponse:cachedResponse client:client];
    if (self) atomic_fetch_add(&HJTestLiveProtocols, 1);
    return self;
}
- (void)dealloc {
    atomic_fetch_sub(&HJTestLiveProtocols, 1);
}
- (void)answerWithBody {
    NSURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:self.request.HTTPBody ?: [NSData data]];
    [self.client URLProtocolDidFinishLoading:self];
}
- (void)answerMyself {
    NSURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:[@"mine" dataUsingEncoding:NSUTF8StringEncoding]];
    [self.client URLProtocolDidFinishLoading:self];
}
@end

@interface HJTestProtocol2 : HJURLProtocol
@end
@implementation HJTestProtocol2
@end

@interface HJTestResult : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, strong) NSHTTPURLResponse *response;
@property (nonatomic, strong) NSError *error;
@end
@implementation HJTestResult
@end

@interface HJProtocolTests : XCTestCase
@end

@implementation HJProtocolTests {
    HJProtocolManager *_manager;
    NSURLSession *_session;
}

- (void)setUp {
    self.continueAfterFailure = NO;
    _manager = [HJProtocolManager sharedManager];
    [self resetManager];
    _session = [self sessionWithProtocol:HJTestProtocol.class];
}

- (void)tearDown {
    [_session invalidateAndCancel];
    [self resetManager];
}

- (void)resetManager {
    _manager.sessionAuthenticationChallengeHandler = nil;
    _manager.collectingMetricsBlock = nil;
    _manager.requestHeaderField = nil;
    _manager.dnsNodeBlock = nil;
    _manager.useDNS = NO;
    _manager.securityPolicy = nil;
    _manager.sessionConfiguration = nil;
    _manager.debugLogEnabled = NO;
}

- (NSURLSession *)sessionWithProtocol:(Class)protocol {
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.protocolClasses = @[protocol];
    config.timeoutIntervalForRequest = 8;
    return [NSURLSession sessionWithConfiguration:config];
}

- (HJTestResult *)load:(NSURLRequest *)request in:(NSURLSession *)session {
    HJTestResult *result = [HJTestResult new];
    XCTestExpectation *done = [self expectationWithDescription:request.URL.absoluteString];
    [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        result.text = [[NSString alloc] initWithData:data ?: [NSData data] encoding:NSUTF8StringEncoding];
        result.response = (NSHTTPURLResponse *)response;
        result.error = error;
        [done fulfill];
    }] resume];
    [self waitForExpectations:@[done] timeout:30];
    return result;
}

- (HJTestResult *)get:(NSString *)url {
    return [self load:[NSURLRequest requestWithURL:[NSURL URLWithString:url]] in:_session];
}

- (HJTestServer *)echoServer {
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse text:request.path];
    }];
}

/// Maps the host to the server, like an HTTPDNS answer
- (void)mapHost:(NSString *)host to:(HJTestServer *)server {
    NSString *domain = [NSString stringWithFormat:@"http://%@", host], *base = server.baseUrl;
    _manager.useDNS = YES;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url hasPrefix:domain] ? [url stringByReplacingOccurrencesOfString:domain withString:base] : url;
        node.host = [NSURL URLWithString:url].host;
        return node;
    };
}

#pragma mark - Custom schemes

- (void)testCustomSchemeCanBeUnregisteredTwice {
    XCTestExpectation *done = [self expectationWithDescription:@"no deadlock"];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [HJCustomScheme unregisterScheme:@"never"];
        [HJCustomScheme registerScheme:@"hjone" selector:@selector(answerMyself)];
        [HJCustomScheme unregisterScheme:@"hjone"];
        [HJCustomScheme unregisterScheme:@"hjone"];
        XCTAssertFalse([HJCustomScheme containsScheme:@"hjone"]);
        [done fulfill];
    });
    [self waitForExpectations:@[done] timeout:30];
}

- (void)testCustomSchemeNames {
    SEL selector = @selector(answerMyself);
    [HJCustomScheme registerScheme:@"HJTwo" selector:selector];
    XCTAssertTrue([HJCustomScheme containsScheme:@"hjtwo://x/y"]);
    XCTAssertTrue([HJCustomScheme containsScheme:@"HJTWO://x/y"]);
    XCTAssertEqual([HJCustomScheme objectSchemeForKey:@"hjtwo://x"].selector, selector);
    [HJCustomScheme unregisterScheme:@"hjtwo://other"];
    XCTAssertFalse([HJCustomScheme containsScheme:@"hjtwo"]);
    
    // http and https: one host
    [HJCustomScheme registerScheme:@"https://Only.test/a" selector:selector];
    XCTAssertTrue([HJCustomScheme containsScheme:@"http://only.test/b"]);
    XCTAssertTrue([HJCustomScheme containsScheme:@"HTTPS://only.test/b"]);
    XCTAssertFalse([HJCustomScheme containsScheme:@"https://other.test"]);
    [HJCustomScheme unregisterScheme:@"https://only.test"];
    
    // a scheme that only starts like http
    [HJCustomScheme registerScheme:@"httpx://" selector:selector];
    XCTAssertTrue([HJCustomScheme containsScheme:@"httpx://a/b"]);
    XCTAssertTrue([HJCustomScheme containsScheme:@"httpx://c"]);
    [HJCustomScheme unregisterScheme:@"httpx"];
    XCTAssertFalse([HJCustomScheme containsScheme:@"httpx://c"]);
    
    [HJCustomScheme registerScheme:@"" selector:selector];
    [HJCustomScheme registerScheme:(id)@5 selector:selector];
    [HJCustomScheme unregisterScheme:(id)NSNull.null];
    XCTAssertFalse([HJCustomScheme containsScheme:(id)@5]);
    XCTAssertFalse([HJCustomScheme containsScheme:(id _Nonnull)nil]);
    XCTAssertNil([HJCustomScheme objectSchemeForKey:@""]);
}

- (void)testCustomSchemeRequest {
    [HJProtocolManager registerCustomScheme:@"hjthree" selector:@selector(answerMyself)];
    XCTAssertEqualObjects([self get:@"hjthree://page/x"].text, @"mine");
    [HJProtocolManager unregisterCustomScheme:@"hjthree"];
    XCTAssertFalse([HJTestProtocol canInitWithRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"hjthree://page/x"]]]);
    XCTAssertNotNil([self get:@"hjthree://page/x"].error);
}

/// Between canInit and canonicalRequest another thread may unregister the scheme
- (void)testCanonicalRequestOfAnUnknownScheme {
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"hjgone://page/x"]];
    XCTAssertEqualObjects(HJCanonicalRequestForRequest(request).URL, request.URL);
}

#pragma mark - Requests

- (void)testGetAndErrors {
    HJTestServer *server = [self echoServer];
    HJTestResult *result = [self get:[server.baseUrl stringByAppendingString:@"/a?b=c"]];
    XCTAssertEqualObjects(result.text, @"/a");
    XCTAssertEqual(result.response.statusCode, 200);
    XCTAssertEqualObjects(server.requests[0].query, @"b=c");
    
    [server stop];
    NSString *closed = server.baseUrl;
    server = nil;
    XCTAssertEqual([self get:closed].error.code, NSURLErrorCannotConnectToHost);
}

- (void)testBodies {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:200 body:request.body];
        response.headers = @{ @"X-Method": request.method };
        return response;
    }];
    NSMutableData *big = [NSMutableData data];
    for (int i = 0; i < 20000; i++) [big appendData:[@"0123456789" dataUsingEncoding:NSUTF8StringEncoding]];
    NSString *text = [[NSString alloc] initWithData:big encoding:NSUTF8StringEncoding];
    
    for (NSString *method in @[@"POST", @"PUT", @"PATCH", @"DELETE"]) {
        for (NSNumber *stream in @[@NO, @YES]) {
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
            request.HTTPMethod = method;
            if (stream.boolValue) request.HTTPBodyStream = [NSInputStream inputStreamWithData:big];
            else request.HTTPBody = big;
            HJTestResult *result = [self load:request in:_session];
            XCTAssertTrue([result.text isEqualToString:text], @"%@ %@ %@", method, stream, result.error);
            XCTAssertEqualObjects([result.response valueForHTTPHeaderField:@"X-Method"], method);
        }
    }
    NSMutableURLRequest *empty = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
    empty.HTTPMethod = @"POST";
    XCTAssertEqualObjects([self load:empty in:_session].text, @"");
}

/// A part of the body must not be sent as if it was everything
- (void)testUnreadableBody {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test"]];
    request.HTTPMethod = @"POST";
    request.HTTPBodyStream = [NSInputStream inputStreamWithFileAtPath:@"/does/not/exist"];
    XCTAssertTrue(HJShouldReadBodyOfRequest(request));
    XCTAssertNil(HJReadBodyStream(request.HTTPBodyStream, ^{ return NO; }));
    // Stopped before the end
    NSMutableData *data = [NSMutableData dataWithLength:100000];
    __block int reads = 0;
    XCTAssertNil(HJReadBodyStream([NSInputStream inputStreamWithData:data], ^BOOL { return ++reads > 2; }));
    XCTAssertEqualObjects(HJReadBodyStream([NSInputStream inputStreamWithData:data], ^{ return NO; }), data);
    XCTAssertEqual([self load:request in:_session].response, nil);
}

- (void)testRequestHeaderField {
    HJTestServer *server = [self echoServer];
    _manager.requestHeaderField = @{ @"X-One": @"default", @"X-Two": @"default" };
    XCTAssertEqualObjects(_manager.requestHeaderField[@"X-One"], @"default");
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
    [request setValue:@"own" forHTTPHeaderField:@"X-Two"];
    [self load:request in:_session];
    XCTAssertEqualObjects(server.requests[0].headers[@"x-one"], @"default");
    XCTAssertEqualObjects(server.requests[0].headers[@"x-two"], @"own");
}

- (void)testCancel {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:@"late"];
        response.delay = 0.5;
        return response;
    }];
    XCTestExpectation *done = [self expectationWithDescription:@"cancelled"];
    NSURLSessionDataTask *task = [_session dataTaskWithURL:[NSURL URLWithString:server.baseUrl]
                                         completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        XCTAssertEqual(error.code, NSURLErrorCancelled);
        [done fulfill];
    }];
    [task resume];
    [NSThread sleepForTimeInterval:0.1];
    [task cancel];
    [self waitForExpectations:@[done] timeout:30];
    [NSThread sleepForTimeInterval:0.6];
}

- (void)testRegisteredProtocolAndMetrics {
    HJTestServer *server = [self echoServer];
    XCTestExpectation *metrics = [self expectationWithDescription:@"metrics"];
    _manager.collectingMetricsBlock = ^(NSURLSession *session, NSURLSessionTask *task, NSURLSessionTaskMetrics *value) {
        XCTAssertEqual(value.transactionMetrics.count, 1);
        [metrics fulfill];
    };
    [HJProtocolManager registerProtocol:HJTestProtocol.class];
    XCTAssertEqualObjects([self load:[NSURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:@"/s"]]]
                                  in:NSURLSession.sharedSession].text, @"/s");
    [self waitForExpectations:@[metrics] timeout:30];
    [HJProtocolManager unregisterProtocol:HJTestProtocol.class];
    _manager.collectingMetricsBlock = ^(NSURLSession *session, NSURLSessionTask *task, NSURLSessionTaskMetrics *value) {
        XCTFail(@"not registered any more");
    };
    XCTAssertEqualObjects([self load:[NSURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:@"/t"]]]
                                  in:NSURLSession.sharedSession].text, @"/t");
}

#pragma mark - DNS and redirects

- (void)testDNSKeepsTheHost {
    HJTestServer *server = [self echoServer];
    [self mapHost:@"a.test" to:server];
    XCTAssertEqualObjects([self get:@"http://a.test/x"].text, @"/x");
    XCTAssertEqualObjects(server.requests[0].headers[@"host"], @"a.test");
    
    // the system may ask more than once
    NSURLRequest *once = [HJTestProtocol canonicalRequestForRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/x"]]];
    NSURLRequest *twice = [HJTestProtocol canonicalRequestForRequest:once];
    XCTAssertEqualObjects(twice.URL, once.URL);
    XCTAssertEqualObjects([twice valueForHTTPHeaderField:@"host"], @"a.test");
    
    _manager.useDNS = NO;
    XCTAssertEqualObjects([HJTestProtocol canonicalRequestForRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/x"]]].URL.host, @"a.test");
}

- (void)testRedirects {
    HJTestServer *other = [self echoServer];
    NSString *absolute = [other.baseUrl stringByAppendingString:@"/other"];
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:request.path];
        if ([request.path isEqualToString:@"/relative"]) {
            response.statusCode = 302;
            response.headers = @{ @"Location": @"/next?q=1" };
        } else if ([request.path isEqualToString:@"/absolute"]) {
            response.statusCode = 302;
            response.headers = @{ @"Location": absolute };
        }
        return response;
    }];
    XCTAssertEqualObjects([self get:[server.baseUrl stringByAppendingString:@"/relative"]].text, @"/next");
    XCTAssertEqualObjects([self get:[server.baseUrl stringByAppendingString:@"/absolute"]].text, @"/other");
    
    // With DNS: the Host header belongs to the domain, not to the next one
    [self mapHost:@"a.test" to:server];
    HJTestResult *relative = [self get:@"http://a.test/relative"];
    XCTAssertEqualObjects(relative.text, @"/next", @"%@", relative.error);
    XCTAssertEqualObjects(server.requests.lastObject.path, @"/next");
    XCTAssertEqualObjects(server.requests.lastObject.query, @"q=1");
    XCTAssertEqualObjects(server.requests.lastObject.headers[@"host"], @"a.test");
    XCTAssertEqualObjects(relative.response.URL.path, @"/next");
    XCTAssertEqualObjects([self get:@"http://a.test/absolute"].text, @"/other");
    XCTAssertTrue([other.requests.lastObject.headers[@"host"] hasPrefix:@"127.0.0.1"], @"%@", other.requests.lastObject.headers[@"host"]);
}

/// The other way round: the first server is reached directly, the second one only with the DNS
- (void)testRedirectToAMappedHost {
    HJTestServer *target = [self echoServer];
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{ @"Location": @"http://b.test/end" };
        return response;
    }];
    [self mapHost:@"b.test" to:target];
    HJTestResult *result = [self get:server.baseUrl];
    XCTAssertEqualObjects(result.text, @"/end", @"%@", result.error);
    XCTAssertEqualObjects(target.requests[0].headers[@"host"], @"b.test");
}

#pragma mark - Certificates

- (HJTestServer *)TLSServer {
    return [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse text:@"safe"];
    }];
}

typedef void (^HJTestAnswer)(NSURLSessionAuthChallengeDisposition, NSURLCredential *);

- (void)testHandlerReturnsItsAnswer {
    HJTestServer *server = [self TLSServer];
    _manager.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, HJTestAnswer answer) {
        return [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust];
    };
    XCTAssertEqualObjects([self get:server.baseUrl].text, @"safe");
}

/// Refused connections have to fail at once, not after the timeout
- (void)testRefusedCertificateFailsAtOnce {
    HJTestServer *server = [self TLSServer];
    NSArray *answers = @[@(NSURLSessionAuthChallengeCancelAuthenticationChallenge),
                         [NSError errorWithDomain:@"test" code:1 userInfo:nil],
                         NSNull.null]; // nil, without calling the block
    for (id value in answers) {
        _manager.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, HJTestAnswer answer) {
            return value == NSNull.null ? nil : value;
        };
        NSDate *start = [NSDate date];
        HJTestResult *result = [self get:server.baseUrl];
        XCTAssertNotNil(result.error);
        XCTAssertLessThan(-start.timeIntervalSinceNow, 4, @"%@ %@", value, result.error);
        XCTAssertNotEqual(result.error.code, NSURLErrorTimedOut);
    }
    XCTAssertEqual(server.requests.count, 0);
}

/// nil: the handler calls the block itself, now or later, on any thread
- (void)testHandlerCallsTheBlock {
    HJTestServer *server = [self TLSServer];
    for (NSNumber *later in @[@NO, @YES]) {
        _manager.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, HJTestAnswer answer) {
            dispatch_block_t block = ^{
                answer(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust]);
                answer(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil); // only the first one counts
            };
            if (later.boolValue) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_global_queue(0, 0), block);
            else block();
            return nil;
        };
        HJTestResult *result = [self get:server.baseUrl];
        XCTAssertEqualObjects(result.text, @"safe", @"%@ %@", later, result.error);
    }
}

- (void)testCancelWhileTheHandlerThinks {
    HJTestServer *server = [self TLSServer];
    XCTestExpectation *asked = [self expectationWithDescription:@"asked"];
    XCTestExpectation *answered = [self expectationWithDescription:@"answered"];
    _manager.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, HJTestAnswer answer) {
        [asked fulfill];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_global_queue(0, 0), ^{
            answer(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust]);
            [answered fulfill];
        });
        return nil;
    };
    NSURLSessionDataTask *task = [_session dataTaskWithURL:[NSURL URLWithString:server.baseUrl]];
    [task resume];
    [self waitForExpectations:@[asked] timeout:30];
    [task cancel];
    [self waitForExpectations:@[answered] timeout:30];
    [NSThread sleepForTimeInterval:0.2];
    XCTAssertEqual(server.requests.count, 0);
}

/// Without a handler: the same rules as for all other requests of this library
- (void)testCertificateCheckWithoutHandler {
    static BOOL registered = NO; // can't be withdrawn
    HJTestServer *server = [self TLSServer];
    if (!registered) {
        NSDate *start = [NSDate date];
        XCTAssertNotNil([self get:server.baseUrl].error);
        XCTAssertLessThan(-start.timeIntervalSinceNow, 4);
        XCTAssertEqual(server.requests.count, 0);
    }
    registered = YES;
    [HJCredentialChallenge setCertificatePublicKeys:@[HJTestServer.certificateFingerprint]];
    XCTAssertEqualObjects([self get:server.baseUrl].text, @"safe");
    
    // the handler may leave the decision to the manager
    _manager.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, HJTestAnswer answer) {
        return @(NSURLSessionAuthChallengePerformDefaultHandling);
    };
    XCTAssertEqualObjects([self get:server.baseUrl].text, @"safe");
}

#pragma mark - Memory

/// After success, redirect, refusal and cancel nothing may keep the protocol instances
- (void)testInstancesAreReleased {
    HJTestServer *plain = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:[request.path isEqualToString:@"/r"] ? 302 : 200 body:nil];
        if (response.statusCode == 302) response.headers = @{ @"Location": @"/" };
        response.delay = [request.path isEqualToString:@"/slow"] ? 1 : 0;
        return response;
    }];
    HJTestServer *safe = [self TLSServer];
    _manager.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, HJTestAnswer answer) {
        return nil;
    };
    [self get:plain.baseUrl];
    [self get:[plain.baseUrl stringByAppendingString:@"/r"]];
    [self get:safe.baseUrl];
    NSURLSessionDataTask *slow = [_session dataTaskWithURL:[NSURL URLWithString:[plain.baseUrl stringByAppendingString:@"/slow"]]];
    [slow resume];
    [NSThread sleepForTimeInterval:0.1];
    XCTAssertGreaterThan(atomic_load(&HJTestLiveProtocols), 0);
    [slow cancel];
    
    for (int i = 0; i < 100 && atomic_load(&HJTestLiveProtocols) > 0; i++) [NSThread sleepForTimeInterval:0.05];
    XCTAssertEqual(atomic_load(&HJTestLiveProtocols), 0);
}

#pragma mark - Session configuration

- (void)testConfigurationWithProtocol {
    NSURLSessionConfiguration *one = [HJProtocolManager configurationWithProtocol:HJTestProtocol.class];
    NSURLSessionConfiguration *two = [HJProtocolManager configurationWithProtocol:HJTestProtocol2.class];
    XCTAssertEqual(one.protocolClasses[0], HJTestProtocol.class);
    XCTAssertEqual(two.protocolClasses[0], HJTestProtocol2.class);
    XCTAssertFalse([two.protocolClasses containsObject:HJTestProtocol.class]);
}

- (void)testSessionConfigurationCanBeReplaced {
    HJTestServer *server = [self echoServer];
    for (NSString *value in @[@"1", @"2"]) {
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.HTTPAdditionalHeaders = @{ @"X-Config": value };
        NSArray *classes = config.protocolClasses;
        _manager.sessionConfiguration = config;
        XCTAssertEqualObjects(_manager.sessionConfiguration.HTTPAdditionalHeaders, config.HTTPAdditionalHeaders);
        [self get:server.baseUrl];
        XCTAssertEqualObjects(server.requests.lastObject.headers[@"x-config"], value);
        XCTAssertEqualObjects(config.protocolClasses, classes, @"the configuration belongs to the app");
    }
    // a running request goes on in the old session
    XCTestExpectation *done = [self expectationWithDescription:@"running"];
    HJTestServer *slow = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:@"done"];
        response.delay = 0.4;
        return response;
    }];
    [[_session dataTaskWithURL:[NSURL URLWithString:slow.baseUrl] completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        XCTAssertEqual(data.length, 4, @"%@", error);
        [done fulfill];
    }] resume];
    [NSThread sleepForTimeInterval:0.15];
    _manager.sessionConfiguration = nil;
    [self waitForExpectations:@[done] timeout:30];
    [self get:server.baseUrl];
    XCTAssertNil(server.requests.lastObject.headers[@"x-config"]);
}

#pragma mark - Cache

- (void)testCacheStoragePolicy {
    NSMutableURLRequest *http = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test"]];
    NSMutableURLRequest *https = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://a.test"]];
    NSHTTPURLResponse *(^response)(NSInteger, NSString *) = ^(NSInteger status, NSString *control) {
        return [[NSHTTPURLResponse alloc] initWithURL:http.URL statusCode:status HTTPVersion:nil
                                         headerFields:control ? @{ @"Cache-Control": control } : nil];
    };
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(http, response(200, nil)), NSURLCacheStorageAllowed);
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(https, response(200, nil)), NSURLCacheStorageAllowedInMemoryOnly);
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(http, response(500, nil)), NSURLCacheStorageNotAllowed);
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(http, response(200, @"No-Store")), NSURLCacheStorageNotAllowed);
    [http setValue:@"no-cache" forHTTPHeaderField:@"Cache-Control"];
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(http, response(200, nil)), NSURLCacheStorageAllowed);
    [http setValue:@"no-store" forHTTPHeaderField:@"Cache-Control"];
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(http, response(200, nil)), NSURLCacheStorageNotAllowed);
}

#pragma mark - Concurrency

- (void)testConcurrentUse {
    HJTestServer *server = [self echoServer];
    _manager.debugLogEnabled = YES;
    [self mapHost:@"a.test" to:server];
    NSMutableArray *all = [NSMutableArray array];
    for (int i = 0; i < 40; i++) {
        NSString *path = [NSString stringWithFormat:@"/%d", i];
        NSString *url = [i % 2 ? @"http://a.test" : server.baseUrl stringByAppendingString:path];
        XCTestExpectation *done = [self expectationWithDescription:path];
        [all addObject:done];
        [[_session dataTaskWithURL:[NSURL URLWithString:url] completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            XCTAssertEqualObjects([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding], path, @"%@", error);
            [done fulfill];
        }] resume];
    }
    HJProtocolManager *manager = _manager;
    HJTestConcurrently(400, ^(size_t i) {
        NSString *scheme = [NSString stringWithFormat:@"hjc%zu", i % 4];
        if (i % 3 == 0) [HJCustomScheme registerScheme:scheme selector:@selector(answerMyself)];
        if (i % 3 == 1) [HJCustomScheme unregisterScheme:scheme];
        [HJCustomScheme objectSchemeForKey:scheme];
        manager.requestHeaderField = @{ @"X-Number": @(i).stringValue };
        manager.securityPolicy = i % 2 ? nil : [AFSecurityPolicy defaultPolicy];
        XCTAssertNotNil(manager.securityPolicy);
        if (i % 20 == 0) manager.sessionConfiguration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        manager.dnsNodeBlock = manager.dnsNodeBlock;
        (void)manager.sessionConfiguration;
        manager.collectingMetricsBlock = ^(NSURLSession *session, NSURLSessionTask *task, NSURLSessionTaskMetrics *metrics) {};
    });
    [self waitForExpectations:all timeout:30];
    for (int i = 0; i < 4; i++) [HJCustomScheme unregisterScheme:[NSString stringWithFormat:@"hjc%d", i]];
}

#pragma mark - Bodies and languages

/// Before: PUT and PATCH waited for the timeout, their body had been sent already
- (void)testRedirectSendsTheBodyAgain {
    HJTestServer *second = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse text:[NSString stringWithFormat:@"%@ %lu", request.method, (unsigned long)request.body.length]];
    }];
    HJTestServer *first = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:307 body:nil];
        response.headers = @{ @"Location": [second.baseUrl stringByAppendingString:@"/x"] };
        return response;
    }];
    for (NSString *method in @[@"POST", @"PUT", @"PATCH", @"DELETE"]) {
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:first.baseUrl]];
        request.HTTPMethod = method;
        request.HTTPBody = [NSMutableData dataWithLength:100000];
        HJTestResult *result = [self load:request in:_session];
        XCTAssertEqualObjects(result.text, ([method stringByAppendingString:@" 100000"]), @"%@", result.error);
    }
}

/// A body that is only streamed can't be sent again: it has to fail at once, not after the timeout
- (void)testRedirectOfAStreamFailsAtOnce {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:307 body:nil];
        response.headers = @{ @"Location": @"/x" };
        return response;
    }];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
    request.HTTPMethod = @"PUT";
    request.HTTPBodyStream = [NSInputStream inputStreamWithData:[NSMutableData dataWithLength:1000]];
    XCTAssertEqual([self load:request in:_session].error.code, NSURLErrorRequestBodyStreamExhausted);
}

/// Before: a POST was read into memory whatever its size
- (void)testOnlySmallBodiesAreReadIntoMemory {
    for (NSString *method in @[@"PUT", @"POST"]) {
        for (NSNumber *length in @[@1000, @(10 * 1024 * 1024), @(10 * 1024 * 1024 + 1)]) {
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test"]];
            request.HTTPMethod = method;
            request.HTTPBodyStream = [NSInputStream inputStreamWithData:[NSMutableData dataWithLength:length.unsignedIntegerValue]];
            [request setValue:length.stringValue forHTTPHeaderField:@"Content-Length"];
            XCTAssertEqual(HJShouldReadBodyOfRequest(request), length.integerValue <= 10 * 1024 * 1024, @"%@ %@", method, length);
        }
    }
}

/// Data that comes later, like that of a recording
- (NSOutputStream *)outputForBodyOf:(NSMutableURLRequest *)request {
    NSInputStream *input;
    NSOutputStream *output;
    [NSStream getBoundStreamsWithBufferSize:4096 inputStream:&input outputStream:&output];
    [output open];
    request.HTTPMethod = @"POST";
    request.HTTPBodyStream = input;
    return output;
}

/// Before: the other requests of the session waited for the stream, and neither the timeout nor cancelling had an effect
- (void)testBodyThatWaitsBlocksNobody {
    HJTestServer *server = [self echoServer];
    for (NSString *length in @[@"", @"4"]) {
        for (NSNumber *cancel in @[@NO, @YES]) {
            NSMutableURLRequest *post = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
            NSOutputStream *output = [self outputForBodyOf:post];
            if (length.length) [post setValue:length forHTTPHeaderField:@"Content-Length"];
            post.timeoutInterval = cancel.boolValue ? 60 : 2;
            XCTestExpectation *ended = [self expectationWithDescription:@"post"];
            __block NSError *error;
            NSURLSessionTask *task = [_session dataTaskWithRequest:post completionHandler:^(NSData *data, NSURLResponse *response, NSError *postError) {
                error = postError;
                [ended fulfill];
            }];
            [task resume];
            [NSThread sleepForTimeInterval:0.3];
            XCTAssertEqualObjects([self get:[server.baseUrl stringByAppendingString:@"/other"]].text, @"/other");
            XCTAssertNil(error);
            if (cancel.boolValue) [task cancel];
            [self waitForExpectations:@[ended] timeout:10];
            XCTAssertEqual(error.code, cancel.boolValue ? NSURLErrorCancelled : NSURLErrorTimedOut);
            [output close];
        }
    }
    for (HJTestServerRequest *request in server.requests) XCTAssertEqualObjects(request.method, @"GET");
    // The stream has ended, so nothing keeps the protocol
    for (int i = 0; i < 100 && atomic_load(&HJTestLiveProtocols) > 0; i++) [NSThread sleepForTimeInterval:0.05];
    XCTAssertEqual(atomic_load(&HJTestLiveProtocols), 0);
}

/// The timeout is the time without progress, not the one for the whole body. Before: a body that was sent while it was
/// read, such as that of a PUT, failed after it.
- (void)testSlowBodyArrives {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse status:200 body:request.body];
    }];
    for (NSString *method in @[@"POST", @"PUT"]) {
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
        NSOutputStream *output = [self outputForBodyOf:request];
        request.HTTPMethod = method;
        request.timeoutInterval = 2;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            for (int i = 0; i < 8; i++) {
                [NSThread sleepForTimeInterval:0.5];
                [output write:(const uint8_t *)"abcd" maxLength:4];
            }
            [output close];
        });
        HJTestResult *result = [self load:request in:_session];
        XCTAssertNil(result.error, @"%@", method);
        XCTAssertEqual(result.text.length, 32, @"%@", method);
    }
}

/// The session that sends the request keeps the timeout of the request
- (void)testTimeoutOfARequestWithABody {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:200 body:nil];
        if (![request.path isEqualToString:@"/307"]) {
            response.delay = 5;
        } else {
            response.statusCode = 307;
            response.headers = @{ @"Location": @"/new" };
        }
        return response;
    }];
    for (NSString *path in @[@"/", @"/307"]) {
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:path]]];
        request.HTTPMethod = @"POST";
        request.HTTPBody = [NSMutableData dataWithLength:10];
        request.timeoutInterval = 1;
        NSDate *start = [NSDate date];
        XCTAssertEqual([self load:request in:_session].error.code, NSURLErrorTimedOut, @"%@", path);
        XCTAssertLessThan(-start.timeIntervalSinceNow, 4, @"%@", path);
    }
}

/// The code of the app finds the body in its request
- (void)testCustomSchemeGetsTheBody {
    [HJProtocolManager registerCustomScheme:@"hjbody" selector:@selector(answerWithBody)];
    for (NSNumber *stream in @[@NO, @YES]) {
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"hjbody://a"]];
        request.HTTPMethod = @"POST";
        NSData *body = [@"hello" dataUsingEncoding:NSUTF8StringEncoding];
        if (stream.boolValue) request.HTTPBodyStream = [NSInputStream inputStreamWithData:body];
        else request.HTTPBody = body;
        XCTAssertEqualObjects([self load:request in:_session].text, @"hello", @"%@", stream);
    }
    [HJProtocolManager unregisterCustomScheme:@"hjbody"];
}

/// A body that is only streamed arrives complete, and a redirect that drops it still works
- (void)testLargePost {
    NSMutableData *body = [NSMutableData dataWithLength:11 * 1024 * 1024];
    arc4random_buf(body.mutableBytes, body.length);
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        if ([request.method isEqualToString:@"GET"]) return [HJTestServerResponse text:@"redirected"];
        if (![request.body isEqualToData:body]) return [HJTestServerResponse status:400 body:nil];
        if (![request.path isEqualToString:@"/302"] && ![request.path isEqualToString:@"/307"]) return [HJTestServerResponse text:@"complete"];
        HJTestServerResponse *response = [HJTestServerResponse status:request.path.lastPathComponent.integerValue body:nil];
        response.headers = @{ @"Location": @"/new" };
        return response;
    }];
    for (NSNumber *stream in @[@NO, @YES]) {
        HJTestResult *(^post)(NSString *) = ^(NSString *path) {
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:path]]];
            request.HTTPMethod = @"POST";
            if (stream.boolValue) {
                request.HTTPBodyStream = [NSInputStream inputStreamWithData:body];
                [request setValue:@(body.length).stringValue forHTTPHeaderField:@"Content-Length"];
            } else {
                request.HTTPBody = body;
            }
            return [self load:request in:self->_session];
        };
        XCTAssertEqualObjects(post(@"/").text, @"complete");
        XCTAssertEqualObjects(post(@"/302").text, @"redirected");
        XCTAssertEqual(post(@"/307").error.code, NSURLErrorRequestBodyStreamExhausted);
    }
}

/// Before: the request waited for the timeout. The body is asked for again after the login, but it was only streamed.
- (void)testLargeBodyThatNeedsALogin {
    for (NSString *method in @[@"POST", @"PUT"]) {
        for (NSNumber *megabytes in @[@1, @11]) {
            // Each with its own: the login is sent along at once the next time
            HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
                if (request.headers[@"authorization"]) return [HJTestServerResponse text:@(request.body.length).stringValue];
                HJTestServerResponse *response = [HJTestServerResponse status:401 body:nil];
                response.headers = @{ @"WWW-Authenticate": @"Basic realm=\"a\"" };
                return response;
            }];
            NSURLProtectionSpace *space = [[NSURLProtectionSpace alloc] initWithHost:@"127.0.0.1" port:server.port protocol:@"http" realm:@"a"
                                                                authenticationMethod:NSURLAuthenticationMethodHTTPBasic];
            NSURLCredential *credential = [NSURLCredential credentialWithUser:@"u" password:@"p" persistence:NSURLCredentialPersistenceForSession];
            [NSURLCredentialStorage.sharedCredentialStorage setDefaultCredential:credential forProtectionSpace:space];
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
            request.HTTPMethod = method;
            request.timeoutInterval = 10;
            request.HTTPBody = [NSMutableData dataWithLength:megabytes.unsignedIntegerValue << 20];
            HJTestResult *result = [self load:request in:_session];
            if (megabytes.integerValue == 1) XCTAssertEqualObjects(result.text, @"1048576", @"%@ %@", method, result.error);
            else XCTAssertEqual(result.error.code, NSURLErrorRequestBodyStreamExhausted, @"%@", method);
            [NSURLCredentialStorage.sharedCredentialStorage removeCredential:credential forProtectionSpace:space];
        }
    }
}

/// Before: always en-us
- (void)testLanguageIsTheOneOfTheSystem {
    HJTestServer *server = [self echoServer];
    [self load:[NSURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]] in:[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration]];
    [self get:server.baseUrl];
    XCTAssertNotNil(server.requests[0].headers[@"accept-language"]);
    XCTAssertEqualObjects(server.requests[1].headers[@"accept-language"], server.requests[0].headers[@"accept-language"]);
    
    NSMutableURLRequest *own = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
    [own setValue:@"fr" forHTTPHeaderField:@"Accept-Language"];
    [self load:own in:_session];
    XCTAssertEqualObjects(server.requests[2].headers[@"accept-language"], @"fr");
}

@end
