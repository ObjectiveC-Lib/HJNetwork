//
//  HJUploadCustomConfig.m
//  HJNetworkDemo
//
//  Created by navy on 2024/4/9.
//

#import "HJUploadCustomConfig.h"
#import <CommonCrypto/CommonCryptor.h>

@implementation HJUploadCustomConfig

- (instancetype)init {
    self = [super init];
    if (self) {
        self.fragmentEnable = YES;
        self.fragmentSize = 1*1024*1024;
        
        self.retryEnable = YES;
        self.allowBackground = YES;
        self.maxConcurrentCount = 3;
        self.formType = HJUploadFormTypeStream;
    }
    return self;
}

/// The random start value, and the data filled up to the next block
static unsigned long long DMEncryptedSize(unsigned long long size) {
    return kCCBlockSizeAES128 + (size / kCCBlockSizeAES128 + 1) * kCCBlockSizeAES128;
}

- (unsigned long long)cryptoDataSize:(unsigned long long)size {
    unsigned long long rest = size % self.bufferSize;
    return size / self.bufferSize * DMEncryptedSize(self.bufferSize) + (rest > 0 ? DMEncryptedSize(rest) : 0);
}

- (NSData *)cryptoData:(NSData *)data {
    // Only for the example: an app gets its key from a safe place
    static const uint8_t key[kCCKeySizeAES256] = "HJNetwork example key, not safe";
    NSMutableData *result = [NSMutableData dataWithLength:(NSUInteger)DMEncryptedSize(data.length)];
    uint8_t *bytes = result.mutableBytes;
    if (SecRandomCopyBytes(kSecRandomDefault, kCCBlockSizeAES128, bytes) != errSecSuccess) return nil;
    size_t length = 0;
    CCCryptorStatus status = CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, key, sizeof(key), bytes,
                                     data.bytes, data.length, bytes + kCCBlockSizeAES128, result.length - kCCBlockSizeAES128, &length);
    return status == kCCSuccess ? result : nil;
}

@end
