//
//  HJNetworkDemoUITests.m
//  HJNetworkDemoUITests
//
//  Created by navy on 2022/5/19.
//

#import <XCTest/XCTest.h>

/// Uses every example once and checks the result on the screen. Needs no internet access.
@interface HJNetworkDemoUITests : XCTestCase

@end

@implementation HJNetworkDemoUITests {
    XCUIApplication *_app;
}

- (void)setUp {
    self.continueAfterFailure = NO;
    _app = [[XCUIApplication alloc] init];
    [_app launch];
}

- (void)tap:(NSString *)button {
    [_app.buttons[button] tap];
}

- (void)expect:(NSString *)text {
    NSPredicate *predicate = [NSPredicate predicateWithFormat:@"value CONTAINS %@", text];
    XCTNSPredicateExpectation *expectation = [[XCTNSPredicateExpectation alloc] initWithPredicate:predicate object:_app.textViews[@"log"]];
    XCTWaiterResult result = [XCTWaiter waitForExpectations:@[expectation] timeout:30];
    XCTAssertEqual(result, XCTWaiterResultCompleted, @"Missing: %@ In: %@", text, _app.textViews[@"log"].value);
}

- (void)addScreenshot:(NSString *)name {
    XCTAttachment *attachment = [XCTAttachment attachmentWithScreenshot:_app.screenshot];
    attachment.name = name;
    attachment.lifetime = XCTAttachmentLifetimeKeepAlways;
    [self addAttachment:attachment];
}

- (void)testRequests {
    [self tap:@"GET"];
    [self expect:@"GET 成功：appver=1.0"];
    [self tap:@"POST"];
    [self expect:@"POST 成功：appver=1.0，name=HJNetwork，x-demo=1"];
    [self tap:@"404"];
    [self expect:@"404 失败：状态码 404"];
    [self tap:@"Session"];
    [self expect:@"Session 成功：key=value"];
    [self addScreenshot:@"Requests"];
}

- (void)testRetry {
    [self tap:@"重试"];
    [self expect:@"重试成功：第 3 次"];
    [self tap:@"重试下载"];
    [self expect:@"重试下载成功"];
    [self addScreenshot:@"Retry"];
}

- (void)testUploads {
    [self tap:@"任务上传"];
    [self expect:@"任务上传成功：服务器收到 6"];
    [self tap:@"分片上传"];
    [self expect:@"分片上传成功：8 片，进度 100%"];
    [self tap:@"加密上传"];
    [self expect:@"加密上传成功：8 片，进度 100%"];
    [self tap:@"分片上传"];
    [self tap:@"取消上传"];
    [self expect:@"分片上传已取消"];
    [self addScreenshot:@"Uploads"];
}

- (void)testDownloadContinues {
    [self tap:@"下载"];
    [self expect:@"下载开始"];
    [NSThread sleepForTimeInterval:2];
    [self tap:@"暂停下载"];
    [self expect:@"下载停止"];
    [self tap:@"下载"];
    [self expect:@"下载成功：文件 2000000 字节，从断点继续"];
    [self addScreenshot:@"Download"];
}

- (void)testDNS {
    [self tap:@"解析域名"];
    [self expect:@"解析：url = "];
    [self tap:@"标记不可用"];
    [self expect:@"标记不可用：https://"];
    [self tap:@"解析域名"];
    [self tap:@"标记可用"];
    [self expect:@"标记可用：https://"];
    [self addScreenshot:@"DNS"];
}

- (void)testPages {
    [self tap:@"图片"];
    NSPredicate *loaded = [NSPredicate predicateWithFormat:@"label CONTAINS 'SDWebImage：成功' AND label CONTAINS 'HJCache：成功'"];
    XCTAssertTrue([[_app.staticTexts matchingPredicate:loaded].firstMatch waitForExistenceWithTimeout:30]);
    [self addScreenshot:@"Images"];
    [_app.navigationBars.buttons.firstMatch tap];
    [self tap:@"网页"];
    // The first web page after the boot of a simulator starts the WebKit processes, which took 27 s on CI.
    XCTAssertTrue([_app.webViews.staticTexts[@"HJNetwork"] waitForExistenceWithTimeout:120]);
    [self addScreenshot:@"Web page"];
}

@end
