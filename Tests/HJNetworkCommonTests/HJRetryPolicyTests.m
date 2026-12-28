//
//  HJRetryPolicyTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJNetworkCommon.h>
#import "HJTestConcurrency.h"

@interface HJRetryPolicyTests : XCTestCase
@end

@implementation HJRetryPolicyTests

- (void)testCountsDown {
    HJRetryPolicy *policy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:2 retryInterval:0];
    XCTestExpectation *runs = [self expectationWithDescription:@"runs"];
    runs.expectedFulfillmentCount = 2;
    runs.assertForOverFulfill = YES;
    
    XCTAssertTrue(policy.canRetry);
    XCTAssertTrue([policy scheduleRetry:^{ [runs fulfill]; }]);
    XCTAssertEqual(policy.remainingCount, 1);
    XCTAssertEqual(policy.retriedCount, 1);
    XCTAssertTrue([policy scheduleRetry:^{ [runs fulfill]; }]);
    XCTAssertFalse(policy.canRetry);
    XCTAssertFalse([policy scheduleRetry:^{ XCTFail(@"no retry left"); }]);
    XCTAssertEqual(policy.retriedCount, 2);
    [self waitForExpectations:@[runs] timeout:30];
    
    [policy reset];
    XCTAssertTrue(policy.canRetry);
    XCTAssertEqual(policy.remainingCount, 2);
    XCTAssertEqual(policy.retriedCount, 0);
}

- (void)testDisabledOrWithoutBlock {
    HJRetryPolicy *disabled = [HJRetryPolicy policyWithRetryEnable:NO retryCount:3 retryInterval:0];
    XCTAssertFalse(disabled.canRetry);
    XCTAssertFalse([disabled scheduleRetry:^{ XCTFail(@"disabled"); }]);
    XCTAssertEqual(disabled.remainingCount, 3);
    
    HJRetryPolicy *policy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:1 retryInterval:0];
    dispatch_block_t none = nil;
    XCTAssertFalse([policy scheduleRetry:none]);
    XCTAssertEqual(policy.remainingCount, 1);
    XCTAssertFalse([HJRetryPolicy policyWithRetryEnable:YES retryCount:0 retryInterval:0].canRetry);
}

- (void)testWaitsForTheInterval {
    XCTAssertEqual([HJRetryPolicy policyWithRetryEnable:YES retryCount:1 retryInterval:-1].retryInterval, 0);
    
    HJRetryPolicy *policy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:1 retryInterval:0.3];
    XCTestExpectation *ran = [self expectationWithDescription:@"ran"];
    NSDate *start = [NSDate date];
    [policy scheduleRetry:^{
        XCTAssertGreaterThanOrEqual(-start.timeIntervalSinceNow, 0.29);
        XCTAssertFalse(NSThread.isMainThread);
        [ran fulfill];
    }];
    [self waitForExpectations:@[ran] timeout:30];
}

- (void)testConcurrentUseNeverExceedsTheCount {
    HJRetryPolicy *policy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:50 retryInterval:0];
    XCTestExpectation *runs = [self expectationWithDescription:@"runs"];
    runs.expectedFulfillmentCount = 50;
    runs.assertForOverFulfill = YES;
    HJTestConcurrently(500, ^(size_t i) {
        [policy scheduleRetry:^{ [runs fulfill]; }];
    });
    XCTAssertEqual(policy.remainingCount, 0);
    [self waitForExpectations:@[runs] timeout:30];
}

- (void)testCopyAndArchiveKeepTheState {
    HJRetryPolicy *policy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:3 retryInterval:1.5];
    [policy scheduleRetry:^{}];
    
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:policy requiringSecureCoding:YES error:nil];
    HJRetryPolicy *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:HJRetryPolicy.class fromData:data error:nil];
    for (HJRetryPolicy *other in @[[policy copy], decoded]) {
        XCTAssertTrue(other.retryEnable);
        XCTAssertEqual(other.retryCount, 3);
        XCTAssertEqual(other.remainingCount, 2);
        XCTAssertEqual(other.retryInterval, 1.5);
        [other reset];
    }
    XCTAssertEqual(policy.remainingCount, 2, @"a copy counts on its own");
}

- (void)testTemporaryErrors {
    BOOL (^isTemporary)(NSErrorDomain, NSInteger, NSInteger) = ^BOOL(NSErrorDomain domain, NSInteger code, NSInteger status) {
        return [HJRetryPolicy isTemporaryError:[NSError errorWithDomain:domain code:code userInfo:nil] statusCode:status];
    };
    XCTAssertTrue(isTemporary(NSURLErrorDomain, NSURLErrorTimedOut, 0));
    XCTAssertTrue(isTemporary(NSURLErrorDomain, NSURLErrorNotConnectedToInternet, 0));
    XCTAssertTrue(isTemporary(NSURLErrorDomain, NSURLErrorNetworkConnectionLost, 200));
    XCTAssertTrue(isTemporary(NSPOSIXErrorDomain, ECONNRESET, 0));
    XCTAssertFalse(isTemporary(NSPOSIXErrorDomain, ENOSPC, 0));
    XCTAssertFalse(isTemporary(NSURLErrorDomain, NSURLErrorCancelled, 0));
    XCTAssertFalse(isTemporary(NSURLErrorDomain, NSURLErrorCancelled, 503));
    XCTAssertFalse(isTemporary(NSURLErrorDomain, NSURLErrorBadURL, 0));
    XCTAssertFalse(isTemporary(NSURLErrorDomain, NSURLErrorServerCertificateUntrusted, 0));
    
    for (NSNumber *status in @[@408, @425, @429, @500, @503, @599]) XCTAssertTrue(isTemporary(@"other", 1, status.integerValue), @"%@", status);
    for (NSNumber *status in @[@0, @200, @400, @401, @404, @499, @600]) XCTAssertFalse(isTemporary(@"other", 1, status.integerValue), @"%@", status);
    XCTAssertFalse([HJRetryPolicy isTemporaryError:nil statusCode:0]);
    XCTAssertTrue([HJRetryPolicy isTemporaryError:nil statusCode:502]);
}

/// Thread Sanitizer: the count was read without the lock
- (void)testCountsAreReadWhileRetrying {
    HJRetryPolicy *policy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:200 retryInterval:0];
    HJTestConcurrently(400, ^(size_t i) {
        if (i % 2) [policy scheduleRetry:^{}];
        XCTAssertLessThanOrEqual(policy.remainingCount, 200);
        XCTAssertLessThanOrEqual(policy.retriedCount, 200);
    });
    XCTAssertEqual(policy.remainingCount, 0);
}

/// [M5] NaN / Infinity / huge retryInterval must be sanitized to finite safe bounds.
- (void)testNonFiniteAndOverflowRetryIntervalsAreClamped {
    HJRetryPolicy *nanPolicy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:1 retryInterval:NAN];
    XCTAssertTrue(isfinite(nanPolicy.retryInterval));
    XCTAssertEqual(nanPolicy.retryInterval, 0);

    HJRetryPolicy *negInfPolicy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:1 retryInterval:-INFINITY];
    XCTAssertTrue(isfinite(negInfPolicy.retryInterval));
    XCTAssertEqual(negInfPolicy.retryInterval, 0);

    HJRetryPolicy *infPolicy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:1 retryInterval:INFINITY];
    XCTAssertTrue(isfinite(infPolicy.retryInterval));
    XCTAssertLessThanOrEqual(infPolicy.retryInterval, 3600.0 * 24.0 * 365.0);

    HJRetryPolicy *hugePolicy = [HJRetryPolicy policyWithRetryEnable:YES retryCount:1 retryInterval:1e20];
    XCTAssertTrue(isfinite(hugePolicy.retryInterval));
    XCTAssertLessThanOrEqual(hugePolicy.retryInterval, 3600.0 * 24.0 * 365.0);
}

@end
