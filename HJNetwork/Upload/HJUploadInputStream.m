//
//  HJUploadInputStream.m
//  HJNetwork
//
//  Created by navy on 2022/9/7.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJUploadInputStream.h"
#import "HJUploadPrivate.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // MD5, for comparing files with the server, not for security

@interface NSStream ()
@property (readwrite) NSStreamStatus streamStatus;
@property (readwrite, copy) NSError *streamError;
@end

@implementation HJUploadInputStream {
    CC_MD5_CTX _MD5Context;
    HJUploadFileFragment *_fragment;
    HJUploadFileBlock *_block;      ///< The fragment does not keep it
    id<HJUploadConfig> _config;
    
    NSFileHandle *_file;
    unsigned long long _offset;     ///< Read from the file
    NSData *_rest;                  ///< Read from the file, but not asked for yet
    NSUInteger _restOffset;
    BOOL _reachedEOF;               ///< Exact fragment bytes were delivered without error
}
@synthesize delegate;
@synthesize streamStatus;
@synthesize streamError;

- (instancetype)initWithFragment:(nullable HJUploadFileFragment *)fragment {
    self = [super init];
    if (self) {
        _fragment = fragment;
        _block = fragment.block;
        _config = _block.config;
    }
    return self;
}

#pragma mark - NSCopying

/// For a request that has to be sent again: reads the fragment from the beginning, with a file of its own
- (id)copyWithZone:(NSZone *)zone {
    return [[[self class] allocWithZone:zone] initWithFragment:_fragment];
}

#pragma mark - NSStream

- (void)open {
    if (self.streamStatus == NSStreamStatusOpen) return;
    
    _offset = 0;
    _rest = nil;
    _restOffset = 0;
    _reachedEOF = NO;
    self.streamError = nil;
    CC_MD5_Init(&_MD5Context);
    
    NSError *error = nil;
    NSURL *url = _block.absolutePathURL;
    _file = url ? [NSFileHandle fileHandleForReadingFromURL:url error:&error] : nil;
    if ([_file seekToOffset:_fragment.offset error:&error]) {
        self.streamStatus = NSStreamStatusOpen;
    } else {
        [self failWithError:error];
    }
}

- (void)close {
    if (self.streamStatus != NSStreamStatusClosed &&
        self.streamStatus != NSStreamStatusError &&
        !self.streamError &&
        (self.streamStatus == NSStreamStatusAtEnd || _reachedEOF)) {
        NSString *md5 = HJUploadFinalMD5String(&_MD5Context);
        if (_fragment.cryptoEnable) {
            _fragment.knownCryptoMD5 = md5;
        } else {
            _fragment.knownMD5 = md5;
        }
    }
    _reachedEOF = NO;
    [_file closeAndReturnError:NULL];
    _file = nil;
    _rest = nil;
    self.streamStatus = NSStreamStatusClosed;
}

- (id)propertyForKey:(NSString *)key {
    return nil;
}

- (BOOL)setProperty:(id)property forKey:(NSString *)key {
    return NO;
}

/// Consumed by polling (`hasBytesAvailable` / `read:maxLength:`); does not schedule a run-loop source or emit delegate events.
- (void)scheduleInRunLoop:(NSRunLoop *)aRunLoop forMode:(NSString *)mode {
}

- (void)removeFromRunLoop:(NSRunLoop *)aRunLoop forMode:(NSString *)mode {
}

#pragma mark - NSInputStream

- (NSInteger)read:(uint8_t *)buffer maxLength:(NSUInteger)length {
    if (self.streamStatus == NSStreamStatusAtEnd) return 0;
    if (self.streamStatus != NSStreamStatusOpen) return -1;
    
    NSUInteger count = 0;
    while (count < length) {
        if (_restOffset >= _rest.length) {
            if (_offset >= _fragment.size) break;
            @autoreleasepool {
                if (![self readPiece]) return -1;
            }
        }
        NSUInteger part = MIN(length - count, _rest.length - _restOffset);
        [_rest getBytes:buffer + count range:NSMakeRange(_restOffset, part)];
        _restOffset += part;
        count += part;
    }
    if (count == 0 && length > 0) self.streamStatus = NSStreamStatusAtEnd;
    if (count > 0) CC_MD5_Update(&_MD5Context, buffer, (CC_LONG)count);
    if (_offset >= _fragment.size && _restOffset >= _rest.length) _reachedEOF = YES;
    return (NSInteger)count;
}

/// Reads and encrypts pieces of bufferSize, like cryptoDataSize: expects it
- (BOOL)readPiece {
    unsigned long long size = _fragment.bufferSize > 0 ? _fragment.bufferSize : 8 * 1024;
    size = MIN(size, _fragment.size - _offset);
    
    NSError *error = nil;
    NSData *data = [_file readDataUpToLength:(NSUInteger)size error:&error];
    if (data.length != size) {
        // Not less than announced: the request would wait for the rest
        [self failWithError:error];
        return NO;
    }
    _offset += size;
    
    if (_fragment.cryptoEnable) {
        data = HJUploadCryptoData(_config, data);
        if (data.length == 0) {
            [self failWithError:nil];
            return NO;
        }
    }
    _rest = data;
    _restOffset = 0;
    return YES;
}

- (void)failWithError:(NSError *)error {
    [_file closeAndReturnError:NULL];
    _file = nil;
    _rest = nil;
    _restOffset = 0;
    _reachedEOF = NO;
    self.streamError = error ?: [NSError errorWithDomain:NSCocoaErrorDomain
                                                    code:NSFileReadUnknownError
                                                userInfo:@{ NSFilePathErrorKey: _block.absolutePath ?: @"" }];
    self.streamStatus = NSStreamStatusError;
}

- (BOOL)getBuffer:(uint8_t * _Nullable * _Nonnull)buffer length:(NSUInteger *)len {
    return NO;
}

- (BOOL)hasBytesAvailable {
    // Also after the last byte: the end is found only by another read. Without that, a request whose HTTPBodyStream
    // this is would never end.
    return self.streamStatus == NSStreamStatusOpen;
}

@end

#pragma clang diagnostic pop
