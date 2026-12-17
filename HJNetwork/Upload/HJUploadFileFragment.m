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

@implementation HJUploadFileFragment

- (NSData *)fetchData {
    NSData *data = [self fetchData:(NSUInteger)self.size offset:0];
    return data.length == self.size ? data : nil;
}

/// The file is open only here: an app can have few open files, and a file can have many fragments
- (NSData *)fetchData:(NSUInteger)length offset:(unsigned long long)offset {
    NSString *path = self.block.absolutePath;
    NSFileHandle *file = path ? [NSFileHandle fileHandleForReadingAtPath:path] : nil;
    if (![file seekToOffset:self.offset + offset error:NULL]) return nil;
    NSData *data = [file readDataUpToLength:length error:NULL];
    [file closeAndReturnError:NULL];
    return data;
}

- (NSData *)cryptoData:(NSData *)data {
    return HJUploadCryptoData(self.block.config, data);
}

- (NSString *)MD5 {
    NSString *md5 = self.knownMD5;
    if (!md5) {
        if (self.isSingle) {
            md5 = self.block.MD5;
        } else {
            @autoreleasepool {
                md5 = HJNetworkMD5Data([self fetchData]);
            }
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
