//
//  HJDNSResolveManager.m
//  HJNetwork
//
//  Created by navy on 2022/11/10.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJDNSResolveManager.h"
#if __has_include(<HJNetwork/HJNetworkUtility.h>)
#import <HJNetwork/HJNetworkUtility.h>
#else
#import "HJNetworkUtility.h"
#endif
#import <pthread/pthread.h>
#import "HJDNSMap.h"
#import "HJDNSServer.h"

#define Lock() pthread_mutex_lock(&_lock)
#define Unlock() pthread_mutex_unlock(&_lock)

@interface HJDNSResolveManager ()
@property (atomic, strong) HJDNSMap *dnsMap;
@end

@implementation HJDNSResolveManager {
    pthread_mutex_t _lock;
    dispatch_queue_t _queue;
    // Guarded by the lock
    HJDNSNormalizedMap *_defaultMap;
    HJDNSNormalizedMap *_remoteMap;
    NSUInteger _negativeCount;
    NSTimeInterval _recoveryInterval;
    NSTimeInterval _autoFetchInterval;
    NSUInteger _fetchSchedule;
    NSUInteger _fetchCount;
    NSUInteger _answeredFetch;      // the one _remoteMap comes from
}

- (void)dealloc {
    pthread_mutex_destroy(&_lock);
}

+ (instancetype)manager {
    return [[self alloc] init];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _negativeCount = 1;
        _recoveryInterval = 5 * 60;
        _autoFetchInterval = 1 * 60 * 60;
        pthread_mutex_init(&_lock, NULL);
        _queue = dispatch_queue_create("com.hj.dns.resolve", DISPATCH_QUEUE_SERIAL);
        
        [self scheduleFetch];
    }
    return self;
}

- (NSUInteger)negativeCount {
    Lock();
    NSUInteger count = _negativeCount;
    Unlock();
    return count;
}

- (void)setNegativeCount:(NSUInteger)negativeCount {
    Lock();
    _negativeCount = negativeCount;
    self.dnsMap.negativeCount = negativeCount;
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
    self.dnsMap.recoveryInterval = recoveryInterval;
    Unlock();
}

- (NSTimeInterval)autoFetchInterval {
    Lock();
    NSTimeInterval interval = _autoFetchInterval;
    Unlock();
    return interval;
}

- (void)setAutoFetchInterval:(NSTimeInterval)autoFetchInterval {
    Lock();
    _autoFetchInterval = autoFetchInterval;
    Unlock();
    [self scheduleFetch];
}

#pragma mark - Resolve Url

- (HJDNSNode *)resolveURL:(NSURL *)originalURL {
    NSString *url = originalURL.absoluteString;
    if (url.length == 0) return nil;
    
    HJDNSNode *node = [HJDNSNode new];
    node.url = url;
    HJDNSServer *server = [HJDNSServer serverWithURL:url];
    if (!server) return node;
    
    // https://user:password@host are credentials, https://xyz.com@host names the Host header
    BOOL hasCredentials = [server.userInfo containsString:@":"];
    
    if (HJNetworkIsIPAddress(server.host)) {
        if (server.userInfo.length > 0 && !hasCredentials) {
            node.url = [server.key stringByAppendingString:server.rest];
            node.host = server.userInfo;
        }
        return node;
    }
    
    NSDictionary *mapNode = [self.dnsMap getDNSNode:server.key];
    NSString *address = mapNode[@"value"];
    if (address.length > 0) {
        HJDNSServer *target = [HJDNSServer serverWithURL:address];
        // An IP needs the domain it stands for
        if (HJNetworkIsIPAddress(target.host)) target = [HJDNSServer serverWithURL:mapNode[@"key"]];
        node.host = target.hostHeader;
        
        NSRange separator = [address rangeOfString:@"://"];
        if (hasCredentials && separator.location != NSNotFound) {
            address = [address stringByReplacingCharactersInRange:NSMakeRange(NSMaxRange(separator), 0)
                                                       withString:[server.userInfo stringByAppendingString:@"@"]];
        }
        node.url = [address stringByAppendingString:server.rest];
    } else {
        node.host = server.hostHeader;
    }
    
    if (self.debug) HJLog(nil, @"DNS get: MapKey = %@, MapValue = %@", server.key, mapNode[@"value"]);
    
    return node;
}

- (void)setNegativeUrl:(NSString *)url host:(NSString *)host {
    [self markUrl:url host:host isNegative:YES];
}

- (void)setNegativeUrl:(NSString *)url key:(NSString *)key {
    [self markUrl:url host:key isNegative:YES];
}

- (void)setPositiveUrl:(NSString *)url host:(NSString *)host {
    [self markUrl:url host:host isNegative:NO];
}

- (void)setPositiveUrl:(NSString *)url key:(NSString *)key {
    [self markUrl:url host:key isNegative:NO];
}

/// The host can also be a whole key, scheme://host:port
- (void)markUrl:(NSString *)url host:(NSString *)host isNegative:(BOOL)isNegative {
    if (self.ignoreNegative) return;
    
    HJDNSServer *address = [HJDNSServer serverWithURL:url];
    if (!address) return;
    
    HJDNSServer *keyServer = address;
    if (host.length > 0) {
        NSString *key = [host containsString:@"://"] ? host : [NSString stringWithFormat:@"%@://%@", address.scheme, host];
        keyServer = [HJDNSServer serverWithURL:key];
        if (!keyServer) return;
        if (keyServer.port.length == 0) keyServer.port = address.port;
    }
    
    if (self.debug) HJLog(nil, @"DNS set %@: MapKey = %@, MapValue = %@", isNegative ? @"Negative" : @"Positive", keyServer.key, address.key);
    
    HJDNSMap *map = self.dnsMap;
    // With and without the port, the map can contain either; merge reachable keys so nested entries are marked once.
    NSArray<NSString *> *keys = [NSOrderedSet orderedSetWithObjects:keyServer.key, keyServer.keyWithoutPort, nil].array;
    if (isNegative) {
        [map setNegativeDNSValue:address.key keys:keys];
    } else {
        [map setPositiveDNSValue:address.key keys:keys];
    }
}

#pragma mark - Default Map

- (void)setDefaultDNS:(HJDNSDictionary *)dict {
    if (dict) {
        HJDNSNormalizedMap *map = HJDNSNormalizeMap(dict);
        Lock();
        _defaultMap = map;
        Unlock();
        [self composeDNSMap];
    }
    [self fetchRemoteDNS];
}

#pragma mark - Fetch Server Map

- (void)fetchRemoteDNS {
    __weak typeof(self) _self = self;
    dispatch_async(_queue, ^{
        [_self askForRemoteDNS];
    });
}

- (void)askForRemoteDNS {
    HJDNSRemoteDictBlock block = self.dnsRemoteDictBlock;
    if (!block) return;
    
    Lock();
    NSUInteger fetch = ++_fetchCount;
    Unlock();
    // The answer can take long or never come, it does not keep the manager
    __weak typeof(self) _self = self;
    block(self.dnsRemoteUrl, ^(HJDNSDictionary *dict) {
        [_self useRemoteDNS:dict ofFetch:fetch];
    });
}

- (void)useRemoteDNS:(HJDNSDictionary *)dict ofFetch:(NSUInteger)fetch {
    // Nil or something else than a dictionary: the fetch failed, the last map is still the best
    if (![dict isKindOfClass:[NSDictionary class]]) return;
    
    HJDNSNormalizedMap *map = HJDNSNormalizeMap(dict);
    Lock();
    BOOL isLate = fetch < _answeredFetch;
    if (!isLate) {
        _answeredFetch = fetch;
        _remoteMap = map;
    }
    Unlock();
    if (!isLate) [self composeDNSMap];
}

- (void)composeDNSMap {
    Lock();
    NSMutableDictionary *dict = [NSMutableDictionary new];
    if (_defaultMap) [dict addEntriesFromDictionary:_defaultMap];
    if (_remoteMap) [dict addEntriesFromDictionary:_remoteMap];
    HJDNSMap *map = [[HJDNSMap alloc] initWithMap:dict negativeCount:_negativeCount];
    map.recoveryInterval = _recoveryInterval;
    self.dnsMap = map;
    Unlock();
    
    if (self.debug) HJLog(nil, @"DNS map = %@", map);
}

#pragma mark - Private

/// Replaces the former schedule
- (void)scheduleFetch {
    Lock();
    NSUInteger schedule = ++_fetchSchedule;
    NSTimeInterval interval = _autoFetchInterval;
    Unlock();
    if (!(interval > 0)) return;  // also NaN
    interval = MIN(interval, 365 * 24 * 60 * 60.0);  // a larger one does not fit into dispatch_time
    
    __weak typeof(self) _self = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [_self fetchForSchedule:schedule];
    });
}

- (void)fetchForSchedule:(NSUInteger)schedule {
    Lock();
    BOOL isCurrent = schedule == _fetchSchedule;
    Unlock();
    if (!isCurrent) return;
    
    [self fetchRemoteDNS];
    [self scheduleFetch];
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<%@: %p>\n%@", self.class, self, self.dnsMap];
}

@end
