//
//  HJWebViewTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJProtocol.h>
#import <HJNetwork/WKWebView+CustomScheme.h>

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

@interface HJWebViewTests : XCTestCase <WKNavigationDelegate>
@property (nonatomic, strong) XCTestExpectation *loaded;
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
    [self waitForExpectations:@[self.loaded] timeout:15];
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

@end
