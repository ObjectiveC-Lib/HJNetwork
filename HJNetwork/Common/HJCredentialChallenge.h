//
//  HJCredentialChallenge.h
//  HJNetwork
//
//  Created by navy on 2022/10/27.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class AFSecurityPolicy;

/// 服务端证书校验。按以下顺序判断，都不满足则拒绝连接：
/// 1. 证书已登记：setCertificatePublicKeys:，或调用时传入的 trustedFingerprints；
/// 2. 系统校验通过（证书链、有效期、域名），且满足 securityPolicy；用户手动安装的根证书不算通过；
/// 3. proxyEnable 为 YES。
@interface HJCredentialChallenge : NSObject

/// 是否信任任意证书，用于抓包调试，默认 NO。Debug 和 Release 下都有效，并保存在 NSUserDefaults 中。
/// 打开后连接不再防中间人攻击。
+ (BOOL)proxyEnable;
+ (void)setProxyEnable:(BOOL)enable;

/// 登记要信任的证书，例如自签名证书、IP 直连的内网环境。可多次调用，结果累加，对整个 App 生效且不能撤销；
/// 只想对部分请求生效时，用 HJNetworkConfig 的 trustedCertificateFingerprints。
///
/// keys 是证书（DER）的 SHA-256 指纹，十六进制，忽略大小写、冒号和空格：
/// openssl x509 -in server.pem -noout -fingerprint -sha256
///
/// - 登记服务器证书：直接信任，不检查域名和有效期。
/// - 登记 CA 证书：信任它签发的证书，仍然检查域名和有效期；服务器需要在证书链中带上这个 CA。
+ (void)setCertificatePublicKeys:(NSArray<NSString *> *)keys;

+ (BOOL)isIPAddress:(nullable NSString *)address;

/// 等同于 securityPolicy 传 nil。
+ (void)challenge:(NSURLAuthenticationChallenge *)challenge
             host:(nullable NSString *)host
completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *_Nullable credential))completionHandler;

/// @param host 证书应匹配的域名，IP 直连时传 Host 请求头中的域名；证书匹配实际连接的地址时同样通过。
/// @param securityPolicy 附加的校验规则，例如证书锁定；nil 表示只做系统校验。
+ (void)challenge:(NSURLAuthenticationChallenge *)challenge
             host:(nullable NSString *)host
   securityPolicy:(nullable AFSecurityPolicy *)securityPolicy
completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *_Nullable credential))completionHandler;

/// @param trustedFingerprints 只对这次校验生效的登记证书，格式和规则同 setCertificatePublicKeys:。
/// @param completionHandler 在方法返回前同步调用。
+ (void)challenge:(NSURLAuthenticationChallenge *)challenge
             host:(nullable NSString *)host
   securityPolicy:(nullable AFSecurityPolicy *)securityPolicy
trustedFingerprints:(nullable NSArray<NSString *> *)trustedFingerprints
completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *_Nullable credential))completionHandler;

@end

NS_ASSUME_NONNULL_END
