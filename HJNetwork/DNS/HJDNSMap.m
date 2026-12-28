//
//  HJDNSMap.m
//  HJNetwork
//
//  Created by navy on 2022/11/10.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJDNSMap.h"
#import "HJDNSServer.h"
#import <pthread/pthread.h>
#import <time.h>
#if __has_include(<HJNetwork/HJNetworkUtility.h>)
#import <HJNetwork/HJNetworkLog.h>
#import <HJNetwork/HJNetworkUtility.h>
#else
#import "HJNetworkLog.h"
#import "HJNetworkUtility.h"
#endif

#define Lock() pthread_mutex_lock(&_lock)
#define Unlock() pthread_mutex_unlock(&_lock)

@interface HJDNSAddress : NSObject {
    @package
    NSString *_value;
    NSString *_server;      // the key of its server, as it is reported by requests
    NSString *_mapKey;      // where its own addresses can be; nil for an IP and for a value with a path
    NSUInteger _failCount;
    NSTimeInterval _failTime;
}
@end

@implementation HJDNSAddress
@end

HJDNSNormalizedMap *HJDNSNormalizeMap(NSDictionary *dict) {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    [dict enumerateKeysAndObjectsUsingBlock:^(id key, id values, BOOL *stop) {
        HJDNSServer *server = [key isKindOfClass:[NSString class]] ? [HJDNSServer serverWithURL:key] : nil;
        BOOL isKey = server && (server.rest.length == 0 || [server.rest isEqualToString:@"/"]);
        if (!isKey || ![values isKindOfClass:[NSArray class]]) {
            HJLog(nil, @"DNS: the entry of %@ is ignored, it has to map scheme://host[:port] to a list", key);
            return;
        }
        
        NSMutableOrderedSet<NSString *> *list = [NSMutableOrderedSet orderedSet];
        NSCharacterSet *disallowed = [NSCharacterSet characterSetWithCharactersInString:@"?#"];
        for (NSString *value in [values copy]) {
            HJDNSServer *valueServer = [value isKindOfClass:[NSString class]] ? [HJDNSServer serverWithURL:value] : nil;
            BOOL hasQueryOrFragment = [valueServer.rest rangeOfCharacterFromSet:disallowed].location != NSNotFound;
            if (!valueServer || hasQueryOrFragment) {
                HJLog(nil, @"DNS: the address %@ of %@ is ignored, it has to be scheme://host[:port][/path]", value, key);
                continue;
            }
            // The path of the request is appended, it starts with a slash
            [list addObject:[value hasSuffix:@"/"] ? [value substringToIndex:value.length - 1] : [value copy]];
        }
        if (list.count > 0 || [values count] == 0) map[server.key] = list.array;
    }];
    return [map copy];
}

/// Not affected by changes of the date, and goes on while the device sleeps
static NSTimeInterval HJDNSNow(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC) / (NSTimeInterval)NSEC_PER_SEC;
}

@implementation HJDNSMap {
    // The addresses of a key, the one to try first at the front
    NSDictionary<NSString *, NSMutableArray<HJDNSAddress *> *> *_addresses;
    NSUInteger _negativeCount;
    NSTimeInterval _recoveryInterval;
    pthread_mutex_t _lock;
}

- (void)dealloc {
    pthread_mutex_destroy(&_lock);
}

- (instancetype)initWithMap:(HJDNSNormalizedMap *)map negativeCount:(NSUInteger)negativeCount {
    self = [super init];
    if (self) {
        pthread_mutex_init(&_lock, NULL);
        _negativeCount = MAX(negativeCount, 1);
        
        NSMutableDictionary *addresses = [NSMutableDictionary dictionary];
        [map enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSArray<NSString *> *values, BOOL *stop) {
            if (values.count == 0) return;
            NSMutableArray *list = [NSMutableArray array];
            for (NSString *value in values) [list addObject:[self addressWithValue:value]];
            addresses[key] = list;
        }];
        _addresses = [addresses copy];
    }
    return self;
}

- (HJDNSAddress *)addressWithValue:(NSString *)value {
    HJDNSServer *server = [HJDNSServer serverWithURL:value];
    HJDNSAddress *address = [HJDNSAddress new];
    address->_value = value;
    address->_server = server.key;
    if (server.rest.length == 0 && !HJNetworkIsIPAddress(server.host)) address->_mapKey = server.key;
    return address;
}

- (NSUInteger)negativeCount {
    Lock();
    NSUInteger count = _negativeCount;
    Unlock();
    return count;
}

- (void)setNegativeCount:(NSUInteger)negativeCount {
    Lock();
    _negativeCount = MAX(negativeCount, 1);
    Unlock();
}

- (NSTimeInterval)recoveryInterval {
    Lock();
    NSTimeInterval interval = _recoveryInterval;
    Unlock();
    return interval;
}

- (void)setRecoveryInterval:(NSTimeInterval)recoveryInterval {
    Lock();
    _recoveryInterval = recoveryInterval;
    Unlock();
}

#pragma mark - Resolving

/// Call with the lock held. The count stays after the recovery: one more failure is enough to skip it again.
- (BOOL)isUsable:(HJDNSAddress *)address {
    if (address->_failCount < _negativeCount) return YES;
    return _recoveryInterval > 0 && HJDNSNow() - address->_failTime >= _recoveryInterval;
}

- (NSDictionary *)getDNSNode:(NSString *)key {
    if (key.length == 0) return nil;
    
    Lock();
    NSDictionary *node = [self nodeForKey:key tried:[NSMutableSet set]];
    Unlock();
    return node;
}

/// Call with the lock held. `tried` holds the keys that are being tried or have no usable address.
- (NSDictionary *)nodeForKey:(NSString *)key tried:(NSMutableSet<NSString *> *)tried {
    [tried addObject:key];
    for (HJDNSAddress *address in _addresses[key]) {
        if (![self isUsable:address]) continue;
        
        NSString *mapKey = address->_mapKey;
        if (!mapKey || !_addresses[mapKey]) {
            return @{ @"key": key, @"value": address->_value };
        }
        if ([tried containsObject:mapKey]) continue;
        NSDictionary *node = [self nodeForKey:mapKey tried:tried];
        if (node) return node;
    }
    return nil;
}

#pragma mark - Marking

- (void)setNegativeDNSValue:(NSString *)value key:(NSString *)key {
    if (key.length == 0) return;
    [self markValue:value keys:@[key] isNegative:YES];
}

- (void)setPositiveDNSValue:(NSString *)value key:(NSString *)key {
    if (key.length == 0) return;
    [self markValue:value keys:@[key] isNegative:NO];
}

- (void)setNegativeDNSValue:(NSString *)value keys:(NSArray<NSString *> *)keys {
    [self markValue:value keys:keys isNegative:YES];
}

- (void)setPositiveDNSValue:(NSString *)value keys:(NSArray<NSString *> *)keys {
    [self markValue:value keys:keys isNegative:NO];
}

- (void)markValue:(NSString *)value keys:(NSArray<NSString *> *)inputKeys isNegative:(BOOL)isNegative {
    if (value.length == 0 || inputKeys.count == 0) return;
    
    Lock();
    NSMutableOrderedSet<NSString *> *reachable = [NSMutableOrderedSet orderedSet];
    BOOL markAll = NO;
    for (NSString *key in inputKeys) {
        if (key.length == 0) continue;
        if ([value isEqualToString:key]) {
            markAll = YES;
            break;
        }
        [self collectKeysReachableFrom:key into:reachable];
    }
    NSArray<NSString *> *keys = markAll ? _addresses.allKeys : reachable.array;
    for (NSString *mapKey in keys) {
        NSMutableArray<HJDNSAddress *> *list = _addresses[mapKey];
        if (!list) continue;
        NSUInteger index = [list indexOfObjectPassingTest:^BOOL(HJDNSAddress *address, NSUInteger idx, BOOL *stop) {
            return [address->_server isEqualToString:value];
        }];
        if (index == NSNotFound) continue;
        
        HJDNSAddress *address = list[index];
        address->_failCount = isNegative ? address->_failCount + 1 : 0;
        if (isNegative) address->_failTime = HJDNSNow();
        [list removeObjectAtIndex:index];
        [list insertObject:address atIndex:isNegative ? list.count : 0];
    }
    Unlock();
}

/// Call with the lock held
- (void)collectKeysReachableFrom:(NSString *)key into:(NSMutableOrderedSet<NSString *> *)keys {
    if ([keys containsObject:key]) return;
    NSUInteger start = keys.count;
    [keys addObject:key];
    for (NSUInteger i = start; i < keys.count; i++) {
        for (HJDNSAddress *address in _addresses[keys[i]]) {
            if (address->_mapKey && _addresses[address->_mapKey]) [keys addObject:address->_mapKey];
        }
    }
}

#pragma mark -

- (NSString *)description {
    NSMutableDictionary *lists = [NSMutableDictionary dictionary];
    Lock();
    [_addresses enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSMutableArray<HJDNSAddress *> *list, BOOL *stop) {
        NSMutableArray *texts = [NSMutableArray array];
        for (HJDNSAddress *address in list) {
            [texts addObject:[NSString stringWithFormat:@"%@, %lu", address->_value, (unsigned long)address->_failCount]];
        }
        lists[key] = texts;
    }];
    Unlock();
    return [NSString stringWithFormat:@"<%@: %p>\n%@", self.class, self, lists];
}

@end
