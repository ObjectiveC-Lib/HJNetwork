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
@end

@implementation HJCacheMetadata

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (nullable instancetype)initWithCoder:(NSCoder *)aDecoder {
    self = [self init];
    if (!self) return nil;
    self.version = [[aDecoder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(version))] integerValue];
    self.creationDate = [aDecoder decodeObjectOfClass:[NSDate class] forKey:NSStringFromSelector(@selector(creationDate))];
    self.appVersionString = [aDecoder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(appVersionString))];
    self.stringEncoding = [[aDecoder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(stringEncoding))] integerValue];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)aCoder {
    [aCoder encodeObject:@(self.version) forKey:NSStringFromSelector(@selector(version))];
    [aCoder encodeObject:self.creationDate forKey:NSStringFromSelector(@selector(creationDate))];
    [aCoder encodeObject:self.appVersionString forKey:NSStringFromSelector(@selector(appVersionString))];
    [aCoder encodeObject:@(self.stringEncoding) forKey:NSStringFromSelector(@selector(stringEncoding))];
}

@end


/// The content of a cache entry, ready to use
@interface HJCachedAnswer : NSObject
@property (nonatomic, strong) NSData *data;
@property (nonatomic, strong, nullable) NSString *string;
@property (nonatomic, strong, nullable) id JSON;
@property (nonatomic, strong, nullable) NSXMLParser *XML;
@end

@implementation HJCachedAnswer
@end


/// What a request expects of its cache entry. Does not need the request any more, so that it can check the entry on
/// any thread.
@interface HJCacheCondition : NSObject
@property (nonatomic, assign) NSInteger cacheTime;
@property (nonatomic, assign) long long version;
@property (nonatomic, assign) HJResponseSerializerType serializerType;
@end

@implementation HJCacheCondition

- (HJCachedAnswer *)answerFromItem:(HJNetworkCacheItem *)item error:(NSError * _Nullable __autoreleasing *)error {
    HJRequestCacheError code = 0;
    NSString *description = nil;
    HJCachedAnswer *answer = nil;
    
    HJCacheMetadata *metadata = [self metadataFromData:item.metadata];
    NSTimeInterval age = -[metadata.creationDate timeIntervalSinceNow];
    if (!metadata) {
        code = HJRequestCacheErrorInvalidMetadata;
        description = @"Invalid metadata. Cache may not exist";
    } else if (age < 0 || age > self.cacheTime) {
        code = HJRequestCacheErrorExpired;
        description = @"Cache expired";
    } else if (metadata.version != self.version) {
        code = HJRequestCacheErrorVersionMismatch;
        description = @"Cache version mismatch";
    } else if (![self string:metadata.appVersionString isEqual:[HJNetworkUtils appVersionString]]) {
        code = HJRequestCacheErrorAppVersionMismatch;
        description = @"App version mismatch";
    } else {
        answer = [self answerFromData:item.data encoding:metadata.stringEncoding];
        if (!answer) {
            code = HJRequestCacheErrorInvalidCacheData;
            description = @"Invalid cache data";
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
    if (!data) return nil;
    // The unarchiver lets strings, numbers and the like through whatever the class
    id metadata = [NSKeyedUnarchiver unarchivedObjectOfClass:[HJCacheMetadata class] fromData:data error:nil];
    return [metadata isKindOfClass:[HJCacheMetadata class]] ? metadata : nil;
}

- (HJCachedAnswer *)answerFromData:(NSData *)data encoding:(NSStringEncoding)encoding {
    if (!data) return nil;
    HJCachedAnswer *answer = [HJCachedAnswer new];
    answer.data = data;
    answer.string = [[NSString alloc] initWithData:data encoding:encoding];
    switch (self.serializerType) {
        case HJResponseSerializerTypeHTTP:
            break;
        case HJResponseSerializerTypeJSON:
            answer.JSON = [NSJSONSerialization JSONObjectWithData:data options:(NSJSONReadingOptions)0 error:nil];
            if (!answer.JSON) return nil;
            break;
        case HJResponseSerializerTypeXMLParser:
            answer.XML = [[NSXMLParser alloc] initWithData:data];
            break;
    }
    return answer;
}

@end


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

@interface HJRequestCacheContext : NSObject
@property (nonatomic, copy) NSString *key;
@property (nonatomic, strong) HJCacheCondition *condition;
@property (nonatomic, strong) id<HJNetworkCacheStorage> storage;
@property (nonatomic, strong) NSURLSessionConfiguration *configuration;
@property (nonatomic, copy) NSURLRequest *request;
/// The request names its account, so cookies do not matter
@property (nonatomic, assign) BOOL hasAccount;
/// The response that is being saved
@property (nonatomic, strong) NSHTTPURLResponse *response;
@end

@implementation HJRequestCacheContext
@end

@interface HJBaseRequest()
@property (nonatomic, strong) id cacheJSON;
@property (nonatomic, strong) NSData *cacheData;
@property (nonatomic, strong) NSString *cacheString;
@property (nonatomic, strong) NSXMLParser *cacheXML;

@property (nonatomic, assign) BOOL dataFromCache;

@property (nonatomic, assign) BOOL bypassCacheRead;
/// For saveResponseDataToCacheFile: while the answer of a run is saved. The arguments can have changed since `start`.
@property (atomic, strong) HJRequestCacheContext *savingContext;
@end

@implementation HJBaseRequest

- (void)start {
    [self clearCacheVariables];
    self.bypassCacheRead = NO;
    [super start];
}

- (void)startWithoutCache {
    [self clearCacheVariables];
    self.bypassCacheRead = YES;
    [super start];
}

- (HJCacheReadBlock)prepareCacheForRequest:(NSURLRequest *)request
                              cacheRequest:(NSURLRequest *)cacheRequest
                                logicalURL:(NSString *)logicalURL
                                     write:(HJCacheWriteBlock *)write {
    HJRequestCacheContext *context = [self cacheContextForRequest:request cacheRequest:cacheRequest logicalURL:logicalURL
                                                           agent:self.runningAgent ?: self.networkAgent];
    if (!context) return nil;
    if (!self.isLoadMore) {
        *write = ^(HJBaseRequest *request, NSData *data, NSURLSessionTask *task) {
            NSURL *finalURL = task.currentRequest.URL;
            context.response = [task.response isKindOfClass:NSHTTPURLResponse.class] ? (id)task.response : nil;
            if ((finalURL && ![finalURL isEqual:context.request.URL]) || [HJBaseRequest hasUnknownAccount:context] ||
                ![HJBaseRequest canStoreResponse:context.response hasAccount:context.hasAccount]) return;
            request.savingContext = context;
            [request saveResponseDataToCacheFile:data];
            request.savingContext = nil;
        };
    }

    if (self.bypassCacheRead || self.ignoreCache ||
        HJHasCacheDirective([request valueForHTTPHeaderField:@"Cache-Control"], @"no-cache") ||
        HJHasCacheDirective(HJConfiguredCacheControl(context.configuration), @"no-cache")) return nil;

    return ^dispatch_block_t(HJBaseRequest *request) {
        HJCachedAnswer *answer = [context.condition answerFromItem:[context.storage itemForKey:context.key] error:nil];
        if (!answer || [HJBaseRequest hasUnknownAccount:context]) return nil;
        return ^{
            [request useCachedAnswer:answer];
            request.dataFromCache = YES;
        };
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

- (BOOL)isDataFromCache {
    return _dataFromCache;
}

- (NSData *)responseData {
    if (_cacheData) {
        return _cacheData;
    }
    return [super responseData];
}

- (NSString *)responseString {
    if (_cacheString) {
        return _cacheString;
    }
    return [super responseString];
}

- (id)responseJSONObject {
    if (_cacheJSON) {
        return _cacheJSON;
    }
    return [super responseJSONObject];
}

- (id)responseObject {
    if (_cacheJSON) {
        return _cacheJSON;
    }
    if (_cacheXML) {
        return _cacheXML;
    }
    if (_cacheData) {
        return _cacheData;
    }
    return [super responseObject];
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
    HJCacheCondition *condition = context.condition ?: [self cacheCondition];
    HJCachedAnswer *answer = [condition answerFromItem:item error:error];
    if (!answer) return NO;
    [self useCachedAnswer:answer];
    return YES;
}

- (HJCacheCondition *)cacheCondition {
    HJCacheCondition *condition = [HJCacheCondition new];
    condition.cacheTime = [self cacheTimeInSeconds];
    condition.version = [self cacheVersion];
    condition.serializerType = self.responseSerializerType;
    return condition;
}

- (void)useCachedAnswer:(HJCachedAnswer *)answer {
    self.cacheData = answer.data;
    self.cacheString = answer.string;
    self.cacheJSON = answer.JSON;
    self.cacheXML = answer.XML;
}

- (void)saveResponseDataToCacheFile:(NSData *)data {
    HJRequestCacheContext *context = self.savingContext;
    if (!context && [self cacheTimeInSeconds] > 0 && !self.isDataFromCache && !self.isLoadMore && !self.resumableDownloadPath) {
        context = [self manualCacheContext];
        context.response = self.response;
        if (![HJBaseRequest canStoreResponse:context.response hasAccount:context.hasAccount]) return;
    }
    [HJBaseRequest saveData:data context:context];
}

/// Cookies of the session can belong to any account. They can also change while the request runs.
+ (BOOL)hasUnknownAccount:(HJRequestCacheContext *)context {
    return !context.hasAccount && HJNetworkHasSessionCookies(context.request, context.configuration);
}

+ (BOOL)canStoreResponse:(NSHTTPURLResponse *)response hasAccount:(BOOL)hasAccount {
    NSString *control = [response valueForHTTPHeaderField:@"Cache-Control"];
    return !HJHasCacheDirective(control, @"no-store") && !HJHasCacheDirective(control, @"no-cache") &&
           (hasAccount || ![response valueForHTTPHeaderField:@"Set-Cookie"]) &&
           ![[response valueForHTTPHeaderField:@"Vary"] containsString:@"*"];
}

+ (void)saveData:(NSData *)data context:(HJRequestCacheContext *)context {
    if (!data || !context) return;
    HJCacheMetadata *metadata = [HJCacheMetadata new];
    metadata.version = context.condition.version;
    metadata.stringEncoding = [HJNetworkUtils stringEncodingWithResponse:context.response];
    metadata.creationDate = [NSDate date];
    metadata.appVersionString = [HJNetworkUtils appVersionString];
    NSData *archived = [NSKeyedArchiver archivedDataWithRootObject:metadata requiringSecureCoding:YES error:nil];
    if (archived) [context.storage setItem:[[HJNetworkCacheItem alloc] initWithData:data metadata:archived] forKey:context.key];
}

- (void)clearCacheVariables {
    _cacheData = nil;
    _cacheXML = nil;
    _cacheJSON = nil;
    _cacheString = nil;
    _dataFromCache = NO;
}

- (HJRequestCacheContext *)manualCacheContext {
    NSString *logicalURL = nil;
    NSURLRequest *keyRequest = nil;
    NSURLRequest *request = [self.networkAgent buildURLRequest:self logicalURL:&logicalURL cacheRequest:&keyRequest error:nil];
    return [self cacheContextForRequest:request cacheRequest:keyRequest logicalURL:logicalURL agent:self.networkAgent];
}

- (HJRequestCacheContext *)cacheContextForRequest:(NSURLRequest *)request
                                    cacheRequest:(NSURLRequest *)keyRequest
                                      logicalURL:(NSString *)logicalURL
                                           agent:(HJNetworkAgent *)agent {
    if (!request || !keyRequest) return nil;
    NSURLSessionConfiguration *configuration = [agent manager].session.configuration;
    if (HJHasCacheDirective([request valueForHTTPHeaderField:@"Cache-Control"], @"no-store") ||
        HJHasCacheDirective(HJConfiguredCacheControl(configuration), @"no-store")) return nil;

    HJRequestCacheContext *context = [HJRequestCacheContext new];
    id account = [self cacheSensitiveData];
    NSDictionary *headers = [self cacheFileNameFilterForRequestHeaders:HJNetworkRequestHeaders(keyRequest, configuration)];
    context.hasAccount = account || headers[@"authorization"];
    context.configuration = configuration;
    context.request = request;
    if ([HJBaseRequest hasUnknownAccount:context]) {
        HJLog(nil, @"%@ is not cached: the session has cookies for %@, which can belong to any account. Return the account in cacheSensitiveData, or NO in HTTPShouldHandleCookies", [self class], request.URL.host);
        return nil;
    }

    NSString *identity = HJNetworkRequestIdentity(keyRequest, headers, logicalURL);
    id<HJNetworkCacheStorage> storage = identity ? [self networkCache] : nil;
    if (!storage) return nil;

    context.condition = [self cacheCondition];
    context.key = [HJNetworkUtils md5StringFromString:[NSString stringWithFormat:@"%@:%@:%@",
                   NSStringFromClass(agent.class), identity, [account description]]];
    context.storage = storage;
    return context;
}

@end
