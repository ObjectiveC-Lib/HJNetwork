//
//  HJBaseRequest.m
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJBaseRequest.h"
#if __has_include(<HJNetwork/HJNetworkCacheStorage.h>)
#import <HJNetwork/HJNetworkCacheStorage.h>
#else
#import "HJNetworkCacheStorage.h"
#endif
#import "HJNetworkPrivate.h"
#import "HJNetworkConfigPrivate.h"
#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif

/// The part of HJNetworkCache that is used here
@protocol HJBuiltInCache <NSObject>
+ (id<HJNetworkCacheStorage>)sharedCache;
@end

/// Cache is an optional module that Request does not depend on, so its class is looked up. nil without the module.
static id<HJNetworkCacheStorage> HJBuiltInCacheStorage(void) {
    Class<HJBuiltInCache> cls = NSClassFromString(@"HJNetworkCache");
    return [cls respondsToSelector:@selector(sharedCache)] ? [cls sharedCache] : nil;
}

NSErrorDomain const HJRequestCacheErrorDomain = @"com.hj.request.caching";

@interface HJCacheMetadata : NSObject<NSSecureCoding>
@property (nonatomic, assign) long long version;
@property (nonatomic, strong) NSDate *creationDate;
@property (nonatomic, strong) NSString *appVersionString;
@property (nonatomic, assign) NSStringEncoding stringEncoding;
/// nil for manually supplied data without a response, empty for HTTP without a MIME type.
@property (nonatomic, copy) NSString *MIMEType;
@property (nonatomic, copy) NSString *vary;
@property (nonatomic, copy) NSString *varyIdentity;
@end

@implementation HJCacheMetadata

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (nullable instancetype)initWithCoder:(NSCoder *)aDecoder {
    self = [self init];
    if (!self) return nil;
    self.version = [[aDecoder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(version))] longLongValue];
    self.creationDate = [aDecoder decodeObjectOfClass:[NSDate class] forKey:NSStringFromSelector(@selector(creationDate))];
    self.appVersionString = [aDecoder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(appVersionString))];
    self.vary = [aDecoder decodeObjectOfClass:NSString.class forKey:@"vary"];
    self.varyIdentity = [aDecoder decodeObjectOfClass:NSString.class forKey:@"varyIdentity"];
    self.MIMEType = [aDecoder decodeObjectOfClass:NSString.class forKey:@"MIMEType"];
    self.stringEncoding = [[aDecoder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(stringEncoding))] unsignedIntegerValue];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)aCoder {
    [aCoder encodeObject:@(self.version) forKey:NSStringFromSelector(@selector(version))];
    [aCoder encodeObject:self.creationDate forKey:NSStringFromSelector(@selector(creationDate))];
    [aCoder encodeObject:self.appVersionString forKey:NSStringFromSelector(@selector(appVersionString))];
    [aCoder encodeObject:self.vary forKey:@"vary"];
    [aCoder encodeObject:self.varyIdentity forKey:@"varyIdentity"];
    [aCoder encodeObject:self.MIMEType forKey:@"MIMEType"];
    [aCoder encodeObject:@(self.stringEncoding) forKey:NSStringFromSelector(@selector(stringEncoding))];
}

@end


/// What a request expects of its cache entry. Does not need the request any more, so that it can check the entry on
/// any thread.
@interface HJCacheCondition : NSObject
@property (nonatomic, assign) NSInteger cacheTime;
@property (nonatomic, assign) long long version;
@property (nonatomic, assign) HJResponseSerializerType serializerType;
@property (nonatomic, strong) AFHTTPResponseSerializer *serializer;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *sentHeaders;
@end

@implementation HJCacheCondition

- (HJRequestResult *)answerFromItem:(HJNetworkCacheItem *)item error:(NSError * _Nullable __autoreleasing *)error {
    HJRequestCacheError code = 0;
    NSString *description = nil;
    HJRequestResult *answer = nil;
    
    HJCacheMetadata *metadata = [self metadataFromData:item.metadata];
    if (!metadata || !metadata.creationDate) {
        code = HJRequestCacheErrorInvalidMetadata;
        description = @"Invalid metadata. Cache may not exist";
    } else if (metadata.vary.length && ![metadata.varyIdentity isEqual:HJNetworkVaryIdentity(metadata.vary, self.sentHeaders)]) {
        code = HJRequestCacheErrorInvalidCacheData;
        description = @"Request headers do not match Vary";
    } else {
        NSTimeInterval age = -[metadata.creationDate timeIntervalSinceNow];
        if (age < 0 || age > self.cacheTime) {
            code = HJRequestCacheErrorExpired;
            description = @"Cache expired";
        } else if (metadata.version != self.version) {
            code = HJRequestCacheErrorVersionMismatch;
            description = @"Cache version mismatch";
        } else if (![self string:metadata.appVersionString isEqual:[HJNetworkUtils appVersionString]]) {
            code = HJRequestCacheErrorAppVersionMismatch;
            description = @"App version mismatch";
        } else {
            answer = [self answerFromData:item.data metadata:metadata];
            if (!answer) {
                code = HJRequestCacheErrorInvalidCacheData;
                description = @"Invalid cache data";
            }
        }
    }
    if (!answer && error) {
        *error = [NSError errorWithDomain:HJRequestCacheErrorDomain code:code userInfo:@{ NSLocalizedDescriptionKey: description }];
    }
    return answer;
}

- (BOOL)string:(NSString *)string isEqual:(NSString *)other {
    return string == other || [string isEqualToString:other];
}

- (HJCacheMetadata *)metadataFromData:(NSData *)data {
    if (!data.length) return nil;
    // The unarchiver lets strings, numbers and the like through whatever the class
    id metadata = [NSKeyedUnarchiver unarchivedObjectOfClass:[HJCacheMetadata class] fromData:data error:nil];
    return [metadata isKindOfClass:[HJCacheMetadata class]] ? metadata : nil;
}

- (HJRequestResult *)answerFromData:(NSData *)data metadata:(HJCacheMetadata *)metadata {
    if (!data) return nil;
    NSSet *types = self.serializer.acceptableContentTypes;
    if (metadata.MIMEType && types && (metadata.MIMEType.length || data.length) &&
        ![types containsObject:metadata.MIMEType]) return nil;
    HJRequestResult *answer = [HJRequestResult new];
    answer.cached = YES;
    answer.data = data;
    answer.object = data;
    answer.string = [[NSString alloc] initWithData:data encoding:metadata.stringEncoding];
    if (self.serializer) {
        answer.object = [self.serializer responseObjectForResponse:nil data:data error:nil];
        if (!answer.object) return nil;
        if (self.serializerType == HJResponseSerializerTypeJSON) answer.JSONObject = answer.object;
    }
    return answer;
}

@end


/// Keep nil distinct from a supplied value, including NSNull. A description can be shared by unrelated accounts.
static NSString *HJCacheAccountPartition(id account) {
    if (!account) return @"none";
    if ([account isKindOfClass:NSUUID.class]) return [@"uuid:" stringByAppendingString:[account UUIDString]];
    if ([account isKindOfClass:NSData.class]) return [@"data:" stringByAppendingString:[account base64EncodedStringWithOptions:0]];
    if ([account isKindOfClass:NSURL.class]) return [@"url:" stringByAppendingString:[account absoluteString]];
    if ([account isKindOfClass:NSDate.class]) {
        return [NSString stringWithFormat:@"date:%a", [account timeIntervalSinceReferenceDate]];
    }
    NSArray *values = @[account];
    if (![NSJSONSerialization isValidJSONObject:values]) return nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:values options:NSJSONWritingSortedKeys error:nil];
    return json ? [@"json:" stringByAppendingString:[json base64EncodedStringWithOptions:0]] : nil;
}

static BOOL HJHasCacheDirective(NSString *header, NSString *directive) {
    for (NSString *part in [header componentsSeparatedByString:@","]) {
        NSString *name = [[part componentsSeparatedByString:@"="].firstObject
                          stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([name caseInsensitiveCompare:directive] == NSOrderedSame) return YES;
    }
    return NO;
}

static NSString *HJConfiguredCacheControl(NSURLSessionConfiguration *configuration) {
    for (id header in configuration.HTTPAdditionalHeaders) {
        if ([[header description] caseInsensitiveCompare:@"Cache-Control"] == NSOrderedSame) {
            return [configuration.HTTPAdditionalHeaders[header] description];
        }
    }
    return nil;
}

/// Shared only while contexts overlap. Registration never waits for storage I/O.
@interface HJCacheWriteOrder : NSObject
@property (nonatomic, assign) NSUInteger users;
@property (nonatomic, assign) uint64_t issued;
@property (nonatomic, assign) uint64_t committed;
/// One thread calls the storage at a time. The others leave their change here for it, and only the newest is kept.
@property (nonatomic, assign) BOOL isWriting;
/// An HJNetworkCacheItem, or NSNull to invalidate
@property (nonatomic, strong) id pending;
@end

@implementation HJCacheWriteOrder
@end

static NSMutableDictionary<NSString *, HJCacheWriteOrder *> *HJCacheWriteOrders(void) {
    static NSMutableDictionary *orders;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ orders = [NSMutableDictionary dictionary]; });
    return orders;
}

@interface HJRequestCacheContext : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) HJCacheCondition *condition;
@property (nonatomic, strong) id<HJNetworkCacheStorage> storage;
@property (nonatomic, strong) NSURLSessionConfiguration *configuration;
@property (nonatomic, copy) NSURLRequest *request;
/// The request names its account, so cookies do not matter. An Authorization header is not enough: it can be one for the app.
@property (nonatomic, assign) BOOL hasAccount;
/// Headers that are sent, but are not part of the key
@property (nonatomic, copy) NSSet<NSString *> *ignoredHeaders;
/// The response that is being saved
@property (nonatomic, strong) NSHTTPURLResponse *response;
- (void)registerWriter;
- (void)commitItem:(nullable HJNetworkCacheItem *)item;
@end

@implementation HJRequestCacheContext {
    NSString *_orderKey;
    HJCacheWriteOrder *_order;
    uint64_t _generation;
}

- (void)registerWriter {
    // The context retains the storage, so its address is unique for the lifetime of this registration.
    _orderKey = [NSString stringWithFormat:@"%p:%@", self.storage, self.key];
    NSMutableDictionary *orders = HJCacheWriteOrders();
    @synchronized (orders) {
        _order = orders[_orderKey];
        if (!_order) {
            _order = [HJCacheWriteOrder new];
            orders[_orderKey] = _order;
        }
        _order.users += 1;
        _generation = _order.issued + 1;
        _order.issued = _generation;
    }
}

- (void)dealloc {
    if (!_order) return;
    NSMutableDictionary *orders = HJCacheWriteOrders();
    @synchronized (orders) {
        _order.users -= 1;
        if (!_order.users) [orders removeObjectForKey:_orderKey];
    }
}

/// A legacy store may return before its write becomes visible. Remember submitted keys across runs,
/// without retaining the store. At the limit, conservatively invalidate even an apparent miss.
- (BOOL)updateLegacyWritesForSave:(BOOL)saving {
    static NSMapTable *stores;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        stores = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                      valueOptions:NSPointerFunctionsStrongMemory];
    });
    @synchronized (stores) {
        NSMutableSet *keys = [stores objectForKey:_storage];
        if (keys.count >= 1024) return YES;
        if (saving) {
            if (!keys) {
                keys = [NSMutableSet set];
                [stores setObject:keys forKey:_storage];
            }
            [keys addObject:_key];
            return YES;
        }
        BOOL submitted = [keys containsObject:_key];
        [keys removeObject:_key];
        return submitted;
    }
}

/// Older changes are dropped. The storage is called without a lock: it can be code of the app, and wait for another
/// thread that saves the same key. A failed refresh never commits.
- (void)commitItem:(HJNetworkCacheItem *)item {
    @synchronized (_order) {
        if (_generation < _order.committed) return;
        _order.committed = _generation;
        _order.pending = item ?: NSNull.null;
        if (_order.isWriting) return;
        _order.isWriting = YES;
    }
    while (YES) {
        id change = nil;
        @synchronized (_order) {
            change = _order.pending;
            _order.pending = nil;
            if (!change) {
                _order.isWriting = NO;
                return;
            }
        }
        if (change != NSNull.null) {
            if (![self.storage respondsToSelector:@selector(invalidateItemForKey:)]) [self updateLegacyWritesForSave:YES];
            [self.storage setItem:change forKey:self.key];
        } else {
            [self invalidateStoredItem];
        }
    }
}

- (void)invalidateStoredItem {
    if ([self.storage respondsToSelector:@selector(invalidateItemForKey:)]) {
        [self.storage invalidateItemForKey:self.key];
        return;
    }
    // A storage implementing only the original two methods can still replace the stale bytes, if there are any.
    if (![self updateLegacyWritesForSave:NO]) {
        HJNetworkCacheItem *item = [self.storage itemForKey:self.key];
        if (!item || (!item.data.length && !item.metadata.length)) return;
    }
    HJNetworkCacheItem *empty = [[HJNetworkCacheItem alloc] initWithData:NSData.data metadata:NSData.data];
    [self.storage setItem:empty forKey:self.key];
}
@end

@implementation HJBaseRequest

- (void)lockedWillBeginRun {
    [self clearCacheVariables];
}

- (void)start {
    [self startWithBypassCacheRead:NO];
}

- (void)startWithoutCache {
    [self startWithBypassCacheRead:YES];
}

- (HJCacheReadBlock)prepareCacheForRequest:(NSURLRequest *)request
                              cacheRequest:(NSURLRequest *)cacheRequest
                                logicalURL:(NSString *)logicalURL
                             configuration:(NSURLSessionConfiguration *)configuration
                           bypassCacheRead:(BOOL)bypassCacheRead
                                     write:(HJCacheWriteBlock *)write {
    HJRequestCacheContext *context = [self cacheContextForRequest:request
                                                     cacheRequest:cacheRequest
                                                       logicalURL:logicalURL
                                                            agent:self.runningAgent ?: self.networkAgent
                                                    configuration:configuration];
    if (!context) return nil;
    if (!self.isLoadMore) {
        [context registerWriter];
        *write = ^(HJBaseRequest *request, NSData *data, NSURLSessionTask *task) {
            NSURL *finalURL = task.currentRequest.URL;
            context.response = [task.response isKindOfClass:NSHTTPURLResponse.class] ? (id)task.response : nil;
            if ((finalURL && ![finalURL isEqual:context.request.URL]) || [HJBaseRequest hasUnknownAccount:context] ||
                ![HJBaseRequest canStoreResponseOfContext:context]) {
                [context commitItem:nil];
                return;
            }
            // The arguments of the request can have changed since `start`
            HJRequestResult *result = [request resultOfThread];
            result.cacheContext = context;
            [request saveResponseDataToCacheFile:data];
            result.cacheContext = nil;
        };
    }

    if (bypassCacheRead || self.ignoreCache ||
        HJHasCacheDirective([request valueForHTTPHeaderField:@"Cache-Control"], @"no-cache") ||
        HJHasCacheDirective(HJConfiguredCacheControl(context.configuration), @"no-cache")) return nil;

    return ^HJRequestResult *(HJBaseRequest *request, id run) {
        if (request.currentRun != run || request.stopped) return nil;
        HJRequestResult *answer = [context.condition answerFromItem:[context.storage itemForKey:context.key] error:nil];
        if (!answer || [HJBaseRequest hasUnknownAccount:context]) return nil;
        BOOL valid = [request validateCachedAnswer:answer run:run error:nil];
        return valid && request.currentRun == run && !request.stopped ? answer : nil;
    };
}

#pragma mark - Subclass Override

- (id<HJNetworkCacheStorage>)networkCache {
    HJNetworkAgent *agent = self.currentRun ? self.runningAgent ?: self.networkAgent : self.networkAgent;
    id<HJNetworkCacheStorage> storage = agent.config.cacheStorage ?: HJBuiltInCacheStorage();
    if (!storage && [self cacheTimeInSeconds] > 0) {
        HJLog(nil, @"%@ has a cache time, but there is no cache: add the module HJNetwork/Cache (SPM: HJNetworkCache), or set the cacheStorage of the config", [self class]);
    }
    return storage;
}

- (NSInteger)cacheTimeInSeconds {
    return -1;
}

- (long long)cacheVersion {
    return 0;
}

- (id)cacheSensitiveData {
    return nil;
}

- (NSDictionary<NSString *, NSString *> *)cacheFileNameFilterForRequestHeaders:(NSDictionary<NSString *, NSString *> *)headers {
    return headers;
}

#pragma mark -

/// Before it is known whether it will be used
- (BOOL)validateCachedAnswer:(HJRequestResult *)answer run:(id)run error:(NSError * _Nullable __autoreleasing *)error {
    __block BOOL isValid = NO;
    __block NSError *validationError = nil;
    [self performWithResult:answer run:run block:^{
        NSError *reason = nil;
        isValid = [HJNetworkUtils validateContentOfRequest:self run:run error:&reason];
        validationError = reason;
    }];
    if (error) *error = validationError;
    return isValid;
}

- (BOOL)isDataFromCache {
    HJRequestResult *result = [self resultOfThread] ?: self.result;
    return result.isCached;
}

#pragma mark -

- (BOOL)loadCacheWithError:(NSError * _Nullable __autoreleasing *)error {
    // Make sure cache time in valid.
    if ([self cacheTimeInSeconds] < 0) {
        if (error) {
            *error = [NSError errorWithDomain:HJRequestCacheErrorDomain
                                         code:HJRequestCacheErrorInvalidCacheTime
                                     userInfo:@{ NSLocalizedDescriptionKey:@"Invalid cache time"}];
        }
        return NO;
    }
    
    HJRequestCacheContext *context = [self manualCacheContext];
    HJNetworkCacheItem *item = context ? [context.storage itemForKey:context.key] : nil;
    HJCacheCondition *condition = context.condition ?: [self cacheConditionForAgent:self.networkAgent];
    HJRequestResult *answer = [condition answerFromItem:item error:error];
    if (!answer) return NO;
    NSError *validationError = nil;
    if (![self validateCachedAnswer:answer run:nil error:&validationError]) {
        if (error) {
            NSMutableDictionary *info = [@{ NSLocalizedDescriptionKey: @"The validators of the request reject the cache" } mutableCopy];
            info[NSUnderlyingErrorKey] = validationError;
            *error = [NSError errorWithDomain:HJRequestCacheErrorDomain code:HJRequestCacheErrorInvalidCacheData userInfo:info];
        }
        return NO;
    }
    // For the request it is still the same run, with its error: an app can fall back to the cache after a failure
    HJRequestResult *result = [self resultOfThread] ?: self.result;
    if (!result) {
        result = [HJRequestResult new];
        self.result = result;
    }
    result.loadedAnswer = answer;
    return YES;
}

- (HJCacheCondition *)cacheConditionForAgent:(HJNetworkAgent *)agent {
    HJCacheCondition *condition = [HJCacheCondition new];
    condition.cacheTime = [self cacheTimeInSeconds];
    condition.version = [self cacheVersion];
    condition.serializerType = self.responseSerializerType;
    if (condition.serializerType == HJResponseSerializerTypeJSON) {
        condition.serializer = [agent jsonResponseSerializerForRequest:self];
    } else if (condition.serializerType == HJResponseSerializerTypeXMLParser) {
        condition.serializer = [agent xmlParserResponseSerializer];
    }
    return condition;
}

- (void)saveResponseDataToCacheFile:(NSData *)data {
    HJRequestCacheContext *context = [self resultOfThread].cacheContext;
    if (!context && [self cacheTimeInSeconds] > 0 && !self.isDataFromCache && !self.isLoadMore && !self.resumableDownloadPath) {
        context = [self manualCacheContext];
        context.response = self.response;
        if (![HJBaseRequest canStoreResponseOfContext:context]) return;
        [context registerWriter];
    }
    [HJBaseRequest saveData:data context:context];
}

/// Cookies of the session can belong to any account. They can also change while the request runs.
+ (BOOL)hasUnknownAccount:(HJRequestCacheContext *)context {
    return !context.hasAccount && HJNetworkHasSessionCookies(context.request, context.configuration);
}

+ (BOOL)canStoreResponseOfContext:(HJRequestCacheContext *)context {
    NSHTTPURLResponse *response = context.response;
    NSString *control = [response valueForHTTPHeaderField:@"Cache-Control"];
    if (HJHasCacheDirective(control, @"no-store") || HJHasCacheDirective(control, @"no-cache")) return NO;
    if (!context.hasAccount && [response valueForHTTPHeaderField:@"Set-Cookie"]) return NO;

    // The answer depends on these headers of the request, so the key has to
    for (NSString *part in [[response valueForHTTPHeaderField:@"Vary"] componentsSeparatedByString:@","]) {
        NSString *name = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
        // Cache-Control is excluded before the app's header filter, even if absent on this request.
        if ([name isEqualToString:@"*"] || [name isEqualToString:@"cache-control"] ||
            [context.ignoredHeaders containsObject:name]) return NO;
        // The session adds its cookies later, so they are not in the key. Without an account nothing is read while there
        // are any, see hasUnknownAccount:.
        if ([name isEqualToString:@"cookie"] && context.hasAccount && HJNetworkRequestHandlesCookies(context.request) &&
            context.configuration.HTTPShouldSetCookies && context.configuration.HTTPCookieStorage) return NO;
    }
    return YES;
}

+ (void)saveData:(NSData *)data context:(HJRequestCacheContext *)context {
    if (!data || !context) return;
    HJCacheMetadata *metadata = [HJCacheMetadata new];
    metadata.version = context.condition.version;
    if (context.response) metadata.MIMEType = context.response.MIMEType ?: @"";
    metadata.stringEncoding = [HJNetworkUtils stringEncodingWithResponse:context.response];
    metadata.vary = [context.response valueForHTTPHeaderField:@"Vary"];
    if (metadata.vary.length) metadata.varyIdentity = HJNetworkVaryIdentity(metadata.vary, context.condition.sentHeaders);
    metadata.creationDate = [NSDate date];
    metadata.appVersionString = [HJNetworkUtils appVersionString];
    NSData *archived = [NSKeyedArchiver archivedDataWithRootObject:metadata requiringSecureCoding:YES error:nil];
    if (archived) [context commitItem:[[HJNetworkCacheItem alloc] initWithData:data metadata:archived]];
}

- (void)clearCacheVariables {
    HJRequestResult *result = self.result;
    if (result.isCached) {
        self.result = nil;
    } else if (result.loadedAnswer) {
        // Callbacks of the last run can still need the old one
        self.result = [result copyWithoutLoadedAnswer];
    }
}

- (HJRequestCacheContext *)manualCacheContext {
    NSString *logicalURL = nil;
    NSURLRequest *keyRequest = nil;
    NSURLRequest *request = [self.networkAgent buildURLRequest:self logicalURL:&logicalURL cacheRequest:&keyRequest error:nil];
    return [self cacheContextForRequest:request
                           cacheRequest:keyRequest
                             logicalURL:logicalURL
                                  agent:self.networkAgent
                          configuration:[self.networkAgent manager].session.configuration];
}

- (HJRequestCacheContext *)cacheContextForRequest:(NSURLRequest *)request
                                     cacheRequest:(NSURLRequest *)keyRequest
                                       logicalURL:(NSString *)logicalURL
                                            agent:(HJNetworkAgent *)agent
                                    configuration:(NSURLSessionConfiguration *)configuration {
    if (!request || !keyRequest) return nil;
    if (HJHasCacheDirective([request valueForHTTPHeaderField:@"Cache-Control"], @"no-store") ||
        HJHasCacheDirective(HJConfiguredCacheControl(configuration), @"no-store")) return nil;

    HJRequestCacheContext *context = [HJRequestCacheContext new];
    id account = [self cacheSensitiveData];
    NSString *partition = HJCacheAccountPartition(account);
    if (!partition) {
        // Only the class: the value identifies an account
        HJLog(nil, @"%@ is not cached: cacheSensitiveData returned an unsupported value (%@). Return a JSON value, NSUUID, NSData, NSURL or NSDate", [self class], [account class]);
        return nil;
    }
    NSDictionary<NSString *, NSString *> *sentHeaders = HJNetworkRequestHeaders(keyRequest, configuration);
    NSDictionary<NSString *, NSString *> *headers = [self cacheFileNameFilterForRequestHeaders:sentHeaders];
    context.ignoredHeaders = [sentHeaders keysOfEntriesPassingTest:^BOOL(NSString *name, NSString *value, BOOL *stop) {
        return ![headers[name] isEqual:value];
    }];
    context.hasAccount = account != nil;
    context.configuration = configuration;
    context.request = request;
    if ([HJBaseRequest hasUnknownAccount:context]) {
        HJLog(nil, @"%@ is not cached: the session has cookies for %@, which can belong to any account. Return the account in cacheSensitiveData, or NO in HTTPShouldHandleCookies", [self class], request.URL.host);
        return nil;
    }

    NSString *identity = HJNetworkRequestIdentity(keyRequest, headers, logicalURL);
    id<HJNetworkCacheStorage> storage = identity ? [self networkCache] : nil;
    if (!storage) return nil;

    context.condition = [self cacheConditionForAgent:agent];
    context.condition.sentHeaders = sentHeaders;
    // Older entries lack the fields needed to check Vary on read.
    context.key = [HJNetworkUtils md5StringFromString:[NSString stringWithFormat:@"v5:%@:%@:%@",
                                                       NSStringFromClass(agent.class), identity, partition]];
    context.storage = storage;
    return context;
}

@end
