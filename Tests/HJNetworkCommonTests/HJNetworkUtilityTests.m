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

    // [N-L8] Discontiguous NSData (dispatch_data_t) must hash identically to contiguous NSData
    NSData *part1 = [@"hello " dataUsingEncoding:NSUTF8StringEncoding];
    NSData *part2 = [@"world!" dataUsingEncoding:NSUTF8StringEncoding];
    dispatch_data_t d1 = dispatch_data_create(part1.bytes, part1.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    dispatch_data_t d2 = dispatch_data_create(part2.bytes, part2.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    dispatch_data_t concat = dispatch_data_create_concat(d1, d2);
    XCTAssertEqualObjects(HJNetworkMD5Data((NSData *)concat), HJNetworkMD5String(@"hello world!"));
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
