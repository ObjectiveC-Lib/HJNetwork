//
//  HJProtocolDelegateTests.m
//  HJNetwork
//
//  Wrong or incomplete input from the app, and who owns the settings. Runs before HJProtocolTests (by name), so that the
//  shared manager does not exist yet in the first test.
//

#import <XCTest/XCTest.h>
#import <pthread/pthread.h>
#import <HJNetwork/HJProtocol.h>
#import <HJNetwork/HJNetworkCommon.h>
#import "HJTestServer.h"

@interface HJInputProtocol : HJURLProtocol
@end
@implementation HJInputProtocol
@end

/// Wants the challenges, but has no method to answer them
@interface HJHalfDelegate : NSObject <HJURLProtocolDelegate>
@property (atomic, assign) int asked;
@end
@implementation HJHalfDelegate
- (BOOL)HJURLProtocol:(HJURLProtocol *)protocol canAuthenticateAgainstProtectionSpace:(NSURLProtectionSpace *)protectionSpace {
    self.asked++;
    return YES;
}
@end

@interface HJProtocolDelegateTests : XCTestCase
@end

@implementation HJProtocolDelegateTests {
    NSURLSession *_session;
}

- (void)setUp {
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.protocolClasses = @[HJInputProtocol.class];
    config.timeoutIntervalForRequest = 8;
    _session = [NSURLSession sessionWithConfiguration:config];
}

- (void)tearDown {
    [_session invalidateAndCancel];
    HJProtocolManager *manager = [HJProtocolManager sharedManager];
    [HJURLProtocol setDelegate:nil];
    manager.sessionAuthenticationChallengeHandler = nil;
    manager.dnsNodeBlock = nil;
    manager.useDNS = NO;
    manager.sessionConfiguration = nil;
    manager.debugLogEnabled = NO;
}

/// The text, or the error
- (id)get:(NSString *)url {
    __block id result = nil;
    XCTestExpectation *done = [self expectationWithDescription:url];
    [[_session dataTaskWithURL:[NSURL URLWithString:url] completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        result = error ?: [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        [done fulfill];
    }] resume];
    [self waitForExpectations:@[done] timeout:30];
    return result;
}

- (HJTestServer *)server:(BOOL)TLS {
    HJTestServerResponse *(^handler)(HJTestServerRequest *) = ^(HJTestServerRequest *request) { return [HJTestServerResponse text:request.path]; };
    return TLS ? [HJTestServer TLSServerWithHandler:handler] : [HJTestServer serverWithHandler:handler];
}

/// Before: the first use of the manager replaced the delegate of the app. And a delegate without the second method crashed.
- (void)testADelegateOfTheApp {
    HJHalfDelegate *delegate = [HJHalfDelegate new];
    [HJURLProtocol setDelegate:delegate];
    [HJProtocolManager registerProtocol:HJInputProtocol.class];
    [HJProtocolManager unregisterProtocol:HJInputProtocol.class];
    HJTestServer *server = [self server:YES];
    XCTAssertTrue([[self get:server.baseUrl] isKindOfClass:NSError.class], @"the system refuses the certificate");
    XCTAssertGreaterThan(delegate.asked, 0);
    XCTAssertEqual(server.requests.count, 0);
}

/// Before: each new manager took over, and the settings of the shared one had no effect any more
- (void)testAnotherManagerDoesNotTakeOver {
    HJTestServer *server = [self server:NO];
    NSString *base = server.baseUrl;
    HJProtocolManager *manager = [HJProtocolManager sharedManager];
    manager.useDNS = YES;
    manager.dnsNodeBlock = ^HJDNSNode *(NSString *url) {
        HJDNSNode *node = [HJDNSNode new];
        node.url = [url stringByReplacingOccurrencesOfString:@"http://a.test" withString:base];
        node.host = @"a.test";
        return node;
    };
    id other = [[(id)HJProtocolManager.class alloc] init];
    XCTAssertEqualObjects([self get:@"http://a.test/x"], @"/x", @"%@", other);
}

/// Before: an exception, or a connection that went on without an answer
- (void)testInvalidAnswersOfTheHandlerRefuse {
    HJTestServer *server = [self server:YES];
    for (id answer in @[@"yes", @(NSURLSessionAuthChallengeUseCredential), @42]) {
        [HJProtocolManager sharedManager].sessionAuthenticationChallengeHandler = ^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *challenge,
                                                                                     void (^completion)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) {
            return answer;
        };
        NSDate *start = [NSDate date];
        XCTAssertTrue([[self get:server.baseUrl] isKindOfClass:NSError.class], @"%@", answer);
        XCTAssertLessThan(-start.timeIntervalSinceNow, 4, @"%@", answer);
    }
    XCTAssertEqual(server.requests.count, 0);
}

/// A scheme the class does not answer itself goes to the system, and its response is not always HTTP
/// Before: an assertion, also in Release
- (void)testResponseThatIsNotHTTP {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"hj.txt"];
    XCTAssertTrue([@"file" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
    [HJProtocolManager registerCustomScheme:@"file" selector:NSSelectorFromString(@"hj_notThere")];
    id result = [self get:[NSURL fileURLWithPath:path].absoluteString];
    [HJProtocolManager unregisterCustomScheme:@"file"];
    XCTAssertEqualObjects(result, @"file");
}

/// Before: an assertion, also in Release
- (void)testOddURLs {
    for (NSString *url in @[@"http:", @"http:/", @"http:///", @"HTTP:x", @"http://?a", @"http:#f", @"https://[::1]", @"http://a.test:80?x#y",
                            @"http://user:pw@A.test", @"http://%00/", @"http://a%ZZ/", @"http:?", @"http://:80", @"https://@", @"http:////x"]) {
        NSURL *value = [NSURL URLWithString:url];
        if (!value) continue;
        NSURLRequest *request = [NSURLRequest requestWithURL:value];
        XCTAssertNotNil([HJInputProtocol canonicalRequestForRequest:request].URL, @"%@", url);
    }
}

/// Before: written to stderr whatever HJNetworkLog said, and each thread was kept forever
- (void)testLog {
    BOOL enabled = HJNetworkLog.enabled;
    NSMutableArray<NSString *> *messages = [NSMutableArray array];
    HJNetworkLog.handler = ^(NSString *message) { @synchronized (messages) { [messages addObject:message]; } };
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://log.test/x"]];
    // Only those of this request: the ones of the tests before can still log that they end
    NSUInteger (^count)(void) = ^{
        @synchronized (messages) {
            return [messages filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF CONTAINS %@", @"log.test"]].count;
        }
    };
    HJProtocolManager *manager = [HJProtocolManager sharedManager];
    HJNetworkLog.enabled = YES;
    [HJInputProtocol canInitWithRequest:request];
    XCTAssertEqual(count(), 0, @"debugLogEnabled is off");
    manager.debugLogEnabled = YES;
    // a thread with a name that is not UTF-8
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [NSThread detachNewThreadWithBlock:^{
        pthread_setname_np("\xff\xfe");
        [HJInputProtocol canInitWithRequest:request];
        dispatch_semaphore_signal(done);
    }];
    XCTAssertEqual(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)), 0);
    XCTAssertEqual(count(), 1);
    HJNetworkLog.enabled = NO;
    [HJInputProtocol canInitWithRequest:request];
    XCTAssertEqual(count(), 1);
    HJNetworkLog.enabled = enabled;
    HJNetworkLog.handler = nil;
}

/// Before: all shared one object, a change for one of them applied to the others
- (void)testConfigurationsAreIndependent {
    NSURLSessionConfiguration *one = [HJProtocolManager configurationWithProtocol:HJInputProtocol.class];
    one.HTTPAdditionalHeaders = @{ @"X-One": @"1" };
    NSURLSessionConfiguration *two = [HJProtocolManager configurationWithProtocol:HJInputProtocol.class];
    XCTAssertNil(two.HTTPAdditionalHeaders);
    XCTAssertEqual(two.protocolClasses.firstObject, HJInputProtocol.class);
    
    // what is set counts, not what happens to the object later
    HJTestServer *server = [self server:NO];
    HJProtocolManager *manager = [HJProtocolManager sharedManager];
    manager.sessionConfiguration = one;
    one.HTTPAdditionalHeaders = @{ @"X-One": @"2" };
    manager.sessionConfiguration.HTTPAdditionalHeaders = @{ @"X-One": @"3" };
    [self get:server.baseUrl];
    XCTAssertEqualObjects(server.requests.lastObject.headers[@"x-one"], @"1");
}

@end
