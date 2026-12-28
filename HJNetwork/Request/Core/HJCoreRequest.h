//
//  HJCoreRequest.h
//  HJNetwork
//
//  Created by navy on 2018/7/4.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The response arrived, but it is not valid. Errors of the connection keep the domain of the system.
FOUNDATION_EXPORT NSErrorDomain const HJRequestValidationErrorDomain;

typedef NS_ERROR_ENUM(HJRequestValidationErrorDomain, HJRequestValidationError) {
    HJRequestValidationErrorInvalidStatusCode = -8,
    HJRequestValidationErrorInvalidJSONFormat = -9,
    HJRequestValidationErrorInvalidCustomError = -10,
};

typedef NS_ENUM(NSInteger, HJRequestMethod) {
    HJRequestMethodGET = 0,
    HJRequestMethodPOST,
    HJRequestMethodHEAD,
    HJRequestMethodPUT,
    HJRequestMethodDELETE,
    HJRequestMethodPATCH,
};

typedef NS_ENUM(NSInteger, HJRequestSerializerType) {
    HJRequestSerializerTypeHTTP = 0,
    HJRequestSerializerTypeJSON,
};

typedef NS_ENUM(NSInteger, HJResponseSerializerType) {
    HJResponseSerializerTypeHTTP = 0,
    HJResponseSerializerTypeJSON,
    HJResponseSerializerTypeXMLParser,
};

typedef NS_ENUM(NSInteger, HJRequestPriority) {
    HJRequestPriorityLow = -4L,
    HJRequestPriorityDefault = 0,
    HJRequestPriorityHigh = 4,
};

@protocol AFMultipartFormData;
typedef void (^AFConstructingBlock)(id<AFMultipartFormData> formData);
typedef void (^AFURLSessionTaskProgressBlock)(NSProgress *);

@class HJCoreRequest;
typedef void(^HJRequestCompletionBlock)(__kindof HJCoreRequest *request);


///  All the delegate methods will be called on the main queue.
@protocol HJRequestDelegate <NSObject>
@optional
- (void)requestFinished:(__kindof HJCoreRequest *)request;
- (void)requestFailed:(__kindof HJCoreRequest *)request;
@end


///  Track the status of a request.
///  `requestWillStart:` is called synchronously on the calling thread of `start`.
///  `requestWillStop:` and `requestDidStop:` are called synchronously on the calling thread of `stop`,
///  or on the main queue when the request finishes normally.
@protocol HJRequestAccessory <NSObject>
@optional
- (void)requestWillStart:(id)request;
- (void)requestWillStop:(id)request;
- (void)requestDidStop:(id)request;
@end

@class HJDNSNode;
@class HJNetworkAgent;

@interface HJCoreRequest : NSObject
/// nil before the first start, and while the cache is read or when the answer came from it
@property (atomic, strong, readonly, nullable) NSURLSessionTask *requestTask;
@property (nonatomic, strong, readonly, nullable) NSURLRequest *currentRequest;
@property (nonatomic, strong, readonly, nullable) NSURLRequest *originalRequest;
/// The cache policy of the receiver. Default is NSURLRequestUseProtocolCachePolicy
/// It is about the URL cache of the system, which a request with a DNS node does not read: domains with the same node would get
/// the answers of each other. The answer is stored under the original URL. NSURLRequestReturnCacheDataDontLoad uses no node and
/// finds it there; the URL of that response is the one of the node.
/// The cache of HJBaseRequest goes by the original URL and is not affected.
@property (nonatomic, assign) NSURLRequestCachePolicy requestCachePolicy;

@property (nonatomic, strong, readonly, nullable) NSHTTPURLResponse *response;
@property (nonatomic, assign, readonly) NSInteger responseStatusCode;
@property (nonatomic, strong, readonly, nullable) NSDictionary *responseHeaders;
@property (nonatomic, strong, readonly, nullable) NSData *responseData;
@property (nonatomic, strong, readonly, nullable) NSString *responseString;
///  This serialized response object. The actual type of this object is determined by `HJResponseSerializerType`.
///  @discussion If `resumableDownloadPath` and DownloadTask is using, this value will be the path to which file is successfully saved (NSURL)
@property (nonatomic, strong, readonly, nullable) id responseObject;
@property (nonatomic, strong, readonly, nullable) id responseJSONObject;

///  This error can be either serialization error or network error
@property (nonatomic, strong, readonly, nullable) NSError *error;

@property (nonatomic, readonly, getter=isCancelled) BOOL cancelled;
@property (nonatomic, readonly, getter=isExecuting) BOOL executing;
@property (atomic, readwrite, getter=isLoadMore) BOOL loadMore;

#pragma mark - Request Debug

/// Default value is NO
@property (nonatomic, assign) BOOL debugLogEnabled;

#pragma mark - Request Configuration

///  Sends this request. Default is the shared agent of `agentClass`; set another one, or override the getter in a class,
///  to use an agent made with `agentWithConfig:`. Changes apply from the next start on. nil: the default again.
@property (nonatomic, strong, null_resettable) HJNetworkAgent *networkAgent;

///  Tag can be used to identify request. Default value is 0.
@property (nonatomic, assign) NSInteger tag;

///  The userInfo can be used to store additional info about the request. Default is nil.
@property (nonatomic, strong, nullable) NSDictionary *userInfo;

@property (nonatomic, assign) HJRequestPriority requestPriority;
///  Thread-safe. Getter returns a copy and setter copies the array; use `addAccessory:` or assign this property to modify.
@property (nonatomic, strong, nullable) NSMutableArray<id<HJRequestAccessory>> *requestAccessories;

@property (nonatomic, weak, nullable) id<HJRequestDelegate> delegate;
@property (nonatomic, copy, nullable) HJRequestCompletionBlock successCompletionBlock;
@property (nonatomic, copy, nullable) HJRequestCompletionBlock failureCompletionBlock;

///  This value is used to perform resumable download request. Default is nil.
///
///  @discussion Uses NSURLSessionDownloadTask. Only for GET, also the one of `buildCustomUrlRequest`: other methods fail with
///              NSFeatureUnsupportedError (NSCocoaErrorDomain) and are not sent.
///              A successful download atomically replaces the destination. Failure or
///              cancellation before replacement preserves the existing destination. A path used by another download as
///              its incomplete file cannot be replaced.
///              On download failure, at most the first 64 KiB of the downloaded response are available as
///              `responseData` and, if decodable, `responseString`, without a character that is cut at the
///              end. Cancellation does not load the response file.
///              To resume, the server must support `Range` and provide an appropriate `Last-Modified` or `ETag`.
///              If you set Range, the requested part is the output and automatic resume is disabled. Otherwise
///              a 206 response must complete an automatic resume and the file size must match Content-Range.
///              Changing request headers, including Cache-Control, starts a separate download. A session cookie
///              for the URL disables resume data reuse and storage. Redirects, Set-Cookie and Vary naming Cookie
///              or * prevent saving resume data.
///              The system continues at the address the data came from, so with another DNS node than before the
///              download starts over. The path within the sandbox identifies the resume data, so it is found after the
///              system has moved the sandbox, for example with an update of the app.
///              When downloads share resume data, an older one can't change it once a newer one has used or saved it, or
///              has finished. The progress of the older one is kept if the newer one ends without any.
///              Resume data is used once. If the app ends while a download continues, the next one starts over.
///              When given an existing directory, the download takes the file name from the URL.
@property (nonatomic, strong, nullable) NSString *resumableDownloadPath;
///  Default is NO.
@property (nonatomic, assign) BOOL ignoreResumableData;
@property (nonatomic, copy, nullable) AFURLSessionTaskProgressBlock resumableDownloadProgressBlock;
@property (nonatomic, copy, nullable) AFURLSessionTaskProgressBlock uploadProgressBlock;

///  This can be use to construct HTTP body when needed in POST request. Default is nil.
///  Kept after the request has ended, so that it can be started again: do not capture the request strongly.
@property (nonatomic, copy, nullable) AFConstructingBlock constructingBodyBlock;

///  The completion and progress blocks are cleared when the request ends, just before the callbacks.
- (void)clearCompletionBlock;

- (void)setCompletionBlockWithSuccess:(nullable HJRequestCompletionBlock)success
                              failure:(nullable HJRequestCompletionBlock)failure;

- (void)addAccessory:(id<HJRequestAccessory>)accessory;

#pragma mark - Request Action

///  A request can be started again, also in its callbacks. Only the last run is reported.
- (void)start;
///  The accessories are told right away, if the request was running. Then the failure block
///  is called with `NSURLErrorCancelled`, the delegate is not.
///  A download that has already been moved into place completes successfully even if its callback is still pending.
///  Within the validators, requestCompletePreprocessor and requestFailedPreprocessor, on their thread, it only stops the run
///  whose answer they look at, not one that was started since.
///  HJBatchRequest and -[HJNetworkAgent cancelAllRequests] only stop the run that was current when they were called. If a
///  subclass overrides this method they call it instead, and then a run that was started meanwhile on another thread can
///  be stopped too.
- (void)stop;
- (void)startWithCompletionBlockWithSuccess:(nullable HJRequestCompletionBlock)success
                                    failure:(nullable HJRequestCompletionBlock)failure;
- (void)startWithCompletionBlockWithSuccess:(nullable HJRequestCompletionBlock)success
                                    failure:(nullable HJRequestCompletionBlock)failure
                                   loadMore:(BOOL)loadMore;

#pragma mark - Subclass Override

///  The class whose shared agent is the default of `networkAgent`. Default is HJNetworkAgent.
+ (Class)agentClass;

- (void)requestCompletePreprocessor;

- (void)requestCompleteFilter;

- (void)requestFailedPreprocessor;

- (void)requestFailedFilter;

///  The baseURL of request. This should only contain the host part of URL, e.g., http://www.example.com.
- (NSString *)baseUrl;

///  The URL path of request. This should only contain the path part of URL, e.g., /v1/user.
///  Additionaly, if `requestUrl` itself is a valid URL, it will be used as the result URL and `baseUrl` will be ignored.
- (NSString *)requestUrl;

///  Optional CDN URL for request.
- (NSString *)cdnUrl;

///  The address to connect to, nil: `dnsNodeBlock` of HJNetworkConfig is asked. Only with `useDNS`. See HJDNSNode.
- (nullable HJDNSNode *)dnsNode;

///  Request timeout interval. Default is 60s.
- (NSTimeInterval)requestTimeoutInterval;

///  Additional request argument.
- (nullable id)requestArgument;

///  Override this method to filter requests with certain arguments when caching.
- (nullable id)cacheFileNameFilterForRequestArgument:(nullable id)argument;

- (HJRequestMethod)requestMethod;

- (HJRequestSerializerType)requestSerializerType;

- (HJResponseSerializerType)responseSerializerType;

///  Username and password used for HTTP authorization. Should be formed as @[@"Username", @"Password"].
- (nullable NSArray<NSString *> *)requestAuthorizationHeaderFieldArray;

///  Additional HTTP request header field.
- (nullable NSDictionary<NSString *, NSString *> *)requestHeaderFieldValueDictionary;

///  Use this to build custom request. A non-nil value is sent as it is: set the URL, method, headers, body, timeout, cache policy,
///  cellular access and cookie handling in it. Everything that would otherwise build the request is ignored:
///  - `requestUrl`, `baseUrl`, `cdnUrl`, `useCDN`, and `baseUrl`, `cdnUrl` and `urlFilters` of HJNetworkConfig
///  - `useDNS`, `dnsNode` and `dnsNodeBlock` of HJNetworkConfig: the host is not mapped to an IP address
///  - `requestMethod`, `requestArgument`, `constructingBodyBlock`, `requestSerializerType`
///  - `requestHeaderFieldValueDictionary`, `requestAuthorizationHeaderFieldArray`
///  - `requestTimeoutInterval`, `requestCachePolicy`, `allowsCellularAccess`, `HTTPShouldHandleCookies`
///  - `cacheFileNameFilterForRequestArgument:`
///
///  What concerns the response and the transfer still applies, such as `responseSerializerType`, the validators, the cache of
///  HJBaseRequest, `uploadProgressBlock` and, for GET, `resumableDownloadPath`.
- (nullable NSURLRequest *)buildCustomUrlRequest;

- (BOOL)useCDN;

- (BOOL)useDNS;

///  Default is YES.
- (BOOL)allowsCellularAccess;

/// Decide whether default cookie handling will happen for this request
/// (YES if cookies should be sent with and set for this request; otherwise NO).
/// The default is YES - in other words, cookies are sent from and stored to the cookie manager by default.
- (BOOL)HTTPShouldHandleCookies;

///  Default is NO.
- (BOOL)removesKeysWithNullValues;

///  The validator will be used to test if `responseJSONObject` is correctly formed.
- (nullable id)jsonValidator;

///  This validator will be used to test if `responseStatusCode` is valid.
- (BOOL)statusCodeValidator;

///  Custom Default is NO.
///  This validator will be used to test if `custom error` is valid.
- (BOOL)customErrorValidator:(NSError * _Nullable __autoreleasing *)error;

@end

NS_ASSUME_NONNULL_END
