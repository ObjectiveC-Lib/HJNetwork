//
//  HJCredentialChallengeTests.m
//  HJNetwork
//
//  Offline tests: the trust objects are built from the certificates below, no server is contacted.
//

#import <XCTest/XCTest.h>
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import <HJNetwork/HJNetworkCommon.h>
#import "HJTestServer.h"

FOUNDATION_EXPORT id _Nullable HJNetworkAskChallengeHandler(HJURLSessionTaskAuthenticationChallengeBlock handler,
                                                            NSURLSession *session,
                                                            NSURLSessionTask *task,
                                                            NSURLAuthenticationChallenge *challenge,
                                                            void (^completionHandler)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *_Nullable credential));

/// Self-signed, its name is "ISRG Root X1" (the Let's Encrypt root), for self.hj.test
static NSString *const kForgedCert = @"MIIBYDCCAQagAwIBAgIJAMxAwoQRFwDlMAoGCCqGSM49BAMCMBcxFTATBgNVBAMMDElTUkcgUm9vdCBYMTAeFw0yNjEyMTUwNzQzMTlaFw0yOTAyMjIwNzQzMTlaMBcxFTATBgNVBAMMDElTUkcgUm9vdCBYMTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABCEkTo3CXOG68n42m7FnA2Fnm352VvsqDPs1yqGXd6rtHNzmGKlYwzThi7yFrZfzuBHCtoUOA/YXGqv6PFmWprqjOzA5MAkGA1UdEwQCMAAwEwYDVR0lBAwwCgYIKwYBBQUHAwEwFwYDVR0RBBAwDoIMc2VsZi5oai50ZXN0MAoGCCqGSM49BAMCA0gAMEUCIBG879p4aVNg2AxgSQ8+IlaVMAHIDB2v8XwBtPBcJ514AiEAiXlwK1pIVX09ikP9y7AT5hDinlzlta0dSkkTBRcUbzs=";
/// Self-signed, for self.hj.test
static NSString *const kSelfSignedCert = @"MIIBYDCCAQagAwIBAgIJAJXzP29L52nMMAoGCCqGSM49BAMCMBcxFTATBgNVBAMMDHNlbGYuaGoudGVzdDAeFw0yNjEyMTUwNzQzMTlaFw0yOTAyMjIwNzQzMTlaMBcxFTATBgNVBAMMDHNlbGYuaGoudGVzdDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABDCxq2Yd26FadTPdvSXd1acz9mhqhOTUgyL3OGL2bd9fsoZkd+wuQm7ElaT2eVdBR8fm4paGC4ZY4IOg0zhd/uKjOzA5MAkGA1UdEwQCMAAwEwYDVR0lBAwwCgYIKwYBBQUHAwEwFwYDVR0RBBAwDoIMc2VsZi5oai50ZXN0MAoGCCqGSM49BAMCA0gAMEUCIGT32qfcUCgJeY+iqLYRRBNmIRmDlbiYc51lwFR603fuAiEAwPKfWXnPJXFf+L5mV8bgdebIf6bu+HbRuDT0WJIVrWU=";
/// Private CA
static NSString *const kPrivateCA = @"MIIBaDCCAQ+gAwIBAgIJAOfmUBautXHwMAoGCCqGSM49BAMCMBgxFjAUBgNVBAMMDUhKIFByaXZhdGUgQ0EwHhcNMjYxMjE1MDc0MzE5WhcNMzYxMjEyMDc0MzE5WjAYMRYwFAYDVQQDDA1ISiBQcml2YXRlIENBMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEyIMhd3Po/WEy9VYCs/HtpZUb4vKEqPYhY7Fe0cwAS5G2EsWCdEmv9EZqodq6bu7i94Nuz5iy8PBuw+CGlo0ZF6NCMEAwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFPEZsbWWu7TepUm/P6pZpn7JhG6yMAoGCCqGSM49BAMCA0cAMEQCIAqatr09dP+pTX1G7OuZ1ZifJcQf09XOj4999KFxgzQyAiBhuJVIl1yEGOqAiIFbaeEnJYGFLenSrO9cWwRnMZptUw==";
/// Issued by the private CA, for api.hj.test
static NSString *const kLeafCert = @"MIIBkTCCATagAwIBAgIJAJlog4SXvNezMAoGCCqGSM49BAMCMBgxFjAUBgNVBAMMDUhKIFByaXZhdGUgQ0EwHhcNMjYxMjE1MDc0MzQ0WhcNMjkwMjIyMDc0MzQ0WjAWMRQwEgYDVQQDDAthcGkuaGoudGVzdDBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABNIFyglvGwdVWTB8zt088/xD6usTgv2xrl9IRccWZE5j3U0tRqbdQv/+wG4va1yco88f7/dtOKunN9/tRtS9uyCjazBpMAkGA1UdEwQCMAAwDgYDVR0PAQH/BAQDAgeAMBMGA1UdJQQMMAoGCCsGAQUFBwMBMBYGA1UdEQQPMA2CC2FwaS5oai50ZXN0MB8GA1UdIwQYMBaAFPEZsbWWu7TepUm/P6pZpn7JhG6yMAoGCCqGSM49BAMCA0kAMEYCIQCeDuWsKR4wIsZHYMriVVcRcBEXdBj4WEDgoyOdxIZ+FgIhALJn5tuDnRPxEWem9SmyocOIsEq2xYnh5N+bHCFGfif1";
/// Same name as kLeafCert, issued by another CA
static NSString *const kOtherCALeafCert = @"MIIBjzCCATSgAwIBAgIJAOOFN7mr4JZ7MAoGCCqGSM49BAMCMBYxFDASBgNVBAMMC0hKIE90aGVyIENBMB4XDTI2MTIxNTA3NDM0NFoXDTI5MDIyMjA3NDM0NFowFjEUMBIGA1UEAwwLYXBpLmhqLnRlc3QwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAATx9n1mVggf+sBswT1QeuDGNDy1+GrRl+tVygNIi3BmlgAQiJOcLv8lXKb49DT6tvlx13UagNUb1oR6wi8vL9DGo2swaTAJBgNVHRMEAjAAMA4GA1UdDwEB/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDATAWBgNVHREEDzANggthcGkuaGoudGVzdDAfBgNVHSMEGDAWgBTQJkF/0ME6cltO48kKMvulmjfjNDAKBggqhkjOPQQDAgNJADBGAiEAwYpXyl+uHc0/7M3q7V7Ywd9ZK3pSZR5X8lTPdr7BabYCIQDjPsW6CXrZCT57rSgZKJouhkuxtAigkn82bb5ddpL8Jg==";
/// CA of an imaginary debugging proxy, never registered in these tests, and a certificate it issued for proxied.hj.test
static NSString *const kProxyCA = @"MIIBbjCCARWgAwIBAgIJAImiqhKVrbEZMAoGCCqGSM49BAMCMBsxGTAXBgNVBAMMEEhKIFRlc3QgUHJveHkgQ0EwHhcNMjYxMjE1MDgxNjI2WhcNMzYxMjEyMDgxNjI2WjAbMRkwFwYDVQQDDBBISiBUZXN0IFByb3h5IENBMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE97R003G5KKqjE6Rfx0byue+9ozDxm49fF5Pcr4qiltrXBDCcMhoTE4e8Z4LR05zgwKPXBKLoTK1paA8ru3prf6NCMEAwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFNrFWsFOxjwVa9YfZynL1Eo/sXBvMAoGCCqGSM49BAMCA0cAMEQCIBgorLatJJ5FJ1fpdTNCD2bKzvUY83k+FFvXYw0H657OAiAdTVMt/oMcYALCyONBQrobP1mmQ4ANyeRR+IZFfVEBHQ==";
static NSString *const kProxyLeafCert = @"MIIBfjCCASOgAwIBAgIJANjauz8QWjpAMAoGCCqGSM49BAMCMBsxGTAXBgNVBAMMEEhKIFRlc3QgUHJveHkgQ0EwHhcNMjYxMjE1MDgxNjI2WhcNMjkwMjIyMDgxNjI2WjAaMRgwFgYDVQQDDA9wcm94aWVkLmhqLnRlc3QwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAAQQtJfIvzito3crqOAgxj5YBz39YQ1xpEiQh44bt/Vms4VNIf2Wn4hKPlnObyrDOCRBSuawGh5Sl4U0FUA21GAmo1EwTzAMBgNVHRMBAf8EAjAAMA4GA1UdDwEB/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDATAaBgNVHREEEzARgg9wcm94aWVkLmhqLnRlc3QwCgYIKoZIzj0EAwIDSQAwRgIhAIbYBBG28UFj/RIJMkItk4Zqi/i4gZ9rMIYaLlWGO30TAiEAznONM9gPAlrnj5CaMs+kHHQ96JRgwmL4pXMLqpGOUAQ=";

@interface HJTestProtectionSpace : NSURLProtectionSpace
@property (nonatomic) SecTrustRef trust;
@end

@implementation HJTestProtectionSpace
- (SecTrustRef)serverTrust { return _trust; }
@end

@interface HJTestTask : NSObject
@property (nonatomic, strong) NSURLRequest *currentRequest;
@end

@implementation HJTestTask
@end

@interface HJCaseSensitiveHeadersRequest : NSURLRequest
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *caseSensitiveHeaders;
@end

@implementation HJCaseSensitiveHeadersRequest
- (NSDictionary<NSString *, NSString *> *)allHTTPHeaderFields { return self.caseSensitiveHeaders; }
- (NSString *)valueForHTTPHeaderField:(NSString *)field {
    for (NSString *key in self.caseSensitiveHeaders) {
        if ([key caseInsensitiveCompare:field] == NSOrderedSame) return self.caseSensitiveHeaders[key];
    }
    return nil;
}
@end

@interface HJCredentialChallengeTests : XCTestCase
@end

@implementation HJCredentialChallengeTests {
    NSMutableArray *_trusts;
}

- (void)setUp {
    _trusts = [NSMutableArray array];
    [HJCredentialChallenge setProxyEnable:NO];
}

- (void)tearDown {
    [HJCredentialChallenge setProxyEnable:NO];
}

#pragma mark - Helpers

static NSData *HJDer(NSString *base64) {
    return [[NSData alloc] initWithBase64EncodedString:base64 options:0];
}

static NSString *HJFingerprint(NSString *base64) {
    NSData *der = HJDer(base64);
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(der.bytes, (CC_LONG)der.length, digest);
    NSMutableString *result = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [result appendFormat:@"%02X", digest[i]];
    return result;
}

- (NSURLAuthenticationChallenge *)challengeWithHost:(NSString *)host chain:(NSArray<NSString *> *)chain {
    NSMutableArray *certificates = [NSMutableArray array];
    for (NSString *base64 in chain) {
        id certificate = CFBridgingRelease(SecCertificateCreateWithData(NULL, (__bridge CFDataRef)HJDer(base64)));
        XCTAssertNotNil(certificate);
        [certificates addObject:certificate];
    }
    SecPolicyRef policy = SecPolicyCreateSSL(true, (__bridge CFStringRef)host);
    SecTrustRef trust = NULL;
    XCTAssertEqual(SecTrustCreateWithCertificates((__bridge CFArrayRef)certificates, policy, &trust), errSecSuccess);
    CFRelease(policy);
    // 2027-01-01, inside the validity of every test certificate
    SecTrustSetVerifyDate(trust, (__bridge CFDateRef)[NSDate dateWithTimeIntervalSince1970:1798761600]);
    [_trusts addObject:CFBridgingRelease(trust)];
    
    HJTestProtectionSpace *space = [[HJTestProtectionSpace alloc] initWithHost:host
                                                                          port:443
                                                                      protocol:NSURLProtectionSpaceHTTPS
                                                                         realm:nil
                                                          authenticationMethod:NSURLAuthenticationMethodServerTrust];
    space.trust = trust;
    return [[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:space
                                                      proposedCredential:nil
                                                    previousFailureCount:0
                                                         failureResponse:nil
                                                                   error:nil
                                                                  sender:(id<NSURLAuthenticationChallengeSender>)self];
}

- (BOOL)isAccepted:(NSArray<NSString *> *)chain connectedTo:(NSString *)connectedHost host:(NSString *)host {
    __block BOOL called = NO;
    __block BOOL accepted = NO;
    [HJCredentialChallenge challenge:[self challengeWithHost:connectedHost chain:chain]
                                host:host
                   completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
        called = YES;
        accepted = (disposition == NSURLSessionAuthChallengeUseCredential);
        XCTAssertEqual(accepted, credential != nil);
    }];
    XCTAssertTrue(called, @"the completion handler must be called synchronously");
    return accepted;
}

#pragma mark - Untrusted certificates

- (void)testRejectsCertificateNamedLikeARootCA {
    XCTAssertFalse([self isAccepted:@[kForgedCert] connectedTo:@"self.hj.test" host:@"self.hj.test"]);
}

/// Before: the name matched the built-in root CA list, and an IP address skipped the failed evaluation.
- (void)testRejectsCertificateNamedLikeARootCAOnIPAddress {
    XCTAssertFalse([self isAccepted:@[kForgedCert] connectedTo:@"10.0.0.1" host:@"self.hj.test"]);
    XCTAssertFalse([self isAccepted:@[kForgedCert] connectedTo:@"10.0.0.1" host:@"10.0.0.1"]);
    XCTAssertFalse([self isAccepted:@[kForgedCert] connectedTo:@"10.0.0.1" host:nil]);
}

- (void)testRejectsUnregisteredSelfSignedCertificate {
    XCTAssertFalse([self isAccepted:@[kSelfSignedCert] connectedTo:@"self.hj.test" host:@"self.hj.test"]);
}

- (void)testReportsTheSystemErrorForUntrustedCertificates {
    [HJCredentialChallenge challenge:[self challengeWithHost:@"self.hj.test" chain:@[kSelfSignedCert]]
                                host:nil
                   completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
        XCTAssertEqual(disposition, NSURLSessionAuthChallengePerformDefaultHandling);
    }];
}

#pragma mark - Registered certificates

/// Registered fingerprints cannot be removed, so each of these tests uses certificates no other test relies on.
- (void)testAcceptsRegisteredServerCertificate {
    NSString *fingerprint = HJFingerprint(kOtherCALeafCert);
    XCTAssertFalse([self isAccepted:@[kOtherCALeafCert] connectedTo:@"10.0.0.1" host:nil]);
    
    // the format printed by openssl, in lower case
    NSMutableArray *bytes = [NSMutableArray array];
    for (NSUInteger i = 0; i < fingerprint.length; i += 2) {
        [bytes addObject:[fingerprint substringWithRange:NSMakeRange(i, 2)].lowercaseString];
    }
    [HJCredentialChallenge setCertificatePublicKeys:@[[bytes componentsJoinedByString:@":"]]];
    XCTAssertTrue([self isAccepted:@[kOtherCALeafCert] connectedTo:@"10.0.0.1" host:nil]);
    XCTAssertFalse([self isAccepted:@[kSelfSignedCert] connectedTo:@"10.0.0.1" host:nil]);
}

- (void)testRegisteredCAHasToIssueTheCertificateForTheHost {
    NSArray *chain = @[kLeafCert, kPrivateCA];
    XCTAssertFalse([self isAccepted:chain connectedTo:@"api.hj.test" host:nil]);
    
    [HJCredentialChallenge setCertificatePublicKeys:@[HJFingerprint(kPrivateCA)]];
    XCTAssertTrue([self isAccepted:chain connectedTo:@"api.hj.test" host:nil]);
    XCTAssertTrue([self isAccepted:chain connectedTo:@"10.0.0.1" host:@"api.hj.test"]);
    XCTAssertTrue([self isAccepted:chain connectedTo:@"10.0.0.1" host:@"api.hj.test:8443"]);
    XCTAssertFalse([self isAccepted:chain connectedTo:@"evil.hj.test" host:@"evil.hj.test"]);
    // The CA is in the chain but did not issue the certificate
    NSArray *unrelated = @[kSelfSignedCert, kPrivateCA];
    XCTAssertFalse([self isAccepted:unrelated connectedTo:@"self.hj.test" host:nil]);
}

#pragma mark - proxyEnable and securityPolicy

- (void)testProxyEnableAcceptsAnyCertificate {
    [HJCredentialChallenge setProxyEnable:YES];
    XCTAssertTrue([self isAccepted:@[kSelfSignedCert] connectedTo:@"10.0.0.1" host:nil]);
}

/// Before: the handler never looked at securityPolicy.
- (void)testDefaultHandlerAppliesSecurityPolicy {
    XCTAssertFalse([self isSelfSignedCertificateAcceptedWithPolicy:[AFSecurityPolicy defaultPolicy]]);
    
    AFSecurityPolicy *pinned = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModeCertificate
                                                withPinnedCertificates:[NSSet setWithObject:HJDer(kSelfSignedCert)]];
    pinned.allowInvalidCertificates = YES;
    XCTAssertTrue([self isSelfSignedCertificateAcceptedWithPolicy:pinned]);
    
    pinned.pinnedCertificates = [NSSet setWithObject:HJDer(kForgedCert)];
    XCTAssertFalse([self isSelfSignedCertificateAcceptedWithPolicy:pinned]);
}

- (BOOL)isSelfSignedCertificateAcceptedWithPolicy:(AFSecurityPolicy *)policy {
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.securityPolicy = policy;
    HJTestTask *task = [HJTestTask new];
    task.currentRequest = [NSURLRequest requestWithURL:[NSURL URLWithString:@"https://self.hj.test/"]];
    __block NSUInteger calls = 0;
    id result = config.sessionAuthenticationChallengeHandler([NSURLSession sharedSession],
                                                             (NSURLSessionTask *)task,
                                                             [self challengeWithHost:@"self.hj.test" chain:@[kSelfSignedCert]],
                                                             ^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
        calls += 1;
    });
    // AFNetworking calls the handler itself when it gets a credential
    XCTAssertEqual(calls, result ? 0 : 1);
    return result != nil;
}

- (void)testCertificatePinningNeedsAValidChainUnlessInvalidCertificatesAreAllowed {
    AFSecurityPolicy *pinned = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModeCertificate
                                                withPinnedCertificates:[NSSet setWithObject:HJDer(kSelfSignedCert)]];
    XCTAssertFalse([self isSelfSignedCertificateAcceptedWithPolicy:pinned]);
}

- (void)testPublicKeyPinning {
    AFSecurityPolicy *pinned = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModePublicKey
                                                withPinnedCertificates:[NSSet setWithObject:HJDer(kSelfSignedCert)]];
    pinned.allowInvalidCertificates = YES;
    XCTAssertTrue([self isSelfSignedCertificateAcceptedWithPolicy:pinned]);
    pinned.pinnedCertificates = [NSSet setWithObject:HJDer(kForgedCert)];
    XCTAssertFalse([self isSelfSignedCertificateAcceptedWithPolicy:pinned]);
}

- (void)testIgnoringTheDomainDoesNotAcceptUntrustedCertificates {
    AFSecurityPolicy *policy = [AFSecurityPolicy defaultPolicy];
    policy.validatesDomainName = NO;
    XCTAssertFalse([self isSelfSignedCertificateAcceptedWithPolicy:policy]);
}

#pragma mark - Other input

- (void)testLeavesOtherAuthenticationMethodsToTheSystem {
    NSURLProtectionSpace *space = [[NSURLProtectionSpace alloc] initWithHost:@"a.com" port:80 protocol:NSURLProtectionSpaceHTTP
                                                                       realm:nil authenticationMethod:NSURLAuthenticationMethodHTTPBasic];
    NSURLAuthenticationChallenge *challenge = [[NSURLAuthenticationChallenge alloc] initWithProtectionSpace:space
                                                                                         proposedCredential:nil
                                                                                       previousFailureCount:0
                                                                                            failureResponse:nil
                                                                                                      error:nil
                                                                                                     sender:(id<NSURLAuthenticationChallengeSender>)self];
    __block BOOL called = NO;
    [HJCredentialChallenge challenge:challenge host:nil completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
        called = YES;
        XCTAssertEqual(disposition, NSURLSessionAuthChallengePerformDefaultHandling);
        XCTAssertNil(credential);
    }];
    XCTAssertTrue(called);
}

- (void)testIsIPAddress {
    for (NSString *address in @[@"127.0.0.1", @"255.255.255.255", @"::1", @"fe80::1", @"2001:db8::ff00:42:8329"]) {
        XCTAssertTrue([HJCredentialChallenge isIPAddress:address], @"%@", address);
    }
    for (NSString *address in @[@"", @"a.com", @"1.2.3", @"256.1.1.1", @"1.2.3.4:80", @"[::1]"]) {
        XCTAssertFalse([HJCredentialChallenge isIPAddress:address], @"%@", address);
    }
    NSString *none = nil;
    XCTAssertFalse([HJCredentialChallenge isIPAddress:none]);
}

#pragma mark - Real TLS connection

/// The whole path: NSURLSession, AFNetworking, the default handler of HJNetworkConfig, a self-signed server.
- (void)testConnectionToSelfSignedServer {
    HJTestServer *server = [HJTestServer TLSServerWithHandler:^(HJTestServerRequest *request) {
        return [HJTestServerResponse text:@"hello"];
    }];
    XCTAssertNotNil(server);
    
    NSError *error = [self errorConnectingTo:server.baseUrl];
    XCTAssertEqualObjects(error.domain, NSURLErrorDomain);
    XCTAssertEqual(error.code, NSURLErrorServerCertificateUntrusted);
    XCTAssertEqual(server.requests.count, 0);
    
    [HJCredentialChallenge setProxyEnable:YES];
    XCTAssertNil([self errorConnectingTo:server.baseUrl]);
    [HJCredentialChallenge setProxyEnable:NO];
    XCTAssertNotNil([self errorConnectingTo:server.baseUrl]);
    
    [HJCredentialChallenge setCertificatePublicKeys:@[HJTestServer.certificateFingerprint]];
    XCTAssertNil([self errorConnectingTo:server.baseUrl]);
    XCTAssertEqual(server.requests.count, 2);
}

- (NSError *)errorConnectingTo:(NSString *)url {
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.sessionConfiguration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    AFHTTPSessionManager *manager = [[AFHTTPSessionManager alloc] initWithSessionConfiguration:config.sessionConfiguration];
    manager.responseSerializer = [AFHTTPResponseSerializer serializer];
    [manager setAuthenticationChallengeHandler:config.sessionAuthenticationChallengeHandler];
    
    __block NSError *result = nil;
    XCTestExpectation *done = [self expectationWithDescription:url];
    [manager GET:url parameters:nil headers:nil progress:nil success:^(NSURLSessionDataTask *task, id response) {
        XCTAssertEqualObjects(response, [@"hello" dataUsingEncoding:NSUTF8StringEncoding]);
        [done fulfill];
    } failure:^(NSURLSessionDataTask *task, NSError *error) {
        result = error;
        [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:30];
    [manager invalidateSessionCancelingTasks:YES resetSession:NO];
    return result;
}

#pragma mark - Root certificate installed by hand

/// To cover the interesting case install kProxyCA first: xcrun simctl keychain booted add-root-cert proxy-ca.pem
/// The system then trusts this chain like the one of a debugging proxy. Both with and without it the answer is no.
- (void)testRejectsUnregisteredCAWhateverThePolicyAndHost {
    NSArray *chain = @[kProxyLeafCert, kProxyCA];
    for (NSString *host in @[@"proxied.hj.test", @"other.com", @"[::1]:8443", @"[::1"]) {
        XCTAssertFalse([self isAccepted:chain connectedTo:@"proxied.hj.test" host:host], @"%@", host);
    }
    AFSecurityPolicy *pinned = [AFSecurityPolicy policyWithPinningMode:AFSSLPinningModePublicKey
                                                withPinnedCertificates:[NSSet setWithObject:HJDer(kProxyLeafCert)]];
    AFSecurityPolicy *anyDomain = [AFSecurityPolicy defaultPolicy];
    anyDomain.validatesDomainName = NO;
    for (AFSecurityPolicy *policy in @[pinned, anyDomain]) {
        [HJCredentialChallenge challenge:[self challengeWithHost:@"proxied.hj.test" chain:chain] host:nil securityPolicy:policy
                       completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
            XCTAssertNil(credential);
            XCTAssertEqual(disposition, NSURLSessionAuthChallengeCancelAuthenticationChallenge);
        }];
    }
}

#pragma mark - Certificates registered for one config

- (void)testConfigFingerprintsApplyToThatConfigOnly {
    HJNetworkConfig *config = [HJNetworkConfig config], *other = [HJNetworkConfig config];
    NSArray *chain = @[kProxyLeafCert, kProxyCA];
    XCTAssertFalse([self isChain:chain host:@"proxied.hj.test" acceptedBy:config]);
    
    config.trustedCertificateFingerprints = @[HJFingerprint(kProxyCA).lowercaseString];
    XCTAssertTrue([self isChain:chain host:@"proxied.hj.test" acceptedBy:config]);
    XCTAssertFalse([self isChain:chain host:@"bank.com" acceptedBy:config]);
    XCTAssertFalse([self isChain:chain host:@"proxied.hj.test" acceptedBy:other]);
    
    config.trustedCertificateFingerprints = nil;
    XCTAssertFalse([self isChain:chain host:@"proxied.hj.test" acceptedBy:config]);
}

- (BOOL)isChain:(NSArray *)chain host:(NSString *)host acceptedBy:(HJNetworkConfig *)config {
    HJTestTask *task = [HJTestTask new];
    task.currentRequest = [NSURLRequest requestWithURL:[NSURL URLWithString:[@"https://" stringByAppendingString:host]]];
    return config.sessionAuthenticationChallengeHandler([NSURLSession sharedSession], (NSURLSessionTask *)task,
                                                        [self challengeWithHost:host chain:chain],
                                                        ^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
    }) != nil;
}

/// [H1] Default challenge handler must read Host header case-insensitively (e.g. @"Host").
- (void)testDefaultChallengeHandlerReadsCaseInsensitiveHostHeader {
    HJNetworkConfig *config = [HJNetworkConfig config];
    config.trustedCertificateFingerprints = @[HJFingerprint(kPrivateCA)];
    NSArray *chain = @[kLeafCert, kPrivateCA]; // valid for api.hj.test, NOT 203.0.113.1
    HJCaseSensitiveHeadersRequest *request = [[HJCaseSensitiveHeadersRequest alloc] initWithURL:[NSURL URLWithString:@"https://203.0.113.1/v1"]];
    request.caseSensitiveHeaders = @{ @"Host": @"api.hj.test" };
    XCTAssertNil(request.allHTTPHeaderFields[@"host"]);
    HJTestTask *task = [HJTestTask new];
    task.currentRequest = request;
    id credential = config.sessionAuthenticationChallengeHandler([NSURLSession sharedSession], (NSURLSessionTask *)task,
                                                                 [self challengeWithHost:@"203.0.113.1" chain:chain],
                                                                 ^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *cred) {});
    XCTAssertNotNil(credential);
}

/// [N-L10] Challenge handler returning @YES or @NO must be rejected (not matched against NSURLSessionAuthChallengeDisposition).
- (void)testChallengeHandlerRejectsBooleanNumbers {
    NSURLAuthenticationChallenge *challenge = [self challengeWithHost:@"api.hj.test" chain:@[kLeafCert, kPrivateCA]];
    for (NSNumber *boolean in @[@YES, @NO]) {
        id answer = HJNetworkAskChallengeHandler(^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *c,
                                                     void (^completionHandler)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) {
            return boolean;
        }, NSURLSession.sharedSession, (NSURLSessionTask *)[HJTestTask new], challenge, ^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {});
        XCTAssertEqualObjects(answer, @(NSURLSessionAuthChallengeCancelAuthenticationChallenge), @"boolean %@", boolean);
        XCTAssertTrue(CFGetTypeID((__bridge CFTypeRef)answer) != CFBooleanGetTypeID());
    }

    // Genuine integer disposition must still be accepted
    id validAnswer = HJNetworkAskChallengeHandler(^id(NSURLSession *session, NSURLSessionTask *task, NSURLAuthenticationChallenge *c,
                                                      void (^completionHandler)(NSURLSessionAuthChallengeDisposition, NSURLCredential *)) {
        return @(NSURLSessionAuthChallengePerformDefaultHandling);
    }, NSURLSession.sharedSession, (NSURLSessionTask *)[HJTestTask new], challenge, ^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {});
    XCTAssertEqualObjects(validAnswer, @(NSURLSessionAuthChallengePerformDefaultHandling));
}

@end
