//
//  HJNetworkConfig.h
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class AFSecurityPolicy;
@class HJDNSNode;
@protocol HJNetworkCacheStorage;

typedef void (^HJURLSessionTaskDidFinishCollectingMetricsBlock)(NSURLSession *session,
                                                                NSURLSessionTask *task,
                                                                NSURLSessionTaskMetrics *metrics);

/// Custom
typedef HJDNSNode  *_Nullable (^HJDNSNodeBlock)(NSString *originalURLString);

typedef id _Nullable (^HJURLSessionTaskAuthenticationChallengeBlock)(NSURLSession *session,
                                                                     NSURLSessionTask *task,
                                                                     NSURLAuthenticationChallenge *challenge,
                                                                     void (^completionHandler)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *_Nullable credential));

/// 一组网络设置，可以给多个管理器共用，也可以创建多份。所有属性都可以在任意线程读写。
///
/// 修改后什么时候生效：
/// - 「连接设置」在创建管理器时读取，之后再改对已有的管理器无效，应在创建之前设置好。
///   HJNetworkAgent 可以调用 resetURLSessionManager 换用新的设置。
/// - 「证书规则」修改后对新建立的连接生效，已经建立的连接不会重新校验。
/// - 「请求设置」每次发请求时读取，修改后对之后的请求生效。
///   例外：HJHTTPSessionManager 和 HJDownloadSessionManager 的 baseUrl 在创建时确定。
@interface HJNetworkConfig : NSObject

#pragma mark - 连接设置

/// 默认是 defaultSessionConfiguration。创建管理器之后修改它的属性同样无效。
@property (atomic, strong, nullable) NSURLSessionConfiguration *sessionConfiguration;
/// 默认按 HJCredentialChallenge 的规则校验，并执行下面的证书规则。设为 nil 时只按 securityPolicy 校验。
/// 返回值：
/// - NSURLCredential：接受证书。
/// - NSError 或 @(NSURLSessionAuthChallengeCancelAuthenticationChallenge)：拒绝。返回 NSError 时请求以这个错误失败。
/// - @(NSURLSessionAuthChallengePerformDefaultHandling)：只按 securityPolicy 校验。
/// - nil：由 completionHandler 给出结果，可以稍后在任意线程调用，只有第一次有效。没有调用就释放时按拒绝处理。
/// 返回其他值时按拒绝处理，并输出日志。
@property (atomic, copy, nullable) HJURLSessionTaskAuthenticationChallengeBlock sessionAuthenticationChallengeHandler;
/// 默认在 debugLogEnabled 为 YES 时输出统计。在后台线程调用。
@property (atomic, copy, nullable) HJURLSessionTaskDidFinishCollectingMetricsBlock collectingMetricsBlock;

#pragma mark - 证书规则

/// 由默认的 sessionAuthenticationChallengeHandler 执行；替换该 block 后需自行处理。

/// 在系统校验之外附加的规则，例如证书锁定。
@property (atomic, strong) AFSecurityPolicy *securityPolicy;
/// 只对使用这个 config 的连接生效的登记证书，格式和规则同 +[HJCredentialChallenge setCertificatePublicKeys:]，设为 nil 即撤销。
@property (atomic, copy, nullable) NSArray<NSString *> *trustedCertificateFingerprints;

#pragma mark - 请求设置

@property (atomic, copy, nullable) NSString *baseUrl;
/// 请求的 useCDN 返回 YES 时代替 baseUrl。只用于 HJCoreRequest。
@property (atomic, copy, nullable) NSString *cdnUrl;
/// 除默认类型外还接受的 Content-Type。只用于 HJCoreRequest。
@property (atomic, copy, nullable) NSArray <NSString *> *jsonResponseContentTypes;
@property (atomic, copy, nullable) NSArray <NSString *> *xmlResponseContentTypes;
/// 响应缓存存在哪里，例如每个用户一个 +[HJNetworkCache cacheWithPath:]，或者自己实现的存储。只用于 HJBaseRequest。
/// 默认为 nil：添加了 Cache 模块时使用 +[HJNetworkCache sharedCache]，否则不缓存。
@property (atomic, strong, nullable) id<HJNetworkCacheStorage> cacheStorage;
/// 返回实际连接的地址和原来的域名，返回 nil 或无效地址时按原地址请求，见 HJDNSNode。在发起请求的线程上调用。
@property (atomic, copy, nullable) HJDNSNodeBlock dnsNodeBlock;
/// HJHTTPSessionManager 和 HJDownloadSessionManager 是否使用 dnsNodeBlock，默认 NO。
/// HJCoreRequest 不看这里，由请求自己的 useDNS 决定。
@property (atomic, assign) BOOL useDNS;
/// 产生请求的调试日志，默认 NO。是否输出还要看 HJNetworkLog.enabled，Release 下默认不输出。
@property (atomic, assign) BOOL debugLogEnabled;

+ (instancetype)config;

@end

NS_ASSUME_NONNULL_END
