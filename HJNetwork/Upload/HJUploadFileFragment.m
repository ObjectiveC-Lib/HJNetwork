//
//  HJUploadFileFragment.m
//  HJNetwork
//
//  Created by navy on 2022/9/2.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJUploadFileFragment.h"
#if __has_include(<HJNetwork/HJNetworkUtility.h>)
#import <HJNetwork/HJNetworkUtility.h>
#else
#import "HJNetworkUtility.h"
#endif
#import "HJUploadPrivate.h"
#include <limits.h>

@implementation HJUploadFileFragment

- (NSData *)fetchData {
    NSData *data = [self fetchData:(NSUInteger)self.size offset:0];
    return data.length == self.size ? data : nil;
}

/// The file is open only here: an app can have few open files, and a file can have many fragments
- (NSData *)fetchData:(NSUInteger)length offset:(unsigned long long)offset {
    if (offset > self.size || self.offset > ULLONG_MAX - offset) return nil;
    NSString *path = self.block.absolutePath;
    NSFileHandle *file = path ? [NSFileHandle fileHandleForReadingAtPath:path] : nil;
    if (!file) return nil;
    unsigned long long remaining = self.size - offset;
    NSUInteger clampedLength = (NSUInteger)MIN((unsigned long long)length, remaining);
    NSData *data = nil;
    if ([file seekToOffset:self.offset + offset error:NULL]) {
        data = clampedLength > 0 ? [file readDataUpToLength:clampedLength error:NULL] : [NSData data];
    }
    [file closeAndReturnError:NULL];
    return data;
}

- (NSData *)cryptoData:(NSData *)data {
    return HJUploadCryptoData(self.block.config, data);
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // MD5, for comparing files with the server, not for security
- (nullable NSString *)streamingMD5 {
    NSString *path = self.block.absolutePath;
    NSFileHandle *file = path ? [NSFileHandle fileHandleForReadingAtPath:path] : nil;
    if (!file) return nil;
    if (![file seekToOffset:self.offset error:NULL]) {
        [file closeAndReturnError:NULL];
        return nil;
    }
    CC_MD5_CTX context;
    CC_MD5_Init(&context);
    unsigned long long remaining = self.size;
    static const NSUInteger kChunkSize = 64 * 1024;
    BOOL ok = YES;
    while (remaining > 0) {
        @autoreleasepool {
            NSUInteger toRead = (NSUInteger)MIN((unsigned long long)kChunkSize, remaining);
            NSData *chunk = [file readDataUpToLength:toRead error:NULL];
            if (chunk.length == 0) {
                ok = NO;
                break;
            }
            CC_MD5_Update(&context, chunk.bytes, (CC_LONG)chunk.length);
            remaining -= chunk.length;
        }
    }
    [file closeAndReturnError:NULL];
    return ok ? HJUploadFinalMD5String(&context) : nil;
}
#pragma clang diagnostic pop

- (NSString *)MD5 {
    NSString *md5 = self.knownMD5;
    if (!md5) {
        if (self.isSingle) {
            md5 = self.block.MD5;
        } else {
            md5 = [self streamingMD5];
        }
        self.knownMD5 = md5;
    }
    return md5;
}

#pragma mark - NSSecureCoding

// The block sets itself when it is decoded or copied

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if (self = [super initWithCoder:coder]) {
        self.fragmentId = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(fragmentId))];
        self.index = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(index))] unsignedIntegerValue];
        self.offset = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(offset))] unsignedLongLongValue];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [super encodeWithCoder:coder];
    [coder encodeObject:self.fragmentId forKey:NSStringFromSelector(@selector(fragmentId))];
    [coder encodeObject:[NSNumber numberWithUnsignedInteger:self.index] forKey:NSStringFromSelector(@selector(index))];
    [coder encodeObject:[NSNumber numberWithUnsignedLongLong:self.offset] forKey:NSStringFromSelector(@selector(offset))];
}

#pragma mark - NSCopying

- (id)copyWithZone:(NSZone *)zone {
    HJUploadFileFragment *fragment = [super copyWithZone:zone];
    fragment.fragmentId = self.fragmentId;
    fragment.index = self.index;
    fragment.offset = self.offset;
    return fragment;
}

@end
