//
//  HJHTTPSessionManager.m
//  HJNetwork
//
//  Created by navy on 2022/8/9.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJHTTPSessionManager.h"
#import "HJDNSCookieIsolation.h"
#import "HJNetworkConfigPrivate.h"

static NSString *const kHJHTTPSessionMappingKey = @"com.hj.httpsession.dns.mapping";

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
/// `mapping` is the original URL, that of the node and its host, nil if there is no node.
- (NSString *)resolveURLString:(NSString *)URLString
                       headers:(NSDictionary<NSString *, NSString *> **)headers
                       mapping:(NSArray **)mapping {
    *mapping = nil;
    if (!self.config.useDNS || !HJNetworkCanUseNode(self.requestSerializer.cachePolicy, nil)) return URLString;
    NSURL *original = [NSURL URLWithString:URLString relativeToURL:self.baseURL];
    HJDNSNode *node = HJNetworkDNSNode(self.config, original.absoluteString);
    NSURL *nodeURL = HJNetworkURLOfNode(node);
    if (!nodeURL) return URLString;

    if (node.host.length > 0) {
        NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:*headers];
        BOOL hasHost = NO;
        for (NSString *name in *headers) {
            if ([name caseInsensitiveCompare:@"host"] == NSOrderedSame) hasHost = YES;
        }
        if (!hasHost) all[@"host"] = node.host;
        *headers = all;
    }
    *mapping = @[original.absoluteURL, nodeURL, node.host ?: @""];
    return node.url;
}

- (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request
                               uploadProgress:(nullable void (^)(NSProgress *uploadProgress))uploadProgressBlock
                             downloadProgress:(nullable void (^)(NSProgress *downloadProgress))downloadProgressBlock
                            completionHandler:(nullable void (^)(NSURLResponse *response, id _Nullable responseObject, NSError * _Nullable error))completionHandler {
    NSArray *mapping = NSThread.currentThread.threadDictionary[kHJHTTPSessionMappingKey];
    NSURL *logicalURL = mapping.firstObject;
    NSURLRequest *wireRequest = request;
    if (logicalURL) {
        NSMutableURLRequest *mutableRequest = [request mutableCopy];
        HJNetworkIsolateURLCache(mutableRequest, logicalURL, mapping[1], mapping[2]);
        HJDNSCookiePrepareRequest(mutableRequest, logicalURL, self.session.configuration);
        wireRequest = mutableRequest;
    }
    NSURLSessionDataTask *task = [super dataTaskWithRequest:wireRequest
                                             uploadProgress:uploadProgressBlock
                                           downloadProgress:downloadProgressBlock
                                          completionHandler:completionHandler];
    if (logicalURL) HJDNSCookieAttachToTask(task, wireRequest);
    return task;
}

- (NSURLSessionUploadTask *)uploadTaskWithStreamedRequest:(NSURLRequest *)request
                                                 progress:(nullable void (^)(NSProgress *uploadProgress))uploadProgressBlock
                                        completionHandler:(nullable void (^)(NSURLResponse *response, id _Nullable responseObject, NSError * _Nullable error))completionHandler {
    NSArray *mapping = NSThread.currentThread.threadDictionary[kHJHTTPSessionMappingKey];
    NSURL *logicalURL = mapping.firstObject;
    NSURLRequest *wireRequest = request;
    if (logicalURL) {
        NSMutableURLRequest *mutableRequest = [request mutableCopy];
        HJNetworkIsolateURLCache(mutableRequest, logicalURL, mapping[1], mapping[2]);
        HJDNSCookiePrepareRequest(mutableRequest, logicalURL, self.session.configuration);
        wireRequest = mutableRequest;
    }
    NSURLSessionUploadTask *task = [super uploadTaskWithStreamedRequest:wireRequest
                                                               progress:uploadProgressBlock
                                                      completionHandler:completionHandler];
    if (logicalURL) HJDNSCookieAttachToTask(task, wireRequest);
    return task;
}

- (NSURLSessionDataTask *)dataTaskWithHTTPMethod:(NSString *)method
                                       URLString:(NSString *)URLString
                                      parameters:(id)parameters
                                         headers:(nullable NSDictionary <NSString *, NSString *> *)headers
                                  uploadProgress:(nullable void (^)(NSProgress *uploadProgress))uploadProgress
                                downloadProgress:(nullable void (^)(NSProgress *downloadProgress))downloadProgress
                                         success:(nullable void (^)(NSURLSessionDataTask *task, id _Nullable responseObject))success
                                         failure:(nullable void (^)(NSURLSessionDataTask * _Nullable task, NSError *error))failure {
    NSArray *mapping = nil;
    NSString *urlString = [self resolveURLString:URLString headers:&headers mapping:&mapping];
    NSMutableDictionary *threadDict = NSThread.currentThread.threadDictionary;
    id previous = threadDict[kHJHTTPSessionMappingKey];
    threadDict[kHJHTTPSessionMappingKey] = mapping;
    @try {
        return [super dataTaskWithHTTPMethod:method
                                   URLString:urlString
                                  parameters:parameters
                                     headers:headers
                              uploadProgress:uploadProgress
                            downloadProgress:downloadProgress
                                     success:success
                                     failure:failure];
    } @finally {
        threadDict[kHJHTTPSessionMappingKey] = previous;
    }
}

- (NSURLSessionDataTask *)POST:(NSString *)URLString
                    parameters:(nullable id)parameters
                       headers:(nullable NSDictionary<NSString *,NSString *> *)headers
     constructingBodyWithBlock:(nullable void (^)(id<AFMultipartFormData> _Nonnull))block
                      progress:(nullable void (^)(NSProgress * _Nonnull))uploadProgress
                       success:(nullable void (^)(NSURLSessionDataTask * _Nonnull, id _Nullable))success
                       failure:(void (^)(NSURLSessionDataTask * _Nullable, NSError * _Nonnull))failure {
    NSArray *mapping = nil;
    NSString *urlString = [self resolveURLString:URLString headers:&headers mapping:&mapping];
    NSMutableDictionary *threadDict = NSThread.currentThread.threadDictionary;
    id previous = threadDict[kHJHTTPSessionMappingKey];
    threadDict[kHJHTTPSessionMappingKey] = mapping;
    @try {
        return [super POST:urlString
                parameters:parameters
                   headers:headers
 constructingBodyWithBlock:block
                  progress:uploadProgress
                   success:success
                   failure:failure];
    } @finally {
        threadDict[kHJHTTPSessionMappingKey] = previous;
    }
}

#pragma mark - Redirects & Responses

/// AFURLSessionManager answers NO unless its block is set, and NSURLSession then skips the methods below.
- (BOOL)respondsToSelector:(SEL)selector {
    if (selector == @selector(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:) ||
        selector == @selector(URLSession:dataTask:didReceiveResponse:completionHandler:) ||
        selector == @selector(URLSession:dataTask:willCacheResponse:completionHandler:)) return YES;
    return [super respondsToSelector:selector];
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    HJDNSCookieStoreResponseForTask(dataTask, response, session.configuration);
    [super URLSession:session dataTask:dataTask didReceiveResponse:response completionHandler:completionHandler];
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
 willCacheResponse:(NSCachedURLResponse *)proposedResponse
 completionHandler:(void (^)(NSCachedURLResponse *_Nullable))completionHandler {
    [super URLSession:session dataTask:dataTask willCacheResponse:proposedResponse completionHandler:^(NSCachedURLResponse *response) {
        completionHandler(HJNetworkCacheResponse(session, dataTask, response));
    }];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler {
    NSURLRequest *redirect = HJNetworkRequestForRedirect(request, task, response);
    redirect = HJDNSCookieHandleRedirectForTask(task, response, redirect, session.configuration);
    [super URLSession:session task:task willPerformHTTPRedirection:response
           newRequest:redirect completionHandler:^(NSURLRequest *appRequest) {
        completionHandler(HJNetworkRequestOfAppForRedirect(appRequest, redirect));
    }];
}

@end
