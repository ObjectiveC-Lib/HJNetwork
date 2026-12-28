//
//  HJWebViewTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJProtocol.h>
#import <HJNetwork/WKWebView+CustomScheme.h>
#import "HJTestServer.h"

@interface HJWebViewTestProtocol : HJURLProtocol
- (void)answerPage;
@end
@implementation HJWebViewTestProtocol
- (void)answerPage {
    NSData *page = [@"<!doctype html><html><head><title>App scheme</title></head><body>Content from HJURLProtocol</body></html>"
                    dataUsingEncoding:NSUTF8StringEncoding];
    NSURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
                                                       headerFields:@{@"Content-Type": @"text/html; charset=utf-8",
                                                                      @"Content-Length": @(page.length).stringValue}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:page];
    [self.client URLProtocolDidFinishLoading:self];
}
@end

/// Sends the second part when the test asks for it
@interface HJWebViewSlowProtocol : HJURLProtocol
@end
static dispatch_block_t HJWebViewSendTheRest;
@implementation HJWebViewSlowProtocol
- (void)answerSlowly {
    NSURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
                                                       headerFields:@{@"Content-Type": @"application/octet-stream"}];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:[NSMutableData dataWithLength:100000]];
    BOOL fails = [self.request.URL.path isEqualToString:@"/fails"];
    HJWebViewSendTheRest = ^{
        if (fails) {
            [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNetworkConnectionLost userInfo:nil]];
            return;
        }
        [self.client URLProtocol:self didLoadData:[NSMutableData dataWithLength:50000]];
        [self.client URLProtocolDidFinishLoading:self];
    };
}
@end

/// Like the one of WebKit: an error to use it after it ended or was stopped
@interface HJWebViewTestTask : NSObject <WKURLSchemeTask>
@property (nonatomic, copy) NSURLRequest *request;
@property (nonatomic, strong) NSURLResponse *response;
@property (nonatomic, assign) NSUInteger length;
@property (nonatomic, strong) NSError *error;
@property (nonatomic, assign) BOOL ended;
@property (nonatomic, copy) dispatch_block_t onResponse;
@end
@implementation HJWebViewTestTask
- (void)check {
    NSAssert(NSThread.isMainThread && !self.ended, @"used after its end, or on another thread");
}
- (void)didReceiveResponse:(NSURLResponse *)response {
    [self check];
    self.response = response;
    if (self.onResponse) self.onResponse();
}
- (void)didReceiveData:(NSData *)data {
    [self check];
    self.length += data.length;
}
- (void)didFinish {
    [self check];
    self.ended = YES;
}
- (void)didFailWithError:(NSError *)error {
    [self check];
    self.error = error;
    self.ended = YES;
}
@end

@interface HJWebViewTests : XCTestCase <WKNavigationDelegate>
@property (nonatomic, strong) XCTestExpectation *loaded;
@end

static NSString *HJWebViewRedirectTarget;
@interface HJWebViewRedirectProtocol : HJURLProtocol
@end
@implementation HJWebViewRedirectProtocol
- (void)answerRedirect {
    NSURL *target = [NSURL URLWithString:HJWebViewRedirectTarget];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:302 HTTPVersion:@"HTTP/1.1"
                                                            headerFields:@{ @"Location": target.absoluteString }];
    [self.client URLProtocol:self wasRedirectedToRequest:[NSURLRequest requestWithURL:target] redirectResponse:response];
    [self.client URLProtocolDidFinishLoading:self];
}
@end

@implementation HJWebViewTests

- (void)tearDown {
    WKWebView.customSchemeEnabled = NO;
    [HJProtocolManager unregisterCustomScheme:@"hjweb"];
}

- (void)testRegistrationAppliesOnlyToNewConfigurations {
    XCTAssertFalse(WKWebView.customSchemeEnabled);
    XCTAssertFalse([WKWebView registerCustomScheme:@"hjweb"]);

    WKWebView.customSchemeEnabled = YES;
    XCTAssertFalse([WKWebView registerCustomScheme:@"HTTP"]);
    XCTAssertFalse([WKWebView registerCustomScheme:@"https"]);
    XCTAssertFalse([WKWebView registerCustomScheme:@"invalid scheme"]);
    XCTAssertTrue([WKWebView registerCustomScheme:@"HJWeb://page"]);

    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    [WKWebView configureCustomSchemesInConfiguration:configuration protocolClass:HJWebViewTestProtocol.class];
    id existingHandler = [configuration urlSchemeHandlerForURLScheme:@"hjweb"];
    XCTAssertNotNil(existingHandler);
    [WKWebView configureCustomSchemesInConfiguration:configuration protocolClass:nil];
    XCTAssertEqual([configuration urlSchemeHandlerForURLScheme:@"hjweb"], existingHandler);

    [WKWebView unregisterCustomScheme:@"HJWEB://other"];
    WKWebViewConfiguration *other = [WKWebViewConfiguration new];
    [WKWebView configureCustomSchemesInConfiguration:other protocolClass:nil];
    XCTAssertNil([other urlSchemeHandlerForURLScheme:@"hjweb"]);
    XCTAssertEqual([configuration urlSchemeHandlerForURLScheme:@"hjweb"], existingHandler);
}

- (void)testWebViewLoadsAnAppDefinedScheme {
    WKWebView.customSchemeEnabled = YES;
    [WKWebView registerCustomScheme:@"hjweb"];
    [HJProtocolManager registerCustomScheme:@"hjweb" selector:@selector(answerPage)];
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    [WKWebView configureCustomSchemesInConfiguration:configuration protocolClass:HJWebViewTestProtocol.class];
    WKWebView *webView = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100) configuration:configuration];
    webView.navigationDelegate = self;
    self.loaded = [self expectationWithDescription:@"loaded from HJURLProtocol"];
    [webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"hjweb://page/index"]]];
    // The first web page after the boot of a simulator starts the WebKit processes, which took 27 s on CI
    [self waitForExpectations:@[self.loaded] timeout:120];
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    [webView evaluateJavaScript:@"document.body.textContent" completionHandler:^(id result, NSError *error) {
        XCTAssertNil(error);
        XCTAssertEqualObjects(result, @"Content from HJURLProtocol");
        [self.loaded fulfill];
    }];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    XCTFail(@"%@", error);
    [self.loaded fulfill];
}

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    for (int i = 0; i < 200 && !condition(); i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return condition();
}

/// Before: the web view got nothing until everything had arrived, and all of it was in memory
- (void)testDataIsPassedOnAsItArrives {
    WKWebView.customSchemeEnabled = YES;
    [WKWebView registerCustomScheme:@"hjweb"];
    [HJProtocolManager registerCustomScheme:@"hjweb" selector:@selector(answerSlowly)];
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    [WKWebView configureCustomSchemesInConfiguration:configuration protocolClass:HJWebViewSlowProtocol.class];
    id<WKURLSchemeHandler> handler = [configuration urlSchemeHandlerForURLScheme:@"hjweb"];
    WKWebView *webView = [WKWebView new];
    for (NSString *end in @[@"finishes", @"fails", @"stopped", @"stoppedByResponse"]) {
        HJWebViewSendTheRest = nil;
        HJWebViewTestTask *task = [HJWebViewTestTask new];
        task.request = [NSURLRequest requestWithURL:[NSURL URLWithString:[@"hjweb://page/" stringByAppendingString:end]]];
        dispatch_block_t stop = ^{
            [handler webView:webView stopURLSchemeTask:task];
            task.ended = YES;
        };
        BOOL stopsEarly = [end isEqualToString:@"stoppedByResponse"];
        __weak HJWebViewTestTask *weakTask = task;
        if (stopsEarly) task.onResponse = ^{
            [handler webView:webView stopURLSchemeTask:weakTask];
            weakTask.ended = YES;
        };
        [handler webView:webView startURLSchemeTask:task];
        if (stopsEarly) {
            XCTAssertTrue([self waitUntil:^{ return task.ended; }]);
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
            XCTAssertEqual(task.length, 0);
            continue;
        }
        XCTAssertTrue([self waitUntil:^BOOL { return task.length == 100000; }], @"%@ %lu", end, (unsigned long)task.length);
        XCTAssertNotNil(task.response);
        XCTAssertFalse(task.ended);
        if ([end isEqualToString:@"stopped"]) {
            stop();
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
            continue;
        }
        HJWebViewSendTheRest();
        XCTAssertTrue([self waitUntil:^{ return task.ended; }]);
        XCTAssertEqual(task.error.code, [end isEqualToString:@"fails"] ? NSURLErrorNetworkConnectionLost : 0);
        if (!task.error) XCTAssertEqual(task.length, 150000);
    }
    HJWebViewSendTheRest = nil;
}

- (void)neverAnswer {}

/// The handler belongs to the configuration: it must not keep the web view or itself alive, not even with a running request
- (void)testWebViewAndHandlerAreReleased {
    WKWebView.customSchemeEnabled = YES;
    [WKWebView registerCustomScheme:@"hjweb"];
    [HJProtocolManager registerCustomScheme:@"hjweb" selector:@selector(neverAnswer)];
    __weak WKWebView *weakView = nil;
    __weak id weakHandler = nil;
    @autoreleasepool {
        WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
        [WKWebView configureCustomSchemesInConfiguration:configuration protocolClass:HJWebViewTestProtocol.class];
        WKWebView *webView = [[WKWebView alloc] initWithFrame:CGRectMake(0, 0, 100, 100) configuration:configuration];
        [webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"hjweb://page/index"]]];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        weakView = webView;
        weakHandler = [configuration urlSchemeHandlerForURLScheme:@"hjweb"];
        XCTAssertNotNil(weakHandler);
    }
    for (int i = 0; i < 200 && (weakView || weakHandler); i++) {
        @autoreleasepool {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
    }
    XCTAssertNil(weakView);
    XCTAssertNil(weakHandler);
}

/// [M10] Custom scheme loader must refuse cross-scheme redirects (e.g. hjweb:// -> http://).
- (void)testCustomSchemeRefusesCrossSchemeRedirect {
    HJTestServer *server = [HJTestServer serverWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse text:@"cross-origin-secret"];
    }];
    HJWebViewRedirectTarget = [server.baseUrl stringByAppendingString:@"/secret"];
    WKWebView.customSchemeEnabled = YES;
    [WKWebView registerCustomScheme:@"hjweb"];
    [HJProtocolManager registerCustomScheme:@"hjweb" selector:@selector(answerRedirect)];
    WKWebViewConfiguration *configuration = [WKWebViewConfiguration new];
    [WKWebView configureCustomSchemesInConfiguration:configuration protocolClass:HJWebViewRedirectProtocol.class];
    id<WKURLSchemeHandler> handler = [configuration urlSchemeHandlerForURLScheme:@"hjweb"];
    WKWebView *webView = [WKWebView new];
    HJWebViewTestTask *task = [HJWebViewTestTask new];
    task.request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"hjweb://page/start"]];
    [handler webView:webView startURLSchemeTask:task];
    XCTAssertTrue([self waitUntil:^{ return task.ended; }]);
    XCTAssertEqual(server.requests.count, 0, @"must not follow redirect to http://");
    [server stop];
}

@end
