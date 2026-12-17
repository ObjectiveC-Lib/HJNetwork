//
//  HJNetworkAgent.m
//  HJNetwork
//
//  Created by navy on 2018/7/4.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJNetworkAgent.h"
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#import "HJNetworkCommon.h"
#import "HJNetworkConfig+UrlFilter.h"
#import "HJNetworkConfigPrivate.h"
#import "HJNetworkPrivate.h"
#import <pthread/pthread.h>
#import <stdio.h>
#import <errno.h>
#import <objc/runtime.h>

#define Lock() pthread_mutex_lock(&_lock)
#define Unlock() pthread_mutex_unlock(&_lock)

#define kHJNetworkIncompleteDownloadFolderName @"HJNetworkIncomplete"

static const char HJResumeDataURLKey;

/// Makes the task of a request whose content is already decided
typedef NSURLSessionTask * (^HJTaskBlock)(void);

@interface HJNetworkAgent ()
@property (nonatomic, strong) HJNetworkConfig *config;
@end

@implementation HJNetworkAgent {
    /// Read it through `useManager:`, or it can be replaced, and its session become invalid, meanwhile
    AFHTTPSessionManager *_manager;
    NSObject *_managerLock;
    // By run: the task, not its identifier, that is only unique within one session; another object while the cache is read.
    // Whoever takes a run without a task out of here, under the lock, goes on with it: the read, or the cancelling.
    NSMapTable<id, HJCoreRequest *> *_requestsRecord;
    
    dispatch_queue_t _processingQueue;
    pthread_mutex_t _lock;
    NSIndexSet *_allStatusCodes;
}

- (void)dealloc {
    // A session keeps its delegate, the manager, until it is invalidated
    [_manager invalidateSessionCancelingTasks:NO resetSession:NO];
    pthread_mutex_destroy(&_lock);
}

+ (instancetype)sharedAgent {
    static NSMutableDictionary<NSString *, HJNetworkAgent *> *agents = nil;
    @synchronized ([HJNetworkAgent class]) {
        if (!agents) agents = [NSMutableDictionary dictionary];
        NSString *name = NSStringFromClass(self);
        HJNetworkAgent *agent = agents[name];
        if (!agent) {
            BOOL isBase = self == [HJNetworkAgent class];
            agent = [self agentWithConfig:isBase ? nil : [HJNetworkAgent sharedAgent].config];
            agents[name] = agent;
        }
        return agent;
    }
}

+ (instancetype)agentWithConfig:(HJNetworkConfig *)config {
    HJNetworkAgent *agent = [[self alloc] initWithConfig:config];
    return agent;
}

- (instancetype)initWithConfig:(HJNetworkConfig *)config {
    self = [super init];
    if (self) {
        _config = config?:[HJNetworkConfig config];
        _managerLock = [NSObject new];
        _requestsRecord = [NSMapTable strongToStrongObjectsMapTable];
        _processingQueue = dispatch_queue_create("com.hj.networkagent.processing", DISPATCH_QUEUE_CONCURRENT);
        _allStatusCodes = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(100, 500)];
        pthread_mutex_init(&_lock, NULL);
        
        _manager = [self managerWithConfiguration:_config.sessionConfiguration];
    }
    return self;
}

- (AFHTTPSessionManager *)managerWithConfiguration:(NSURLSessionConfiguration *)configuration {
    AFHTTPSessionManager *manager = [[AFHTTPSessionManager alloc] initWithSessionConfiguration:configuration];
    manager.completionQueue = _processingQueue;
    manager.responseSerializer = [AFHTTPResponseSerializer serializer];
    manager.responseSerializer.acceptableStatusCodes = _allStatusCodes;
    HJNetworkSetupManager(manager, _config);
    return manager;
}

// Answers are processed concurrently and each request has its own settings,
// so each answer gets its own serializer.

- (AFJSONResponseSerializer *)jsonResponseSerializerForRequest:(HJCoreRequest *)request {
    AFJSONResponseSerializer *serializer = [AFJSONResponseSerializer serializer];
    serializer.acceptableStatusCodes = _allStatusCodes;
    serializer.removesKeysWithNullValues = request.removesKeysWithNullValues;
    NSArray *contentTypes = _config.jsonResponseContentTypes;
    if (contentTypes.count) {
        serializer.acceptableContentTypes = [serializer.acceptableContentTypes setByAddingObjectsFromArray:contentTypes];
    }
    return serializer;
}

- (AFXMLParserResponseSerializer *)xmlParserResponseSerializer {
    AFXMLParserResponseSerializer *serializer = [AFXMLParserResponseSerializer serializer];
    serializer.acceptableStatusCodes = _allStatusCodes;
    NSArray *contentTypes = _config.xmlResponseContentTypes;
    if (contentTypes.count) {
        serializer.acceptableContentTypes = [serializer.acceptableContentTypes setByAddingObjectsFromArray:contentTypes];
    }
    return serializer;
}

#pragma mark -

- (void)addRequest:(HJCoreRequest *)request {
    NSParameterAssert(request != nil);
    
    id run = request.startedRun;
    request.startedRun = nil;
    if (!run) {
        // Added without `start`
        run = [NSObject new];
        [request beginRun:run];
    }
    request.runningAgent = self;
    
    // Everything is asked here, on the thread of `start`: the request can be changed while the cache is read
    NSError * __autoreleasing requestSerializationError = nil;
    NSString *logicalURL = nil;
    NSURLRequest *cacheRequest = nil;
    HJBaseRequest *cached = [request isKindOfClass:HJBaseRequest.class] ? (HJBaseRequest *)request : nil;
    BOOL shouldCache = cached && !request.resumableDownloadPath && [cached cacheTimeInSeconds] > 0;
    NSURLRequest *urlRequest = [self buildURLRequest:request logicalURL:&logicalURL
                                       cacheRequest:shouldCache ? &cacheRequest : NULL error:&requestSerializationError];
    HJCacheReadBlock cacheReadBlock = nil;
    HJTaskBlock taskBlock = nil;
    if (urlRequest && logicalURL && request.resumableDownloadPath && [urlRequest.HTTPMethod isEqualToString:@"GET"]) {
        NSString *path = [request.resumableDownloadPath copy];
        BOOL ignoreResumeData = request.ignoreResumableData;
        AFURLSessionTaskProgressBlock progress = request.resumableDownloadProgressBlock;
        taskBlock = ^{
            return [self downloadTaskToPath:path logicalUrl:logicalURL URLRequest:urlRequest
                           ignoreResumeData:ignoreResumeData progress:progress];
        };
    } else if (urlRequest) {
        HJCacheWriteBlock write = nil;
        if (shouldCache) {
            cacheReadBlock = [cached prepareCacheForRequest:urlRequest cacheRequest:cacheRequest logicalURL:logicalURL write:&write];
        }
        taskBlock = [self taskBlockWithURLRequest:urlRequest uploadProgress:request.uploadProgressBlock cacheWrite:write];
    }
    
    Lock();
    if (taskBlock) [_requestsRecord setObject:request forKey:run];  // retains the request
    Unlock();
    
    if (!taskBlock) {
        [self resetResultOfRequest:request];
        [self requestDidFailWithRequest:request run:run error:requestSerializationError ?: [self errorWithCode:NSURLErrorUnknown]];
    } else if (request.stopped) {
        // Before it was recorded, so nobody has reported it
        [self cancelRequest:request];
    } else if (cacheReadBlock) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            dispatch_block_t useAnswer = cacheReadBlock(request);
            if (useAnswer) {
                [self finishRequest:request run:run withCachedAnswer:useAnswer];
            } else {
                [self sendRequest:request run:run taskBlock:taskBlock];
            }
        });
    } else {
        [self sendRequest:request run:run taskBlock:taskBlock];
    }
}

- (NSError *)errorWithCode:(NSInteger)code {
    return [NSError errorWithDomain:NSURLErrorDomain code:code userInfo:nil];
}

- (void)sendRequest:(HJCoreRequest *)request run:(id)run taskBlock:(HJTaskBlock)taskBlock {
    Lock();
    BOOL wanted = [_requestsRecord objectForKey:run] != nil && request.currentRun == run;
    if (!wanted) [_requestsRecord removeObjectForKey:run];
    Unlock();
    if (!wanted) return;  // stopped or started again while the cache was read
    
    NSURLSessionTask *task = taskBlock();
    switch (request.requestPriority) {
        case HJRequestPriorityHigh:
            task.priority = NSURLSessionTaskPriorityHigh;
            break;
        case HJRequestPriorityLow:
            task.priority = NSURLSessionTaskPriorityLow;
            break;
        case HJRequestPriorityDefault:
        default:
            task.priority = NSURLSessionTaskPriorityDefault;
            break;
    }
    
    Lock();
    wanted = [_requestsRecord objectForKey:run] != nil;
    [_requestsRecord removeObjectForKey:run];
    if (wanted && task) {
        wanted = [request continueRun:run withTask:task];
        if (wanted) [_requestsRecord setObject:request forKey:task];
    }
    Unlock();
    
    if (!wanted) {
        [task cancel];
    } else if (!task) {
        [self resetResultOfRequest:request];
        [self requestDidFailWithRequest:request run:run error:[self errorWithCode:NSURLErrorUnknown]];
    } else {
        if (request.debugLogEnabled) HJLog(nil, @"Start Request: %@", request);
        [task resume];
    }
}

- (void)finishRequest:(HJCoreRequest *)request run:(id)run withCachedAnswer:(dispatch_block_t)useAnswer {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self takeRun:run] || request.currentRun != run) return;  // stopped or started again
        
        [self resetResultOfRequest:request];
        useAnswer();
        [request requestCompletePreprocessor];
        [request finishRun:run succeed:YES];
    });
}

/// NO if somebody else goes on with it
- (BOOL)takeRun:(id)run {
    Lock();
    BOOL taken = [_requestsRecord objectForKey:run] != nil;
    [_requestsRecord removeObjectForKey:run];
    Unlock();
    return taken;
}

- (void)cancelRequest:(HJCoreRequest *)request {
    NSParameterAssert(request != nil);
    
    Lock();
    NSURLSessionTask *task = request.requestTask;
    id run = request.currentRun;
    BOOL reading = !task && run && [_requestsRecord objectForKey:run] != nil;
    if (reading) [_requestsRecord removeObjectForKey:run];
    Unlock();
    
    if (reading) {
        // There is no task yet that would report it
        dispatch_async(_processingQueue, ^{
            if (request.currentRun != run) return;
            [self resetResultOfRequest:request];
            [self requestDidFailWithRequest:request run:run error:[self errorWithCode:NSURLErrorCancelled]];
        });
        return;
    }
    
    NSURL *resumeDataUrl = objc_getAssociatedObject(task, &HJResumeDataURLKey);
    if (resumeDataUrl && !request.ignoreResumableData && [task isKindOfClass:[NSURLSessionDownloadTask class]]) {
        [(NSURLSessionDownloadTask *)task cancelByProducingResumeData:^(NSData *resumeData) {
            [resumeData writeToURL:resumeDataUrl atomically:YES];
        }];
    } else {
        [task cancel];
    }
}

- (void)cancelAllRequests {
    Lock();
    NSArray<HJCoreRequest *> *requests = _requestsRecord.objectEnumerator.allObjects;
    Unlock();
    for (HJCoreRequest *request in requests) {
        [request stop];
    }
}

- (void)removeTaskFromRecord:(NSURLSessionTask *)task {
    Lock();
    [_requestsRecord removeObjectForKey:task];
    Unlock();
}

- (NSString *)buildRequestUrl:(HJCoreRequest *)request {
    NSParameterAssert(request != nil);
    
    NSString *detailUrl = [request requestUrl];
    NSURL *temp = [NSURL URLWithString:detailUrl];
    if (temp && temp.host && temp.scheme) {
        return detailUrl;
    }
    
    NSArray *filters = [_config urlFilters];
    for (id<HJUrlFilterProtocol> filter in filters) {
        detailUrl = [filter filterUrl:detailUrl withRequest:request];
    }
    
    NSString *baseUrl;
    if ([request useCDN]) {
        if ([request cdnUrl].length > 0) {
            baseUrl = [request cdnUrl];
        } else {
            baseUrl = [_config cdnUrl];
        }
    } else {
        if ([request baseUrl].length > 0) {
            baseUrl = [request baseUrl];
        } else {
            baseUrl = [_config baseUrl];
        }
    }
    
    // URL slash compatibility
    NSURL *url = [NSURL URLWithString:baseUrl];
    if (baseUrl.length > 0 && ![baseUrl hasSuffix:@"/"]) {
        url = [url URLByAppendingPathComponent:@""];
    }
    
    NSString *resultUrl = [NSURL URLWithString:detailUrl relativeToURL:url].absoluteString;
    
    return resultUrl;
}

- (HJDNSNode *)dnsNodeForRequest:(HJCoreRequest *)request url:(NSString *)url {
    if (![request useDNS]) return nil;
    
    HJDNSNode *node = [request dnsNode];
    if (!node) {
        HJDNSNodeBlock block = _config.dnsNodeBlock;
        if (block) node = block(url);
    }
    return node;
}

- (AFHTTPRequestSerializer *)requestSerializerForRequest:(HJCoreRequest *)request node:(HJDNSNode *)node {
    AFHTTPRequestSerializer *requestSerializer = nil;
    if (request.requestSerializerType == HJRequestSerializerTypeHTTP) {
        requestSerializer = [AFHTTPRequestSerializer serializer];
    } else if (request.requestSerializerType == HJRequestSerializerTypeJSON) {
        requestSerializer = [AFJSONRequestSerializer serializer];
    }
    
    requestSerializer.allowsCellularAccess = [request allowsCellularAccess];
    requestSerializer.HTTPShouldHandleCookies = [request HTTPShouldHandleCookies];
    requestSerializer.timeoutInterval = [request requestTimeoutInterval];
    requestSerializer.cachePolicy = [request requestCachePolicy];
    
    // If api needs server username and password
    NSArray<NSString *> *authorizationHeaderFieldArray = [request requestAuthorizationHeaderFieldArray];
    if (authorizationHeaderFieldArray != nil) {
        [requestSerializer setAuthorizationHeaderFieldWithUsername:authorizationHeaderFieldArray.firstObject
                                                          password:authorizationHeaderFieldArray.lastObject];
    }
    
    // If api needs to add custom value to HTTPHeaderField
    NSDictionary<NSString *, NSString *> *headerFieldValueDictionary = [request requestHeaderFieldValueDictionary];
    if (headerFieldValueDictionary != nil) {
        for (NSString *httpHeaderField in headerFieldValueDictionary.allKeys) {
            NSString *value = headerFieldValueDictionary[httpHeaderField];
            [requestSerializer setValue:value forHTTPHeaderField:httpHeaderField];
        }
    }
    
    // If api needs to add Host to HTTPHeaderField
    if (node.host.length > 0) {
        [requestSerializer setValue:node.host forHTTPHeaderField:@"host"];
    }
    
    return requestSerializer;
}

- (NSURLRequest *)buildURLRequest:(HJCoreRequest *)request
                       logicalURL:(NSString **)logicalURL
                     cacheRequest:(NSURLRequest **)cacheRequest
                            error:(NSError **)error {
    NSURLRequest *customRequest = [request buildCustomUrlRequest];
    if (customRequest) {
        NSURLRequest *serialized = [customRequest copy];
        if (cacheRequest) *cacheRequest = serialized;
        return serialized;
    }

    NSString *logical = [self buildRequestUrl:request];
    if (logicalURL) *logicalURL = logical;
    HJDNSNode *node = [self dnsNodeForRequest:request url:logical];
    NSString *url = HJNetworkURLStringWithNode(node, logical);
    if (url.length == 0 || ![NSURL URLWithString:url]) {
        if (error) {
            NSString *description = [NSString stringWithFormat:@"Invalid URL (%@)", url];
            *error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadURL
                                     userInfo:@{NSLocalizedDescriptionKey: description}];
        }
        return nil;
    }

    NSString *method = nil;
    switch (request.requestMethod) {
        case HJRequestMethodGET: method = @"GET"; break;
        case HJRequestMethodPOST: method = @"POST"; break;
        case HJRequestMethodPUT: method = @"PUT"; break;
        case HJRequestMethodHEAD: method = @"HEAD"; break;
        case HJRequestMethodDELETE: method = @"DELETE"; break;
        case HJRequestMethodPATCH: method = @"PATCH"; break;
    }
    if (!method) return nil;

    id parameters = request.requestArgument;
    AFHTTPRequestSerializer *serializer = [self requestSerializerForRequest:request node:node];
    AFConstructingBlock body = request.constructingBodyBlock;
    if (body && ([method isEqualToString:@"POST"] || [method isEqualToString:@"PUT"])) {
        return [serializer multipartFormRequestWithMethod:method URLString:url parameters:parameters
                                constructingBodyWithBlock:body error:error];
    }
    NSURLRequest *serialized = [serializer requestWithMethod:method URLString:url parameters:parameters error:error];
    if (serialized && cacheRequest) {
        id filtered = [request cacheFileNameFilterForRequestArgument:parameters];
        BOOL isJSON = [serializer isKindOfClass:AFJSONRequestSerializer.class];
        // The order of the keys in a dictionary can change, that of Swift with every launch
        if (isJSON) ((AFJSONRequestSerializer *)serializer).writingOptions |= NSJSONWritingSortedKeys;
        *cacheRequest = filtered == parameters && !isJSON ? serialized :
                        [serializer requestWithMethod:method URLString:url parameters:filtered error:nil];
    }
    return serialized;
}

- (HJTaskBlock)taskBlockWithURLRequest:(NSURLRequest *)urlRequest
                      uploadProgress:(AFURLSessionTaskProgressBlock)uploadProgress
                           cacheWrite:(HJCacheWriteBlock)cacheWrite {
    return ^NSURLSessionTask * {
        __block NSURLSessionDataTask *dataTask = nil;
        [self useManager:^(AFHTTPSessionManager *manager) {
            dataTask = [manager dataTaskWithRequest:urlRequest
                                     uploadProgress:uploadProgress
                                   downloadProgress:nil
                                  completionHandler:^(NSURLResponse * __unused response, id responseObject, NSError *error) {
                [self handleRequestResult:dataTask responseObject:responseObject downloadTarget:nil cacheWrite:cacheWrite error:error];
            }];
        }];
        return dataTask;
    };
}

- (NSURLSessionDownloadTask *)downloadTaskToPath:(NSString *)downloadPath
                                        logicalUrl:(NSString *)logicalUrl
                                        URLRequest:(NSURLRequest *)urlRequest
                                  ignoreResumeData:(BOOL)ignoreResumeData
                                          progress:(AFURLSessionTaskProgressBlock)downloadProgressBlock {
    // If targetPath is a directory, use the file name we got from the urlRequest.
    // Make sure downloadTargetPath is always a file, not directory.
    NSString *downloadTargetPath;
    BOOL isDirectory = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:downloadPath isDirectory:&isDirectory]) {
        isDirectory = NO;
    }
    if (isDirectory) {
        NSString *name = urlRequest.URL.lastPathComponent;
        BOOL validName = name.length && ![name containsString:@"/"] && ![@[@".", @".."] containsObject:name];
        downloadTargetPath = [downloadPath stringByAppendingPathComponent:validName ? name : @"download"];
    } else {
        downloadTargetPath = downloadPath;
    }

    NSURL *target = [NSURL fileURLWithPath:downloadTargetPath isDirectory:NO];
    NSURL *stage = [target.URLByDeletingLastPathComponent
                    URLByAppendingPathComponent:[@".hj-download-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    BOOL resumeSucceeded = NO;
    __block NSURLSessionDownloadTask *downloadTask = nil;
    __block NSError *stagingError = nil;
    __block BOOL staged = NO;
    NSURL *(^destination)(NSURL *, NSURLResponse *) = ^NSURL *(NSURL *temporary, NSURLResponse *response) {
        NSError *error = nil;
        staged = [[NSFileManager new] moveItemAtURL:temporary toURL:stage error:&error];
        stagingError = error;
        return nil; // This block handles the move and owns the result.
    };
    void (^completionHandler)(NSURLResponse *, NSURL *, NSError *) = ^(NSURLResponse *response, NSURL *filePath, NSError *error) {
        NSError *failure = error ?: stagingError;
        if (!failure && !staged) failure = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:nil];
        [self handleRequestResult:downloadTask responseObject:staged ? stage : nil downloadTarget:target cacheWrite:nil error:failure];
    };

    // With the headers: the resume data contains those of the first request, such as an old token.
    // Whether the content is still the same is checked by NSURLSession.
    NSDictionary *headers = HJNetworkRequestHeaders(urlRequest, self.manager.session.configuration);
    NSString *source = HJNetworkRequestIdentity(urlRequest, headers, logicalUrl);
    NSURL *localUrl = source ? [self resumeDataUrlForDownloadPath:downloadPath source:source] : nil;
    if (localUrl && !ignoreResumeData) {
        BOOL resumeDataFileExists = [[NSFileManager defaultManager] fileExistsAtPath:localUrl.path];
        NSData *data = [NSData dataWithContentsOfURL:localUrl];
        BOOL resumeDataIsValid = [HJNetworkUtils validateResumeData:data];
        
        BOOL canBeResumed = resumeDataFileExists && resumeDataIsValid;
        // Try to resume with resumeData.
        // Even though we try to validate the resumeData, this may still fail and raise excecption.
        if (canBeResumed) {
            @try {
                [self useManager:^(AFHTTPSessionManager *manager) {
                    downloadTask = [manager downloadTaskWithResumeData:data
                                                              progress:downloadProgressBlock
                                                           destination:destination
                                                     completionHandler:completionHandler];
                }];
                resumeSucceeded = downloadTask != nil;
            } @catch (NSException *exception) {
                HJLog(nil, @"Resume download failed, reason = %@", exception.reason);
                resumeSucceeded = NO;
            }
        }
    }
    
    if (!resumeSucceeded) {
        [self useManager:^(AFHTTPSessionManager *manager) {
            downloadTask = [manager downloadTaskWithRequest:urlRequest
                                                   progress:downloadProgressBlock
                                                destination:destination
                                          completionHandler:completionHandler];
        }];
    }
    
    if (downloadTask && localUrl) objc_setAssociatedObject(downloadTask, &HJResumeDataURLKey, localUrl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return downloadTask;
}

- (void)handleRequestResult:(NSURLSessionTask *)task
             responseObject:(id)responseObject
             downloadTarget:(NSURL *)target
                  cacheWrite:(HJCacheWriteBlock)cacheWrite
                      error:(NSError *)error {
    Lock();
    HJCoreRequest *request = [_requestsRecord objectForKey:task];
    Unlock();
    
    if (!request || request.currentRun != task) {
        if (target && responseObject) [[NSFileManager new] removeItemAtURL:responseObject error:nil];
        [self removeTaskFromRecord:task];
        return;
    }

    if (request.debugLogEnabled) HJLog(nil, @"Finished Request: %@", request);
    
    NSError * __autoreleasing validationError = nil;
    NSError * __autoreleasing serializationError = nil;
    [self resetResultOfRequest:request];
    request.responseObject = responseObject;
    if ([request.responseObject isKindOfClass:[NSData class]]) {
        request.responseData = responseObject;
        request.responseString = [[NSString alloc] initWithData:responseObject encoding:[HJNetworkUtils stringEncodingWithRequest:request]];
        switch (request.responseSerializerType) {
            case HJResponseSerializerTypeHTTP: {
            } break;
            case HJResponseSerializerTypeJSON: {
                request.responseObject = [[self jsonResponseSerializerForRequest:request] responseObjectForResponse:task.response
                                                                                                               data:request.responseData
                                                                                                              error:&serializationError];
                request.responseJSONObject = request.responseObject;
            } break;
            case HJResponseSerializerTypeXMLParser: {
                request.responseObject = [self.xmlParserResponseSerializer responseObjectForResponse:task.response
                                                                                                data:request.responseData
                                                                                               error:&serializationError];
            } break;
        }
    }
    
    BOOL succeed = NO;
    NSError *requestError = nil;
    if (error) {
        succeed = NO;
        requestError = error;
    } else if (serializationError) {
        succeed = NO;
        requestError = serializationError;
    } else {
        succeed = [self validateResult:request error:&validationError];
        requestError = validationError;
    }
    
    if (succeed && target) {
        NSURL *stage = responseObject;
        __block int writeError = 0;
        BOOL current = [request performWhileRunning:task block:^{
            if (rename(stage.fileSystemRepresentation, target.fileSystemRepresentation) != 0) writeError = errno;
        }];
        succeed = current && writeError == 0;
        if (succeed) {
            request.responseObject = target;
        } else if (current) {
            [[NSFileManager new] removeItemAtURL:stage error:nil];
            request.responseObject = nil;
            requestError = [NSError errorWithDomain:NSPOSIXErrorDomain code:writeError
                                           userInfo:@{NSFilePathErrorKey: target.path}];
        } else {
            requestError = [self errorWithCode:NSURLErrorCancelled];
        }
    }

    if (succeed) {
        if (cacheWrite && !request.stopped && [responseObject isKindOfClass:NSData.class]) cacheWrite(request, responseObject, task);
        // Used up: it must not be used for the next download
        NSURL *resumeDataUrl = objc_getAssociatedObject(task, &HJResumeDataURLKey);
        if (resumeDataUrl) [[NSFileManager defaultManager] removeItemAtURL:resumeDataUrl error:nil];
        [self requestDidSucceedWithRequest:request run:task];
    } else {
        [self requestDidFailWithRequest:request run:task error:requestError];
    }
}

- (void)resetResultOfRequest:(HJCoreRequest *)request {
    request.error = nil;
    request.responseObject = nil;
    request.responseJSONObject = nil;
    request.responseData = nil;
    request.responseString = nil;
}

- (BOOL)validateResult:(HJCoreRequest *)request error:(NSError * _Nullable __autoreleasing *)error {
    BOOL result = [request statusCodeValidator];
    if (!result) {
        if (error) {
            NSString *desc = [NSString stringWithFormat:@"Invalid status code (%ld)", (long)[request responseStatusCode]];
            *error = [NSError errorWithDomain:HJRequestValidationErrorDomain
                                         code:HJRequestValidationErrorInvalidStatusCode
                                     userInfo:@{NSLocalizedDescriptionKey:desc}];
        }
        return result;
    }
    
    id json = [request responseJSONObject];
    id validator = [request jsonValidator];
    if (json && validator) {
        result = [HJNetworkUtils validateJSON:json withValidator:validator];
        if (!result) {
            if (error) {
                *error = [NSError errorWithDomain:HJRequestValidationErrorDomain
                                             code:HJRequestValidationErrorInvalidJSONFormat
                                         userInfo:@{NSLocalizedDescriptionKey:@"Invalid JSON format"}];
            }
            return result;
        }
    }
    
    /// Custom
    NSError * __autoreleasing customError = nil;
    result = [request customErrorValidator:&customError];
    if (result) {
        if (error) {
            if (customError) {
                *error = customError;
            } else {
                *error = [NSError errorWithDomain:HJRequestValidationErrorDomain
                                             code:HJRequestValidationErrorInvalidCustomError
                                         userInfo:@{NSLocalizedDescriptionKey:@"Invalid custom error"}];
            }
        }
        return !result;
    }
    
    return YES;
}

- (void)requestDidSucceedWithRequest:(HJCoreRequest *)request run:(id)run {
    @autoreleasepool {
        [request requestCompletePreprocessor];
    }
    [self finishRequest:request run:run succeed:YES];
}

- (void)finishRequest:(HJCoreRequest *)request run:(id)run succeed:(BOOL)succeed {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([run isKindOfClass:[NSURLSessionTask class]]) [self removeTaskFromRecord:run];
        [request finishRun:run succeed:succeed];
    });
}

- (void)requestDidFailWithRequest:(HJCoreRequest *)request run:(id)run error:(NSError *)error {
    request.error = error;
    
    if (request.debugLogEnabled) HJLog(nil, @"Failed Request: %@\n{\n status code = %ld\n error domain = %@\n error code: %ld\n error desc: %@\n error reason: %@\n error info = %@\n underlying error = %@\n}",
                                       request,
                                       (long)request.responseStatusCode,
                                       request.error.domain,
                                       (long)request.error.code,
                                       request.error.localizedDescription,
                                       request.error.localizedFailureReason,
                                       request.error.userInfo,
                                       request.error.userInfo[NSUnderlyingErrorKey]
                                       );
    
    // Save incomplete download data.
    NSURL *resumeDataUrl = objc_getAssociatedObject(run, &HJResumeDataURLKey);
    if (resumeDataUrl) {
        NSData *resumeData = error.userInfo[NSURLSessionDownloadTaskResumeData];
        if (resumeData) {
            if (!request.ignoreResumableData) [resumeData writeToURL:resumeDataUrl atomically:YES];
        } else if (![self isConnectionError:error]) {
            // It did not work, the next attempt starts from the beginning
            [[NSFileManager defaultManager] removeItemAtURL:resumeDataUrl error:nil];
        }
    }
    
    // Load response from file and clean up if download task failed.
    if ([request.responseObject isKindOfClass:[NSURL class]]) {
        NSURL *url = request.responseObject;
        if (url.isFileURL && [[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
            request.responseData = [NSData dataWithContentsOfURL:url];
            request.responseString = [[NSString alloc] initWithData:request.responseData encoding:[HJNetworkUtils stringEncodingWithRequest:request]];
            
            [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
        }
        request.responseObject = nil;
    }
    
    @autoreleasepool {
        [request requestFailedPreprocessor];
    }
    [self finishRequest:request run:run succeed:NO];
}

#pragma mark - Resumable Download

/// The path can be a directory for several downloads, or be used again for another file.
/// So the name depends on the source too.
- (NSURL *)resumeDataUrlForDownloadPath:(NSString *)downloadPath source:(NSString *)source {
    NSString *folder = [self incompleteDownloadTempCacheFolder];
    if (downloadPath.length == 0 || !folder) return nil;
    
    NSString *name = [HJNetworkUtils md5StringFromString:[NSString stringWithFormat:@"%@\n%@", downloadPath, source]];
    return [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
}

/// Errors after which the resume data is still good
- (BOOL)isConnectionError:(NSError *)error {
    if (![error.domain isEqualToString:NSURLErrorDomain]) return NO;
    switch (error.code) {
        case NSURLErrorCancelled:
        case NSURLErrorTimedOut:
        case NSURLErrorCannotFindHost:
        case NSURLErrorCannotConnectToHost:
        case NSURLErrorNetworkConnectionLost:
        case NSURLErrorDNSLookupFailed:
        case NSURLErrorNotConnectedToInternet:
        case NSURLErrorInternationalRoamingOff:
        case NSURLErrorCallIsActive:
        case NSURLErrorDataNotAllowed:
        case NSURLErrorSecureConnectionFailed:
            return YES;
        default:
            return NO;
    }
}

- (NSString *)incompleteDownloadTempCacheFolder {
    NSFileManager *fileManager = [NSFileManager new];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSStringFromClass([self class])];
    NSString *cacheFolder = [path stringByAppendingPathComponent:kHJNetworkIncompleteDownloadFolderName];
    
    BOOL isDirectory = NO;
    if ([fileManager fileExistsAtPath:cacheFolder isDirectory:&isDirectory] && isDirectory) {
        return cacheFolder;
    }
    
    NSError *error = nil;
    if ([fileManager createDirectoryAtPath:cacheFolder withIntermediateDirectories:YES attributes:nil error:&error] && error == nil) {
        return cacheFolder;
    }
    
    HJLog(nil, @"Failed to create cache directory at %@ with error: %@", cacheFolder, error != nil ? error.localizedDescription : @"unkown");
    return nil;
}

#pragma mark - Session

- (AFHTTPSessionManager *)manager {
    @synchronized (_managerLock) {
        return _manager;
    }
}

/// The manager is not replaced before the block returns. A task that it makes is finished, also when the manager is
/// replaced right afterwards. @synchronized, because making a task from damaged resume data can throw.
- (void)useManager:(NS_NOESCAPE void (^)(AFHTTPSessionManager *manager))block {
    @synchronized (_managerLock) {
        block(_manager);
    }
}

- (void)resetURLSessionManager {
    [self resetURLSessionManagerWithConfiguration:_config.sessionConfiguration];
}

- (void)resetURLSessionManagerWithConfiguration:(NSURLSessionConfiguration *)configuration {
    AFHTTPSessionManager *manager = [self managerWithConfiguration:configuration], *old = nil;
    @synchronized (_managerLock) {
        old = _manager;
        _manager = manager;
    }
    [old invalidateSessionCancelingTasks:NO resetSession:NO];
}

@end
