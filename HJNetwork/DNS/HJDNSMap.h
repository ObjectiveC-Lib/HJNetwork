//
//  HJDNSMap.h
//  HJNetwork
//
//  Created by navy on 2022/11/10.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

/// Internal, not a public header.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NSDictionary<NSString *, NSArray<NSString *> *> HJDNSNormalizedMap;

///  A copy with one spelling for each server, see HJDNSServer.key. Maps usually come from a server, so entries with other
///  types, without a scheme or host, or keys with a path are left out. An empty list stays: it turns a mapping off.
FOUNDATION_EXTERN HJDNSNormalizedMap *HJDNSNormalizeMap(NSDictionary *dict);

///  Addresses for each `scheme://host[:port]`, in the order in which they are tried.
///  An address can be a key itself, its addresses are then tried in its place.
///  Maps that point to each other are allowed: each key is tried once. Thread-safe.
@interface HJDNSMap : NSObject

///  An address is skipped after it has failed this many times. At least 1.
@property (atomic, assign) NSUInteger negativeCount;

///  A skipped address is tried again this many seconds after its last failure. Default 0: never.
@property (atomic, assign) NSTimeInterval recoveryInterval;

- (instancetype)initWithMap:(HJDNSNormalizedMap *)map negativeCount:(NSUInteger)negativeCount;

///  The first usable address as "value", and the "key" it is listed under. Nil when there is none.
- (nullable NSDictionary *)getDNSNode:(NSString *)key;

///  A failed address is tried last from now on, one that worked is tried first again.
///  Both are keys of HJDNSServer. When they are the same, the address is marked wherever it is used.
- (void)setNegativeDNSValue:(NSString *)value key:(NSString *)key;
- (void)setPositiveDNSValue:(NSString *)value key:(NSString *)key;
- (void)setNegativeDNSValue:(NSString *)value keys:(NSArray<NSString *> *)keys;
- (void)setPositiveDNSValue:(NSString *)value keys:(NSArray<NSString *> *)keys;

@end

NS_ASSUME_NONNULL_END
