//
//  HJWebViewInterceptTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <objc/runtime.h>
#import <HJNetwork/HJProtocol.h>
#import <HJNetwork/WKWebView+HTTPIntercept.h>
#import "HJTestConcurrency.h"
#import "HJTestServer.h"

@interface HJWebViewInterceptProtocol : HJURLProtocol
@end
@implementation HJWebViewInterceptProtocol
@end

@interface HJWebViewInterceptTests : XCTestCase <WKNavigationDelegate>
@property (nonatomic, strong) XCTestExpectation *navigation;
@property (nonatomic, strong) NSError *navigationError;
@end

@implementation HJWebViewInterceptTests

- (void)tearDown {
    [WKWebView unregisterHTTPInterceptForScheme:@"http"];
    [WKWebView unregisterHTTPInterceptForScheme:@"https"];
}

/// Replaces the private methods and returns what was called with them while `block` ran, such as "+http"; nil if they are gone
- (NSArray<NSString *> *)webKitCallsDuring:(dispatch_block_t)block {
    Class cls = NSClassFromString(@"WKBrowsingContextController");
    Method add = class_getClassMethod(cls, NSSelectorFromString(@"registerSchemeForCustomProtocol:"));
    Method remove = class_getClassMethod(cls, NSSelectorFromString(@"unregisterSchemeForCustomProtocol:"));
    if (!add || !remove) return nil;
    
    NSMutableArray *calls = [NSMutableArray array];
    IMP oldAdd = method_setImplementation(add, imp_implementationWithBlock(^(id cls, NSString *scheme) {
        @synchronized (calls) { [calls addObject:[@"+" stringByAppendingString:scheme]]; }
    }));
    IMP oldRemove = method_setImplementation(remove, imp_implementationWithBlock(^(id cls, NSString *scheme) {
        @synchronized (calls) { [calls addObject:[@"-" stringByAppendingString:scheme]]; }
    }));
    block();
    method_setImplementation(add, oldAdd);
    method_setImplementation(remove, oldRemove);
    return calls;
}

- (void)testSchemes {
    NSArray *calls = [self webKitCallsDuring:^{
        [WKWebView unregisterHTTPInterceptForScheme:@"https"];
        XCTAssertFalse([WKWebView registerHTTPInterceptForScheme:@"myapp"]);
        XCTAssertFalse([WKWebView registerHTTPInterceptForScheme:@""]);
        XCTAssertTrue([WKWebView registerHTTPInterceptForScheme:@"HTTP"]);
        [WKWebView unregisterHTTPInterceptForScheme:@"http"];
        [WKWebView unregisterHTTPInterceptForScheme:@"http"];
    }];
    if (!calls) XCTSkip(@"this system has no such methods");
    XCTAssertEqualObjects(calls, (@[@"+http", @"-http"]));
}

/// [N-L9] Duplicate registration of the same scheme must be deduplicated and thread-safe.
- (void)testDuplicateRegisterIsDeduplicatedAndThreadSafe {
    NSArray *calls = [self webKitCallsDuring:^{
        XCTAssertTrue([WKWebView registerHTTPInterceptForScheme:@"http"]);
        XCTAssertTrue([WKWebView registerHTTPInterceptForScheme:@"HTTP"]);
        XCTAssertTrue([WKWebView registerHTTPInterceptForScheme:@"http"]);
        [WKWebView unregisterHTTPInterceptForScheme:@"http"];
    }];
    if (!calls) XCTSkip(@"this system has no such methods");
    XCTAssertEqualObjects(calls, (@[@"+http", @"-http"]));

    // Thread-safety check under concurrent register/unregister
    NSArray *concurrentCalls = [self webKitCallsDuring:^{
        HJTestConcurrently(100, ^(size_t i) {
            NSString *scheme = (i % 2 == 0) ? @"http" : @"https";
            if (i % 3 == 0) {
                [WKWebView unregisterHTTPInterceptForScheme:scheme];
            } else {
                [WKWebView registerHTTPInterceptForScheme:scheme];
            }
        });
        [WKWebView unregisterHTTPInterceptForScheme:@"http"];
        [WKWebView unregisterHTTPInterceptForScheme:@"https"];
    }];
    XCTAssertNotNil(concurrentCalls);
}

/// With the real private API
- (void)testWebViewRequests {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse text:request.path];
    }];
    [HJProtocolManager sharedManager].requestHeaderField = @{ @"X-Intercepted": @"yes" };
    [HJProtocolManager registerProtocol:HJWebViewInterceptProtocol.class];
    WKWebView *webView = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
    BOOL (^isIntercepted)(NSString *) = ^(NSString *path) {
        [webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:path]]]];
        HJTestServerRequest *(^find)(void) = ^HJTestServerRequest * {
            for (HJTestServerRequest *request in server.requests) if ([request.path isEqualToString:path]) return request;
            return nil;
        };
        for (int i = 0; i < 300 && !find(); i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        XCTAssertNotNil(find(), @"%@", path);
        return (BOOL)(find().headers[@"x-intercepted"] != nil);
    };
    XCTAssertFalse(isIntercepted(@"/default"));
    BOOL registered = [WKWebView registerHTTPInterceptForScheme:@"http"];
    BOOL on = isIntercepted(@"/on");
    [WKWebView unregisterHTTPInterceptForScheme:@"http"];
    BOOL off = isIntercepted(@"/off");
    [HJProtocolManager unregisterProtocol:HJWebViewInterceptProtocol.class];
    [HJProtocolManager sharedManager].requestHeaderField = nil;
    NSLog(@"HJ intercept supported: %d", registered);
    XCTAssertEqual(on, registered);
    XCTAssertFalse(off);
}

/// Before: every page that was redirected failed as cancelled
- (void)testRedirectedPage {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        HJTestServerResponse *response = [HJTestServerResponse text:request.path];
        NSString *location = @{ @"/one": @"/end", @"/two": @"/one" }[request.path];
        if (location) {
            response.statusCode = 302;
            response.headers = @{ @"Location": location };
        }
        return response;
    }];
    if (![WKWebView registerHTTPInterceptForScheme:@"http"]) XCTSkip(@"not supported by this system");
    [HJProtocolManager sharedManager].requestHeaderField = @{ @"X-Intercepted": @"yes" };
    [HJProtocolManager registerProtocol:HJWebViewInterceptProtocol.class];
    WKWebView *webView = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)];
    webView.navigationDelegate = self;
    for (NSString *path in @[@"/one", @"/two"]) {
        self.navigation = [self expectationWithDescription:path];
        self.navigationError = nil;
        [webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[server.baseUrl stringByAppendingString:path]]]];
        [self waitForExpectations:@[self.navigation] timeout:30];
        XCTAssertNil(self.navigationError, @"%@", path);
        XCTAssertEqualObjects(webView.URL.path, @"/end", @"%@", path);
    }
    XCTAssertEqualObjects(server.requests.lastObject.headers[@"x-intercepted"], @"yes");
    webView.navigationDelegate = nil;
    [HJProtocolManager unregisterProtocol:HJWebViewInterceptProtocol.class];
    [HJProtocolManager sharedManager].requestHeaderField = nil;
    [server stop];
}

/// Like an app whose main thread is busy
- (void)webView:(WKWebView *)webView decidePolicyForNavigationAction:(WKNavigationAction *)action decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ decisionHandler(WKNavigationActionPolicyAllow); });
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    [self.navigation fulfill];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    self.navigationError = error;
    [self.navigation fulfill];
}

@end
