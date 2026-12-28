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
#import "../../HJNetwork/Common/Internal/HJDNSCookieIsolation.h"  // internal
#import <HJNetwork/HJNetworkCommon.h>
#import "HJTestServer.h"
#import "HJTestURLCache.h"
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

@interface HJTestURLCacheSubclass : NSURLCache
@end
@implementation HJTestURLCacheSubclass
@end

/// The client of a protocol. The thread of the protocol is busy for a while after it has told the client about a redirect.
static NSTimeInterval HJTestBusyTime;

@interface HJTestBusyClient : NSProxy
@property (nonatomic, strong) id<NSURLProtocolClient> client;
@end
@implementation HJTestBusyClient
- (NSMethodSignature *)methodSignatureForSelector:(SEL)selector {
    return [(NSObject *)self.client methodSignatureForSelector:selector];
}
- (void)forwardInvocation:(NSInvocation *)invocation {
    [invocation invokeWithTarget:self.client];
    if (invocation.selector == @selector(URLProtocol:wasRedirectedToRequest:redirectResponse:)) [NSThread sleepForTimeInterval:HJTestBusyTime];
}
@end

@interface HJTestBusyProtocol : HJURLProtocol
@end
@implementation HJTestBusyProtocol
- (id<NSURLProtocolClient>)client {
    HJTestBusyClient *client = [HJTestBusyClient alloc];
    client.client = [super client];
    return (id<NSURLProtocolClient>)client;
}
@end

/// Lets the client follow a redirect just when the protocol is about to send the error for a refused one. Its thread is busy, so it can't
/// be stopped before.
@interface HJTestLateProtocol : HJURLProtocol
@property (class, nonatomic, copy) dispatch_block_t follow;
@end
@interface HJURLProtocol (HJTest)
- (void)failRefusedRedirect;
@end
@implementation HJTestLateProtocol
static dispatch_block_t HJTestFollow;
+ (dispatch_block_t)follow { return HJTestFollow; }
+ (void)setFollow:(dispatch_block_t)follow { HJTestFollow = [follow copy]; }
- (void)failRefusedRedirect {
    HJTestFollow();
    [NSThread sleepForTimeInterval:0.05];
    [super failRefusedRedirect];
}
@end

@interface HJTestLateDelegate : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, strong) XCTestExpectation *done;
@property (atomic, strong) NSError *error;
@end
@implementation HJTestLateDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
    HJTestLateProtocol.follow = ^{ completionHandler(request); };
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    self.error = error;
    [self.done fulfill];
}
@end

/// Refuses all redirects
@interface HJTestRefusingDelegate : NSObject <NSURLSessionTaskDelegate>
@property (nonatomic, assign) NSTimeInterval delay;
@property (nonatomic, strong) XCTestExpectation *done;
@property (atomic, copy) NSArray<NSString *> *events;
@end
@implementation HJTestRefusingDelegate
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
    self.events = [self.events ?: @[] arrayByAddingObject:@"redirect"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(self.delay * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ completionHandler(nil); });
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    self.events = [self.events ?: @[] arrayByAddingObject:[NSString stringWithFormat:@"%@ %ld", error.domain, (long)error.code]];
    [self.done fulfill];
}
@end

@interface HJTestProtocol2 : HJURLProtocol
@end
@implementation HJTestProtocol2
@end

/// Remembers the requests it was asked about
@interface HJTestAskingProtocol : HJURLProtocol
+ (NSSet<NSString *> *)takeAskedPaths;
@end
@implementation HJTestAskingProtocol
static NSMutableSet<NSString *> *HJTestAskedPaths;
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    @synchronized (HJTestProtocol.class) {
        if (!HJTestAskedPaths) HJTestAskedPaths = [NSMutableSet set];
        if (request.URL.path) [HJTestAskedPaths addObject:request.URL.path];
    }
    return [super canInitWithRequest:request];
}
+ (NSSet<NSString *> *)takeAskedPaths {
    @synchronized (HJTestProtocol.class) {
        NSSet *paths = [HJTestAskedPaths copy];
        [HJTestAskedPaths removeAllObjects];
        return paths;
    }
}
@end

/// Tells when -stopLoading has returned. The session can report the end of a task before it calls that.
@interface HJTestStoppingProtocol : HJURLProtocol
@property (class, atomic, strong) dispatch_semaphore_t stopped;  ///< For the requests that start from now on
@end
@implementation HJTestStoppingProtocol {
    dispatch_semaphore_t _ownStopped;
}
static dispatch_semaphore_t HJTestStopped;
+ (dispatch_semaphore_t)stopped {
    @synchronized (HJTestStoppingProtocol.class) { return HJTestStopped; }
}
+ (void)setStopped:(dispatch_semaphore_t)stopped {
    @synchronized (HJTestStoppingProtocol.class) { HJTestStopped = stopped; }
}
- (void)startLoading {
    _ownStopped = HJTestStoppingProtocol.stopped;
    [super startLoading];
}
- (void)stopLoading {
    [super stopLoading];
    if (_ownStopped) dispatch_semaphore_signal(_ownStopped);
}
@end

/// A stream of an app whose read waits until the test lets it go on
@interface HJPausedStream : NSInputStream
@property (nonatomic, strong, readonly) dispatch_semaphore_t reading;   ///< Signalled within a read
@property (nonatomic, strong, readonly) dispatch_semaphore_t proceed;
@property (atomic) BOOL isEmpty;    ///< Does not wait. Says that it has no data, as it is at its end.
@property (atomic) int reads;
@property (atomic) int closes;
@property (atomic, strong) NSThread *readingThread;
@property (atomic, strong) NSThread *closingThread;
@end
@implementation HJPausedStream {
    _Atomic(NSStreamStatus) _status;
}
- (instancetype)init {
    self = [super initWithData:[NSData data]];
    if (self) {
        _reading = dispatch_semaphore_create(0);
        _proceed = dispatch_semaphore_create(0);
    }
    return self;
}
- (void)open { _status = NSStreamStatusOpen; }
- (void)close {
    self.closingThread = NSThread.currentThread;
    self.closes++;
    _status = NSStreamStatusClosed;
}
- (NSStreamStatus)streamStatus { return _status; }
- (NSError *)streamError { return nil; }
- (BOOL)hasBytesAvailable { return !self.isEmpty; }
- (NSInteger)read:(uint8_t *)buffer maxLength:(NSUInteger)length {
    if (self.isEmpty) return 0;
    self.reads++;
    self.readingThread = NSThread.currentThread;
    dispatch_semaphore_signal(_reading);
    dispatch_semaphore_wait(_proceed, dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC));
    buffer[0] = 'x';
    return 1;
}
- (BOOL)getBuffer:(uint8_t **)buffer length:(NSUInteger *)length { return NO; }
- (void)scheduleInRunLoop:(NSRunLoop *)runLoop forMode:(NSRunLoopMode)mode { }
- (void)removeFromRunLoop:(NSRunLoop *)runLoop forMode:(NSRunLoopMode)mode { }
- (id)propertyForKey:(NSStreamPropertyKey)key { return nil; }
- (BOOL)setProperty:(id)property forKey:(NSStreamPropertyKey)key { return NO; }
@end

@interface HJTestResult : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, strong) NSHTTPURLResponse *response;
@property (nonatomic, strong) NSError *error;
@end
@implementation HJTestResult
@end

/// For one request at a time
@interface HJTestCacheDelegate : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, strong) XCTestExpectation *done;  ///< Set for each one, clears the rest
@property (atomic, assign) BOOL isRefused;
@property (atomic, assign) NSUInteger proposed;
@property (atomic, copy) NSString *text;
@property (atomic, strong) NSError *error;
@end
@implementation HJTestCacheDelegate {
    XCTestExpectation *_done;
}
- (XCTestExpectation *)done { return _done; }
- (void)setDone:(XCTestExpectation *)done {
    _done = done;
    self.proposed = 0;
    self.text = @"";
    self.error = nil;
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    self.text = [self.text stringByAppendingString:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]];
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask willCacheResponse:(NSCachedURLResponse *)proposedResponse
 completionHandler:(void (^)(NSCachedURLResponse *))completionHandler {
    self.proposed++;
    completionHandler(self.isRefused ? nil : proposedResponse);
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    self.error = error;
    [self.done fulfill];
}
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
    for (NSUInteger i = 0; i < HJTestLength(20000, 5000); i++) [big appendData:[@"0123456789" dataUsingEncoding:NSUTF8StringEncoding]];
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
    XCTAssertNil(HJReadBodyStream(request.HTTPBodyStream, ^{ return NO; }, nil));
    // Stopped before the end
    NSMutableData *data = [NSMutableData dataWithLength:100000];
    __block int reads = 0;
    XCTAssertNil(HJReadBodyStream([NSInputStream inputStreamWithData:data], ^BOOL { return ++reads > 2; }, nil));
    XCTAssertEqualObjects(HJReadBodyStream([NSInputStream inputStreamWithData:data], ^{ return NO; }, nil), data);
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

- (void)useNode:(NSString *)baseUrl {
    _manager.useDNS = YES;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSURLComponents *components = [NSURLComponents componentsWithString:url];
        if (![components.host hasSuffix:@".test"]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.host = components.host;
        node.url = [baseUrl stringByAppendingFormat:@"%@%@", components.path, components.query ? [@"?" stringByAppendingString:components.query] : @""];
        return node;
    };
}

/// Before: b.test got what the URL cache had for a.test, as both have the same node
- (void)testURLCacheKeepsDomainsApart {
    for (NSNumber *cookies in @[@YES, @NO]) {
        _manager.sessionConfiguration = HJTestCachingConfiguration();
        NSURLSessionConfiguration *client = HJTestCachingConfiguration();
        client.protocolClasses = @[HJTestProtocol.class];
        NSURLSession *session = [NSURLSession sessionWithConfiguration:client];
        // Both that of our session and that of the client: the system stores what the protocol delivers in the latter
        NSArray *problems = HJTestURLCacheProblems(_manager.sessionConfiguration.URLCache, YES, ^(NSString *baseUrl) {
            [client.URLCache removeAllCachedResponses];
            [self useNode:baseUrl];
        }, ^NSDictionary *(NSString *url) {
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
            request.HTTPShouldHandleCookies = cookies.boolValue;
            HJTestResult *result = [self load:request in:session];
            if (result.error) return @{ @"error": result.error.description };
            return [NSJSONSerialization JSONObjectWithData:[result.text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        });
        XCTAssertEqualObjects(problems, @[]);
        [session invalidateAndCancel];
    }
}

/// Before: b.test got the answer of a.test, as http://a.test@ip/path and http://b.test@ip/path are sent to the same URL
- (void)testURLCacheOfTheHostInTheURL {
    for (NSNumber *isShared in @[@NO, @YES]) {
        NSURLSessionConfiguration *client = HJTestCachingConfiguration();
        client.protocolClasses = @[HJTestProtocol.class];
        NSURLSessionConfiguration *own = HJTestCachingConfiguration();
        if (isShared.boolValue) own.URLCache = client.URLCache;
        _manager.sessionConfiguration = own;
        _manager.useDNS = YES;
        _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            NSString *host = nil;
            HJDNSNode *node = [HJDNSNode new];
            node.url = HJTestNodeOfHostInURL(url, &host);
            node.host = host;
            return node;
        };
        NSURLSession *session = [NSURLSession sessionWithConfiguration:client];
        HJTestURLCacheLoad load = ^NSDictionary *(NSString *url, NSURLRequestCachePolicy policy, NSDictionary *headers) {
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
            request.cachePolicy = policy;
            HJTestResult *result = [self load:request in:session];
            if (result.error) return @{ @"code": @(result.error.code) };
            return [NSJSONSerialization JSONObjectWithData:[result.text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        };
        XCTAssertEqualObjects(HJTestURLCacheOfHostInURLProblems(own.URLCache, client.URLCache, load), @[], @"%@", isShared);
        [session invalidateAndCancel];
    }
}

/// Before: the domain was lost, as the DNS was asked for http://ip/end and http://ip/page
- (void)testRedirectsAndCopiesOfTheHostInTheURL {
    HJTestServer *other = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) { return [HJTestServerResponse text:request.headers[@"host"]]; }];
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:[NSString stringWithFormat:@"%@ %@", request.headers[@"host"], request.path]];
        NSString *location = @{ @"/two": @"/one", @"/one": @"/end", @"/away": [other.baseUrl stringByAppendingString:@"/end"] }[request.path];
        response.headers = @{ @"Content-Type": @"text/plain", @"Cache-Control": @"max-age=600", @"Location": location ?: @"" };
        if (location) response.statusCode = 302;
        return response;
    }];
    NSString *ip = [server.baseUrl substringFromIndex:7], *otherHost = [other.baseUrl substringFromIndex:7];
    _manager.useDNS = YES;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSString *host = nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = HJTestNodeOfHostInURL(url, &host);
        node.host = host;
        return node;
    };
    for (NSNumber *isShared in @[@NO, @YES]) {
        NSURLSessionConfiguration *client = HJTestCachingConfiguration();
        client.protocolClasses = @[HJTestProtocol.class];
        NSURLSessionConfiguration *own = HJTestCachingConfiguration();
        if (isShared.boolValue) own.URLCache = client.URLCache;
        _manager.sessionConfiguration = own;
        HJTestCacheDelegate *delegate = [HJTestCacheDelegate new];
        NSURLSession *session = [NSURLSession sessionWithConfiguration:client delegate:delegate delegateQueue:nil];
        NSURLRequest *(^send)(NSURLRequest *) = ^(NSURLRequest *request) {
            delegate.done = [self expectationWithDescription:request.URL.absoluteString];
            NSURLSessionTask *task = [session dataTaskWithRequest:request];
            [task resume];
            [self waitForExpectations:@[delegate.done] timeout:10];
            [NSThread sleepForTimeInterval:0.1];
            return task.currentRequest;
        };
        NSMutableURLRequest *(^requestTo)(NSString *, NSString *) = ^(NSString *host, NSString *path) {
            return [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://%@@%@%@", host, ip, path]]];
        };
        for (NSNumber *policy in @[@(NSURLRequestUseProtocolCachePolicy), @(NSURLRequestReturnCacheDataElseLoad)]) {
            for (NSString *host in @[@"a.test", @"b.test", @"a.test"]) {
                for (NSString *path in @[@"/one", @"/two"]) {
                    NSMutableURLRequest *request = requestTo(host, path);
                    request.cachePolicy = policy.unsignedIntegerValue;
                    NSURLRequest *current = send(request);
                    XCTAssertEqualObjects(delegate.text, [host stringByAppendingString:@" /end"], @"%@ %@", isShared, path);
                    XCTAssertEqualObjects(current.URL.absoluteString, [server.baseUrl stringByAppendingString:@"/end"]);
                    XCTAssertEqual(current.cachePolicy, request.cachePolicy);
                    XCTAssertTrue(delegate.proposed);
                }
                send(requestTo(host, @"/away"));
                XCTAssertEqualObjects(delegate.text, otherHost);
            }
            for (NSString *host in @[@"a.test", @"b.test"]) {
                NSUInteger count = server.requests.count;
                NSMutableURLRequest *request = requestTo(host, @"/end");
                request.cachePolicy = NSURLRequestReturnCacheDataDontLoad;
                send(request);
                XCTAssertEqual(delegate.error.code, NSURLErrorResourceUnavailable, @"%@ %@", isShared, delegate.text);
                XCTAssertEqual(server.requests.count, count);
            }
        }
        
        // Copies, as in testChangedCopyOfTheCurrentRequest
        for (NSString *path in @[@"/plain", @"/one"]) {
            NSURLRequest *current = send(requestTo(@"a.test", path));
            NSString *(^copy)(NSString *, NSString *) = ^(NSString *url, NSString *host) {
                NSMutableURLRequest *request = [current mutableCopy];
                if (url) request.URL = [NSURL URLWithString:url];
                if (host) [request setValue:host forHTTPHeaderField:@"Host"];
                send(request);
                return delegate.text;
            };
            NSString *page = [NSString stringWithFormat:@"/page%@%@", isShared, path];
            XCTAssertEqualObjects(copy(nil, nil), ([NSString stringWithFormat:@"a.test %@", current.URL.path]));
            XCTAssertEqualObjects(copy([server.baseUrl stringByAppendingString:page], nil), [@"a.test " stringByAppendingString:page]);
            XCTAssertEqualObjects(copy(requestTo(@"a.test", page).URL.absoluteString, nil), [@"a.test " stringByAppendingString:page]);
            XCTAssertEqualObjects(copy(requestTo(@"b.test", page).URL.absoluteString, nil), [@"b.test " stringByAppendingString:page]);
            XCTAssertEqualObjects(copy([server.baseUrl stringByAppendingString:page], @"b.test"), [@"b.test " stringByAppendingString:page]);
            XCTAssertEqualObjects(copy([other.baseUrl stringByAppendingString:page], nil), otherHost);
        }
        [session invalidateAndCancel];
    }
    [server stop];
    [other stop];
}

/// Before: http://a.test@ip/path that leads to http://b.test@ip/path was sent to a.test again
- (void)testRedirectToAnotherHostInTheURL {
    __block NSString *ip = nil;
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        NSString *body = [[NSString alloc] initWithData:request.body encoding:NSUTF8StringEncoding];
        HJTestServerResponse *response = [HJTestServerResponse text:[@[request.method, request.headers[@"host"], request.path, body] componentsJoinedByString:@" "]];
        NSString *location = @{ @"/other": @"http://b.test@%@/end", @"/password": @"http://u:p@%@/end", @"/address": @"http://%@/end",
                                @"/chain": @"http://b.test@%@/relative", @"/back": @"http://b.test@%@/again", @"/again": @"http://a.test@%@/relative" }[request.path];
        if (location) location = [location stringByReplacingOccurrencesOfString:@"%@" withString:ip];
        if ([request.path isEqualToString:@"/relative"]) location = @"/end";
        response.headers = @{ @"Content-Type": @"text/plain", @"Cache-Control": @"max-age=600", @"Location": location ?: @"" };
        if (location) response.statusCode = 307;
        return response;
    }];
    ip = [server.baseUrl substringFromIndex:7];
    _manager.useDNS = YES;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSString *host = nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = HJTestNodeOfHostInURL(url, &host);
        node.host = host;
        return node;
    };
    NSURLSessionConfiguration *client = HJTestCachingConfiguration();
    client.protocolClasses = @[HJTestProtocol.class];
    _manager.sessionConfiguration = HJTestCachingConfiguration();
    NSURLSession *session = [NSURLSession sessionWithConfiguration:client];
    NSDictionary<NSString *, NSString *> *hosts = @{ @"/other": @"b.test", @"/password": ip, @"/address": @"a.test", @"/chain": @"b.test", @"/back": @"a.test" };
    for (NSString *method in @[@"GET", @"POST"]) {
        for (NSString *path in hosts) {
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://a.test@%@%@", ip, path]]];
            request.HTTPMethod = method;
            NSString *body = [method isEqualToString:@"POST"] ? @"body" : @"";
            if (body.length) request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
            XCTestExpectation *done = [self expectationWithDescription:path];
            __block NSString *text = nil;
            [[session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                text = error ? error.description : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
                [done fulfill];
            }] resume];
            [self waitForExpectations:@[done] timeout:10];
            XCTAssertEqualObjects(text, ([@[method, hosts[path], @"/end", body] componentsJoinedByString:@" "]), @"%@", path);
        }
    }
    [session invalidateAndCancel];
    [server stop];
}

/// Before: http://b.test@ip was asked for as the domain of the first request, unlike the same redirect from http://a.test@ip
- (void)testRedirectOfADomainToAnotherHostInTheURL {
    __block NSDictionary<NSString *, NSString *> *locations = nil;
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:[NSString stringWithFormat:@"%@ %@", request.headers[@"host"], request.path]];
        NSString *location = locations[request.path];
        if (location) {
            response.statusCode = 307;
            response.headers = @{ @"Location": location };
        }
        return response;
    }];
    NSString *baseUrl = server.baseUrl, *ip = [baseUrl substringFromIndex:7];
    NSString *(^at)(NSString *, NSString *) = ^(NSString *user, NSString *path) { return [NSString stringWithFormat:@"http://%@@%@%@", user, ip, path]; };
    locations = @{ @"/other": at(@"b.test", @"/end"), @"/encoded": at(@"b%2Etest", @"/end"), @"/chain": at(@"b.test", @"/relative"), @"/relative": @"/end",
                   @"/back": at(@"b.test", @"/again"), @"/again": at(@"a.test", @"/end"), @"/same": at(@"A.test", @"/end"), @"/password": at(@"u:p", @"/end"),
                   @"/account": at(@"user", @"/end"), @"/mail": at(@"user%40b.test", @"/end"), @"/number": at(@"1.2.3.4", @"/end") };
    // An account is not a domain, those stay with the first domain
    NSDictionary<NSString *, NSString *> *hosts = @{ @"/other": @"b.test", @"/encoded": @"b.test", @"/chain": @"b.test", @"/back": @"a.test", @"/same": @"a.test:9",
                                                     @"/password": @"a.test:9", @"/account": @"a.test:9", @"/mail": @"a.test:9", @"/number": @"a.test:9" };
    _manager.useDNS = YES;
    _manager.sessionConfiguration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    for (NSNumber *knowsUserNames in @[@YES, @NO]) {
        _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            NSURLComponents *components = [NSURLComponents componentsWithString:url];
            HJDNSNode *node = [HJDNSNode new];
            node.url = [baseUrl stringByAppendingString:components.path];
            if ([components.host hasSuffix:@".test"]) {
                node.host = [NSString stringWithFormat:@"%@:%@", components.host, components.port];
            } else if (knowsUserNames.boolValue && components.user) {
                node.host = components.user;
            } else {
                return nil;
            }
            return node;
        };
        for (NSString *path in hosts) {
            NSString *host = knowsUserNames.boolValue ? hosts[path] : @"a.test:9";
            NSString *text = [self get:[@"http://a.test:9" stringByAppendingString:path]].text;
            XCTAssertEqualObjects(text, [host stringByAppendingString:@" /end"], @"%@ %@", path, knowsUserNames);
        }
    }
    [server stop];
}

/// Before: the domain was lost if the redirect had the default port of the node, or only the node had it
- (void)testRedirectWithTheDefaultPort {
    SEL undo = NSSelectorFromString(@"undoDNSInRedirectRequest:from:");
    _manager.useDNS = YES;
    for (NSArray<NSString *> *each in @[@[@"http", @"80", @"443"], @[@"https", @"443", @"80"]]) {
        NSString *scheme = each[0], *address = [scheme stringByAppendingString:@"://1.2.3.4"];
        NSString *(^with)(NSString *) = ^(NSString *port) { return [NSString stringWithFormat:@"%@:%@", address, port]; };
        for (NSString *node in @[address, with(each[1])]) {
            _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
                HJDNSNode *result = [HJDNSNode new];
                result.url = [node stringByAppendingString:@"/move"];
                result.host = @"a.test";
                return result;
            };
            for (NSString *user in @[@"", @"a.test@1.2.3.4"]) {
                NSString *start = [NSString stringWithFormat:@"%@://%@/move", scheme, user.length ? user : @"a.test"];
                NSURLRequest *canonical = [HJTestProtocol canonicalRequestForRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:start]]];
                HJTestProtocol *protocol = [[HJTestProtocol alloc] initWithRequest:canonical cachedResponse:nil client:nil];
                NSURLRequest *(^redirect)(NSString *) = ^(NSString *location) {
                    NSMutableURLRequest *request = [canonical mutableCopy];
                    request.URL = [NSURL URLWithString:[location stringByAppendingString:@"/end"]];
                    ((void (*)(id, SEL, NSMutableURLRequest *, NSURLRequest *))[protocol methodForSelector:undo])(protocol, undo, request, canonical);
                    return request;
                };
                for (NSString *location in @[address, with(each[1])]) {
                    NSURLRequest *request = redirect(location);
                    NSString *expected = [user.length ? address : [scheme stringByAppendingString:@"://a.test"] stringByAppendingString:@"/end"];
                    XCTAssertEqualObjects(request.URL.absoluteString, expected, @"%@ %@ %@", start, node, location);
                    XCTAssertEqualObjects([request valueForHTTPHeaderField:@"Host"], user.length ? @"a.test" : nil, @"%@ %@ %@", start, node, location);
                }
                // Another server
                NSURLRequest *request = redirect(with(each[2]));
                XCTAssertEqualObjects(request.URL.absoluteString, [with(each[2]) stringByAppendingString:@"/end"]);
                XCTAssertNil([request valueForHTTPHeaderField:@"Host"]);
            }
        }
    }
}

/// Before: the Host header of the app was lost with every redirect. The system, and the other classes of the library, keep it for the
/// same server.
- (void)testRedirectKeepsTheHostOfTheApp {
    __block NSDictionary<NSString *, NSString *> *locations = nil;
    HJTestServerHandler handler = ^(HJTestServerRequest *request) {
        NSString *body = [[NSString alloc] initWithData:request.body encoding:NSUTF8StringEncoding];
        HJTestServerResponse *response = [HJTestServerResponse text:[@[request.method, request.headers[@"host"], request.path, body] componentsJoinedByString:@" "]];
        NSString *location = locations[request.path];
        response.headers = @{ @"Content-Type": @"text/plain", @"Cache-Control": @"max-age=600", @"Location": location ?: @"" };
        if (location) response.statusCode = 307;
        return response;
    };
    HJTestServer *server = [HJTestServer serverWithHandler:handler], *other = [HJTestServer serverWithHandler:handler];
    HJTestServer *safe = [HJTestServer TLSServerWithHandler:handler];
    NSString *ip = [server.baseUrl substringFromIndex:7], *port = [NSString stringWithFormat:@":%hu", server.port], *baseUrl = server.baseUrl;
    NSString *(^withUser)(NSString *) = ^(NSString *user) { return [NSString stringWithFormat:@"http://%@@%@/end", user, ip]; };
    locations = @{ @"/relative": @"/end", @"/twice": @"/relative", @"/address": [baseUrl stringByAppendingString:@"/end"],
                   @"/password": withUser(@"u:p"), @"/a": @"http://a.test:9/end", @"/b": @"http://b.test:9/end", @"/user-a": withUser(@"A.test"),
                   @"/user-b": withUser(@"b.test"), @"/server": [other.baseUrl stringByAppendingString:@"/end"],
                   @"/port": @"http://a.test:10/end", @"/scheme": [safe.baseUrl stringByAppendingString:@"/end"],
                   @"/name": [NSString stringWithFormat:@"http://localhost%@/end", port], @"/b-twice": @"http://b.test:9/relative", @"/user-a-twice": @"/user-a" };
    _manager.useDNS = YES;
    _manager.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, void (^answer)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) {
        return [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust];
    };
    // All domains have the same node
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSURLComponents *components = [NSURLComponents componentsWithString:url];
        NSString *host = nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = HJTestNodeOfHostInURL(url, &host);
        if ([components.host hasSuffix:@".test"]) node.url = [baseUrl stringByAppendingString:components.path];
        node.host = host;
        return node;
    };
    NSURLSessionConfiguration *client = HJTestCachingConfiguration();
    client.protocolClasses = @[HJTestProtocol.class];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:client];
    NSArray *kept = @[@"/relative", @"/twice", @"/address", @"/password"];
    NSString *localhost = [@"localhost" stringByAppendingString:port], *otherHost = [other.baseUrl substringFromIndex:7], *safeHost = [safe.baseUrl substringFromIndex:8];
    NSDictionary *always = @{ @"/b": @"b.test:9", @"/b-twice": @"b.test:9", @"/server": otherHost, @"/port": @"a.test:10", @"/scheme": safeHost, @"/name": localhost };
    NSDictionary<NSString *, NSDictionary *> *starts = @{
        @"http://a.test:9": @{ @"/a": @"own.test", @"/user-a": @"own.test", @"/user-a-twice": @"own.test", @"/user-b": @"b.test" },
        [@"http://a.test@" stringByAppendingString:ip]: @{ @"/a": @"a.test:9", @"/user-a": @"own.test", @"/user-a-twice": @"own.test", @"/user-b": @"b.test" },
        baseUrl: @{ @"/a": @"a.test:9", @"/user-a": @"A.test", @"/user-a-twice": @"A.test", @"/user-b": @"b.test" },
    };
    for (NSString *start in starts) {
        NSMutableDictionary<NSString *, NSString *> *hosts = [always mutableCopy];
        [hosts addEntriesFromDictionary:starts[start]];
        for (NSString *path in kept) hosts[path] = @"own.test";
        for (NSString *method in @[@"GET", @"POST"]) {
            for (NSString *path in hosts) {
                _manager.sessionConfiguration = HJTestCachingConfiguration();
                NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[start stringByAppendingString:path]]];
                request.HTTPMethod = method;
                [request setValue:@"own.test" forHTTPHeaderField:@"Host"];
                NSString *body = [method isEqualToString:@"POST"] ? @"body" : @"";
                if (body.length) request.HTTPBody = [body dataUsingEncoding:NSUTF8StringEncoding];
                XCTAssertEqualObjects([self load:request in:session].text, ([@[method, hosts[path], @"/end", body] componentsJoinedByString:@" "]), @"%@%@", start, path);
            }
        }
    }
    [session invalidateAndCancel];
    for (HJTestServer *each in @[server, other, safe]) [each stop];
}

/// The DNS has a node for the first request only. Still the Host header of the app must not get to another server.
- (void)testHostOfTheAppIsNotSentToAnotherServerWithoutANode {
    HJTestServer *other = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) { return [HJTestServerResponse text:request.headers[@"host"]]; }];
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:302 body:nil];
        response.headers = @{ @"Location": [request.path isEqualToString:@"/move"] ? @"/away" : [other.baseUrl stringByAppendingString:@"/end"] };
        return response;
    }];
    __block HJDNSNode *node = [HJDNSNode new];
    node.url = [server.baseUrl stringByAppendingString:@"/move"];
    _manager.useDNS = YES;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) { return [url hasSuffix:@"/move"] ? node : nil; };
    _manager.sessionConfiguration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:node.url]];
    [request setValue:@"own.test" forHTTPHeaderField:@"Host"];
    XCTAssertEqualObjects([self load:request in:_session].text, [other.baseUrl substringFromIndex:7]);
    XCTAssertEqualObjects([server.requests valueForKeyPath:@"headers.host"], (@[@"own.test", @"own.test"]));
    [server stop];
    [other stop];
}

/// All of them are redirected to the same URL, each with its own Host header
- (void)testRedirectWithTheHostOfTheAppIsNotCached {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:request.headers[@"host"]];
        response.headers = @{ @"Content-Type": @"text/plain", @"Cache-Control": @"max-age=600", @"Location": @"/end" };
        if ([request.path isEqualToString:@"/move"]) response.statusCode = 302;
        return response;
    }];
    NSString *ip = [server.baseUrl substringFromIndex:7], *baseUrl = server.baseUrl;
    _manager.useDNS = YES;
    for (NSString *start in @[@"http://a.test:9", [@"http://a.test@" stringByAppendingString:ip], baseUrl]) {
        for (NSNumber *isShared in @[@NO, @YES]) {
            for (NSNumber *policy in @[@(NSURLRequestUseProtocolCachePolicy), @(NSURLRequestReturnCacheDataElseLoad)]) {
                _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
                    NSString *host = nil;
                    HJDNSNode *node = [HJDNSNode new];
                    node.url = HJTestNodeOfHostInURL(url, &host);
                    if ([start hasSuffix:@":9"]) node.url = [baseUrl stringByAppendingString:[NSURL URLWithString:url].path];
                    node.host = host;
                    return node;
                };
                NSURLSessionConfiguration *client = HJTestCachingConfiguration(), *own = HJTestCachingConfiguration();
                // One that the system asks, unlike its own, also if both sessions have it
                client.URLCache = [[HJTestURLCacheSubclass alloc] initWithMemoryCapacity:10 << 20 diskCapacity:0 diskPath:nil];
                if (isShared.boolValue) own.URLCache = client.URLCache;
                client.protocolClasses = @[HJTestProtocol.class];
                _manager.sessionConfiguration = own;
                NSURLSession *session = [NSURLSession sessionWithConfiguration:client];
                for (NSString *host in @[@"one.test", @"two.test", @"", @"one.test"]) {
                    // The system stores for the client what the protocol delivers, and the address itself is not kept apart from that
                    if (host.length == 0 && isShared.boolValue && start == baseUrl) continue;
                    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[start stringByAppendingString:@"/move"]]];
                    request.cachePolicy = policy.unsignedIntegerValue;
                    if (host.length) [request setValue:host forHTTPHeaderField:@"Host"];
                    NSString *expected = host.length ? host : [start hasSuffix:@":9"] ? @"a.test:9" : start == baseUrl ? ip : @"a.test";
                    XCTAssertEqualObjects([self load:request in:session].text, expected, @"%@ %@ %@", start, isShared, policy);
                    [NSThread sleepForTimeInterval:0.05];
                }
                [session invalidateAndCancel];
            }
        }
    }
    [server stop];
}

/// Before: the error for a refused redirect came right after the redirect. If the client had followed already, but had not stopped the
/// protocol yet, the request failed as cancelled.
- (void)testRedirectWithABusyThread {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:request.path];
        NSString *location = @{ @"/one": @"/end", @"/two": @"/one" }[request.path];
        if (location) {
            response.statusCode = 302;
            response.headers = @{ @"Location": location };
        }
        return response;
    }];
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.protocolClasses = @[HJTestBusyProtocol.class];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];
    // The second one is longer than the protocol waits
    for (NSNumber *time in @[@0.03, @0.25]) {
        HJTestBusyTime = time.doubleValue;
        for (NSString *path in @[@"/one", @"/two"]) {
            HJTestResult *result = [self load:[NSURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:path]]] in:session];
            XCTAssertNil(result.error, @"%@ %@", path, time);
            XCTAssertEqualObjects(result.text, @"/end", @"%@ %@", path, time);
        }
    }
    [session invalidateAndCancel];
    [server stop];
}

/// The client follows just when the error is due
- (void)testRedirectThatIsFollowedLate {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        // The second one leads to the same URL
        HJTestServerResponse *response = [HJTestServerResponse text:@"end"];
        if ([request.path isEqualToString:@"/end"] || request.headers[@"cookie"]) return response;
        response.statusCode = 302;
        response.headers = @{ @"Location": [request.path isEqualToString:@"/same"] ? @"/same" : @"/end", @"Set-Cookie": @"seen=1" };
        return response;
    }];
    for (NSString *path in @[@"/move", @"/same"]) {
        _manager.sessionConfiguration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        HJTestLateDelegate *delegate = [HJTestLateDelegate new];
        delegate.done = [self expectationWithDescription:path];
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        configuration.protocolClasses = @[HJTestLateProtocol.class];
        NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration delegate:delegate delegateQueue:nil];
        [[session dataTaskWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:path]]] resume];
        [self waitForExpectations:@[delegate.done] timeout:30];
        XCTAssertNil(delegate.error, @"%@", path);
        [session invalidateAndCancel];
    }
    HJTestLateProtocol.follow = nil;
    XCTAssertEqual(server.requests.count, 4);
    [server stop];
}

/// The system does not end a task whose redirect was refused, it waits for the protocol
- (void)testRefusedRedirect {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse status:307 body:nil];
        response.headers = @{ @"Location": @"/end" };
        return response;
    }];
    for (NSNumber *delay in @[@0, @0.3]) {  // answers before and after the protocol sends the error
        for (NSString *method in @[@"GET", @"POST"]) {
            HJTestRefusingDelegate *delegate = [HJTestRefusingDelegate new];
            delegate.delay = delay.doubleValue;
            delegate.done = [self expectationWithDescription:method];
            NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
            configuration.protocolClasses = @[HJTestProtocol.class];
            NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration delegate:delegate delegateQueue:nil];
            NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
            request.HTTPMethod = method;
            if ([method isEqualToString:@"POST"]) request.HTTPBody = [@"body" dataUsingEncoding:NSUTF8StringEncoding];
            [[session dataTaskWithRequest:request] resume];
            [self waitForExpectations:@[delegate.done] timeout:10];
            [NSThread sleepForTimeInterval:0.3];  // would be told twice
            XCTAssertEqualObjects(delegate.events, (@[@"redirect", @"NSCocoaErrorDomain 3072"]), @"%@ %@", method, delay);
            [session invalidateAndCancel];
        }
    }
    XCTAssertEqual(server.requests.count, 4);
    [server stop];
}

/// The certificate is checked for the Host header, for the next request as for the first one
- (void)testRedirectKeepsTheDomainOfTheCertificate {
    HJTestServer *server = [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:request.headers[@"host"]];
        response.headers = @{ @"Connection": @"close", @"Location": @"/end" };
        if ([request.path isEqualToString:@"/move"]) response.statusCode = 302;
        return response;
    }];
    NSString *baseUrl = server.baseUrl;
    _manager.useDNS = YES;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = [baseUrl stringByAppendingString:[NSURL URLWithString:url].path];
        node.host = @"a.test";
        return node;
    };
    for (NSString *own in @[@"", @"own.test"]) {
        NSString *host = own.length ? own : @"a.test";
        NSMutableArray *domains = [NSMutableArray array];
        _manager.sessionConfiguration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        _manager.sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge, void (^answer)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) {
            // What the check of the library goes by
            @synchronized (domains) { [domains addObject:[task.originalRequest valueForHTTPHeaderField:@"Host"] ?: @""]; }
            return [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust];
        };
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://a.test/move"]];
        if (own.length) [request setValue:own forHTTPHeaderField:@"Host"];
        XCTAssertEqualObjects([self load:request in:_session].text, host);
        XCTAssertEqualObjects(domains, (@[host, host]));
    }
    [server stop];
}

/// The task of the client has the URL of the node, and its policy. The system stores the answer as for any other protocol.
- (void)testTaskOfTheClientWithANode {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:request.headers[@"host"]];
        response.headers = @{ @"Content-Type": @"text/plain", @"Cache-Control": @"max-age=600" };
        return response;
    }];
    [self useNode:server.baseUrl];
    NSURL *nodeURL = [NSURL URLWithString:[server.baseUrl stringByAppendingString:@"/me"]];
    NSURLRequest *nodeRequest = [NSURLRequest requestWithURL:nodeURL];
    for (NSNumber *isShared in @[@NO, @YES]) {
        NSURLSessionConfiguration *client = HJTestCachingConfiguration();
        client.protocolClasses = @[HJTestProtocol.class];
        NSURLSessionConfiguration *own = HJTestCachingConfiguration();
        if (isShared.boolValue) own.URLCache = client.URLCache;
        _manager.sessionConfiguration = own;
        HJTestCacheDelegate *delegate = [HJTestCacheDelegate new];
        NSURLSession *session = [NSURLSession sessionWithConfiguration:client delegate:delegate delegateQueue:nil];
        for (NSNumber *policy in @[@(NSURLRequestUseProtocolCachePolicy), @(NSURLRequestReturnCacheDataElseLoad), @(NSURLRequestReturnCacheDataDontLoad)]) {
            for (NSString *host in @[@"a.test", @"b.test", @"a.test"]) {
                NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://%@/me", host]]];
                request.cachePolicy = policy.unsignedIntegerValue;
                BOOL isLoaded = policy.unsignedIntegerValue != NSURLRequestReturnCacheDataDontLoad;
                NSString *name = [NSString stringWithFormat:@"%@ %@ %@", isShared, policy, host];
                NSUInteger count = server.requests.count;
                delegate.done = [self expectationWithDescription:name];
                NSURLSessionTask *task = [session dataTaskWithRequest:request];
                [task resume];
                [self waitForExpectations:@[delegate.done] timeout:10];
                [NSThread sleepForTimeInterval:0.1];
                // Before: the original one
                XCTAssertEqualObjects(task.currentRequest.URL, nodeURL, @"%@", name);
                XCTAssertEqual(task.currentRequest.cachePolicy, request.cachePolicy, @"%@", name);
                XCTAssertEqualObjects(task.originalRequest.URL, request.URL, @"%@", name);
                XCTAssertEqual(server.requests.count, count + isLoaded, @"%@", name);
                XCTAssertEqual(delegate.proposed, isLoaded, @"%@", name);
                if (isLoaded) XCTAssertEqualObjects(delegate.text, host, @"%@", name);
                else XCTAssertEqual(delegate.error.code, NSURLErrorResourceUnavailable, @"%@ %@", name, delegate.text);
            }
        }
        XCTAssertNotNil([client.URLCache cachedResponseForRequest:nodeRequest]);
        if (!isShared.boolValue) XCTAssertNil([own.URLCache cachedResponseForRequest:nodeRequest]);
        
        // The app decides
        [client.URLCache removeAllCachedResponses];
        delegate.isRefused = YES;
        delegate.done = [self expectationWithDescription:@"refused"];
        [[session dataTaskWithURL:[NSURL URLWithString:@"http://a.test/me"]] resume];
        [self waitForExpectations:@[delegate.done] timeout:10];
        [NSThread sleepForTimeInterval:0.3];
        XCTAssertNil([client.URLCache cachedResponseForRequest:nodeRequest]);
        [session invalidateAndCancel];
    }
}

/// Tells what was asked for. A path that ends with /relative leads to "next".
- (HJTestServer *)serverForCopies {
    return [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:[NSString stringWithFormat:@"%@ %@?%@ cookie=%@", request.headers[@"host"],
                                                                     request.path, request.query ?: @"", request.headers[@"cookie"] ?: @""]];
        if ([request.path hasSuffix:@"/relative"]) {
            response.statusCode = 302;
            response.headers = @{ @"Location": @"next" };
        }
        return response;
    }];
}

/// The app copies the currentRequest of a task, changes its URL and sends it. Before: it got the old page.
- (void)testChangedCopyOfTheCurrentRequest {
    HJTestServer *server = [self serverForCopies], *other = [self serverForCopies];
    [self useNode:server.baseUrl];
    NSMutableArray<NSString *> *asked = [NSMutableArray array];
    HJDNSNodeBlock block = _manager.dnsNodeBlock;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        @synchronized (asked) { [asked addObject:url]; }
        return block(url);
    };
    NSURLSessionConfiguration *own = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    for (NSString *host in @[@"a.test", @"b.test"]) {
        for (NSString *path in @[@"/", @"/dir"]) {
            [own.HTTPCookieStorage setCookie:[NSHTTPCookie cookieWithProperties:@{
                NSHTTPCookieName: [path isEqualToString:@"/"] ? @"root" : @"dir", NSHTTPCookieValue: host, NSHTTPCookieDomain: host, NSHTTPCookiePath: path }]];
        }
    }
    _manager.sessionConfiguration = own;
    NSURLRequest *current = [self currentRequestAfter:[NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/page1"]]];
    NSString *node = server.baseUrl, *otherHost = [other.baseUrl substringFromIndex:7];
    XCTAssertEqualObjects(current.URL.absoluteString, [node stringByAppendingString:@"/page1"]);
    
    // The URL, what arrives, and what the DNS is asked
    NSArray *cases = @[
        @[[node stringByAppendingString:@"/page1"], @"a.test /page1? cookie=root=a.test", @[]],
        @[[node stringByAppendingString:@"/page1?p=2"], @"a.test /page1?p=2 cookie=root=a.test", @[]],
        @[[node stringByAppendingString:@"/dir/page2"], @"a.test /dir/page2? cookie=dir=a.test; root=a.test", @[]],
        @[[node stringByAppendingString:@"/dir/relative"], @"a.test /dir/next? cookie=dir=a.test; root=a.test", @[@"http://a.test/dir/next"]],
        @[@"http://a.test/page2", @"a.test /page2? cookie=root=a.test", @[@"http://a.test/page2"]],
        @[@"http://b.test/dir/page3", @"b.test /dir/page3? cookie=dir=b.test; root=b.test", @[@"http://b.test/dir/page3"]],
        @[[other.baseUrl stringByAppendingString:@"/page4"], [otherHost stringByAppendingString:@" /page4? cookie="], @[[other.baseUrl stringByAppendingString:@"/page4"]]],
    ];
    for (NSArray *one in cases) {
        NSMutableURLRequest *copy = [current mutableCopy];
        copy.URL = [NSURL URLWithString:one[0]];
        @synchronized (asked) { [asked removeAllObjects]; }
        HJTestResult *result = [self load:copy in:_session];
        XCTAssertEqualObjects(result.text, one[1], @"%@ %@", one[0], result.error);
        @synchronized (asked) { XCTAssertEqualObjects(asked, one[2], @"%@", one[0]); }
    }
    
    // A copy of a copy
    NSMutableURLRequest *copy = [current mutableCopy];
    copy.URL = [NSURL URLWithString:[node stringByAppendingString:@"/dir/page2"]];
    copy = [[self currentRequestAfter:copy] mutableCopy];
    copy.URL = [NSURL URLWithString:@"http://b.test/page5"];
    XCTAssertEqualObjects([self load:copy in:_session].text, @"b.test /page5? cookie=root=b.test");
}

- (void)testCopyKeepsTheHeadersOfTheApp {
    HJTestServer *server = [self serverForCopies], *other = [self serverForCopies];
    [self useNode:server.baseUrl];
    _manager.sessionConfiguration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/page1"]];
    [request setValue:@"mine=1" forHTTPHeaderField:@"Cookie"];
    NSURLRequest *current = [self currentRequestAfter:request];
    [request setValue:@"own.test" forHTTPHeaderField:@"Host"];
    NSURLRequest *withHost = [self currentRequestAfter:request];
    for (NSString *base in @[server.baseUrl, @"http://a.test", @"http://b.test", other.baseUrl]) {
        NSURL *URL = [NSURL URLWithString:[base stringByAppendingString:@"/page2"]];
        NSMutableURLRequest *copy = [current mutableCopy];
        copy.URL = URL;
        XCTAssertTrue([[self load:copy in:_session].text hasSuffix:@"cookie=mine=1"], @"%@", base);
        [copy setValue:@"mine=2" forHTTPHeaderField:@"Cookie"];
        XCTAssertTrue([[self load:copy in:_session].text hasSuffix:@"cookie=mine=2"], @"%@", base);
        [copy setValue:@"new.test" forHTTPHeaderField:@"Host"];
        XCTAssertEqualObjects([self load:copy in:_session].text, @"new.test /page2? cookie=mine=2", @"%@", base);
        copy = [withHost mutableCopy];
        copy.URL = URL;
        XCTAssertEqualObjects([self load:copy in:_session].text, @"own.test /page2? cookie=mine=1", @"%@", base);
    }
}

/// The timeout of a request with a body is replaced for the system, and the one of the app is kept with the request
- (void)testCopyKeepsTheTimeout {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/x"]];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [NSData dataWithBytes:"x" length:1];
    request.timeoutInterval = 5;
    NSURLRequest *first = [HJTestProtocol canonicalRequestForRequest:request];
    NSURLRequest *second = [HJTestProtocol canonicalRequestForRequest:first];
    XCTAssertEqual(second.timeoutInterval, first.timeoutInterval);
    XCTAssertEqualObjects([NSURLProtocol propertyForKey:@"com.hj.timeout.HJURLProtocol" inRequest:second], @5);
    NSMutableURLRequest *withoutBody = [first mutableCopy];
    withoutBody.HTTPMethod = @"GET";
    withoutBody.HTTPBody = nil;
    XCTAssertEqual([HJTestProtocol canonicalRequestForRequest:withoutBody].timeoutInterval, 5);
}

- (NSURLRequest *)currentRequestAfter:(NSURLRequest *)request {
    XCTestExpectation *done = [self expectationWithDescription:request.URL.absoluteString];
    NSURLSessionTask *task = [_session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        XCTAssertNil(error);
        [done fulfill];
    }];
    [task resume];
    [self waitForExpectations:@[done] timeout:30];
    return task.currentRequest;
}

- (void)testUnusableNode {
    HJTestServer *server = [self echoServer];
    _manager.useDNS = YES;
    for (NSString *address in @[@"http://[", @"", @"127.0.0.1", @"not a url", @"http://bad host/x", @"ftp://127.0.0.1/x", @"http:///x"]) {
        _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            HJDNSNode *node = [HJDNSNode new];
            node.url = address;
            node.host = @"a.test";
            return node;
        };
        HJTestResult *result = [self get:[server.baseUrl stringByAppendingString:@"/x"]];
        XCTAssertEqualObjects(result.text, @"/x", @"%@ %@", address, result.error);
        XCTAssertNotEqualObjects(server.requests.lastObject.headers[@"host"], @"a.test", @"%@", address);
    }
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

/// [M1] Cache-Control lookup must be case-insensitive and non-GET/HEAD must not be cached.
- (void)testCacheStoragePolicyCaseInsensitiveAndMethodRestricted {
    NSMutableURLRequest *http = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test"]];
    NSHTTPURLResponse *lowercaseResp = [[NSHTTPURLResponse alloc] initWithURL:http.URL statusCode:200 HTTPVersion:nil
                                                                 headerFields:@{ @"cache-control": @"no-store" }];
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(http, lowercaseResp), NSURLCacheStorageNotAllowed);

    NSMutableURLRequest *lowercaseReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test"]];
    [lowercaseReq setValue:@"no-store" forHTTPHeaderField:@"cache-control"];
    NSHTTPURLResponse *okResp = [[NSHTTPURLResponse alloc] initWithURL:http.URL statusCode:200 HTTPVersion:nil headerFields:nil];
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(lowercaseReq, okResp), NSURLCacheStorageNotAllowed);

    NSMutableURLRequest *postReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test"]];
    postReq.HTTPMethod = @"POST";
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(postReq, okResp), NSURLCacheStorageNotAllowed);

    NSMutableURLRequest *headReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test"]];
    headReq.HTTPMethod = @"HEAD";
    XCTAssertEqual(HJCacheStoragePolicyForRequestAndResponse(headReq, okResp), NSURLCacheStorageAllowed);
}

/// [M3] HJReadBodyStream must enforce the 10 MiB limit and return nil when exceeded.
- (void)testReadBodyStreamEnforcesTenMiBLimit {
    NSData *overLimit = [NSMutableData dataWithLength:10 * 1024 * 1024 + 1];
    NSInputStream *stream = [NSInputStream inputStreamWithData:overLimit];
    NSData *result = HJReadBodyStream(stream, ^BOOL { return NO; }, nil);
    XCTAssertNil(result);
    XCTAssertEqual(stream.streamStatus, NSStreamStatusClosed);
}

/// [H3] HTTPDNS IP rewrite in HJURLProtocol must isolate cookies by logical domain, not IP.
- (void)testHTTPDNSCookieIsolationBetweenDomainsOnSameIP {
    HJTestServer *server = [HJTestServer serverWithHandler:^HJTestServerResponse *(HJTestServerRequest *request) {
        if ([request.path isEqualToString:@"/login"]) {
            HJTestServerResponse *resp = [HJTestServerResponse text:@"ok"];
            resp.headers = @{ @"Set-Cookie": @"sid=alpha; Path=/" };
            return resp;
        }
        return [HJTestServerResponse text:request.headers[@"cookie"] ?: @""];
    }];
    NSString *base = server.baseUrl;
    _manager.useDNS = YES;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        NSURL *u = [NSURL URLWithString:url];
        if (![u.host isEqualToString:@"alpha.test"] && ![u.host isEqualToString:@"beta.test"]) return nil;
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:[NSString stringWithFormat:@"http://%@", u.host] withString:base];
        node.host = u.host;
        return node;
    };
    NSURLSessionConfiguration *innerCfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    _manager.sessionConfiguration = innerCfg;

    XCTAssertEqualObjects([self get:@"http://alpha.test/login"].text, @"ok");
    XCTAssertTrue([[self get:@"http://alpha.test/check"].text containsString:@"sid=alpha"]);
    XCTAssertFalse([[self get:@"http://beta.test/check"].text containsString:@"sid=alpha"], @"cookie leaked across domains on same IP");
    XCTAssertEqual([innerCfg.HTTPCookieStorage cookiesForURL:[NSURL URLWithString:base]].count, 0U, @"cookie stored under IP address");
    [server stop];
}

/// [H5] Challenge received after stopLoading must immediately cancel without hanging; stopLoading cancels pending challenge synchronously.
- (void)testChallengeAfterStopLoadingCancelsImmediately {
    NSURLRequest *req = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://a.test/"]];
    HJTestProtocol *protocol = [[HJTestProtocol alloc] initWithRequest:req cachedResponse:nil client:nil];
    [protocol setValue:[NSThread currentThread] forKey:@"clientThread"];
    [protocol setValue:@[NSDefaultRunLoopMode] forKey:@"modes"];
    [protocol stopLoading];

    NSURLProtectionSpace *space = [[NSURLProtectionSpace alloc] initWithHost:@"a.test" port:443 protocol:NSURLProtectionSpaceHTTPS
                                                                       realm:nil authenticationMethod:NSURLAuthenticationMethodServerTrust];
    NSURLAuthenticationChallenge *challenge = [[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:space
                                                                                         proposedCredential:nil
                                                                                       previousFailureCount:0
                                                                                            failureResponse:nil
                                                                                                      error:nil
                                                                                                     sender:(id)self];
    __block BOOL called = NO;
    __block NSURLSessionAuthChallengeDisposition gotDisp = NSURLSessionAuthChallengePerformDefaultHandling;
    [(id<NSURLSessionTaskDelegate>)protocol URLSession:NSURLSession.sharedSession
                                                  task:[NSURLSession.sharedSession dataTaskWithRequest:req]
                                   didReceiveChallenge:challenge
                                     completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
        called = YES;
        gotDisp = disposition;
    }];
    XCTAssertTrue(called, @"completionHandler must be called immediately when stopped");
    XCTAssertEqual(gotDisp, NSURLSessionAuthChallengeCancelAuthenticationChallenge);
}

/// [H6] willPerformHTTPRedirection: must always invoke completionHandler(nil), and callbacks after stop/end must be guarded.
- (void)testRedirectAlwaysCallsCompletionHandlerAndGuardsPostEndCallbacks {
    NSURL *url = [NSURL URLWithString:@"http://a.test/start"];
    NSURL *next = [NSURL URLWithString:@"http://a.test/next"];
    HJTestProtocol *protocol = [[HJTestProtocol alloc] initWithRequest:[NSURLRequest requestWithURL:url] cachedResponse:nil client:nil];
    [protocol setValue:[NSThread currentThread] forKey:@"clientThread"];
    [protocol setValue:@[NSDefaultRunLoopMode] forKey:@"modes"];
    NSHTTPURLResponse *resp = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:302 HTTPVersion:@"HTTP/1.1"
                                                        headerFields:@{ @"Location": next.absoluteString }];
    NSURLSessionDataTask *fakeTask = [NSURLSession.sharedSession dataTaskWithURL:url];
    __block BOOL redirectCalled = NO;
    __block NSURLRequest *redirectResult = (id)NSNull.null;
    [(id<NSURLSessionTaskDelegate>)protocol URLSession:NSURLSession.sharedSession
                                                  task:fakeTask
                            willPerformHTTPRedirection:resp
                                            newRequest:[NSURLRequest requestWithURL:next]
                                     completionHandler:^(NSURLRequest *r) {
        redirectCalled = YES;
        redirectResult = r;
    }];
    XCTAssertTrue(redirectCalled);
    XCTAssertNil(redirectResult);

    // After ended, didReceiveResponse: must cancel and willCacheResponse: must pass nil.
    __block NSURLSessionResponseDisposition respDisp = NSURLSessionResponseAllow;
    [(id<NSURLSessionDataDelegate>)protocol URLSession:NSURLSession.sharedSession
                                              dataTask:fakeTask
                                    didReceiveResponse:resp
                                     completionHandler:^(NSURLSessionResponseDisposition disposition) {
        respDisp = disposition;
    }];
    XCTAssertEqual(respDisp, NSURLSessionResponseCancel);

    __block NSCachedURLResponse *cached = (id)NSNull.null;
    [(id<NSURLSessionDataDelegate>)protocol URLSession:NSURLSession.sharedSession
                                              dataTask:fakeTask
                                     willCacheResponse:[[NSCachedURLResponse alloc] initWithResponse:resp data:[NSData data]]
                                     completionHandler:^(NSCachedURLResponse *c) {
        cached = c;
    }];
    XCTAssertNil(cached);
}

/// [M8] Each subclass has a session of its own: the requests of one are not offered to another.
- (void)testMultipleProtocolSubclassesCoexist {
    HJTestServer *server = [self echoServer];
    NSURLSession *asking = [self sessionWithProtocol:HJTestAskingProtocol.class];
    NSURLSession *other = [self sessionWithProtocol:HJTestProtocol2.class];
    // Again after the sessions were replaced, and in the other order
    for (NSArray<NSURLSession *> *sessions in @[@[asking, other], @[other, asking]]) {
        _manager.sessionConfiguration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        [HJTestAskingProtocol takeAskedPaths];
        for (NSURLSession *session in sessions) {
            NSString *path = session == asking ? @"/asking" : @"/other";
            NSURL *url = [NSURL URLWithString:[server.baseUrl stringByAppendingString:path]];
            XCTAssertEqualObjects([self load:[NSURLRequest requestWithURL:url] in:session].text, path);
        }
        XCTAssertEqualObjects([HJTestAskingProtocol takeAskedPaths], [NSSet setWithObject:@"/asking"]);
    }
    [asking invalidateAndCancel];
    [other invalidateAndCancel];
    [server stop];
}

/// A POST with this body and an unknown length. Runs the block once it is being read, and returns the error.
- (NSError *)postBody:(NSInputStream *)stream timeout:(NSTimeInterval)timeout whenReading:(void (^)(NSURLSessionTask *task))block {
    HJTestServer *server = [self echoServer];
    NSMutableURLRequest *post = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:server.baseUrl]];
    post.HTTPMethod = @"POST";
    post.HTTPBodyStream = stream;
    post.timeoutInterval = timeout;
    XCTestExpectation *ended = [self expectationWithDescription:@"post"];
    __block NSError *error = nil;
    NSURLSessionTask *task = [_session dataTaskWithRequest:post completionHandler:^(NSData *data, NSURLResponse *response, NSError *postError) {
        error = postError;
        [ended fulfill];
    }];
    [task resume];
    block(task);
    [self waitForExpectations:@[ended] timeout:20];
    [server stop];
    return error;
}

- (BOOL)waitForStatusClosed:(NSInputStream *)stream {
    for (int i = 0; i < 1000 && stream.streamStatus != NSStreamStatusClosed; i++) [NSThread sleepForTimeInterval:0.01];
    return stream.streamStatus == NSStreamStatusClosed;
}

/// [M3] Before: it was closed on the thread of the client, in the middle of a read. An app crashed, for example with
/// HJUploadInputStream.
- (void)testBodyIsClosedByTheThreadThatReadsIt {
    [_session invalidateAndCancel];
    _session = [self sessionWithProtocol:HJTestStoppingProtocol.class];
    for (NSNumber *cancel in @[@YES, @NO]) {
        dispatch_semaphore_t stopped = HJTestStoppingProtocol.stopped = dispatch_semaphore_create(0);
        HJPausedStream *stream = [HJPausedStream new];
        NSError *error = [self postBody:stream timeout:cancel.boolValue ? 60 : 1 whenReading:^(NSURLSessionTask *task) {
            XCTAssertEqual(dispatch_semaphore_wait(stream.reading, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)), 0);
            if (cancel.boolValue) [task cancel];
        }];
        // Reported although the read still waits
        XCTAssertEqual(error.code, cancel.boolValue ? NSURLErrorCancelled : NSURLErrorTimedOut);
        // A cancelled task can be reported before -stopLoading. A read that ends in between is followed by another one.
        XCTAssertEqual(dispatch_semaphore_wait(stopped, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)), 0);
        XCTAssertEqual(stream.closes, 0, @"in the middle of a read");
        dispatch_semaphore_signal(stream.proceed);
        XCTAssertTrue([self waitForStatusClosed:stream]);
        XCTAssertEqual(stream.closes, 1);
        XCTAssertEqual(stream.reads, 1);
        XCTAssertEqual(stream.closingThread, stream.readingThread);
    }
}

/// [M3] The thread that waits for a stream without data ends, although nobody writes to the stream or closes it
- (void)testBodyWithoutDataIsClosed {
    for (NSNumber *cancel in @[@YES, @NO]) {
        NSInputStream *input;
        NSOutputStream *output;
        [NSStream getBoundStreamsWithBufferSize:4096 inputStream:&input outputStream:&output];
        [output open];
        NSError *error = [self postBody:input timeout:cancel.boolValue ? 60 : 1 whenReading:^(NSURLSessionTask *task) {
            for (int i = 0; i < 1000 && input.streamStatus != NSStreamStatusOpen; i++) [NSThread sleepForTimeInterval:0.01];
            if (cancel.boolValue) [task cancel];
        }];
        XCTAssertEqual(error.code, cancel.boolValue ? NSURLErrorCancelled : NSURLErrorTimedOut);
        XCTAssertTrue([self waitForStatusClosed:input]);
        [output close];
    }
}

/// Some streams say that they have no data when they are at their end
- (void)testEndOfEmptyBodies {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    XCTAssertTrue([[NSData data] writeToFile:path atomically:NO]);
    HJPausedStream *own = [HJPausedStream new];
    own.isEmpty = YES;
    for (NSInputStream *stream in @[[NSInputStream inputStreamWithData:[NSData data]], [NSInputStream inputStreamWithFileAtPath:path], own]) {
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:5];
        XCTAssertEqualObjects(HJReadBodyStream(stream, ^BOOL { return limit.timeIntervalSinceNow < 0; }, nil), [NSData data], @"%@", stream);
        XCTAssertEqual(stream.streamStatus, NSStreamStatusClosed);
    }
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

/// A Secure cookie must not go over http because the address was https before DNS. The rest is as without DNS.
- (void)testCookiesFollowTheSchemeThatIsUsedWithDNS {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:request.headers[@"cookie"] ?: @""];
        if ([request.path isEqualToString:@"/set"]) response.headers = @{ @"Set-Cookie": @"new=1; Path=/, newsafe=1; Path=/; Secure" };
        return response;
    }];
    NSString *address = server.baseUrl;
    NSMutableArray<NSSet *> *stored = [NSMutableArray array];
    for (NSString *base in @[@"https://alpha.test", address]) {
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        _manager.useDNS = YES;
        _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
            if ([url hasPrefix:address]) return nil;
            HJDNSNode *node = [HJDNSNode new];
            node.url = [url stringByReplacingOccurrencesOfString:base withString:address];
            node.host = [NSURL URLWithString:url].host;
            return node;
        };
        _manager.sessionConfiguration = configuration;
        NSURL *https = [NSURL URLWithString:[NSString stringWithFormat:@"https://%@/", [NSURL URLWithString:base].host]];
        [configuration.HTTPCookieStorage setCookies:[NSHTTPCookie cookiesWithResponseHeaderFields:@{ @"Set-Cookie": @"safe=1; Path=/; Secure, plain=1; Path=/" } forURL:https]
                                             forURL:https mainDocumentURL:nil];
        XCTAssertEqualObjects([self get:[base stringByAppendingString:@"/check"]].text, @"plain=1", @"%@", base);
        [self get:[base stringByAppendingString:@"/set"]];
        NSMutableSet *names = [NSMutableSet set];
        for (NSHTTPCookie *cookie in configuration.HTTPCookieStorage.cookies) [names addObject:cookie.name];
        [stored addObject:names];
    }
    XCTAssertEqualObjects(stored[0], stored[1]);
    XCTAssertTrue([stored[0] containsObject:@"new"]);
    [server stop];
}

/// The other way round: the address of the node is https
- (void)testCookieURLHasTheSchemeOfTheNode {
    for (NSArray<NSString *> *schemes in @[@[@"http", @"https"], @[@"https", @"http"], @[@"https", @"https"]]) {
        NSURL *original = [NSURL URLWithString:[schemes[0] stringByAppendingString:@"://alpha.test/a?b=c"]];
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[schemes[1] stringByAppendingString:@"://203.0.113.1/a?b=c"]]];
        XCTAssertTrue(HJDNSCookieMarkRequest(request, original));
        XCTAssertEqualObjects(HJDNSCookieLogicalURLForRequest(request).absoluteString, [schemes[1] stringByAppendingString:@"://alpha.test/a?b=c"]);
    }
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
/// Of the same size with the Thread Sanitizer: smaller ones are read into memory and take another way.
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
        // The second one has the same size with the Thread Sanitizer: only more than 10 MiB are not read into memory
        for (NSNumber *length in @[@(HJTestLength(1 << 20, 50000)), @(11 << 20)]) {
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
            request.HTTPBody = [NSMutableData dataWithLength:length.unsignedIntegerValue];
            HJTestResult *result = [self load:request in:_session];
            if (length.integerValue < 11 << 20) XCTAssertEqualObjects(result.text, length.stringValue, @"%@ %@", method, result.error);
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

/// [N-L3] undoDNSInRedirectRequest:from: must compare scheme and host case-insensitively with nil protection.
- (void)testRedirectUndoDNSCaseInsensitiveSchemeAndHost {
    HJTestServer *server = [self echoServer];
    HJDNSNode *node = [HJDNSNode new];
    node.url = [NSString stringWithFormat:@"http://localhost:%u/start", server.port];
    node.host = @"a.test";
    _manager.useDNS = YES;
    _manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        return [url containsString:@"a.test"] ? node : nil;
    };
    NSURLRequest *canonical = [HJTestProtocol canonicalRequestForRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"http://a.test/start"]]];
    XCTAssertEqualObjects(canonical.URL.host, @"localhost");

    HJTestProtocol *protocol = [[HJTestProtocol alloc] initWithRequest:canonical cachedResponse:nil client:(id<NSURLProtocolClient>)self];
    NSMutableURLRequest *redirect = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"HTTP://LOCALHOST:%u/next", server.port]]];
    SEL undoSel = NSSelectorFromString(@"undoDNSInRedirectRequest:from:");
    XCTAssertTrue([protocol respondsToSelector:undoSel]);
    ((void (*)(id, SEL, NSMutableURLRequest *, NSURLRequest *))[protocol methodForSelector:undoSel])(protocol, undoSel, redirect, canonical);
    XCTAssertEqualObjects(redirect.URL.host, @"a.test");
    XCTAssertEqualObjects(redirect.URL.path, @"/next");

    // Nil host / scheme must not crash or rewrite
    NSMutableURLRequest *nilHostRedirect = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]];
    ((void (*)(id, SEL, NSMutableURLRequest *, NSURLRequest *))[protocol methodForSelector:undoSel])(protocol, undoSel, nilHostRedirect, canonical);
    XCTAssertEqualObjects(nilHostRedirect.URL.absoluteString, @"about:blank");
}

/// [N-L7] Custom scheme and HTTP host namespaces must not collide (myapp:// vs http://myapp/).
- (void)testCustomSchemeAndHTTPHostNamespacesDoNotCollide {
    SEL schemeSel = @selector(answerMyself);
    SEL hostSel = @selector(answerWithBody);
    [HJCustomScheme registerScheme:@"myapp://" selector:schemeSel];
    XCTAssertTrue([HJCustomScheme containsScheme:@"myapp://a"]);
    XCTAssertTrue([HJCustomScheme containsScheme:@"myapp"]);
    XCTAssertFalse([HJCustomScheme containsScheme:@"http://myapp/a"]);
    XCTAssertFalse([HJCustomScheme containsScheme:@"https://myapp/a"]);

    [HJCustomScheme registerScheme:@"http://myapp/" selector:hostSel];
    XCTAssertEqual([HJCustomScheme objectSchemeForKey:@"myapp://a"].selector, schemeSel);
    XCTAssertEqual([HJCustomScheme objectSchemeForKey:@"http://myapp/a"].selector, hostSel);

    [HJCustomScheme unregisterScheme:@"myapp"];
    XCTAssertFalse([HJCustomScheme containsScheme:@"myapp://a"]);
    XCTAssertFalse([HJCustomScheme containsScheme:@"myapp"]);
    XCTAssertTrue([HJCustomScheme containsScheme:@"http://myapp/a"]);
    XCTAssertEqual([HJCustomScheme objectSchemeForKey:@"http://myapp/a"].selector, hostSel);

    // Canonical request for myapp:// must not be treated as a registered custom scheme when only http://myapp/ is registered
    NSURLRequest *unregisteredCustom = [NSURLRequest requestWithURL:[NSURL URLWithString:@"MYAPP://Host"]];
    XCTAssertEqualObjects(HJCanonicalRequestForRequest(unregisteredCustom).URL.absoluteString, @"MYAPP://Host");

    [HJCustomScheme unregisterScheme:@"http://myapp/"];
    XCTAssertFalse([HJCustomScheme containsScheme:@"http://myapp/a"]);
}

@end
