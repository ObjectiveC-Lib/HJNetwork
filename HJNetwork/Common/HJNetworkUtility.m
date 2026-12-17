//
//  HJNetworkUtility.m
//  HJNetwork
//

#import "HJNetworkUtility.h"
#import <CommonCrypto/CommonDigest.h>
#import <arpa/inet.h>

BOOL HJNetworkIsIPAddress(NSString *string) {
    const char *utf8 = string.UTF8String;
    if (!utf8) return NO;
    
    struct in_addr ipv4;
    struct in6_addr ipv6;
    return inet_pton(AF_INET, utf8, &ipv4) == 1 || inet_pton(AF_INET6, utf8, &ipv6) == 1;
}

NSString *HJNetworkMD5Data(NSData *data) {
    if (!data) return nil;
    
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
#pragma clang diagnostic pop
    
    NSMutableString *output = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) {
        [output appendFormat:@"%02x", digest[i]];
    }
    return output;
}

NSString *HJNetworkMD5String(NSString *string) {
    return HJNetworkMD5Data([string dataUsingEncoding:NSUTF8StringEncoding]);
}
