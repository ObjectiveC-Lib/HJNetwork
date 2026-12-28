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
#import "HJDNSCookieIsolation.h"
#import "HJDownloadFileReservation.h"
#import "HJNetworkPrivate.h"
#import <pthread/pthread.h>
#import <stdio.h>
#import <errno.h>
#import <objc/runtime.h>

#define Lock() pthread_mutex_lock(&_lock)
#define Unlock() pthread_mutex_unlock(&_lock)

#define kHJNetworkIncompleteDownloadFolderName @"HJNetworkIncomplete"

/// What the downloads that share a resume file know about it, also those of different agents
@interface HJResumeFile : NSObject
@property (nonatomic, strong) NSURL *URL;
/// Guarded by @synchronized: the number of the last download, and of the one that has used or changed the file
@property (nonatomic, assign) NSUInteger count;
@property (nonatomic, assign) NSUInteger owner;
+ (instancetype)fileWithURL:(NSURL *)URL;
@end

@implementation HJResumeFile

/// The same one as long as a download has it
+ (instancetype)fileWithURL:(NSURL *)URL {
    static NSMapTable<NSURL *, HJResumeFile *> *files;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ files = [NSMapTable strongToWeakObjectsMapTable]; });
    @synchronized (files) {
        HJResumeFile *file = [files objectForKey:URL];
        if (!file) {
            file = [HJResumeFile new];
            file.URL = URL;
            [files setObject:file forKey:URL];
        }
        return file;
    }
}

@end

/// The access of one download to its resume file. Once a newer download has used or changed the file, an older one can't
/// change it any more. A newer one that never had anything to save leaves it to the older one.
/// Only the small file with the resume data is accessed here, never the downloaded content.
@interface HJResumeRecord : NSObject
/// @param oldURL Where an earlier version has saved it. Only read, and removed together with the other one.
- (instancetype)initWithURL:(NSURL *)URL oldURL:(NSURL *)oldURL;
/// The data can be used once: the download adds to the temporary file that it describes. It continues at the address it
/// came from. If that is not `requestURL` any more, for example of another DNS node, it is removed and nil is returned.
- (NSData *)takeDataForURL:(NSURL *)requestURL;
- (void)saveData:(NSData *)data ofURL:(NSURL *)requestURL;
/// The download is complete, so there is nothing to continue
- (void)finish;
@end

static NSString *const HJResumeDataKey = @"data";
static NSString *const HJResumeURLKey = @"url";

/// The address in resume data, nil if it can't be found: the format is not documented. Earlier versions have saved nothing else.
static NSURL *HJURLOfResumeData(NSData *data) {
    NSDictionary *info = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    if (![info isKindOfClass:NSDictionary.class]) return nil;
    if (info[@"$archiver"]) {
        NSDictionary *top = info[@"$top"];
        if (![top isKindOfClass:NSDictionary.class]) return nil;
        @try {
            NSKeyedUnarchiver *unarchiver = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:nil];
            unarchiver.decodingFailurePolicy = NSDecodingFailurePolicySetErrorAndReturn;
            NSSet *classes = [NSSet setWithObjects:NSDictionary.class, NSArray.class, NSString.class, NSNumber.class, NSData.class, NSDate.class, NSURL.class, nil];
            info = [unarchiver decodeObjectOfClasses:classes forKey:top.allKeys.firstObject ?: NSKeyedArchiveRootObjectKey];
            [unarchiver finishDecoding];
        } @catch (NSException *exception) {
            // The system throws for some damaged archives in spite of the policy
            return nil;
        }
        if (![info isKindOfClass:NSDictionary.class]) return nil;
    }
    id address = info[@"NSURLSessionDownloadURL"];
    if ([address isKindOfClass:NSURL.class]) return address;
    return [address isKindOfClass:NSString.class] ? [NSURL URLWithString:address] : nil;
}

@implementation HJResumeRecord {
    HJResumeFile *_file;
    NSURL *_oldURL;
    NSUInteger _number;
}

- (instancetype)initWithURL:(NSURL *)URL oldURL:(NSURL *)oldURL {
    self = [super init];
    if (self) {
        _oldURL = oldURL;
        _file = [HJResumeFile fileWithURL:URL];
        @synchronized (_file) { _number = ++_file.count; }
    }
    return self;
}

/// Called with the lock
- (BOOL)own {
    if (_file.owner > _number) return NO;
    _file.owner = _number;
    return YES;
}

/// Called with the lock. NO if one is still there: it would be used again.
- (BOOL)removeFiles {
    BOOL isRemoved = YES;
    for (NSURL *URL in @[_file.URL, _oldURL]) {
        NSError *error = nil;
        if (![NSFileManager.defaultManager removeItemAtURL:URL error:&error] && error.code != NSFileNoSuchFileError) isRemoved = NO;
    }
    return isRemoved;
}

- (NSData *)takeDataForURL:(NSURL *)requestURL {
    @synchronized (_file) {
        NSData *data = nil, *saved = [NSData dataWithContentsOfURL:_file.URL];
        NSURL *URL = nil;
        if (saved) {
            NSDictionary *info = [NSPropertyListSerialization propertyListWithData:saved options:NSPropertyListImmutable format:NULL error:nil];
            if ([info isKindOfClass:NSDictionary.class] && [info[HJResumeDataKey] isKindOfClass:NSData.class] &&
                [info[HJResumeURLKey] isKindOfClass:NSString.class]) {
                data = info[HJResumeDataKey];
                URL = [NSURL URLWithString:info[HJResumeURLKey]];
            }
        } else {
            data = saved = [NSData dataWithContentsOfURL:_oldURL];
            // If it can't be found, the data is tried: at worst this fails once, and the address is saved with it
            URL = data ? HJURLOfResumeData(data) ?: requestURL : nil;
        }
        if (!saved || ![self own] || ![self removeFiles]) return nil;
        return [URL.absoluteString isEqualToString:requestURL.absoluteString] ? data : nil;
    }
}

- (void)saveData:(NSData *)data ofURL:(NSURL *)requestURL {
    NSDictionary *info = @{ HJResumeDataKey: data, HJResumeURLKey: requestURL.absoluteString ?: @"" };
    NSData *saved = [NSPropertyListSerialization dataWithPropertyList:info format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    @synchronized (_file) {
        if ([self own]) [saved writeToURL:_file.URL atomically:YES];
    }
}

- (void)finish {
    @synchronized (_file) {
        if ([self own]) [self removeFiles];
    }
}

@end

static const char HJResumeRecordKey;
static const char HJResumeCookieStorageKey;
static const char HJUsedResumeDataKey;
static const char HJCallerRangeKey;

/// NSURLSession can finish a 206 successfully even when more bytes remain on the server.
static BOOL HJCompleteDownload(NSURLSessionTask *task, NSURL *stage) {
    NSHTTPURLResponse *response = (id)task.response;
    if (![response isKindOfClass:NSHTTPURLResponse.class] || response.statusCode != 206) return YES;
    if (objc_getAssociatedObject(task, &HJCallerRangeKey)) return YES;
    if (!objc_getAssociatedObject(task, &HJUsedResumeDataKey)) return NO;

    long long start, end, total;
    if (!HJParseContentRange([response valueForHTTPHeaderField:@"Content-Range"], &start, &end, &total) ||
        end != total - 1) return NO;
    NSString *range = [task.currentRequest valueForHTTPHeaderField:@"Range"];
    if (![range.lowercaseString isEqualToString:[NSString stringWithFormat:@"bytes=%lld-", start]]) return NO;
    long long length = response.expectedContentLength;
    if (length >= 0 && length != total - start) return NO;
    NSNumber *size = nil;
    return [stage getResourceValue:&size forKey:NSURLFileSizeKey error:nil] && size.longLongValue == total;
}

/// Recheck before persisting a partial download. The session can receive cookies after task creation.
static BOOL HJCanSaveResumeData(NSURLSessionTask *task) {
    NSURLRequest *request = task.currentRequest ?: task.originalRequest;
    if (![request.URL isEqual:task.originalRequest.URL]) return NO;
    NSHTTPCookieStorage *cookies = objc_getAssociatedObject(task, &HJResumeCookieStorageKey);
    NSURL *cookieURL = HJDNSCookieLogicalURLForTask(task) ?: request.URL;
    if ([cookies cookiesForURL:cookieURL].count) return NO;
    NSHTTPURLResponse *response = [task.response isKindOfClass:NSHTTPURLResponse.class] ? (id)task.response : nil;
    if ([response valueForHTTPHeaderField:@"Set-Cookie"]) return NO;
    // The key of the resume data has all headers that the app sends, so it also changes when one is added. Those of the
    // system, such as Accept-Encoding, stay the same, and If-Range compares the file. Only cookies are added unnoticed.
    for (NSString *field in [[response valueForHTTPHeaderField:@"Vary"] componentsSeparatedByString:@","]) {
        NSString *name = [field stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([name isEqualToString:@"*"] || [name caseInsensitiveCompare:@"Cookie"] == NSOrderedSame) return NO;
    }
    return YES;
}

/// Saves what a download that ended early can continue from. The resume data it started with is only good while nothing
/// was added to its temporary file: after that, the next download would get a part twice.
static void HJSaveResumeData(NSURLSessionTask *task, NSData *resumeData) {
    HJResumeRecord *record = objc_getAssociatedObject(task, &HJResumeRecordKey);
    if (!record) return;
    if (resumeData && !HJCanSaveResumeData(task)) resumeData = nil;
    // `response` is the one of the earlier download until there is an answer. The count then includes what was there.
    if (!resumeData && task.countOfBytesReceived == 0) resumeData = objc_getAssociatedObject(task, &HJUsedResumeDataKey);
    if (resumeData) [record saveData:resumeData ofURL:task.originalRequest.URL];
}

static const NSUInteger HJDownloadErrorBodyLimit = 64 * 1024;

/// Decode the retained prefix, trimming a partial character only if bytes beyond the limit complete it.
static NSString *HJStringOfPrefix(NSData *data, NSData *sample, NSStringEncoding encoding) {
    NSString *string = [[NSString alloc] initWithData:data encoding:encoding];
    if (string || sample.length <= data.length) return string;

    BOOL completedCharacter = NO;
    for (NSUInteger length = data.length + 1; length <= sample.length; length++) {
        NSData *extended = [sample subdataWithRange:NSMakeRange(0, length)];
        if ([[NSString alloc] initWithData:extended encoding:encoding]) {
            completedCharacter = YES;
            break;
        }
    }
    if (!completedCharacter) return nil;

    // A character has at most 4 bytes in UTF-8, UTF-16 and GB18030.
    for (NSUInteger cut = 1; !string && cut < 4 && cut < data.length; cut++) {
        string = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, data.length - cut)] encoding:encoding];
    }
    return string;
}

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
    [manager setDataTaskDidReceiveResponseBlock:^NSURLSessionResponseDisposition(NSURLSession *session, NSURLSessionDataTask *dataTask, NSURLResponse *response) {
        HJDNSCookieStoreResponseForTask(dataTask, response, session.configuration);
        return NSURLSessionResponseAllow;
    }];
    [manager setDataTaskWillCacheResponseBlock:^NSCachedURLResponse *(NSURLSession *session, NSURLSessionDataTask *dataTask, NSCachedURLResponse *proposedResponse) {
        return HJNetworkCacheResponse(session, dataTask, proposedResponse);
    }];
    [manager setTaskWillPerformHTTPRedirectionBlock:^NSURLRequest *(NSURLSession *session, NSURLSessionTask *task, NSURLResponse *response, NSURLRequest *request) {
        NSURLRequest *redirect = HJNetworkRequestForRedirect(request, task, response);
        return HJDNSCookieHandleRedirectForTask(task, response, redirect, session.configuration);
    }];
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
    [self addRequest:request run:nil bypassCacheRead:NO];
}

- (void)addRequest:(HJCoreRequest *)request run:(nullable id)run bypassCacheRead:(BOOL)bypassCacheRead {
    NSParameterAssert(request != nil);
    
    if (!run) {
        // Added without `start`
        run = [NSObject new];
        [request beginRun:run];
    }
    [request setRunningAgent:self forRun:run];
    
    // Everything is asked here, on the thread of `start`: the request can be changed while the cache is read
    NSError * __autoreleasing requestSerializationError = nil;
    NSString *logicalURL = nil;
    NSURLRequest *cacheRequest = nil;
    HJBaseRequest *cached = [request isKindOfClass:HJBaseRequest.class] ? (HJBaseRequest *)request : nil;
    BOOL shouldCache = cached && !request.resumableDownloadPath && [cached cacheTimeInSeconds] > 0;
    NSURLRequest *urlRequest = [self buildURLRequest:request
                                          logicalURL:&logicalURL
                                        cacheRequest:shouldCache ? &cacheRequest : NULL
                                               error:&requestSerializationError];
    HJCacheReadBlock cacheReadBlock = nil;
    HJTaskBlock taskBlock = nil;
    AFHTTPSessionManager *manager = [self manager];
    if (urlRequest && request.resumableDownloadPath && ![urlRequest.HTTPMethod isEqualToString:@"GET"]) {
        // Without the file, a success would be wrong
        NSString *description = [NSString stringWithFormat:@"resumableDownloadPath needs a GET request, not %@", urlRequest.HTTPMethod];
        requestSerializationError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError
                                                    userInfo:@{ NSLocalizedDescriptionKey: description }];
    } else if (urlRequest && request.resumableDownloadPath) {
        NSString *path = [request.resumableDownloadPath copy];
        BOOL ignoreResumeData = request.ignoreResumableData;
        AFURLSessionTaskProgressBlock progress = request.resumableDownloadProgressBlock;
        taskBlock = ^{
            return [self downloadTaskToPath:path
                                 logicalUrl:logicalURL
                                 URLRequest:urlRequest
                           ignoreResumeData:ignoreResumeData
                                   progress:progress];
        };
    } else if (urlRequest) {
        HJCacheWriteBlock write = nil;
        if (shouldCache) {
            cacheReadBlock = [cached prepareCacheForRequest:urlRequest
                                               cacheRequest:cacheRequest
                                                 logicalURL:logicalURL
                                              configuration:manager.session.configuration
                                            bypassCacheRead:bypassCacheRead
                                                      write:&write];
        }
        taskBlock = [self taskBlockWithURLRequest:urlRequest
                                   uploadProgress:request.uploadProgressBlock
                                       cacheWrite:write
                                          manager:manager];
    }
    
    HJRequestRunState state = HJRequestRunStateActive;
    Lock();
    state = [request stateOfRun:run];
    if (taskBlock && state == HJRequestRunStateActive) {
        [_requestsRecord setObject:request forKey:run];  // retains the request
    }
    Unlock();
    
    if (state == HJRequestRunStateReplaced) {
        return;
    } else if (state == HJRequestRunStateStopped) {
        // Stopped before it was recorded, so nobody has reported it: settle only this specific `run`.
        dispatch_async(_processingQueue, ^{
            if (request.currentRun != run) return;
            [self requestDidFailWithRequest:request run:run error:[self errorWithCode:NSURLErrorCancelled]];
        });
    } else if (!taskBlock) {
        [self requestDidFailWithRequest:request
                                    run:run
                                  error:requestSerializationError ?: [self errorWithCode:NSURLErrorUnknown]];
    } else if (cacheReadBlock) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            HJRequestResult *result = cacheReadBlock(request, run);
            if (result) {
                [self finishRequest:request run:run withCachedResult:result];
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
    // The record can have the last reference. Released with the lock, the dealloc of an app that uses the agent would wait forever.
    NS_VALID_UNTIL_END_OF_SCOPE HJCoreRequest *kept = request;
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
        [self cancelTask:task ofRequest:request];
    } else if (!task) {
        [self requestDidFailWithRequest:request run:run error:[self errorWithCode:NSURLErrorUnknown]];
    } else {
        if (request.debugLogEnabled) HJLog(nil, @"Start Request: %@", request);
        [task resume];
    }
}

- (void)finishRequest:(HJCoreRequest *)request run:(id)run withCachedResult:(HJRequestResult *)result {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![self takeRun:run] || request.currentRun != run) return;  // stopped or started again
        
        [request setResult:result ofRun:run];
        [request performWithResult:result run:run block:^{
            [request requestCompletePreprocessor];
        }];
        [request finishRun:run succeed:YES];
    });
}

/// NO if somebody else goes on with it
- (BOOL)takeRun:(id)run {
    NS_VALID_UNTIL_END_OF_SCOPE HJCoreRequest *request = nil;  // see sendRequest:run:taskBlock:
    Lock();
    request = [_requestsRecord objectForKey:run];
    BOOL taken = request != nil;
    [_requestsRecord removeObjectForKey:run];
    Unlock();
    return taken;
}

- (void)cancelRequest:(HJCoreRequest *)request {
    NSParameterAssert(request != nil);
    
    NS_VALID_UNTIL_END_OF_SCOPE HJCoreRequest *kept = request;  // see sendRequest:run:taskBlock:
    Lock();
    NSURLSessionTask *task = request.currentTask;
    id run = request.currentRun;
    BOOL reading = !task && run && [_requestsRecord objectForKey:run] != nil;
    if (reading) [_requestsRecord removeObjectForKey:run];
    Unlock();
    [self cancelRequest:request run:run task:task reading:reading];
}

- (void)cancelRunNumber:(NSUInteger)number ofRequest:(HJCoreRequest *)request task:(NSURLSessionTask *)oldTask {
    NS_VALID_UNTIL_END_OF_SCOPE HJCoreRequest *kept = request;  // see sendRequest:run:taskBlock:
    // With the lock: the run gets its task with it too
    Lock();
    NSURLSessionTask *task = nil;
    id run = nil;
    BOOL same = [request isRunNumber:number task:&task run:&run];
    if (!same) task = oldTask;
    BOOL reading = same && !task && run && [_requestsRecord objectForKey:run] != nil;
    if (reading) [_requestsRecord removeObjectForKey:run];
    Unlock();
    [self cancelRequest:request run:run task:task reading:reading];
}

- (void)cancelRequest:(HJCoreRequest *)request run:(id)run task:(NSURLSessionTask *)task reading:(BOOL)reading {
    
    if (reading) {
        // There is no task yet that would report it
        dispatch_async(_processingQueue, ^{
            if (request.currentRun != run) return;
            [self requestDidFailWithRequest:request run:run error:[self errorWithCode:NSURLErrorCancelled]];
        });
        return;
    }
    [self cancelTask:task ofRequest:request];
}

- (void)cancelTask:(NSURLSessionTask *)task ofRequest:(HJCoreRequest *)request {
    if (task && objc_getAssociatedObject(task, &HJResumeRecordKey) && !request.ignoreResumableData && [task isKindOfClass:[NSURLSessionDownloadTask class]]) {
        [(NSURLSessionDownloadTask *)task cancelByProducingResumeData:^(NSData *resumeData) {
            HJSaveResumeData(task, resumeData);
        }];
    } else {
        [task cancel];
    }
}

- (void)cancelAllRequests {
    NSMutableArray<dispatch_block_t> *stops = [NSMutableArray array];
    Lock();
    for (id run in _requestsRecord) {
        HJCoreRequest *request = [_requestsRecord objectForKey:run];
        dispatch_block_t stop = [request blockToStopRun:run];
        if (stop) {
            [stops addObject:stop];
        } else if ([run isKindOfClass:NSURLSessionTask.class]) {
            // Started again, maybe by another agent: that run is not one of ours
            [stops addObject:^{ [self cancelTask:run ofRequest:request]; }];
        }
    }
    Unlock();
    for (dispatch_block_t stop in stops) stop();
}

- (void)removeTaskFromRecord:(NSURLSessionTask *)task {
    NS_VALID_UNTIL_END_OF_SCOPE HJCoreRequest *request = nil;  // see sendRequest:run:taskBlock:
    Lock();
    request = [_requestsRecord objectForKey:task];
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
    if (![request useDNS] || !HJNetworkCanUseNode([request requestCachePolicy], nil)) return nil;
    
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
    if ([authorizationHeaderFieldArray isKindOfClass:[NSArray class]] &&
        authorizationHeaderFieldArray.count >= 2 &&
        [authorizationHeaderFieldArray[0] isKindOfClass:[NSString class]] &&
        [authorizationHeaderFieldArray[1] isKindOfClass:[NSString class]]) {
        [requestSerializer setAuthorizationHeaderFieldWithUsername:authorizationHeaderFieldArray[0]
                                                          password:authorizationHeaderFieldArray[1]];
    }
    
    // If api needs to add custom value to HTTPHeaderField
    NSDictionary<NSString *, NSString *> *headerFieldValueDictionary = [request requestHeaderFieldValueDictionary];
    if (headerFieldValueDictionary != nil) {
        for (NSString *httpHeaderField in headerFieldValueDictionary.allKeys) {
            NSString *value = headerFieldValueDictionary[httpHeaderField];
            [requestSerializer setValue:value forHTTPHeaderField:httpHeaderField];
        }
    }
    
    // If api needs to add Host to HTTPHeaderField (only when DNS node actually replaced the URL)
    if (node.host.length > 0 && ![requestSerializer valueForHTTPHeaderField:@"Host"]) {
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
    NSURL *resolvedNodeURL = HJNetworkURLOfNode(node);
    NSString *url = resolvedNodeURL ? node.url : logical;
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
    AFHTTPRequestSerializer *serializer = [self requestSerializerForRequest:request node:resolvedNodeURL ? node : nil];
    AFConstructingBlock body = request.constructingBodyBlock;
    NSURL *logicalNSURL = logical ? [NSURL URLWithString:logical] : nil;
    if (body && ([method isEqualToString:@"POST"] || [method isEqualToString:@"PUT"])) {
        NSMutableURLRequest *multipart = [serializer multipartFormRequestWithMethod:method URLString:url parameters:parameters
                                                          constructingBodyWithBlock:body error:error];
        if (multipart && resolvedNodeURL) {
            HJNetworkIsolateURLCache(multipart, logicalNSURL, resolvedNodeURL, node.host);
            HJDNSCookieMarkRequest(multipart, logicalNSURL);
        }
        return multipart;
    }
    NSMutableURLRequest *serialized = [serializer requestWithMethod:method URLString:url parameters:parameters error:error];
    if (serialized && cacheRequest) {
        id filtered = [request cacheFileNameFilterForRequestArgument:parameters];
        BOOL isJSON = [serializer isKindOfClass:AFJSONRequestSerializer.class];
        // The order of the keys in a dictionary can change, that of Swift with every launch
        if (isJSON) ((AFJSONRequestSerializer *)serializer).writingOptions |= NSJSONWritingSortedKeys;
        *cacheRequest = filtered == parameters && !isJSON ? [serialized copy] :
                        [serializer requestWithMethod:method URLString:url parameters:filtered error:nil];
    }
    if (serialized && resolvedNodeURL) {
        HJNetworkIsolateURLCache(serialized, logicalNSURL, resolvedNodeURL, node.host);
        HJDNSCookieMarkRequest(serialized, logicalNSURL);
    }
    return serialized;
}

/// @param preparedManager The one whose session `cacheWrite` was made for. Another one can send other headers, for example
/// those of another account: its answers do not belong to the same cache entry.
- (HJTaskBlock)taskBlockWithURLRequest:(NSURLRequest *)urlRequest
                      uploadProgress:(AFURLSessionTaskProgressBlock)uploadProgress
                           cacheWrite:(HJCacheWriteBlock)cacheWrite
                              manager:(AFHTTPSessionManager *)preparedManager {
    return ^NSURLSessionTask * {
        __block NSURLSessionDataTask *dataTask = nil;
        [self useManager:^(AFHTTPSessionManager *manager) {
            HJCacheWriteBlock write = manager == preparedManager ? cacheWrite : nil;
            NSURLRequest *wireRequest = urlRequest;
            if (HJDNSCookieLogicalURLForRequest(urlRequest)) {
                NSMutableURLRequest *mutableRequest = [urlRequest mutableCopy];
                HJDNSCookieInjectForMarkedRequest(mutableRequest, manager.session.configuration);
                wireRequest = mutableRequest;
            }
            dataTask = [manager dataTaskWithRequest:wireRequest
                                     uploadProgress:uploadProgress
                                   downloadProgress:nil
                                  completionHandler:^(NSURLResponse * __unused response, id responseObject, NSError *error) {
                [self handleRequestResult:dataTask responseObject:responseObject downloadTarget:nil cacheWrite:write error:error];
            }];
            HJDNSCookieAttachToTask(dataTask, wireRequest);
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
    NSURL *stage = [NSURL fileURLWithPath:HJPrivatePathForPath(downloadTargetPath) isDirectory:NO];
    __block NSURLSessionDownloadTask *downloadTask = nil;
    __block NSError *stagingError = nil;
    __block BOOL staged = NO;
    NSURL *(^destination)(NSURL *, NSURLResponse *) = ^NSURL *(NSURL *temporary, NSURLResponse *response) {
        NSError *error = nil;
        staged = [[NSFileManager new] moveItemAtURL:temporary toURL:stage error:&error];
        stagingError = error;
        return nil; // This block handles the move and owns the result.
    };
    __block NSURLSessionConfiguration *downloadConfiguration = nil;
    void (^completionHandler)(NSURLResponse *, NSURL *, NSError *) = ^(NSURLResponse *response, NSURL *filePath, NSError *error) {
        HJDNSCookieStoreResponseForTask(downloadTask, response ?: downloadTask.response, downloadConfiguration);
        NSError *failure = error ?: stagingError;
        if (!failure && !staged) failure = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:nil];
        [self handleRequestResult:downloadTask responseObject:staged ? stage : nil downloadTarget:target cacheWrite:nil error:failure];
    };

    // All with the same session: its headers are a part of what identifies the resume data
    [self useManager:^(AFHTTPSessionManager *manager) {
        // With the headers: the resume data contains those of the first request, such as an old token.
        // Whether the content is still the same is checked by NSURLSession.
        NSURLSessionConfiguration *configuration = manager.session.configuration;
        downloadConfiguration = configuration;
        NSDictionary *headers = HJNetworkDownloadHeaders(urlRequest, configuration);
        // The session adds cookies after serialization. Its resume data cannot identify their account.
        NSString *source = headers[@"range"] || HJNetworkHasSessionCookies(urlRequest, configuration) ? nil :
            HJNetworkRequestIdentity(urlRequest, headers, logicalUrl);
        NSURL *localUrl = source ? [self resumeDataUrlForDownloadPath:downloadPath source:source] : nil;
        HJResumeRecord *record = localUrl ? [[HJResumeRecord alloc] initWithURL:localUrl
                                                                         oldURL:[self oldResumeDataUrlForDownloadPath:downloadPath source:source]] : nil;
        NSData *data = ignoreResumeData ? nil : [record takeDataForURL:urlRequest.URL];
        NSURLRequest *wireRequest = urlRequest;
        if (HJDNSCookieLogicalURLForRequest(urlRequest)) {
            NSMutableURLRequest *mutableRequest = [urlRequest mutableCopy];
            HJDNSCookieInjectForMarkedRequest(mutableRequest, configuration);
            wireRequest = mutableRequest;
        }
        // Try to resume with resumeData.
        // Even though we try to validate the resumeData, this may still fail and raise excecption.
        if (data && [HJNetworkUtils validateResumeData:data]) {
            @try {
                downloadTask = [manager downloadTaskWithResumeData:data
                                                          progress:downloadProgressBlock
                                                       destination:destination
                                                 completionHandler:completionHandler];
            } @catch (NSException *exception) {
                HJLog(nil, @"Resume download failed, reason = %@", exception.reason);
                downloadTask = nil;
            }
            if (downloadTask) objc_setAssociatedObject(downloadTask, &HJUsedResumeDataKey, data, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!downloadTask) {
            downloadTask = [manager downloadTaskWithRequest:wireRequest
                                                   progress:downloadProgressBlock
                                                destination:destination
                                          completionHandler:completionHandler];
        }
        HJDNSCookieAttachToTask(downloadTask, wireRequest);
        if (downloadTask && headers[@"range"]) {
            objc_setAssociatedObject(downloadTask, &HJCallerRangeKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (downloadTask && localUrl) {
            objc_setAssociatedObject(downloadTask, &HJResumeRecordKey, record, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (HJNetworkRequestHandlesCookies(urlRequest) && configuration.HTTPShouldSetCookies) {
                objc_setAssociatedObject(downloadTask, &HJResumeCookieStorageKey, configuration.HTTPCookieStorage, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }];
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
    
    HJRequestResult *result = [HJRequestResult new];
    result.task = task;
    result.object = responseObject;
    [request performWithResult:result run:task block:^{
        [self processResult:result ofRequest:request downloadTarget:target cacheWrite:cacheWrite error:error];
    }];
}

/// Within performWithResult:run:block:, so that the methods of the app get this answer and not the one of another run
- (void)processResult:(HJRequestResult *)result
            ofRequest:(HJCoreRequest *)request
       downloadTarget:(NSURL *)target
           cacheWrite:(HJCacheWriteBlock)cacheWrite
                error:(NSError *)error {
    NSURLSessionTask *task = result.task;
    id responseObject = result.object;
    NSError * __autoreleasing validationError = nil;
    NSError * __autoreleasing serializationError = nil;
    if ([responseObject isKindOfClass:[NSData class]]) {
        result.data = responseObject;
        result.string = [[NSString alloc] initWithData:responseObject encoding:[HJNetworkUtils stringEncodingWithResponse:task.response]];
        switch (request.responseSerializerType) {
            case HJResponseSerializerTypeHTTP: {
            } break;
            case HJResponseSerializerTypeJSON: {
                result.object = [[self jsonResponseSerializerForRequest:request] responseObjectForResponse:task.response
                                                                                                      data:responseObject
                                                                                                     error:&serializationError];
                result.JSONObject = result.object;
            } break;
            case HJResponseSerializerTypeXMLParser: {
                result.object = [self.xmlParserResponseSerializer responseObjectForResponse:task.response
                                                                                       data:responseObject
                                                                                      error:&serializationError];
            } break;
        }
    }
    // The methods of the app can also look at the request on other threads
    [request setResult:result ofRun:task];
    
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
    
    if (succeed && target && !HJCompleteDownload(task, responseObject)) {
        succeed = NO;
        requestError = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse
                                      userInfo:@{NSLocalizedDescriptionKey: @"Incomplete or unexpected partial download"}];
    }
    if (succeed && target) {
        NSURL *stage = responseObject;
        __block int writeError = 0;
        BOOL current = [request commitDownloadForRun:task block:^BOOL{
            BOOL available = [HJDownloadFileReservation performWithTargetPath:target.path owner:nil block:^{
                if (rename(stage.fileSystemRepresentation, target.fileSystemRepresentation) != 0) writeError = errno;
            }];
            if (!available) writeError = EBUSY;
            return writeError == 0;
        }];
        succeed = current && writeError == 0;
        if (succeed) {
            result.object = target;
        } else if (current) {
            [[NSFileManager new] removeItemAtURL:stage error:nil];
            result.object = nil;
            requestError = [NSError errorWithDomain:NSPOSIXErrorDomain code:writeError
                                           userInfo:@{NSFilePathErrorKey: target.path}];
        } else {
            requestError = [self errorWithCode:NSURLErrorCancelled];
        }
    }

    if (succeed) {
        if (cacheWrite && !request.stopped && [responseObject isKindOfClass:NSData.class]) cacheWrite(request, responseObject, task);
        // Used up: it must not be used for the next download
        HJResumeRecord *record = objc_getAssociatedObject(task, &HJResumeRecordKey);
        [record finish];
        [self requestDidSucceedWithRequest:request run:task];
    } else {
        result.error = requestError;
        [self requestDidFailWithRequest:request run:task result:result];
    }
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
    
    return [HJNetworkUtils validateContentOfRequest:request run:nil error:error];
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

/// There is no answer
- (void)requestDidFailWithRequest:(HJCoreRequest *)request run:(id)run error:(NSError *)error {
    HJRequestResult *result = [HJRequestResult new];
    result.error = error;
    [request setResult:result ofRun:run];
    [request performWithResult:result run:run block:^{
        [self requestDidFailWithRequest:request run:run result:result];
    }];
}

/// Within performWithResult:run:block:
- (void)requestDidFailWithRequest:(HJCoreRequest *)request run:(id)run result:(HJRequestResult *)result {
    NSError *error = result.error;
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
    
    // Save incomplete download data. After another error, such as a status code, there is none: what the download has
    // used was removed then, and the file can only have the progress of another download.
    NSData *resumeData = error.userInfo[NSURLSessionDownloadTaskResumeData];
    if ((resumeData || [self isConnectionError:error]) && !request.ignoreResumableData && [run isKindOfClass:NSURLSessionTask.class]) {
        HJSaveResumeData(run, resumeData);
    }

    // Preserve a diagnostic prefix of failed downloads. Cancellation only needs the temporary file removed.
    if ([result.object isKindOfClass:[NSURL class]]) {
        NSURL *url = result.object;
        if (url.isFileURL) {
            BOOL cancelled = error.code == NSURLErrorCancelled && [error.domain isEqualToString:NSURLErrorDomain];
            if (!cancelled && !request.stopped) {
                NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
                NSData *sample = [file readDataUpToLength:HJDownloadErrorBodyLimit + 3 error:nil];
                [file closeAndReturnError:nil];
                if (sample) {
                    result.data = sample.length > HJDownloadErrorBodyLimit
                        ? [sample subdataWithRange:NSMakeRange(0, HJDownloadErrorBodyLimit)] : sample;
                    result.string = HJStringOfPrefix(result.data, sample, [HJNetworkUtils stringEncodingWithResponse:result.task.response]);
                }
            }
            [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
        }
        result.object = nil;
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
    
    // The same after the app was updated or restored, when the system has moved its sandbox
    NSString *path = HJPathInSandbox(downloadPath, NSHomeDirectory()) ?: downloadPath;
    NSString *name = [HJNetworkUtils md5StringFromString:[NSString stringWithFormat:@"v4\n%@\n%@", path, source]];
    return [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
}

/// The name of an earlier version, whose file has the resume data only
- (NSURL *)oldResumeDataUrlForDownloadPath:(NSString *)downloadPath source:(NSString *)source {
    NSString *name = [HJNetworkUtils md5StringFromString:[NSString stringWithFormat:@"v3\n%@\n%@", downloadPath, source]];
    return [NSURL fileURLWithPath:[[self incompleteDownloadTempCacheFolder] stringByAppendingPathComponent:name]];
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
/// replaced right afterwards.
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
