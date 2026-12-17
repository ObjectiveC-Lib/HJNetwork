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
///  Cached HTTP responses must match the current JSON or XML serializer's acceptable content types.
///  `jsonValidator` and `customErrorValidator:` also check the cache, on that background thread: if they reject it, the
///  request is sent. There is no status code then, and `isDataFromCache` is YES.
- (void)start;

///  Whether data is from local cache. Known when the request has ended, not right after `start`.
- (BOOL)isDataFromCache;

///  Manually load cache from storage, on the calling thread. `start` does not need it.
///  Only replaces the content (`responseObject` and the like): `error` and `response` of the last request stay, so that it
///  can be used after a failure. `isDataFromCache` stays NO.
///  A Vary mismatch, unacceptable MIME type or rejection by either validator gives HJRequestCacheErrorInvalidCacheData.
- (BOOL)loadCacheWithError:(NSError * __autoreleasing *)error;

///  Start request without reading local cache even if it exists. Use this to update local cache.
///  A successful response that cannot be reused invalidates the old entry. A failed request preserves it.
///  Once a newer request updates or invalidates the same key in the same storage, older writes are ignored.
- (void)startWithoutCache;

///  Save response data (probably from another request) to this request's cache location.
///  Data saved manually without an HTTP response has no MIME type to check when read.
///  Data saved manually counts as newer than the requests that are already running: their answers do not replace it.
///  If another thread is writing the same key, this returns at once and that thread writes the data next.
///  Also called, on a background thread, with each answer that is going to be cached. Override it to store something else
///  (call super with the new data, on the same thread) or nothing.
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
///  Use a JSON value, NSUUID, NSData, NSURL or NSDate. Other values disable caching for the request and are logged.
///  If this is nil, answers are neither stored nor read while the session has cookies for the URL: they can belong to any
///  account. An Authorization header does not change that, because all accounts can use the same one. An answer with
///  Set-Cookie is not stored then either.
- (nullable id)cacheSensitiveData;

///  The headers that tell cache entries apart. Names are lowercased and Cache-Control is omitted.
///  Cache reads compare Vary fields before filtering, distinguishing an absent field from an empty value.
///  Responses with Vary: Cache-Control are never stored. Override this to
///  leave out those that change with every request, such as a time, a nonce or a signature. Keep those the answer depends
///  on, such as `authorization`. An answer whose Vary header names one that was left out is not stored, and neither is one
///  with `Vary: Cookie` if the session sends its cookies: they are not part of the cache key.
- (NSDictionary<NSString *, NSString *> *)cacheFileNameFilterForRequestHeaders:(NSDictionary<NSString *, NSString *> *)headers;

@end

NS_ASSUME_NONNULL_END
