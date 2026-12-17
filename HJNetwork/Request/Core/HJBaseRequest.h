//
//  HJBaseRequest.h
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJCoreRequest.h"

@protocol HJNetworkCacheStorage;

NS_ASSUME_NONNULL_BEGIN

/// Why the cache of a request cannot be used, see `loadCacheWithError:`
FOUNDATION_EXPORT NSErrorDomain const HJRequestCacheErrorDomain;

typedef NS_ERROR_ENUM(HJRequestCacheErrorDomain, HJRequestCacheError) {
    HJRequestCacheErrorExpired = -1,
    HJRequestCacheErrorVersionMismatch = -2,
    HJRequestCacheErrorAppVersionMismatch = -4,
    HJRequestCacheErrorInvalidCacheTime = -5,
    HJRequestCacheErrorInvalidMetadata = -6,
    HJRequestCacheErrorInvalidCacheData = -7,
};

///  HJBaseRequest is the base class you should inherit to create your own request class.
///  Based on HJCoreRequest, HJBaseRequest adds local caching feature. Note download
///  request will not be cached whatsoever, because download request may involve complicated
///  cache control policy controlled by `Cache-Control`, `Last-Modified`, etc.
@interface HJBaseRequest : HJCoreRequest

///  Whether to use cache as response or not.
///  Default is NO, which means caching will take effect with specific arguments.
@property (nonatomic, assign) BOOL ignoreCache;

///  Uses the cache if it has a valid answer, otherwise sends the request. The cache is read in the background;
///  what the request consists of is decided before `start` returns.
- (void)start;

///  Whether data is from local cache. Known when the request has ended, not right after `start`.
- (BOOL)isDataFromCache;

///  Manually load cache from storage, on the calling thread. `start` does not need it.
- (BOOL)loadCacheWithError:(NSError * __autoreleasing *)error;

///  Start request without reading local cache even if it exists. Use this to update local cache.
- (void)startWithoutCache;

///  Save response data (probably from another request) to this request's cache location.
///  Also called, on a background thread, with each answer that is going to be cached. Override it to store something else
///  (call super with the new data) or nothing.
- (void)saveResponseDataToCacheFile:(NSData *)data;

#pragma mark - Subclass Override

///  The cache that stores the responses. Default is the `cacheStorage` of the config of `networkAgent`. If that is nil it
///  is `[HJNetworkCache sharedCache]`, provided that the app contains the module Cache.
///  Return another one to keep the responses of a class apart. nil: responses are not cached.
- (nullable id<HJNetworkCacheStorage>)networkCache;

///  The max time duration that cache can stay in disk until it's considered expired.
///  Default is -1, which means response is not actually saved as cache.
- (NSInteger)cacheTimeInSeconds;

///  Version can be used to identify and invalidate local cache. Default is 0.
- (long long)cacheVersion;

///  Additional cache partition, such as an account identifier when the account is not in the serialized request.
///  Different values use different entries. Return a stable value for the life of that account.
///
///  If this is nil and there is no Authorization header, answers are neither stored nor read while the session has
///  cookies for the URL: they can belong to any account. An answer with Set-Cookie is not stored then either.
- (nullable id)cacheSensitiveData;

///  The headers that tell cache entries apart. `headers` are all that are sent, with lower case names. Override this to
///  leave out those that change with every request, such as a time, a nonce or a signature. Keep those the answer depends
///  on, such as `authorization`.
- (NSDictionary<NSString *, NSString *> *)cacheFileNameFilterForRequestHeaders:(NSDictionary<NSString *, NSString *> *)headers;

@end

NS_ASSUME_NONNULL_END
