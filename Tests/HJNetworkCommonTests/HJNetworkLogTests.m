//
//  HJNetworkLogTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJNetworkCommon.h>
#import "HJTestConcurrency.h"

@interface HJTestLogsInDealloc : NSObject
@end

@implementation HJTestLogsInDealloc
- (void)dealloc { HJLog(nil, @"dealloc"); }
@end

@interface HJNetworkLogTests : XCTestCase
@end

@implementation HJNetworkLogTests {
    BOOL _enabled;
    NSMutableArray<NSString *> *_messages;
}

- (void)setUp {
    _enabled = HJNetworkLog.enabled;
    NSMutableArray *messages = [NSMutableArray array];
    _messages = messages;
    HJNetworkLog.enabled = YES;
    HJNetworkLog.handler = ^(NSString *message) {
        @synchronized (messages) { [messages addObject:message]; }
    };
}

- (void)tearDown {
    HJNetworkLog.enabled = _enabled;
    HJNetworkLog.handler = nil;
}

- (void)testDefault {
#ifdef DEBUG
    XCTAssertTrue(_enabled);
#else
    XCTAssertFalse(_enabled);
#endif
}

- (void)testMessages {
    HJLog(nil, @"%@ %d", @"text", 1);
    HJLog(@"", @"text");
    // Before: "%" in the prefix was read as a format
    HJLog(@"100%@ %s %n", @"%@", @"%@");
    NSArray *expected = @[@"[HJNetwork] : text 1", @"[HJNetwork] : text", @"100%@ %s %n : %@"];
    XCTAssertEqualObjects(_messages, expected);
}

- (void)testDisabled {
    HJNetworkLog.enabled = NO;
    XCTAssertFalse(HJNetworkLog.enabled);
    HJLog(nil, @"text");
    XCTAssertEqualObjects(_messages, @[]);
    HJNetworkLog.enabled = YES;
    HJLog(nil, @"text");
    XCTAssertEqual(_messages.count, 1);
}

- (void)testWithoutHandler {
    HJNetworkLog.handler = nil;
    XCTAssertNil(HJNetworkLog.handler);
    XCTAssertNoThrow(HJLog(nil, @"100%% %@", @"%@ %s"));
    XCTAssertEqualObjects(_messages, @[]);
}

- (void)testHandlerIsReleasedAndMayUseTheLog {
    __weak HJTestLogsInDealloc *weakObject = nil;
    @autoreleasepool {
        HJTestLogsInDealloc *object = [HJTestLogsInDealloc new];
        weakObject = object;
        HJNetworkLog.handler = ^(NSString *message) {
            (void)object;
            HJNetworkLog.enabled = NO;
        };
        HJLog(nil, @"text");
        XCTAssertFalse(HJNetworkLog.enabled);
        HJNetworkLog.enabled = YES;
    }
    XCTAssertNotNil(weakObject);
    @autoreleasepool { HJNetworkLog.handler = nil; }
    XCTAssertNil(weakObject);
}

- (void)testConcurrentUse {
    NSMutableArray *messages = _messages;
    HJTestConcurrently(400, ^(size_t i) {
        if (i % 4 == 0) HJNetworkLog.handler = ^(NSString *message) {
            @synchronized (messages) { [messages addObject:message]; }
        };
        if (i % 4 == 1) HJNetworkLog.enabled = YES;
        HJLog(nil, @"%zu", i);
    });
    XCTAssertEqual(_messages.count, 400);
    XCTAssertEqual([NSSet setWithArray:_messages].count, 400);
}

/// debugLogEnabled decides what is logged, HJNetworkLog whether it goes out
- (void)testConfigSwitch {
    HJNetworkConfig *config = [HJNetworkConfig config];
    NSURLSession *session = NSURLSession.sharedSession;
    NSURLSessionTask *task = [session dataTaskWithURL:[NSURL URLWithString:@"http://127.0.0.1"]];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // the system has no other way to make one without a request
    NSURLSessionTaskMetrics *metrics = [NSURLSessionTaskMetrics new];
#pragma clang diagnostic pop
    config.collectingMetricsBlock(session, task, metrics);
    XCTAssertEqual(_messages.count, 0);
    config.debugLogEnabled = YES;
    config.collectingMetricsBlock(session, task, metrics);
    XCTAssertEqual(_messages.count, 1);
    HJNetworkLog.enabled = NO;
    config.collectingMetricsBlock(session, task, metrics);
    XCTAssertEqual(_messages.count, 1);
}

@end
