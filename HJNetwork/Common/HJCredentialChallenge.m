//
//  HJCredentialChallenge.m
//  HJNetwork
//
//  Created by navy on 2022/10/27.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJCredentialChallenge.h"
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import "HJNetworkLog.h"
#import "HJNetworkUtility.h"
#import <CommonCrypto/CommonDigest.h>

static NSString *const HJEnableProxyKey = @"HJEnableProxy";

/// Upper case SHA-256 fingerprints, guarded by @synchronized on the class.
static NSMutableSet<NSString *> *_registeredFingerprints = nil;

/// A Host header may carry a port: "a.com:8443", "[::1]:8443".
static NSString *HJHostWithoutPort(NSString *host) {
    if (host.length == 0 || HJNetworkIsIPAddress(host)) return host;
    
    if ([host hasPrefix:@"["]) {
        NSRange end = [host rangeOfString:@"]"];
        return end.location == NSNotFound ? host : [host substringWithRange:NSMakeRange(1, end.location - 1)];
    }
    NSRange colon = [host rangeOfString:@":"];
    return colon.location == NSNotFound ? host : [host substringToIndex:colon.location];
}

/// "ab:cd" and "AB CD" are the same as "ABCD"
static NSSet<NSString *> *HJNormalizedFingerprints(NSArray<NSString *> *fingerprints) {
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@": "];
    NSMutableSet *set = [NSMutableSet set];
    for (NSString *fingerprint in fingerprints) {
        [set addObject:[[fingerprint componentsSeparatedByCharactersInSet:separators] componentsJoinedByString:@""].uppercaseString];
    }
    return set;
}

static NSString *HJCertificateFingerprint(SecCertificateRef certificate) {
    NSData *data = CFBridgingRelease(SecCertificateCopyData(certificate));
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *output = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [output appendFormat:@"%02X", digest[i]];
    }
    return output;
}

/// Evaluates the chain, the dates and the host name.
static BOOL HJEvaluateTrust(SecTrustRef trust, NSString *host) {
    SecPolicyRef policy = SecPolicyCreateSSL(true, (__bridge CFStringRef)host);
    OSStatus status = SecTrustSetPolicies(trust, policy);
    CFRelease(policy);
    return status == errSecSuccess && SecTrustEvaluateWithError(trust, NULL);
}

/// YES if the last evaluation succeeded only because of a root certificate that was installed by hand,
/// such as the one of a debugging proxy. Roots shipped with the system give kSecTrustResultUnspecified.
static BOOL HJTrustedByUserInstalledRoot(SecTrustRef trust) {
    SecTrustResultType result = kSecTrustResultInvalid;
    return SecTrustGetTrustResult(trust, &result) == errSecSuccess && result == kSecTrustResultProceed;
}

@implementation HJCredentialChallenge

#pragma mark - Settings

+ (void)setCertificatePublicKeys:(NSArray<NSString *> *)keys {
    NSSet *fingerprints = HJNormalizedFingerprints(keys);
    @synchronized ([HJCredentialChallenge class]) {
        if (!_registeredFingerprints) _registeredFingerprints = [NSMutableSet set];
        [_registeredFingerprints unionSet:fingerprints];
    }
}

+ (BOOL)proxyEnable {
    return [[NSUserDefaults standardUserDefaults] boolForKey:HJEnableProxyKey];
}

+ (void)setProxyEnable:(BOOL)enable {
    [[NSUserDefaults standardUserDefaults] setBool:enable forKey:HJEnableProxyKey];
}

+ (BOOL)isIPAddress:(NSString *)address {
    return HJNetworkIsIPAddress(address);
}

#pragma mark - Challenge

+ (void)challenge:(NSURLAuthenticationChallenge *)challenge
             host:(NSString *)host
completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential))completionHandler {
    [self challenge:challenge host:host securityPolicy:nil completionHandler:completionHandler];
}

+ (void)challenge:(NSURLAuthenticationChallenge *)challenge
             host:(NSString *)host
   securityPolicy:(AFSecurityPolicy *)securityPolicy
completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential))completionHandler {
    [self challenge:challenge host:host securityPolicy:securityPolicy trustedFingerprints:nil completionHandler:completionHandler];
}

+ (void)challenge:(NSURLAuthenticationChallenge *)challenge
             host:(NSString *)host
   securityPolicy:(AFSecurityPolicy *)securityPolicy
trustedFingerprints:(NSArray<NSString *> *)trustedFingerprints
completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential))completionHandler {
    NSURLCredential *credential = nil;
    NSURLSessionAuthChallengeDisposition disposition = NSURLSessionAuthChallengePerformDefaultHandling;
    
    NSURLProtectionSpace *space = challenge.protectionSpace;
    SecTrustRef trust = NULL;
    if ([space.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) {
        trust = space.serverTrust;
    }
    if (trust) {
        disposition = [self dispositionForTrust:trust
                                  connectedHost:space.host
                                           host:HJHostWithoutPort(host)
                                 securityPolicy:securityPolicy
                            trustedFingerprints:trustedFingerprints];
        if (disposition == NSURLSessionAuthChallengeUseCredential) {
            credential = [NSURLCredential credentialForTrust:trust];
        } else {
            HJLog(nil, @"Untrusted certificate, connected to: %@, host: %@", space.host, host);
        }
    }
    
    if (completionHandler) {
        completionHandler(disposition, credential);
    }
}

+ (NSURLSessionAuthChallengeDisposition)dispositionForTrust:(SecTrustRef)trust
                                              connectedHost:(NSString *)connectedHost
                                                       host:(NSString *)host
                                             securityPolicy:(AFSecurityPolicy *)securityPolicy
                                        trustedFingerprints:(NSArray<NSString *> *)trustedFingerprints {
    if (host.length == 0) host = connectedHost;
    
    NSMutableSet<NSString *> *fingerprints = [HJNormalizedFingerprints(trustedFingerprints) mutableCopy];
    @synchronized ([HJCredentialChallenge class]) {
        if (_registeredFingerprints) [fingerprints unionSet:_registeredFingerprints];
    }
    if ([self isTrust:trust registeredIn:fingerprints connectedHost:connectedHost host:host]) {
        return NSURLSessionAuthChallengeUseCredential;
    }
    
    NSString *validHost = nil;
    if (HJEvaluateTrust(trust, host)) {
        validHost = host;
    } else if (![connectedHost isEqualToString:host] && HJEvaluateTrust(trust, connectedHost)) {
        validHost = connectedHost;
    }
    
    BOOL accepted = NO;
    // The default policy asks for nothing more than the evaluation above.
    BOOL customPolicy = securityPolicy && (securityPolicy.SSLPinningMode != AFSSLPinningModeNone ||
                                           securityPolicy.allowInvalidCertificates ||
                                           !securityPolicy.validatesDomainName);
    if (!customPolicy) {
        accepted = validHost && !HJTrustedByUserInstalledRoot(trust);
    } else if (validHost && HJTrustedByUserInstalledRoot(trust) && !securityPolicy.allowInvalidCertificates) {
        accepted = NO;
    } else {
        accepted = [securityPolicy evaluateServerTrust:trust forDomain:validHost ?: host];
        if (accepted && !securityPolicy.allowInvalidCertificates) {
            accepted = !HJTrustedByUserInstalledRoot(trust);
        }
    }
    
    if (accepted || [self proxyEnable]) {
        return NSURLSessionAuthChallengeUseCredential;
    }
    // The system rejects this trust as well and reports why. In the other cases it could accept it.
    if (!validHost && !customPolicy) {
        return NSURLSessionAuthChallengePerformDefaultHandling;
    }
    return NSURLSessionAuthChallengeCancelAuthenticationChallenge;
}

/// A registered server certificate is trusted as is. A registered CA has to have issued a valid certificate for the host:
/// its own certificate is public, so finding it in the chain proves nothing.
+ (BOOL)isTrust:(SecTrustRef)trust
   registeredIn:(NSSet<NSString *> *)fingerprints
  connectedHost:(NSString *)connectedHost
           host:(NSString *)host {
    if (fingerprints.count == 0) return NO;
    
    NSArray *chain = CFBridgingRelease(SecTrustCopyCertificateChain(trust));
    NSMutableArray *anchors = [NSMutableArray array];
    for (NSUInteger i = 0; i < chain.count; i++) {
        SecCertificateRef certificate = (__bridge SecCertificateRef)chain[i];
        if (![fingerprints containsObject:HJCertificateFingerprint(certificate)]) continue;
        if (i == 0) return YES;
        [anchors addObject:chain[i]];
    }
    if (anchors.count == 0) return NO;
    
    SecTrustSetAnchorCertificates(trust, (__bridge CFArrayRef)anchors);
    SecTrustSetAnchorCertificatesOnly(trust, true);
    BOOL valid = HJEvaluateTrust(trust, host) || HJEvaluateTrust(trust, connectedHost);
    if (!valid) {
        // Back to the system roots
        SecTrustSetAnchorCertificates(trust, NULL);
        SecTrustSetAnchorCertificatesOnly(trust, false);
    }
    return valid;
}

@end
