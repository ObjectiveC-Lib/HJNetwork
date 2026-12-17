//
//  HJNetworkMetrics.m
//  HJNetwork
//
//  Created by navy on 2022/8/29.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJNetworkMetrics.h"

@interface HJNetworkMetrics ()
@property (nonatomic, copy, nullable) NSString *http_method;
@property (nonatomic, copy, nullable) NSString *protocol_name;
@property (nonatomic, assign) NSInteger status_code;
@property (nonatomic, copy, nullable) NSString *req_url;
@property (nonatomic, copy, nullable) NSString *req_params;
@property (nonatomic, copy, nullable) NSDictionary *req_headers;
@property (nonatomic, assign) int64_t req_header_byte;
@property (nonatomic, assign) int64_t req_body_byte;
@property (nonatomic, copy, nullable) NSDictionary *res_headers;
@property (nonatomic, assign) int64_t res_header_byte;
@property (nonatomic, assign) int64_t res_body_byte;
@property (nonatomic, assign) BOOL proxy_connection;
@property (nonatomic, assign) BOOL cellular;
@property (nonatomic, copy, nullable) NSString *local_ip;
@property (nonatomic, assign) NSInteger local_port;
@property (nonatomic, copy, nullable) NSString *remote_ip;
@property (nonatomic, assign) NSInteger remote_port;
@property (nonatomic, assign) int64_t dns_time;
@property (nonatomic, assign) int64_t tcp_time;
@property (nonatomic, assign) int64_t ssl_time;
@property (nonatomic, assign) int64_t req_time;
@property (nonatomic, assign) int64_t res_time;
@property (nonatomic, assign) int64_t req_total_time;
@end

@implementation HJNetworkMetrics

- (instancetype)initWithMetrics:(NSURLSessionTaskMetrics *)metrics
                        session:(NSURLSession *)session
                           task:(NSURLSessionTask *)task {
    self = [super init];
    if (self) {
        [self setupMetrics:metrics session:session task:task];
    }
    return self;
}

- (void)setupMetrics:(NSURLSessionTaskMetrics *)metrics
             session:(NSURLSession *)session
                task:(NSURLSessionTask *)task {
    [metrics.transactionMetrics enumerateObjectsUsingBlock:^(NSURLSessionTaskTransactionMetrics * _Nonnull obj, NSUInteger idx, BOOL * _Nonnull stop) {
        if (obj.resourceFetchType == NSURLSessionTaskMetricsResourceFetchTypeNetworkLoad) {
            self.req_url = [obj.request.URL absoluteString];
            self.req_params = [obj.request.URL query];
            self.req_headers = obj.request.allHTTPHeaderFields;
            
            self.req_header_byte = obj.countOfRequestHeaderBytesSent;
            self.req_body_byte = obj.countOfRequestBodyBytesSent;
            
            self.res_header_byte = obj.countOfResponseHeaderBytesReceived;
            self.res_body_byte = obj.countOfResponseBodyBytesReceived;
            
            self.local_ip = obj.localAddress;
            self.local_port = obj.localPort.integerValue;
            
            self.remote_ip = obj.remoteAddress;
            self.remote_port = obj.remotePort.integerValue;
            
            self.cellular = obj.cellular;
            
            NSHTTPURLResponse *response = (NSHTTPURLResponse *)obj.response;
            if ([response isKindOfClass:NSHTTPURLResponse.class]) {
                self.res_headers = response.allHeaderFields;
                self.status_code = response.statusCode;
            }
            
            self.http_method = obj.request.HTTPMethod;
            self.protocol_name = obj.networkProtocolName;
            self.proxy_connection = obj.proxyConnection;
            
            if (obj.domainLookupStartDate && obj.domainLookupEndDate) {
                self.dns_time = ceil([obj.domainLookupEndDate timeIntervalSinceDate:obj.domainLookupStartDate] * 1000);
            }
            
            if (obj.connectStartDate && obj.connectEndDate) {
                self.tcp_time = ceil([obj.connectEndDate timeIntervalSinceDate:obj.connectStartDate] * 1000);
            }
            
            if (obj.secureConnectionStartDate && obj.secureConnectionEndDate) {
                self.ssl_time = ceil([obj.secureConnectionEndDate timeIntervalSinceDate:obj.secureConnectionStartDate] * 1000);
            }
            
            if (obj.requestStartDate && obj.requestEndDate) {
                self.req_time = ceil([obj.requestEndDate timeIntervalSinceDate:obj.requestStartDate] * 1000);
            }
            
            if (obj.responseStartDate && obj.responseEndDate) {
                self.res_time = ceil([obj.responseEndDate timeIntervalSinceDate:obj.responseStartDate] * 1000);
            }
            
            if (obj.fetchStartDate && obj.responseEndDate) {
                self.req_total_time = ceil([obj.responseEndDate timeIntervalSinceDate:obj.fetchStartDate] * 1000);
            }
        }
    }];
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<%@: %p>\n (http_method: %@,\n protocol_name: %@,\n status_code: %@,\n req_url: %@,\n req_params: %@,\n req_headers: %@,\n req_header_byte: %@,\n req_body_byte: %@,\n res_headers: %@,\n res_header_byte: %@,\n res_body_byte: %@,\n proxy_connection: %@,\n cellular: %@,\n local_ip: %@,\n local_port: %@,\n remote_ip: %@,\n remote_port: %@,\n dns_time: %@,\n tcp_time: %@,\n ssl_time: %@,\n req_time: %@,\n res_time: %@,\n req_total_time: %@)",
            self.class, self,
            _http_method,
            _protocol_name,
            @(_status_code),
            _req_url,
            _req_params,
            _req_headers,
            @(_req_header_byte),
            @(_req_body_byte),
            _res_headers,
            @(_res_header_byte),
            @(_res_body_byte),
            @(_proxy_connection),
            @(_cellular),
            _local_ip,
            @(_local_port),
            _remote_ip,
            @(_remote_port),
            @(_dns_time),
            @(_tcp_time),
            @(_ssl_time),
            @(_req_time),
            @(_res_time),
            @(_req_total_time)
    ];
}

@end
