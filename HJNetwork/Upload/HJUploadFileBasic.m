//
//  HJUploadFileBasic.m
//  HJNetwork
//
//  Created by navy on 2022/9/7.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJUploadFileBasic.h"
#if __has_include(<HJNetwork/HJNetworkUtility.h>)
#import <HJNetwork/HJNetworkUtility.h>
#else
#import "HJNetworkUtility.h"
#endif
#import "HJUploadPrivate.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSString *HJUploadContentTypeForPathExtension(NSString *extension) {
    UTType *type = extension.length > 0 ? [UTType typeWithFilenameExtension:extension] : nil;
    return type.preferredMIMEType ?: @"application/octet-stream";
}

NSString *HJUploadCreateId(NSString *name) {
    return HJNetworkMD5String([name stringByAppendingString:NSUUID.UUID.UUIDString]);
}

NSString *HJUploadFinalMD5String(CC_MD5_CTX *context) {
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // for comparing files with the server, not for security
    CC_MD5_Final(digest, context);
#pragma clang diagnostic pop
    NSMutableString *result = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_MD5_DIGEST_LENGTH; i++) [result appendFormat:@"%02x", digest[i]];
    return result;
}

NSString *HJFileMD5String(NSString *filePath, NSInteger bufferSize) {
    if (filePath.length == 0) return nil;
    
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:filePath];
    if (!file) return nil;
    
    NSUInteger length = bufferSize > 0 ? MIN((NSUInteger)bufferSize, 1024 * 1024) : 64 * 1024;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // for comparing files with the server, not for security
    CC_MD5_CTX context;
    CC_MD5_Init(&context);
    BOOL hasMore = YES, hasFailed = NO;
    while (hasMore && !hasFailed) {
        @autoreleasepool {
            NSData *data = [file readDataUpToLength:length error:NULL];
            hasFailed = data == nil;
            hasMore = data.length > 0;
            CC_MD5_Update(&context, data.bytes, (CC_LONG)data.length);
        }
    }
#pragma clang diagnostic pop
    [file closeAndReturnError:NULL];
    return hasFailed ? nil : HJUploadFinalMD5String(&context);
}

@implementation HJUploadFileBasic

- (NSString *)MD5 {
    return self.knownMD5;
}

- (NSString *)cryptoMD5 {
    return self.knownCryptoMD5;
}

#pragma mark - NSSecureCoding

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if (self = [super init]) {
        self.isSingle = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(isSingle))] boolValue];
        self.cryptoEnable = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(cryptoEnable))] boolValue];
        self.size = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(size))] unsignedLongLongValue];
        self.cryptoSize = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(cryptoSize))] unsignedLongLongValue];
        self.bufferSize = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(bufferSize))] unsignedLongLongValue];
        self.knownMD5 = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(MD5))];
        self.knownCryptoMD5 = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(cryptoMD5))];
        self.requestUrl = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(requestUrl))];
        HJUploadStatus status = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(status))] unsignedIntegerValue];
        self.status = status == HJUploadStatusProcessing ? HJUploadStatusWaiting : status;
        NSData *info = [coder decodeObjectOfClass:[NSData class] forKey:NSStringFromSelector(@selector(callbackInfo))];
        if (info) {
            NSSet *classes = [NSSet setWithObjects:[NSDictionary class], [NSArray class], [NSString class], [NSNumber class],
                              [NSData class], [NSDate class], [NSNull class], [NSURL class], nil];
            self.callbackInfo = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:info error:NULL];
        }
        NSString *domain = [coder decodeObjectOfClass:[NSString class] forKey:@"errorDomain"];
        if (domain) {
            NSString *description = [coder decodeObjectOfClass:[NSString class] forKey:@"errorDescription"];
            self.error = [NSError errorWithDomain:domain
                                             code:[coder decodeIntegerForKey:@"errorCode"]
                                         userInfo:description ? @{ NSLocalizedDescriptionKey: description } : nil];
        }
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:[NSNumber numberWithBool:self.isSingle] forKey:NSStringFromSelector(@selector(isSingle))];
    [coder encodeObject:[NSNumber numberWithBool:self.cryptoEnable] forKey:NSStringFromSelector(@selector(cryptoEnable))];
    [coder encodeObject:[NSNumber numberWithUnsignedLongLong:self.size] forKey:NSStringFromSelector(@selector(size))];
    [coder encodeObject:[NSNumber numberWithUnsignedLongLong:self.cryptoSize] forKey:NSStringFromSelector(@selector(cryptoSize))];
    [coder encodeObject:[NSNumber numberWithUnsignedLongLong:self.bufferSize] forKey:NSStringFromSelector(@selector(bufferSize))];
    [coder encodeObject:self.knownMD5 forKey:NSStringFromSelector(@selector(MD5))];
    [coder encodeObject:self.knownCryptoMD5 forKey:NSStringFromSelector(@selector(cryptoMD5))];
    [coder encodeObject:self.requestUrl forKey:NSStringFromSelector(@selector(requestUrl))];
    [coder encodeObject:[NSNumber numberWithUnsignedInteger:self.status] forKey:NSStringFromSelector(@selector(status))];
    // Both come from the server or the app, and can have objects that can't be encoded: that would be an exception
    id info = self.callbackInfo;
    if (info) {
        [coder encodeObject:[NSKeyedArchiver archivedDataWithRootObject:info requiringSecureCoding:YES error:NULL]
                     forKey:NSStringFromSelector(@selector(callbackInfo))];
    }
    NSError *error = self.error;
    if (error) {
        [coder encodeObject:error.domain forKey:@"errorDomain"];
        [coder encodeInteger:error.code forKey:@"errorCode"];
        [coder encodeObject:error.localizedDescription forKey:@"errorDescription"];
    }
}

#pragma mark - NSCopying

- (id)copyWithZone:(NSZone *)zone {
    HJUploadFileBasic *basic = [[[self class] allocWithZone:zone] init];
    basic.isSingle = self.isSingle;
    basic.cryptoEnable = self.cryptoEnable;
    basic.size = self.size;
    basic.cryptoSize = self.cryptoSize;
    basic.bufferSize = self.bufferSize;
    basic.knownMD5 = self.knownMD5;
    basic.knownCryptoMD5 = self.knownCryptoMD5;
    basic.requestUrl = self.requestUrl;
    HJUploadStatus status = self.status;
    basic.status = status == HJUploadStatusProcessing ? HJUploadStatusWaiting : status;
    basic.callbackInfo = self.callbackInfo;
    basic.error = self.error;
    return basic;
}

@end
