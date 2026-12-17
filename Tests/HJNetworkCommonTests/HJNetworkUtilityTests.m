//
//  HJNetworkUtilityTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJNetworkCommon.h>

@interface HJNetworkUtilityTests : XCTestCase
@end

@implementation HJNetworkUtilityTests

/// File names and cache keys on disk depend on these values
- (void)testMD5 {
    XCTAssertEqualObjects(HJNetworkMD5String(@""), @"d41d8cd98f00b204e9800998ecf8427e");
    XCTAssertEqualObjects(HJNetworkMD5String(@"abc"), @"900150983cd24fb0d6963f7d28e17f72");
    XCTAssertEqualObjects(HJNetworkMD5String(@"中文"), @"a7bac2239fcdcb3a067903d8077c4a07");
    XCTAssertEqualObjects(HJNetworkMD5Data([@"abc" dataUsingEncoding:NSUTF8StringEncoding]), @"900150983cd24fb0d6963f7d28e17f72");
    XCTAssertNil(HJNetworkMD5String(nil));
    XCTAssertNil(HJNetworkMD5Data(nil));
}

- (void)testIsIPAddress {
    XCTAssertTrue(HJNetworkIsIPAddress(@"1.2.3.4"));
    XCTAssertTrue(HJNetworkIsIPAddress(@"::ffff:1.2.3.4"));
    XCTAssertFalse(HJNetworkIsIPAddress(@"1.2.3.4.5"));
    XCTAssertFalse(HJNetworkIsIPAddress(@"a.com"));
    XCTAssertFalse(HJNetworkIsIPAddress(@""));
    XCTAssertFalse(HJNetworkIsIPAddress(nil));
}

@end
