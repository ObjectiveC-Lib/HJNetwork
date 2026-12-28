//
//  HJDNSTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJDNSResolve.h>
#import <HJNetwork/HJNetworkLog.h>
#import "../../HJNetwork/DNS/HJDNSServer.h"
#import "HJTestServer.h"

@interface HJDNSTests : XCTestCase
@end

@implementation HJDNSTests

- (HJDNSResolveManager *)managerWithDNS:(NSDictionary *)dns {
    HJDNSResolveManager *manager = [HJDNSResolveManager manager];
    [manager setDefaultDNS:dns];
    return manager;
}

/// "url | host"; fails instead of hanging when the resolver does not return
- (NSString *)resolve:(NSString *)url with:(HJDNSResolveManager *)manager {
    __block NSString *result = nil;
    XCTestExpectation *done = [self expectationWithDescription:url];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            HJDNSNode *node = [manager resolveURL:[NSURL URLWithString:url]];
            result = [NSString stringWithFormat:@"%@ | %@", node.url, node.host];
        } @catch (NSException *exception) {
            result = exception.reason;
        }
        [done fulfill];
    });
    [self waitForExpectations:@[done] timeout:30];
    return result;
}

#define HJAssertResolves(manager, url, expected) XCTAssertEqualObjects([self resolve:url with:manager], expected)

- (BOOL)waitUntil:(BOOL (^)(void))condition {
    // The fetch on a schedule has a low priority, a busy machine delays it
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:120];
    while (!condition()) {
        if (limit.timeIntervalSinceNow < 0) return NO;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }
    return YES;
}

#pragma mark - Resolving

- (void)testMapsToIPOrDomain {
    HJDNSResolveManager *manager = [self managerWithDNS:@{
        @"https://ip.test": @[@"https://203.0.113.1", @"https://203.0.113.2"],
        @"https://domain.test": @[@"https://backup.test"],
        @"https://port.test:8443": @[@"https://203.0.113.3:9443"],
        @"https://six.test": @[@"https://[2001:db8::1]"],
        @"https://path.test": @[@"https://gateway.test/api"],
    }];
    HJAssertResolves(manager, @"https://ip.test/v1/user?a=1#f", @"https://203.0.113.1/v1/user?a=1#f | ip.test");
    HJAssertResolves(manager, @"https://ip.test", @"https://203.0.113.1 | ip.test");
    HJAssertResolves(manager, @"https://ip.test?a=1", @"https://203.0.113.1?a=1 | ip.test");
    HJAssertResolves(manager, @"https://domain.test/v1", @"https://backup.test/v1 | backup.test");
    HJAssertResolves(manager, @"https://port.test:8443/v1", @"https://203.0.113.3:9443/v1 | port.test:8443");
    HJAssertResolves(manager, @"http://other.test:8080/v1", @"http://other.test:8080/v1 | other.test:8080");
    HJAssertResolves(manager, @"http://other.test:80/v1", @"http://other.test:80/v1 | other.test");
    HJAssertResolves(manager, @"https://port.test/v1", @"https://port.test/v1 | port.test");
    HJAssertResolves(manager, @"http://ip.test/v1", @"http://ip.test/v1 | ip.test");
    HJAssertResolves(manager, @"https://six.test/v1", @"https://[2001:db8::1]/v1 | six.test");
    HJAssertResolves(manager, @"https://path.test/v1", @"https://gateway.test/api/v1 | gateway.test");
    HJAssertResolves(manager, @"https://other.test/v1", @"https://other.test/v1 | other.test");
    HJAssertResolves(manager, @"https://203.0.113.9/v1", @"https://203.0.113.9/v1 | (null)");
}

/// [M6] IPv6 Host header must bracket the address, especially with a non-default port.
- (void)testIPv6HostHeaderUsesBrackets {
    HJDNSServer *withPort = [HJDNSServer serverWithURL:@"https://[2001:db8::1]:8443/v1"];
    XCTAssertEqualObjects(withPort.hostHeader, @"[2001:db8::1]:8443");
    HJDNSServer *defaultPort = [HJDNSServer serverWithURL:@"https://[2001:db8::1]:443/v1"];
    XCTAssertEqualObjects(defaultPort.hostHeader, @"[2001:db8::1]");
    HJDNSServer *noPort = [HJDNSServer serverWithURL:@"http://[2001:db8::1]/v1"];
    XCTAssertEqualObjects(noPort.hostHeader, @"[2001:db8::1]");
}

/// Before: the address was replaced in the query too
- (void)testReplacesOnlyTheHost {
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.1"] }];
    HJAssertResolves(manager, @"https://a.test/login?back=https://a.test/home", @"https://203.0.113.1/login?back=https://a.test/home | a.test");
}

/// scheme://host@ip: the part before the @ is the Host header
/// Before: the last character of the address was cut off when a path followed
- (void)testExtraHost {
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.1"], @"https://b.test": @[@"https://c.test"] }];
    HJAssertResolves(manager, @"https://x.test@203.0.113.7/path", @"https://203.0.113.7/path | x.test");
    HJAssertResolves(manager, @"https://x.test@203.0.113.7", @"https://203.0.113.7 | x.test");
    HJAssertResolves(manager, @"https://x.test@203.0.113.7:8443/path", @"https://203.0.113.7:8443/path | x.test");
    HJAssertResolves(manager, @"https://x.test@203.0.113.7?a=1", @"https://203.0.113.7?a=1 | x.test");
    HJAssertResolves(manager, @"https://x.test@a.test/path", @"https://203.0.113.1/path | a.test");
    HJAssertResolves(manager, @"https://x.test@b.test/path", @"https://c.test/path | c.test");
    // an @ further back belongs to the path or the query
    HJAssertResolves(manager, @"https://a.test/@name", @"https://203.0.113.1/@name | a.test");
    HJAssertResolves(manager, @"https://a.test?mail=x@y.test", @"https://203.0.113.1?mail=x@y.test | a.test");
}

/// A user name with a password is not a host
- (void)testCredentialsInTheURL {
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.1"] }];
    HJAssertResolves(manager, @"https://user:pass@203.0.113.7/path", @"https://user:pass@203.0.113.7/path | (null)");
    HJAssertResolves(manager, @"https://user:pass@a.test/path", @"https://user:pass@203.0.113.1/path | a.test");
}

/// Before: crashed
- (void)testURLsWithoutHost {
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.1"] }];
    for (NSString *url in @[@"http:///x", @"file:///tmp/x", @"a.test/path", @"/path", @"data:text/plain,a", @"http://@/x"]) {
        NSString *result = [self resolve:url with:manager];
        XCTAssertTrue([result hasPrefix:[url stringByAppendingString:@" | "]], @"%@ -> %@", url, result);
    }
    NSURL *none = nil;
    XCTAssertNil([manager resolveURL:none]);
    XCTAssertEqualObjects([[HJDNSResolveManager manager] resolveURL:[NSURL URLWithString:@"https://a.test/x"]].url, @"https://a.test/x");
}

#pragma mark - Maps that point to each other

- (NSDictionary *)nested {
    return @{
        @"https://a.test": @[@"https://b.test", @"https://c.test"],
        @"https://b.test": @[@"https://203.0.113.1", @"https://203.0.113.2"],
        @"https://c.test": @[@"https://203.0.113.3"],
    };
}

- (void)testNestedMaps {
    HJDNSResolveManager *manager = [self managerWithDNS:[self nested]];
    NSArray *order = @[@"https://203.0.113.1", @"https://203.0.113.2", @"https://203.0.113.3"];
    NSArray *hosts = @[@"b.test", @"b.test", @"c.test"];
    for (NSUInteger i = 0; i < order.count; i++) {
        NSString *expected = [NSString stringWithFormat:@"%@/x | %@", order[i], hosts[i]];
        HJAssertResolves(manager, @"https://a.test/x", expected);
        [manager setNegativeUrl:[order[i] stringByAppendingString:@"/x"] host:@"a.test"];
    }
    HJAssertResolves(manager, @"https://a.test/x", @"https://a.test/x | a.test");
    [manager setPositiveUrl:@"https://203.0.113.2/x" host:@"a.test"];
    HJAssertResolves(manager, @"https://a.test/x", @"https://203.0.113.2/x | b.test");
}

/// Before: an endless loop that also blocked every other request
- (void)testMapsInACircle {
    NSArray *maps = @[
        @{ @"https://a.test": @[@"https://a.test"] },
        @{ @"https://a.test": @[@"https://b.test"], @"https://b.test": @[@"https://a.test"] },
        @{ @"https://a.test": @[@"https://b.test"], @"https://b.test": @[@"https://c.test"], @"https://c.test": @[@"https://b.test"] },
    ];
    for (NSDictionary *map in maps) {
        HJAssertResolves([self managerWithDNS:map], @"https://a.test/x", @"https://a.test/x | a.test");
    }
    HJDNSResolveManager *manager = [self managerWithDNS:@{
        @"https://a.test": @[@"https://b.test", @"https://203.0.113.1"], @"https://b.test": @[@"https://a.test"],
    }];
    HJAssertResolves(manager, @"https://a.test/x", @"https://203.0.113.1/x | a.test");
}

/// Before: marking an address searched in circles too
- (void)testMarkingInACircle {
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": @[@"https://b.test"], @"https://b.test": @[@"https://a.test"] }];
    XCTestExpectation *done = [self expectationWithDescription:@"returns"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [manager setNegativeUrl:@"https://203.0.113.1/x" host:@"a.test"];
        [done fulfill];
    });
    [self waitForExpectations:@[done] timeout:30];
}

#pragma mark - Marking addresses

- (void)testNegativeCount {
    HJDNSResolveManager *manager = [HJDNSResolveManager manager];
    [manager setDefaultDNS:@{ @"https://a.test": @[@"https://203.0.113.1"] }];
    // Before: without effect once the map was there
    manager.negativeCount = 2;
    [manager setNegativeUrl:@"https://203.0.113.1/x" host:@"a.test"];
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.1 | a.test");
    [manager setNegativeUrl:@"https://203.0.113.1/x" host:@"a.test"];
    HJAssertResolves(manager, @"https://a.test", @"https://a.test | a.test");
    
    [manager setPositiveUrl:@"https://203.0.113.1/x" host:@"a.test"];
    manager.ignoreNegative = YES;
    for (int i = 0; i < 5; i++) [manager setNegativeUrl:@"https://203.0.113.1/x" host:@"a.test"];
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.1 | a.test");
}

/// Before: gave up at the first address that had failed too often, although another one was still good
- (void)testSkipsFailedAddresses {
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.1", @"https://203.0.113.2"] }];
    manager.negativeCount = 2;
    [manager setNegativeUrl:@"https://203.0.113.1/x" host:@"a.test"];
    [manager setNegativeUrl:@"https://203.0.113.1/x" host:@"a.test"];
    [manager setNegativeUrl:@"https://203.0.113.2/x" host:@"a.test"];
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.2 | a.test");
}

/// Without this a short time offline turned the whole map off
- (void)testFailedAddressRecovers {
    HJDNSResolveManager *manager = [HJDNSResolveManager manager];
    XCTAssertEqual(manager.recoveryInterval, 300);
    manager.recoveryInterval = 0.2;
    [manager setDefaultDNS:@{ @"https://a.test": @[@"https://203.0.113.1", @"https://203.0.113.2"] }];
    [manager setNegativeUrl:@"https://203.0.113.1/x" host:@"a.test"];
    [manager setNegativeUrl:@"https://203.0.113.2/x" host:@"a.test"];
    HJAssertResolves(manager, @"https://a.test", @"https://a.test | a.test");
    [NSThread sleepForTimeInterval:0.25];
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.1 | a.test");
    
    // still broken: skipped again after one failure, the next one is tried
    manager.negativeCount = 1;
    [manager setNegativeUrl:@"https://203.0.113.1/x" host:@"a.test"];
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.2 | a.test");
    
    // also for the map that is there already
    [manager setNegativeUrl:@"https://203.0.113.2/x" host:@"a.test"];
    manager.recoveryInterval = 0;
    [NSThread sleepForTimeInterval:0.25];
    HJAssertResolves(manager, @"https://a.test", @"https://a.test | a.test");
}

- (void)testMarkingVariants {
    NSDictionary *dns = @{
        @"https://a.test:8443": @[@"https://203.0.113.1:8443", @"https://203.0.113.2:8443"],
        @"https://b.test": @[@"https://203.0.113.1:8443", @"https://203.0.113.2"],
        @"https://six.test": @[@"https://[2001:db8::1]", @"https://203.0.113.2"],
        @"https://path.test": @[@"https://gateway.test/api", @"https://203.0.113.2"],
    };
    HJDNSResolveManager *manager = [self managerWithDNS:dns];
    [manager setNegativeUrl:@"https://203.0.113.1:8443/x" host:@"a.test"];
    HJAssertResolves(manager, @"https://a.test:8443", @"https://203.0.113.2:8443 | a.test:8443");
    // the key without a port is tried as well
    [manager setNegativeUrl:@"https://203.0.113.1:8443/x" host:@"b.test"];
    HJAssertResolves(manager, @"https://b.test", @"https://203.0.113.2 | b.test");
    // a whole URL as the key
    manager = [self managerWithDNS:dns];
    [manager setNegativeUrl:@"https://203.0.113.1:8443/x" key:@"https://a.test:8443"];
    HJAssertResolves(manager, @"https://a.test:8443", @"https://203.0.113.2:8443 | a.test:8443");
    [manager setPositiveUrl:@"https://203.0.113.1:8443/x" key:@"https://a.test:8443"];
    HJAssertResolves(manager, @"https://a.test:8443", @"https://203.0.113.1:8443 | a.test:8443");
    
    [manager setNegativeUrl:@"https://[2001:db8::1]/x" host:@"six.test"];
    HJAssertResolves(manager, @"https://six.test", @"https://203.0.113.2 | six.test");
    [manager setNegativeUrl:@"https://gateway.test/api/v1" host:@"path.test"];
    HJAssertResolves(manager, @"https://path.test", @"https://203.0.113.2 | path.test");
    
    // nothing to mark
    [manager setNegativeUrl:@"" host:nil];
    [manager setNegativeUrl:@"http:///x" host:nil];
    [manager setNegativeUrl:@"not a url" host:@"six.test"];
    [manager setNegativeUrl:@"https://unknown.test/x" host:nil];
    HJAssertResolves(manager, @"https://six.test", @"https://203.0.113.2 | six.test");
}

/// A backup domain is reported with itself as the host
/// Before: only marked in one of the maps that use it
- (void)testBackupDomainIsMarkedEverywhere {
    HJDNSResolveManager *manager = [self managerWithDNS:@{
        @"https://a.test": @[@"https://backup.test", @"https://203.0.113.1"],
        @"https://b.test": @[@"https://backup.test", @"https://203.0.113.2"],
    }];
    [manager setNegativeUrl:@"https://backup.test/x" host:@"backup.test"];
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.1 | a.test");
    HJAssertResolves(manager, @"https://b.test", @"https://203.0.113.2 | b.test");
    [manager setPositiveUrl:@"https://backup.test/x" host:nil];
    HJAssertResolves(manager, @"https://a.test", @"https://backup.test | backup.test");
    HJAssertResolves(manager, @"https://b.test", @"https://backup.test | backup.test");
}

#pragma mark - The map from the server

- (void)testRemoteMapWinsAndSurvivesAFailedFetch {
    HJDNSResolveManager *manager = [HJDNSResolveManager manager];
    manager.dnsRemoteUrl = @"https://dns.test";
    __block NSDictionary *answer = @{ @"https://a.test": @[@"https://203.0.113.9"] };
    __block int asked = 0;
    manager.dnsRemoteDictBlock = ^(NSString *url, HJDNSDictBlock result) {
        XCTAssertEqualObjects(url, @"https://dns.test");
        result(answer);
        dispatch_async(dispatch_get_main_queue(), ^{ asked++; });
    };
    [manager setDefaultDNS:@{ @"https://a.test": @[@"https://203.0.113.1"], @"https://b.test": @[@"https://203.0.113.2"] }];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(asked == 1); }]);
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.9 | a.test");
    HJAssertResolves(manager, @"https://b.test", @"https://203.0.113.2 | b.test");
    
    // Before: nil, a failed fetch, threw the last map away
    answer = nil;
    [manager fetchRemoteDNS];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(asked == 2); }]);
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.9 | a.test");
    
    answer = @{};
    [manager fetchRemoteDNS];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(asked == 3); }]);
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.1 | a.test");
}

/// Before: crashed on anything that was not a list of strings
- (void)testMalformedMap {
    NSDictionary *odd = @{ @"https://a.test": @"https://203.0.113.1", @"https://b.test": @[@1, NSNull.null, @"", @"https://203.0.113.2", @"https://203.0.113.2"],
                           @"https://c.test": @[], @"https://d.test": NSNull.null, @5: @[@"https://203.0.113.3"] };
    HJDNSResolveManager *manager = [HJDNSResolveManager manager];
    manager.negativeCount = 0;
    XCTAssertNoThrow([manager setDefaultDNS:odd]);
    HJAssertResolves(manager, @"https://a.test", @"https://a.test | a.test");
    HJAssertResolves(manager, @"https://b.test", @"https://203.0.113.2 | b.test");
    HJAssertResolves(manager, @"https://c.test", @"https://c.test | c.test");
    XCTAssertTrue([manager.description containsString:@"https://203.0.113.2"]);
    NSDictionary *none = nil;
    XCTAssertNoThrow([manager setDefaultDNS:none]);
    HJAssertResolves(manager, @"https://b.test", @"https://203.0.113.2 | b.test");
}

/// Before: an answer that came late replaced a newer map
- (void)testLateAnswerDoesNotReplaceANewerOne {
    HJDNSResolveManager *manager = [HJDNSResolveManager manager];
    NSMutableArray<HJDNSDictBlock> *answers = [NSMutableArray array];
    manager.dnsRemoteDictBlock = ^(NSString *url, HJDNSDictBlock result) {
        dispatch_async(dispatch_get_main_queue(), ^{ [answers addObject:result]; });
    };
    [manager fetchRemoteDNS];
    [manager fetchRemoteDNS];
    [manager fetchRemoteDNS];
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(answers.count == 3); }]);
    answers[1](@{ @"https://a.test": @[@"https://203.0.113.2"] });
    answers[0](@{ @"https://a.test": @[@"https://203.0.113.1"] });
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.2 | a.test");
    // the newest one failed: that says nothing about the map
    answers[2](nil);
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.2 | a.test");
    answers[1](@{ @"https://a.test": @[@"https://203.0.113.3"] });
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.3 | a.test");
}

/// Before: entries that cannot be used hid the default ones
- (void)testRemoteEntriesReplaceOnlyWhenUsable {
    HJDNSResolveManager *manager = [self managerWithDNS:@{
        @"https://a.test": @[@"https://203.0.113.1"], @"https://b.test": @[@"https://203.0.113.2"],
        @"https://c.test": @[@"https://203.0.113.3"], @"https://d.test": @[@"https://203.0.113.4"],
    }];
    manager.dnsRemoteDictBlock = ^(NSString *url, HJDNSDictBlock result) {
        result((id)@{ @"https://a.test": NSNull.null, @"https://b.test": @[@7, @"no address"], @"https://c.test": @[], @"https://D.test/": @[@"https://203.0.113.9"] });
    };
    [manager fetchRemoteDNS];
    XCTAssertTrue([self waitUntil:^{ return [[manager resolveURL:[NSURL URLWithString:@"https://d.test"]].url isEqualToString:@"https://203.0.113.9"]; }]);
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.1 | a.test");
    HJAssertResolves(manager, @"https://b.test", @"https://203.0.113.2 | b.test");
    HJAssertResolves(manager, @"https://c.test", @"https://c.test | c.test");  // an empty list turns the mapping off
}

/// Before: an empty map was ignored
- (void)testDefaultMapCanBeCleared {
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.1"] }];
    [manager setDefaultDNS:@{}];
    HJAssertResolves(manager, @"https://a.test", @"https://a.test | a.test");
}

/// Before: lists that were changed afterwards changed the map with the next answer, or crashed
- (void)testMapIsCopied {
    NSMutableArray *list = [NSMutableArray arrayWithObject:@"https://203.0.113.1"];
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": list }];
    list[0] = @"https://203.0.113.2";
    manager.dnsRemoteDictBlock = ^(NSString *url, HJDNSDictBlock result) { result(@{ @"https://b.test": @[@"https://203.0.113.3"] }); };
    [manager fetchRemoteDNS];
    XCTAssertTrue([self waitUntil:^{ return [[manager resolveURL:[NSURL URLWithString:@"https://b.test"]].url isEqualToString:@"https://203.0.113.3"]; }]);
    HJAssertResolves(manager, @"https://a.test", @"https://203.0.113.1 | a.test");
}

/// Before: without effect, the entry was never found or led to a URL that cannot be loaded
- (void)testSpellingOfTheMap {
    HJDNSResolveManager *manager = [self managerWithDNS:@{
        @"HTTPS://Case.Test": @[@"https://203.0.113.1"],
        @"https://slash.test/": @[@"https://203.0.113.2/", @"https://203.0.113.3"],
        @"https://port.test:443": @[@"https://203.0.113.4:443"],
        @"http://plain.test": @[@"http://203.0.113.5"],
        @"https://nested.test": @[@"https://CASE.test/"],
        @"https://bare.test": @[@"203.0.113.6", @"https://203.0.113.7"],
    }];
    HJAssertResolves(manager, @"https://case.test/Path", @"https://203.0.113.1/Path | case.test");
    HJAssertResolves(manager, @"https://CASE.test/Path", @"https://203.0.113.1/Path | case.test");
    HJAssertResolves(manager, @"https://slash.test/x", @"https://203.0.113.2/x | slash.test");
    HJAssertResolves(manager, @"https://slash.test:443/x", @"https://203.0.113.2/x | slash.test");
    HJAssertResolves(manager, @"https://port.test/x", @"https://203.0.113.4:443/x | port.test");
    HJAssertResolves(manager, @"http://plain.test:80/x", @"http://203.0.113.5/x | plain.test");
    HJAssertResolves(manager, @"https://nested.test/x", @"https://203.0.113.1/x | case.test");
    HJAssertResolves(manager, @"https://bare.test/x", @"https://203.0.113.7/x | bare.test");
    
    [manager setNegativeUrl:@"https://203.0.113.2/x" host:@"SLASH.test"];
    HJAssertResolves(manager, @"https://slash.test/x", @"https://203.0.113.3/x | slash.test");
    [manager setNegativeUrl:@"https://203.0.113.4/x" host:@"port.test"];
    HJAssertResolves(manager, @"https://port.test/x", @"https://port.test/x | port.test");
}

/// Before: written with NSLog, whatever HJNetworkLog said
- (void)testLog {
    BOOL enabled = HJNetworkLog.enabled;
    NSMutableArray<NSString *> *messages = [NSMutableArray array];
    HJNetworkLog.handler = ^(NSString *message) { @synchronized (messages) { [messages addObject:message]; } };
    HJNetworkLog.enabled = YES;
    HJDNSResolveManager *manager = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.1"] }];
    [manager resolveURL:[NSURL URLWithString:@"https://a.test/secret?token=1"]];
    XCTAssertEqual(messages.count, 0, @"debug is off");
    manager.debug = YES;
    [manager resolveURL:[NSURL URLWithString:@"https://a.test/secret?token=1"]];
    [manager setNegativeUrl:@"https://203.0.113.1/secret" host:@"a.test"];
    XCTAssertEqual(messages.count, 2);
    XCTAssertFalse([[messages componentsJoinedByString:@""] containsString:@"secret"], @"only the servers");
    HJNetworkLog.enabled = NO;
    [manager resolveURL:[NSURL URLWithString:@"https://a.test/x"]];
    XCTAssertEqual(messages.count, 2);
    HJNetworkLog.enabled = enabled;
    HJNetworkLog.handler = nil;
}

/// A huge interval means never, not at once
- (void)testHugeAutoFetchInterval {
    HJDNSResolveManager *manager = [HJDNSResolveManager manager];
    __block int asked = 0;
    manager.dnsRemoteDictBlock = ^(NSString *url, HJDNSDictBlock result) { dispatch_async(dispatch_get_main_queue(), ^{ asked++; }); };
    for (NSNumber *interval in @[@(DBL_MAX), @(INFINITY), @(NAN), @(-1)]) manager.autoFetchInterval = interval.doubleValue;
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    XCTAssertEqual(asked, 0);
}

/// Before: a new interval counted only after the first hour
- (void)testAutoFetchInterval {
    HJDNSResolveManager *manager = [HJDNSResolveManager manager];
    __block int asked = 0;
    manager.dnsRemoteDictBlock = ^(NSString *url, HJDNSDictBlock result) { dispatch_async(dispatch_get_main_queue(), ^{ asked++; }); };
    XCTAssertEqual(manager.autoFetchInterval, 3600);
    manager.autoFetchInterval = 0.05;
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(asked >= 3); }]);
    manager.autoFetchInterval = 0;  // off
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    int last = asked;
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    XCTAssertEqual(asked, last);
}

#pragma mark - Lifetime and threads

- (void)testManagerIsReleased {
    __weak HJDNSResolveManager *weakManager = nil;
    __block HJDNSDictBlock late = nil;
    @autoreleasepool {
        HJDNSResolveManager *manager = [HJDNSResolveManager manager];
        weakManager = manager;
        manager.autoFetchInterval = 0.01;
        manager.dnsRemoteDictBlock = ^(NSString *url, HJDNSDictBlock result) {
            dispatch_async(dispatch_get_main_queue(), ^{ if (!late) late = result; });
        };
        [manager setDefaultDNS:[self nested]];
        XCTAssertTrue([self waitUntil:^{ return (BOOL)(late != nil); }]);
    }
    // Before: an answer that was still missing kept the manager
    XCTAssertTrue([self waitUntil:^{ return (BOOL)(weakManager == nil); }]);
    late(@{ @"https://a.test": @[@"https://203.0.113.1"] });
}

- (void)testInstancesAreIndependent {
    HJDNSResolveManager *first = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.1"] }];
    HJDNSResolveManager *second = [self managerWithDNS:@{ @"https://a.test": @[@"https://203.0.113.2"] }];
    [first setNegativeUrl:@"https://203.0.113.1" host:@"a.test"];
    HJAssertResolves(first, @"https://a.test", @"https://a.test | a.test");
    HJAssertResolves(second, @"https://a.test", @"https://203.0.113.2 | a.test");
}

- (void)testConcurrentUse {
    HJDNSResolveManager *manager = [self managerWithDNS:[self nested]];
    manager.dnsRemoteDictBlock = ^(NSString *url, HJDNSDictBlock result) { result(@{ @"https://d.test": @[@"https://203.0.113.4"] }); };
    HJTestConcurrently(2000, ^(size_t i) {
        NSString *value = [NSString stringWithFormat:@"https://203.0.113.%zu/x", i % 3 + 1];
        switch (i % 6) {
            case 0: [manager setNegativeUrl:value host:@"a.test"]; break;
            case 1: [manager setPositiveUrl:value host:@"a.test"]; break;
            case 2: if (i % 10 == 2) [manager fetchRemoteDNS]; break;
            case 3: if (i % 100 == 3) (void)manager.description; manager.negativeCount = i % 2 + 1; break;
            default: {
                HJDNSNode *node = [manager resolveURL:[NSURL URLWithString:@"https://a.test/x"]];
                if (![node.url hasSuffix:@"/x"]) XCTFail(@"%@", node.url);
            }
        }
    });
}

/// [N-L4] Nested mapping reachable from both key and keyWithoutPort must only increment failCount once per failure.
- (void)testNestedMapFailureIsCountedOnceAcrossPortAndPortlessKeys {
    HJDNSResolveManager *manager = [self managerWithDNS:@{
        @"https://a.test:8443": @[@"https://pool.test"],
        @"https://a.test": @[@"https://pool.test"],
        @"https://pool.test": @[@"https://203.0.113.1:8443", @"https://203.0.113.2:8443"],
    }];
    manager.negativeCount = 2;

    // One failure on 203.0.113.1:8443 should leave it usable (failCount == 1 < 2)
    [manager setNegativeUrl:@"https://203.0.113.1:8443/x" host:@"a.test:8443"];
    // Disable 203.0.113.2:8443 completely (2 failures)
    [manager setNegativeUrl:@"https://203.0.113.2:8443/x" host:@"a.test:8443"];
    [manager setNegativeUrl:@"https://203.0.113.2:8443/x" host:@"a.test:8443"];

    HJAssertResolves(manager, @"https://a.test:8443/x", @"https://203.0.113.1:8443/x | pool.test");
}

/// [N-L5] HJDNSNormalizeMap must reject values with query or fragment while allowing pure path prefixes.
- (void)testMapRejectsValuesWithQueryOrFragment {
    HJDNSResolveManager *manager = [self managerWithDNS:@{
        @"https://q.test": @[
            @"https://203.0.113.1?foo=1",
            @"https://203.0.113.2/api?bar=2",
            @"https://203.0.113.3#frag",
            @"https://203.0.113.4/api#frag"
        ],
        @"https://p.test": @[@"https://203.0.113.5/api"],
    }];
    HJAssertResolves(manager, @"https://q.test/path", @"https://q.test/path | q.test");
    HJAssertResolves(manager, @"https://p.test/path", @"https://203.0.113.5/api/path | p.test");
}

@end
