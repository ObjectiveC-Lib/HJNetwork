//
//  HJRequestBuildingTests.m
//  HJNetwork
//
//  What a request sends and how its answer is checked
//

#import "HJTestRequest.h"
#import "HJTestConcurrency.h"
#import <HJNetwork/HJDNSNode.h>
#import <HJNetwork/HJNetworkAccessory.h>
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif

@interface HJBuiltRequest : HJTestRequest
@property (nonatomic, copy) NSString *base;
@property (nonatomic, copy) NSString *cdn;
@property (nonatomic, assign) BOOL cdnEnabled;
@property (nonatomic, strong) HJDNSNode *node;
@property (nonatomic, assign) BOOL dnsEnabled;
@property (nonatomic, copy) NSArray *authorization;
@property (nonatomic, copy) NSDictionary *header;
@property (nonatomic, strong) NSURLRequest *custom;
@property (nonatomic, assign) HJResponseSerializerType responseType;
@property (nonatomic, assign) BOOL dropsNull;
@property (nonatomic, strong) id validator;
@property (nonatomic, copy) NSError *(^customError)(void);
@property (nonatomic, assign) NSInteger expectedStatus;
@property (nonatomic, assign) NSTimeInterval timeout;
@end

@implementation HJBuiltRequest
- (NSString *)baseUrl { return self.base ?: [super baseUrl]; }
- (NSString *)cdnUrl { return self.cdn ?: [super cdnUrl]; }
- (BOOL)useCDN { return self.cdnEnabled; }
- (HJDNSNode *)dnsNode { return self.node; }
- (BOOL)useDNS { return self.dnsEnabled; }
- (NSArray *)requestAuthorizationHeaderFieldArray { return self.authorization; }
- (NSDictionary *)requestHeaderFieldValueDictionary { return self.header; }
- (NSURLRequest *)buildCustomUrlRequest { return self.custom; }
- (HJResponseSerializerType)responseSerializerType { return self.responseType; }
- (BOOL)removesKeysWithNullValues { return self.dropsNull; }
- (id)jsonValidator { return self.validator; }
- (BOOL)statusCodeValidator { return self.expectedStatus > 0 ? self.responseStatusCode == self.expectedStatus : [super statusCodeValidator]; }
- (NSTimeInterval)requestTimeoutInterval { return self.timeout > 0 ? self.timeout : [super requestTimeoutInterval]; }
- (BOOL)customErrorValidator:(NSError **)error {
    if (!self.customError) return [super customErrorValidator:error];
    *error = self.customError();
    return YES;
}
@end

@interface HJPrefixFilter : NSObject <HJUrlFilterProtocol>
@end
@implementation HJPrefixFilter
- (NSString *)filterUrl:(NSString *)originUrl withRequest:(HJCoreRequest *)request {
    return [@"v2/" stringByAppendingString:originUrl];
}
@end

@interface HJRequestBuildingTests : HJRequestTestCase
@end

@implementation HJRequestBuildingTests {
    HJTestServer *_json;
    HJNetworkAgent *_agent;
}

- (void)setUp {
    [super setUp];
    _json = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        if ([request.path isEqualToString:@"/xml"]) {
            HJTestServerResponse *response = [HJTestServerResponse text:@"<a/>"];
            response.headers = @{ @"Content-Type": @"application/xml" };
            return response;
        }
        return [HJTestServerResponse JSON:@{ @"user": @{ @"name": @"navy", @"age": NSNull.null }, @"list": @[@1, @2] }];
    }];
    _agent = [HJNetworkAgent agentWithConfig:[HJNetworkConfig config]];
    _agent.config.baseUrl = _json.baseUrl;
}

- (void)tearDown {
    [_json stop];
    [super tearDown];
}

- (HJBuiltRequest *)built:(NSString *)url {
    return [HJBuiltRequest requestWithUrl:url];
}

/// Returns the error, or nil after a success
- (NSError *)run:(HJCoreRequest *)request {
    __block BOOL done = NO;
    void (^block)(HJCoreRequest *) = ^(HJCoreRequest *r) { done = YES; };
    [request setCompletionBlockWithSuccess:block failure:block];
    [_agent addRequest:request];
    XCTAssertTrue([self waitUntil:^{ return done; }]);
    return request.error;
}

#pragma mark - URL

- (void)testUrl {
    _agent.config.baseUrl = @"http://base.test/api";
    _agent.config.cdnUrl = @"http://cdn.test";
    HJBuiltRequest *request = [self built:@"user"];
    XCTAssertEqualObjects([_agent buildRequestUrl:request], @"http://base.test/api/user");
    request.cdnEnabled = YES;
    XCTAssertEqualObjects([_agent buildRequestUrl:request], @"http://cdn.test/user");
    request.cdn = @"http://own-cdn.test/";
    XCTAssertEqualObjects([_agent buildRequestUrl:request], @"http://own-cdn.test/user");
    request.cdnEnabled = NO;
    request.base = @"http://own.test";
    XCTAssertEqualObjects([_agent buildRequestUrl:request], @"http://own.test/user");
    [_agent.config addUrlFilter:[HJPrefixFilter new]];
    XCTAssertEqualObjects([_agent buildRequestUrl:request], @"http://own.test/v2/user");
    request.url = @"http://full.test/x";
    XCTAssertEqualObjects([_agent buildRequestUrl:request], @"http://full.test/x");
}

- (void)testUrlFilters {
    HJNetworkConfig *config = [HJNetworkConfig config];
    XCTAssertEqualObjects(config.urlFilters, @[]);
    HJPrefixFilter *first = [HJPrefixFilter new], *second = [HJPrefixFilter new], *none = nil;
    [config addUrlFilter:first];
    NSArray *snapshot = config.urlFilters;
    [config addUrlFilter:second];
    [config addUrlFilter:none];
    NSArray *both = @[first, second];
    XCTAssertEqualObjects(config.urlFilters, both);
    XCTAssertEqualObjects(snapshot, @[first]);
    XCTAssertEqualObjects([HJNetworkConfig config].urlFilters, @[], @"each config has its own");
    [config clearUrlFilter];
    XCTAssertEqualObjects(config.urlFilters, @[]);
    
    __weak HJPrefixFilter *weakFilter = nil;
    @autoreleasepool {
        HJNetworkConfig *other = [HJNetworkConfig config];
        HJPrefixFilter *filter = [HJPrefixFilter new];
        weakFilter = filter;
        [other addUrlFilter:filter];
    }
    XCTAssertNil(weakFilter);
}

/// Before: crashed, requests read the filters while the app changed them
- (void)testFiltersChangeWhileRequestsReadThem {
    HJNetworkConfig *config = [HJNetworkConfig config];
    HJTestConcurrently(10000, ^(size_t i) {
        @autoreleasepool {
            if (i % 50 == 1) [config clearUrlFilter];
            else if (i % 2) [config addUrlFilter:[HJPrefixFilter new]];
            else for (id filter in config.urlFilters) (void)[filter hash];
        }
    });
    [config clearUrlFilter];
    HJTestConcurrently(500, ^(size_t i) { [config addUrlFilter:[HJPrefixFilter new]]; });
    XCTAssertEqual(config.urlFilters.count, 500);
}

- (void)testDNSNode {
    HJDNSNode *node = [HJDNSNode new];
    node.url = [_json.baseUrl stringByAppendingString:@"/node"];
    node.host = @"api.test";
    
    HJBuiltRequest *request = [self built:@"http://api.test/node"];
    request.dnsEnabled = YES;
    request.node = node;
    XCTAssertNil([self run:request]);
    XCTAssertEqualObjects(_json.requests.lastObject.headers[@"host"], @"api.test");
    
    _agent.config.dnsNodeBlock = ^HJDNSNode *(NSString *url) { return node; };
    request.node = nil;
    XCTAssertNil([self run:request]);
    XCTAssertEqualObjects(_json.requests.lastObject.path, @"/node");
    XCTAssertEqualObjects(_json.requests.lastObject.headers[@"host"], @"api.test");
}

/// Before: the request failed. Default and Download used the original URL.
- (void)testDNSNodeThatIsUnusable {
    HJBuiltRequest *request = [self built:@"node"];
    request.dnsEnabled = YES;
    for (NSString *url in @[@"", @"http://["]) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = url;
        _agent.config.dnsNodeBlock = ^HJDNSNode *(NSString *original) { return node; };
        XCTAssertNil([self run:request], @"%@", url);
        XCTAssertEqualObjects(_json.requests.lastObject.path, @"/node");
    }
    XCTAssertEqual(_json.requests.count, 2);
}

#pragma mark - Changes of the config

/// As HJNetworkConfig.h says: the session keeps its settings until it is reset, the others are read for each request
- (void)testWhenChangesOfTheConfigApply {
    HJNetworkConfig *config = _agent.config;
    NSString *(^sentHeader)(void) = ^NSString *{
        XCTAssertNil([self run:[self built:@"x"]]);
        return self->_json.requests.lastObject.headers[@"x-session"];
    };
    __block int oldMetrics = 0, newMetrics = 0;
    config.collectingMetricsBlock = ^(NSURLSession *session, NSURLSessionTask *task, NSURLSessionTaskMetrics *metrics) { oldMetrics++; };
    [_agent resetURLSessionManager];
    
    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.HTTPAdditionalHeaders = @{ @"X-Session": @"new" };
    config.sessionConfiguration = configuration;
    config.collectingMetricsBlock = ^(NSURLSession *session, NSURLSessionTask *task, NSURLSessionTaskMetrics *metrics) { newMetrics++; };
    XCTAssertNil(sentHeader());
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(oldMetrics == 1); }]);
    XCTAssertEqual(newMetrics, 0);
    
    [_agent resetURLSessionManager];
    XCTAssertEqualObjects(sentHeader(), @"new");
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(newMetrics == 1); }]);
    XCTAssertEqual(oldMetrics, 1);
    
    config.baseUrl = [_json.baseUrl stringByAppendingString:@"/v1"];
    sentHeader();
    XCTAssertEqualObjects(_json.requests.lastObject.path, @"/v1/x");
}

#pragma mark - What is sent

- (void)testMethods {
    NSArray *names = @[@"GET", @"POST", @"HEAD", @"PUT", @"DELETE", @"PATCH"];
    for (NSInteger method = HJRequestMethodGET; method <= HJRequestMethodPATCH; method++) {
        HJBuiltRequest *request = [self built:@"m"];
        request.method = method;
        request.responseType = HJResponseSerializerTypeHTTP;
        request.argument = @{ @"a": @"1" };
        request.requestPriority = method % 2 ? HJRequestPriorityHigh : HJRequestPriorityLow;
        XCTAssertNil([self run:request], @"%@", names[method]);
        HJTestServerRequest *received = _json.requests.lastObject;
        XCTAssertEqualObjects(received.method, names[method]);
        BOOL inUrl = method == HJRequestMethodGET || method == HJRequestMethodHEAD || method == HJRequestMethodDELETE;
        NSString *sent = inUrl ? received.query : [[NSString alloc] initWithData:received.body encoding:NSUTF8StringEncoding];
        XCTAssertEqualObjects(sent, @"a=1", @"%@", names[method]);
    }
}

- (void)testJSONBodyAndHeaders {
    HJBuiltRequest *request = [self built:@"j"];
    request.method = HJRequestMethodPOST;
    request.bodyType = HJRequestSerializerTypeJSON;
    request.argument = @{ @"a": @1 };
    request.header = @{ @"X-Token": @"t" };
    request.authorization = @[@"user", @"pass"];
    XCTAssertNil([self run:request]);
    HJTestServerRequest *received = _json.requests.lastObject;
    XCTAssertEqualObjects([NSJSONSerialization JSONObjectWithData:received.body options:0 error:nil], @{ @"a": @1 });
    XCTAssertEqualObjects(received.headers[@"x-token"], @"t");
    XCTAssertEqualObjects(received.headers[@"authorization"], @"Basic dXNlcjpwYXNz");
}

/// The body block stays, the same upload can be sent again
- (void)testMultipartBodyIsSentAgain {
    HJBuiltRequest *request = [self built:@"u"];
    request.method = HJRequestMethodPOST;
    request.constructingBodyBlock = ^(id<AFMultipartFormData> formData) {
        [formData appendPartWithFormData:[@"content" dataUsingEncoding:NSUTF8StringEncoding] name:@"part"];
    };
    for (int i = 0; i < 2; i++) {
        XCTAssertNil([self run:request]);
        NSString *body = [[NSString alloc] initWithData:_json.requests.lastObject.body encoding:NSUTF8StringEncoding];
        XCTAssertTrue([body containsString:@"name=\"part\""]);
        XCTAssertTrue([body containsString:@"content"]);
    }
}

- (void)testCustomRequest {
    HJBuiltRequest *request = [self built:@"ignored"];
    NSMutableURLRequest *custom = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[_json.baseUrl stringByAppendingString:@"/custom"]]];
    custom.HTTPMethod = @"PUT";
    request.custom = custom;
    XCTAssertNil([self run:request]);
    XCTAssertEqualObjects(_json.requests.lastObject.path, @"/custom");
    XCTAssertEqualObjects(request.originalRequest.HTTPMethod, @"PUT");
    XCTAssertEqualObjects(request.currentRequest.URL.path, @"/custom");
    XCTAssertTrue([request.description containsString:@"/custom"]);
}

#pragma mark - Checking the answer

- (void)testResponseTypes {
    HJBuiltRequest *request = [self built:@"xml"];
    request.responseType = HJResponseSerializerTypeXMLParser;
    XCTAssertNil([self run:request]);
    XCTAssertTrue([request.responseObject isKindOfClass:NSXMLParser.class]);
    
    request = [self built:@"j"];
    request.responseType = HJResponseSerializerTypeHTTP;
    XCTAssertNil([self run:request]);
    XCTAssertTrue([request.responseObject isKindOfClass:NSData.class]);
    XCTAssertEqual(request.responseStatusCode, 200);
    XCTAssertNotNil(request.responseHeaders[@"Content-Type"]);
    XCTAssertFalse(request.isExecuting);
    XCTAssertFalse(request.isCancelled);
    
    request = [self built:@"j"];
    request.responseType = HJResponseSerializerTypeJSON;
    request.dropsNull = YES;
    XCTAssertNil([self run:request]);
    XCTAssertEqualObjects(request.responseJSONObject[@"user"], @{ @"name": @"navy" });
}

- (void)testJSONValidator {
    Class string = NSString.class, number = NSNumber.class;
    NSArray *valid = @[@{ @"user": @{ @"name": string, @"age": number } }, @{ @"list": @[number] }, @{ @"list": @[] }, NSDictionary.class];
    NSArray *invalid = @[@{ @"user": @{ @"name": number } }, @{ @"list": @[string] }, @{ @"missing": string },
                         @{ @"user": string }, @{ @"user": @{ @"name": @{ @"first": string } } }, NSArray.class];
    for (id validator in [valid arrayByAddingObjectsFromArray:invalid]) {
        HJBuiltRequest *request = [self built:@"j"];
        request.responseType = HJResponseSerializerTypeJSON;
        request.validator = validator;
        NSError *error = [self run:request];
        if ([valid containsObject:validator]) {
            XCTAssertNil(error, @"%@", validator);
        } else {
            XCTAssertEqual(error.code, HJRequestValidationErrorInvalidJSONFormat, @"%@", validator);
        }
    }
}

- (void)testCustomError {
    HJBuiltRequest *request = [self built:@"j"];
    request.customError = ^NSError *{ return [NSError errorWithDomain:@"app" code:7 userInfo:nil]; };
    XCTAssertEqual([self run:request].code, 7);
    request.customError = ^NSError *{ return nil; };
    XCTAssertEqual([self run:request].code, HJRequestValidationErrorInvalidCustomError);
    XCTAssertFalse([[HJCoreRequest new] customErrorValidator:NULL]);
}

- (void)testStatusCodeError {
    HJTestRequest *request = [self request:@"/fail"];
    NSError *error = [self run:request];
    XCTAssertEqualObjects(error.domain, HJRequestValidationErrorDomain);
    XCTAssertEqual(error.code, HJRequestValidationErrorInvalidStatusCode);
}

- (void)testOwnStatusCodeValidator {
    HJBuiltRequest *request = [self built:[self.server.baseUrl stringByAppendingString:@"/fail"]];
    request.responseType = HJResponseSerializerTypeHTTP;
    request.expectedStatus = 500;
    XCTAssertNil([self run:request]);
    request.expectedStatus = 418;
    XCTAssertEqual([self run:request].code, HJRequestValidationErrorInvalidStatusCode);
}

- (void)testTimeout {
    HJBuiltRequest *request = [self built:[self.server.baseUrl stringByAppendingString:@"/slow"]];  // answers after 0.5 s
    request.timeout = 0.2;
    XCTAssertEqual([self run:request].code, NSURLErrorTimedOut);
    request.timeout = 5;
    XCTAssertNil([self run:request]);
}

#pragma mark - Accessories

- (void)testAnimatingAccessory {
    HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[]];
    NSArray *targets = @[[HJTestRequest new], batch, [HJChainRequest new]];
    for (HJCoreRequest *target in targets) {
        XCTAssertNil(target.animatingText);
        @autoreleasepool {
            UIView *view = [UIView new];
            target.animatingView = view;
            target.animatingText = @"loading";
            XCTAssertEqual(target.animatingView, view);
            XCTAssertEqual(target.requestAccessories.count, 1, @"both belong to the same accessory");
            [target start];
            [target stop];
        }
        XCTAssertEqualObjects(target.animatingText, @"loading");
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(target.animatingView == nil); }], @"the view is not kept");
    }
    HJTestRequest *request = [HJTestRequest new];
    request.animatingText = @"text first";
    XCTAssertEqualObjects(request.animatingText, @"text first");
    XCTAssertNotNil([HJRequestAccessory accessoryWithAnimatingView:[UIView new]]);
}

- (void)testBatchWithEventBlocks {
    NSMutableArray *events = [NSMutableArray array];
    __weak HJBatchRequest *weakBatch = nil;
    @autoreleasepool {
        HJBatchRequest *batch = [[HJBatchRequest alloc] initWithRequestArray:@[[self request:@"/ok"]]];
        weakBatch = batch;
        [batch startWithWillStart:^(HJBatchRequest *b) { [events addObject:@"willStart"]; }
                         willStop:^(HJBatchRequest *b) { [events addObject:@"willStop"]; }
                          success:^(HJBatchRequest *b) { [events addObject:@"success"]; }
                          failure:nil
                          didStop:^(HJBatchRequest *b) { if (batch) [events addObject:@"didStop"]; }];  // captures the batch on purpose
    }
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakBatch == nil); }]);
    NSArray *expected = @[@"willStart", @"willStop", @"success", @"didStop"];
    XCTAssertEqualObjects(events, expected);
}

#pragma mark - Certificates

/// AFHTTPSessionManager throws for pinning without an https base URL
- (void)testAgentWithPinning {
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.securityPolicy = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModePublicKey withPinnedCertificates:[NSSet set]];
    XCTAssertNoThrow([HJNetworkAgent agentWithConfig:config]);
}

#pragma mark - Redirects

/// Leads /start to the other server, /relative to itself
- (HJTestServer *)serverThatLeadsTo:(NSString *)location {
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        if ([request.path isEqualToString:@"/end"]) return [HJTestServerResponse JSON:@{ @"end": @1 }];
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{ @"Location": [request.path isEqualToString:@"/relative"] ? @"/end" : location };
        return response;
    }];
}

- (HJBuiltRequest *)request:(NSString *)path mappedTo:(HJTestServer *)server {
    HJBuiltRequest *request = [self built:[@"http://api.test" stringByAppendingString:path]];
    request.dnsEnabled = YES;
    request.node = [HJDNSNode new];
    request.node.url = [server.baseUrl stringByAppendingString:path];
    request.node.host = @"api.test";
    return request;
}

/// Before: the other server got the Host header of the first one
- (void)testRedirectDropsTheHostOfTheNode {
    NSString *host = [NSString stringWithFormat:@"localhost:%d", _json.port];
    HJTestServer *first = [self serverThatLeadsTo:[NSString stringWithFormat:@"http://%@/final", host]];
    for (NSNumber *isDownload in @[@NO, @YES]) {
        NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        HJBuiltRequest *request = [self request:@"/start" mappedTo:first];
        if (isDownload.boolValue) request.resumableDownloadPath = path;
        XCTAssertNil([self run:request]);
        XCTAssertEqualObjects(first.requests.lastObject.headers[@"host"], @"api.test");
        XCTAssertEqualObjects(_json.requests.lastObject.path, @"/final");
        XCTAssertEqualObjects(_json.requests.lastObject.headers[@"host"], host);
        
        // The same server still needs it
        request = [self request:@"/relative" mappedTo:first];
        if (isDownload.boolValue) request.resumableDownloadPath = path;
        XCTAssertNil([self run:request]);
        XCTAssertEqualObjects(first.requests.lastObject.path, @"/end");
        XCTAssertEqualObjects(first.requests.lastObject.headers[@"host"], @"api.test");
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}

/// Before: the certificate of the other server was checked for the domain of the first one
- (void)testRedirectChecksTheCertificateOfTheNewHost {
    HJTestServer *safe = [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) { return [HJTestServerResponse JSON:@{}]; }];
    HJTestServer *first = [self serverThatLeadsTo:[NSString stringWithFormat:@"https://localhost:%d/final", safe.port]];
    HJNetworkConfig *config = [HJNetworkConfig config];
    __block NSString *host = @"not asked";
    config.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge,
                                                       void (^answer)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) {
        // What the default handler checks the certificate for
        host = [task.currentRequest valueForHTTPHeaderField:@"Host"] ?: task.currentRequest.URL.host;
        return [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust];
    };
    _agent = [HJNetworkAgent agentWithConfig:config];
    XCTAssertNil([self run:[self request:@"/start" mappedTo:first]]);
    XCTAssertEqualObjects(host, @"localhost");
}

#pragma mark - Downloads that need GET

/// Before: a success without a file
- (void)testDownloadPathNeedsGET {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    for (NSNumber *method in @[@(HJRequestMethodPOST), @(HJRequestMethodPUT), @(HJRequestMethodHEAD), @(HJRequestMethodDELETE), @(HJRequestMethodPATCH)]) {
        HJBuiltRequest *request = [self built:@"user"];
        request.method = method.integerValue;
        request.resumableDownloadPath = path;
        NSError *error = [self run:request];
        XCTAssertEqualObjects(error.domain, NSCocoaErrorDomain, @"%@", method);
        XCTAssertEqual(error.code, NSFeatureUnsupportedError);
    }
    HJBuiltRequest *request = [self built:@"ignored"];
    NSMutableURLRequest *custom = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[_json.baseUrl stringByAppendingString:@"/custom"]]];
    custom.HTTPMethod = @"POST";
    request.custom = custom;
    request.resumableDownloadPath = path;
    XCTAssertEqual([self run:request].code, NSFeatureUnsupportedError);
    XCTAssertEqual(_json.requests.count, 0);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:path]);
}

/// Before: the answer was in memory, and there was no file
- (void)testDownloadOfACustomRequest {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    HJBuiltRequest *request = [self built:@"ignored"];
    request.custom = [NSURLRequest requestWithURL:[NSURL URLWithString:[_json.baseUrl stringByAppendingString:@"/custom"]]];
    request.resumableDownloadPath = path;
    XCTAssertNil([self run:request]);
    XCTAssertEqualObjects(_json.requests.lastObject.path, @"/custom");
    XCTAssertNotNil([NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] ?: [NSData data] options:0 error:nil]);
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

@end
