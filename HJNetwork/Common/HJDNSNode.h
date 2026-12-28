//
//  HJDNSNode.h
//  HJNetwork
//
//  Created by navy on 2022/6/1.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface HJDNSNode : NSObject

/// 实际连接的完整地址，必须是带主机名的 http 或 https 地址，例如 https://1.2.3.4/path。没有设置或无效时按原地址请求，
/// 也不使用 host，无效时输出日志。
/// 换成节点地址的请求不读系统的 URL 缓存（NSURLCache）：它只按 URL 缓存，同一个节点上的不同域名会读到对方的响应。响应按原地址
/// 保存，实际生效的缓存策略是 NSURLRequestReturnCacheDataDontLoad 的请求不使用节点，可以读到，这时 response.URL 是节点的地址。
/// 地址没有变、只有 host 是另一个域名时（例如原地址是 http://a.com@1.2.3.4/path），响应也不保存。
/// HJURLProtocol 不同：系统把响应存在节点的地址下，见 HJProtocolManager 的 dnsNodeBlock。
@property (nonatomic, copy, nullable) NSString *url;
/// 原来的域名，用作 Host 请求头和证书校验。端口不是默认端口时要带上，例如 a.com:8080，证书校验会忽略端口。
@property (nonatomic, copy, nullable) NSString *host;

@end

NS_ASSUME_NONNULL_END
