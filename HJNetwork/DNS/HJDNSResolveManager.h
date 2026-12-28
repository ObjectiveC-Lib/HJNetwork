//
//  HJDNSResolveManager.h
//  HJNetwork
//
//  Created by navy on 2022/11/10.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#if __has_include(<HJNetwork/HJNetworkCommon.h>)
#import <HJNetwork/HJNetworkCommon.h>
#else
#import "HJNetworkCommon.h"
#endif

NS_ASSUME_NONNULL_BEGIN

typedef NSDictionary<NSString *, NSArray<NSString *> *> HJDNSDictionary;
typedef void (^HJDNSDictBlock)(HJDNSDictionary *_Nullable dictionary);
typedef void (^HJDNSRemoteDictBlock)(NSString *_Nullable dnsRemoteUrl, HJDNSDictBlock dnsDict);

///  Replaces domains by the addresses they are mapped to. Thread-safe.
///  Keys look like `scheme://host` or `scheme://host:port`, addresses as well; these can also have a path that is put in
///  front of the one of the request. Case, a `/` at the end and the default port make no difference. Other entries are ignored.
///
///  @note HTTPS IP-direct limitation (SNI): When a domain is mapped to a literal IP address over HTTPS, URLSession
///  connects to the IP without sending the original domain in the TLS SNI extension. In multi-tenant or CDN setups
///  where the server selects its TLS certificate based on SNI, the server may present a default or mismatched certificate
///  and TLS validation will fail. Use IP-direct HTTPS only with dedicated IPs/certificates or map to a domain alias instead.
@interface HJDNSResolveManager : NSObject

///  Logs each lookup and each report, if HJNetworkLog.enabled is YES as well. Default NO.
@property (atomic, assign) BOOL debug;
///  Ignores `setNegativeUrl:` and `setPositiveUrl:`. Default NO.
@property (atomic, assign) BOOL ignoreNegative;
///  An address is skipped after it has failed this many times, until it is reported as working,
///  the map is fetched again or `recoveryInterval` has passed. Default 1.
@property (atomic, assign) NSUInteger negativeCount;
///  A skipped address is tried again this long after its last failure. Default 5 minutes, 0 turns it off.
@property (atomic, assign) NSTimeInterval recoveryInterval;
///  How often the remote map is fetched, counted from when it is set. Default 1 hour, 0 turns it off.
@property (atomic, assign) NSTimeInterval autoFetchInterval;
@property (atomic,   copy, nullable) NSString *dnsRemoteUrl;
///  Called on a private serial queue. Fetches the remote map and passes it on, on any queue. Pass nil if that failed: the
///  last map stays. An answer that comes after the one of a later fetch is ignored.
///  Entries of the remote map replace the default ones, an empty list turns a mapping off. Do not capture the manager strongly.
@property (atomic,   copy, nullable) HJDNSRemoteDictBlock dnsRemoteDictBlock;

///  A new instance with its own map each time. Keep it as long as it is needed.
+ (instancetype)manager;

///  Calls dnsRemoteDictBlock soon, also while an earlier fetch has not been answered. Does nothing without the block.
- (void)fetchRemoteDNS;
///  The map to use until the remote one is there, and for what that one does not contain. An empty one clears it.
///  Also fetches the remote map: set dnsRemoteDictBlock before.
- (void)setDefaultDNS:(HJDNSDictionary *)dict;

///  The URL to use and the Host header that belongs to it, with the port if it is not the default one of the scheme.
///  The URL is unchanged when there is no usable address.
///  `scheme://host@ip/path` stands for that ip with this Host header. Such a request neither reads nor writes the URL cache of the
///  system, so it is always sent, and fails with NSURLRequestReturnCacheDataDontLoad.
- (nullable HJDNSNode *)resolveURL:(NSURL *)originalURL;

///  Reports a URL that could not be reached. The host is the one that was asked for; without it, the one in the URL.
- (void)setNegativeUrl:(NSString *)url host:(nullable NSString *)host;
- (void)setNegativeUrl:(NSString *)url key:(nullable NSString *)key;

///  Reports a URL that works.
- (void)setPositiveUrl:(NSString *)url host:(nullable NSString *)host;
- (void)setPositiveUrl:(NSString *)url key:(nullable NSString *)key;

@end

NS_ASSUME_NONNULL_END
