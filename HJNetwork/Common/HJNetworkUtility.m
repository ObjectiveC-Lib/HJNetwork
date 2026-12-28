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
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // MD5 is used for cache/file keys, not cryptographic security
    CC_MD5_CTX ctx;
    CC_MD5_Init(&ctx);
    CC_MD5_CTX *ctxPtr = &ctx;
    [data enumerateByteRangesUsingBlock:^(const void *bytes, NSRange byteRange, BOOL *stop) {
        const uint8_t *cursor = bytes;
        NSUInteger remaining = byteRange.length;
        while (remaining > 0) {
            CC_LONG chunk = (CC_LONG)MIN(remaining, (NSUInteger)UINT32_MAX);
            CC_MD5_Update(ctxPtr, cursor, chunk);
            cursor += chunk;
            remaining -= chunk;
        }
    }];
    CC_MD5_Final(digest, &ctx);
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
