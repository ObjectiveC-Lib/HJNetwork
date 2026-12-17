//
//  HJNetworkMetrics.h
//  HJNetwork
//
//  Created by navy on 2022/8/29.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 一次请求的统计，取最后一次真正走网络的传输（例如重定向之后的）。没有走网络时都为空或 0。
/// 没有发生的步骤耗时为 0，例如复用连接时的 DNS、TCP 和 SSL。耗时的单位是毫秒，流量的单位是字节。
@interface HJNetworkMetrics : NSObject
/// HTTP 方法
@property (nonatomic, copy, readonly, nullable) NSString *http_method;

/// 协议名
@property (nonatomic, copy, readonly, nullable) NSString *protocol_name;

/// 响应码
@property (nonatomic, assign, readonly) NSInteger status_code;

/// 请求的 URL 地址
@property (nonatomic, copy, readonly, nullable) NSString *req_url;

/// 请求参数
/// URL 中的 query，没有时为 nil
@property (nonatomic, copy, readonly, nullable) NSString *req_params;

/// 请求头
@property (nonatomic, copy, readonly, nullable) NSDictionary *req_headers;

/// 请求头流量
@property (nonatomic, assign, readonly) int64_t req_header_byte;

/// 请求体流量
@property (nonatomic, assign, readonly) int64_t req_body_byte;

/// 响应头
@property (nonatomic, copy, readonly, nullable) NSDictionary *res_headers;

/// 响应头流量
@property (nonatomic, assign, readonly) int64_t res_header_byte;

/// 响应体流量
@property (nonatomic, assign, readonly) int64_t res_body_byte;

/// 是否使用代理
@property (nonatomic, assign, readonly) BOOL proxy_connection;

/// 是否蜂窝连接
@property (nonatomic, assign, readonly) BOOL cellular;

/// 本地 ip
@property (nonatomic, copy, readonly, nullable) NSString *local_ip;

/// 本地端口
@property (nonatomic, assign, readonly) NSInteger local_port;

/// 远端 ip
@property (nonatomic, copy, readonly, nullable) NSString *remote_ip;

/// 远端端口
@property (nonatomic, assign, readonly) NSInteger remote_port;

#pragma mark - cost time

/// DNS 解析耗时
@property (nonatomic, assign, readonly) int64_t dns_time;

/// TCP 连接耗时
@property (nonatomic, assign, readonly) int64_t tcp_time;

/// SSL 握手耗时
@property (nonatomic, assign, readonly) int64_t ssl_time;

/// Request 请求耗时
@property (nonatomic, assign, readonly) int64_t req_time;

/// Response 响应耗时
@property (nonatomic, assign, readonly) int64_t res_time;

/// 请求到响应总耗时
@property (nonatomic, assign, readonly) int64_t req_total_time;

- (instancetype)initWithMetrics:(NSURLSessionTaskMetrics *)metrics
                        session:(NSURLSession *)session
                           task:(NSURLSessionTask *)task;

@end

NS_ASSUME_NONNULL_END
