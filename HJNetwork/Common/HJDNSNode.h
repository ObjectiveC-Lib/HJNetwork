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

/// 实际连接的地址。没有设置时按原地址请求。
@property (nonatomic, copy, nullable) NSString *url;
/// 原来的域名，用作 Host 请求头和证书校验。端口不是默认端口时要带上，例如 a.com:8080，证书校验会忽略端口。
@property (nonatomic, copy, nullable) NSString *host;

@end

NS_ASSUME_NONNULL_END
