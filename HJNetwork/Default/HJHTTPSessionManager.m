//
//  HJHTTPSessionManager.m
//  HJNetwork
//
//  Created by navy on 2022/8/9.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJHTTPSessionManager.h"
#import "HJNetworkConfigPrivate.h"

@interface HJHTTPSessionManager ()
@property (nonatomic, strong) HJNetworkConfig *config;
@end

@implementation HJHTTPSessionManager

+ (instancetype)manager:(HJNetworkConfig *)config {
    config = config ?: [HJNetworkConfig config];
    NSString *baseUrl = config.baseUrl;
    return [[self alloc] initWithBaseURL:baseUrl.length ? [NSURL URLWithString:baseUrl] : nil config:config];
}

- (instancetype)initWithBaseURL:(NSURL *)url config:(HJNetworkConfig *)config {
    self = [super initWithBaseURL:url sessionConfiguration:config.sessionConfiguration];
    if (self) {
        _config = config;
        HJNetworkSetupManager(self, config);
        [self setupDefaultConfig];
    }
    return self;
}

- (void)setupDefaultConfig {
    self.requestSerializer.allowsCellularAccess = YES;
    self.requestSerializer.cachePolicy = NSURLRequestUseProtocolCachePolicy;
    self.requestSerializer.HTTPShouldHandleCookies = YES;
    self.requestSerializer.timeoutInterval = 60;
}

- (instancetype)copyWithZone:(NSZone *)zone {
    if (!self.config) return [super copyWithZone:zone];
    
    HJHTTPSessionManager *manager = [[[self class] allocWithZone:zone] initWithBaseURL:self.baseURL config:self.config];
    manager.requestSerializer = [self.requestSerializer copyWithZone:zone];
    manager.responseSerializer = [self.responseSerializer copyWithZone:zone];
    return manager;
}

#pragma mark - DNS

/// Asks the DNS for the full URL. `headers` gets the Host header: the serializer is shared by all requests.
- (NSString *)resolveURLString:(NSString *)URLString headers:(NSDictionary<NSString *, NSString *> **)headers {
    if (!self.config.useDNS) return URLString;
    HJDNSNode *node = HJNetworkDNSNode(self.config, [NSURL URLWithString:URLString relativeToURL:self.baseURL].absoluteString);
    if (!node) return URLString;
    
    if (node.host.length > 0) {
        NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:*headers];
        BOOL hasHost = NO;
        for (NSString *name in *headers) {
            if ([name caseInsensitiveCompare:@"host"] == NSOrderedSame) hasHost = YES;
        }
        if (!hasHost) all[@"host"] = node.host;
        *headers = all;
    }
    return HJNetworkURLStringWithNode(node, URLString);
}

- (NSURLSessionDataTask *)dataTaskWithHTTPMethod:(NSString *)method
                                       URLString:(NSString *)URLString
                                      parameters:(id)parameters
                                         headers:(nullable NSDictionary <NSString *, NSString *> *)headers
                                  uploadProgress:(nullable void (^)(NSProgress *uploadProgress))uploadProgress
                                downloadProgress:(nullable void (^)(NSProgress *downloadProgress))downloadProgress
                                         success:(nullable void (^)(NSURLSessionDataTask *task, id _Nullable responseObject))success
                                         failure:(nullable void (^)(NSURLSessionDataTask * _Nullable task, NSError *error))failure {
    NSString *urlString = [self resolveURLString:URLString headers:&headers];
    return [super dataTaskWithHTTPMethod:method
                               URLString:urlString
                              parameters:parameters
                                 headers:headers
                          uploadProgress:uploadProgress
                        downloadProgress:downloadProgress
                                 success:success
                                 failure:failure];
}

- (NSURLSessionDataTask *)POST:(NSString *)URLString
                    parameters:(nullable id)parameters
                       headers:(nullable NSDictionary<NSString *,NSString *> *)headers
     constructingBodyWithBlock:(nullable void (^)(id<AFMultipartFormData> _Nonnull))block
                      progress:(nullable void (^)(NSProgress * _Nonnull))uploadProgress
                       success:(nullable void (^)(NSURLSessionDataTask * _Nonnull, id _Nullable))success
                       failure:(void (^)(NSURLSessionDataTask * _Nullable, NSError * _Nonnull))failure {
    NSString *urlString = [self resolveURLString:URLString headers:&headers];
    return [super POST:urlString
            parameters:parameters
               headers:headers
constructingBodyWithBlock:block
              progress:uploadProgress
               success:success
               failure:failure];
}

#pragma mark - Redirects

/// AFURLSessionManager answers NO unless its block is set, and NSURLSession then skips the method below.
- (BOOL)respondsToSelector:(SEL)selector {
    if (selector == @selector(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)) return YES;
    return [super respondsToSelector:selector];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler {
    [super URLSession:session task:task willPerformHTTPRedirection:response
           newRequest:HJNetworkRequestForRedirect(request, task, response) completionHandler:completionHandler];
}

@end
