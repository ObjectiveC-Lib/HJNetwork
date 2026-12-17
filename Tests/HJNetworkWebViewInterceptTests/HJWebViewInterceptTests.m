//
//  HJWebViewInterceptTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <objc/runtime.h>
#import <HJNetwork/HJProtocol.h>
#import <HJNetwork/WKWebView+HTTPIntercept.h>
#import "HJTestServer.h"

@interface HJWebViewInterceptProtocol : HJURLProtocol
@end
@implementation HJWebViewInterceptProtocol
@end

@interface HJWebViewInterceptTests : XCTestCase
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
        [calls addObject:[@"+" stringByAppendingString:scheme]];
    }));
    IMP oldRemove = method_setImplementation(remove, imp_implementationWithBlock(^(id cls, NSString *scheme) {
        [calls addObject:[@"-" stringByAppendingString:scheme]];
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

@end
