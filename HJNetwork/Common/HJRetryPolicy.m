//
//  HJRetryPolicy.m
//  HJNetwork
//
//  Created by navy on 2026/12/15.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJRetryPolicy.h"
#import <math.h>
#import <pthread/pthread.h>

static const NSTimeInterval kHJMaxRetryInterval = 3600.0 * 24.0 * 365.0;

static NSTimeInterval HJSanitizeRetryInterval(NSTimeInterval interval) {
    if (isnan(interval) || interval <= 0) return 0;
    if (!isfinite(interval) || interval > kHJMaxRetryInterval) return kHJMaxRetryInterval;
    return interval;
}

@implementation HJRetryPolicy {
    pthread_mutex_t _lock;
    NSUInteger _remainingCount;
}

- (void)dealloc {
    pthread_mutex_destroy(&_lock);
}

+ (instancetype)policyWithRetryEnable:(BOOL)retryEnable
                           retryCount:(NSUInteger)retryCount
                        retryInterval:(NSTimeInterval)retryInterval {
    return [[self alloc] initWithRetryEnable:retryEnable retryCount:retryCount retryInterval:retryInterval];
}

- (instancetype)initWithRetryEnable:(BOOL)retryEnable
                         retryCount:(NSUInteger)retryCount
                      retryInterval:(NSTimeInterval)retryInterval {
    self = [super init];
    if (self) {
        pthread_mutex_init(&_lock, NULL);
        _retryEnable = retryEnable;
        _retryCount = retryCount;
        _retryInterval = HJSanitizeRetryInterval(retryInterval);
        _remainingCount = retryCount;
    }
    return self;
}

+ (BOOL)isTemporaryError:(NSError *)error statusCode:(NSInteger)statusCode {
    if ([error.domain isEqualToString:NSURLErrorDomain]) {
        switch (error.code) {
            case NSURLErrorTimedOut:
            case NSURLErrorCannotFindHost:
            case NSURLErrorCannotConnectToHost:
            case NSURLErrorNetworkConnectionLost:
            case NSURLErrorDNSLookupFailed:
            case NSURLErrorResourceUnavailable:
            case NSURLErrorNotConnectedToInternet:
            case NSURLErrorBadServerResponse:
            case NSURLErrorInternationalRoamingOff:
            case NSURLErrorCallIsActive:
            case NSURLErrorDataNotAllowed:
            case NSURLErrorSecureConnectionFailed:
                return YES;
            case NSURLErrorCancelled:
                return NO;
            default:
                break;
        }
    } else if ([error.domain isEqualToString:NSPOSIXErrorDomain]) {
        // Some errors of the socket are passed on as they are
        switch (error.code) {
            case EPIPE:
            case ENETDOWN:
            case ENETUNREACH:
            case ECONNABORTED:
            case ECONNRESET:
            case ENOTCONN:
            case ETIMEDOUT:
            case ECONNREFUSED:
            case EHOSTUNREACH:
                return YES;
            default:
                break;
        }
    }
    return statusCode == 408 || statusCode == 425 || statusCode == 429 || (statusCode >= 500 && statusCode < 600);
}

- (NSUInteger)remainingCount {
    pthread_mutex_lock(&_lock);
    NSUInteger count = _remainingCount;
    pthread_mutex_unlock(&_lock);
    return count;
}

- (NSUInteger)retriedCount {
    pthread_mutex_lock(&_lock);
    NSUInteger count = _retryCount - _remainingCount;
    pthread_mutex_unlock(&_lock);
    return count;
}

- (BOOL)canRetry {
    pthread_mutex_lock(&_lock);
    BOOL can = _retryEnable && _remainingCount > 0;
    pthread_mutex_unlock(&_lock);
    return can;
}

- (BOOL)scheduleRetry:(dispatch_block_t)block {
    if (!block) return NO;
    
    pthread_mutex_lock(&_lock);
    BOOL can = _retryEnable && _remainingCount > 0;
    if (can) _remainingCount -= 1;
    pthread_mutex_unlock(&_lock);
    if (!can) return NO;
    
    dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
    NSTimeInterval interval = HJSanitizeRetryInterval(_retryInterval);
    if (interval > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * (double)NSEC_PER_SEC)), queue, block);
    } else {
        dispatch_async(queue, block);
    }
    return YES;
}

- (void)reset {
    pthread_mutex_lock(&_lock);
    _remainingCount = _retryCount;
    pthread_mutex_unlock(&_lock);
}

#pragma mark - NSSecureCoding

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    BOOL retryEnable = [coder decodeBoolForKey:NSStringFromSelector(@selector(retryEnable))];
    NSUInteger retryCount = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(retryCount))] unsignedIntegerValue];
    NSTimeInterval retryInterval = [coder decodeDoubleForKey:NSStringFromSelector(@selector(retryInterval))];
    self = [self initWithRetryEnable:retryEnable retryCount:retryCount retryInterval:retryInterval];
    if (self) {
        NSNumber *remaining = [coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(remainingCount))];
        if (remaining) _remainingCount = MIN(remaining.unsignedIntegerValue, retryCount);
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    pthread_mutex_lock(&_lock);
    NSUInteger remaining = _remainingCount;
    pthread_mutex_unlock(&_lock);
    [coder encodeBool:_retryEnable forKey:NSStringFromSelector(@selector(retryEnable))];
    [coder encodeObject:@(_retryCount) forKey:NSStringFromSelector(@selector(retryCount))];
    [coder encodeDouble:_retryInterval forKey:NSStringFromSelector(@selector(retryInterval))];
    [coder encodeObject:@(remaining) forKey:NSStringFromSelector(@selector(remainingCount))];
}

#pragma mark - NSCopying

- (id)copyWithZone:(NSZone *)zone {
    HJRetryPolicy *policy = [[[self class] allocWithZone:zone] initWithRetryEnable:_retryEnable
                                                                        retryCount:_retryCount
                                                                     retryInterval:_retryInterval];
    pthread_mutex_lock(&_lock);
    policy->_remainingCount = _remainingCount;
    pthread_mutex_unlock(&_lock);
    return policy;
}

@end
