//
//  HJNetworkPrivate.h
//  HJNetwork
//
//  Created by navy on 2018/7/4.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

/// Internal, not a public header.

#import <Foundation/Foundation.h>
#import "HJBaseRequest.h"
#import "HJCoreRequest.h"
#import "HJNetworkAgent.h"
#if __has_include(<HJNetwork/HJNetworkConfig.h>)
#import <HJNetwork/HJNetworkConfig.h>
#import <HJNetwork/HJNetworkLog.h>
#else
#import "HJNetworkConfig.h"
#import "HJNetworkLog.h"
#endif

NS_ASSUME_NONNULL_BEGIN

@class AFHTTPSessionManager;

@interface HJNetworkUtils : NSObject
+ (BOOL)validateResumeData:(NSData *)data;
+ (BOOL)validateJSON:(id)json withValidator:(id)jsonValidator;
+ (NSString *)appVersionString;
+ (NSString *)md5StringFromString:(NSString *)string;
+ (NSStringEncoding)stringEncodingWithRequest:(HJCoreRequest *)request;
+ (NSStringEncoding)stringEncodingWithResponse:(nullable NSURLResponse *)response;
@end


@interface HJCoreRequest (Setter)
@property (atomic, strong, readwrite, nullable) NSURLSessionTask *requestTask;
@property (nonatomic, strong, readwrite, nullable) NSData *responseData;
@property (nonatomic, strong, readwrite, nullable) id responseJSONObject;
@property (nonatomic, strong, readwrite, nullable) id responseObject;
@property (nonatomic, strong, readwrite, nullable) NSString *responseString;
@property (nonatomic, strong, readwrite, nullable) NSError *error;
@end


/// Looks for an answer in the cache, called on a background thread. nil: the request has to be sent.
/// The returned block, called on the main queue, makes it the answer of the request.
typedef dispatch_block_t _Nullable (^HJCacheReadBlock)(__kindof HJCoreRequest *request);
/// Stores the answer of a task, if that is allowed
typedef void (^HJCacheWriteBlock)(__kindof HJCoreRequest *request, NSData *data, NSURLSessionTask *task);

@interface HJCoreRequest (Run)
/// Identifies the current run: the task, or any object when there is no task (yet).
/// A request can be started again before the last run has ended, the old run is then no longer reported.
@property (atomic, strong, readonly, nullable) id currentRun;
/// The run that `start` has begun, for `addRequest:`, which takes it
@property (nonatomic, strong, nullable) id startedRun;
/// The agent that carries out the current run, also when `networkAgent` has changed since
@property (atomic, weak, nullable) HJNetworkAgent *runningAgent;
/// Set by `stop`: the accessories know already, and the run ends as cancelled.
@property (atomic, assign) BOOL stopped;
/// Reports to the batch or chain the request belongs to. Unlike the delegate it survives `stop`.
/// Cleared when it is called.
@property (atomic, copy, nullable) void (^groupCompletionBlock)(__kindof HJCoreRequest *request, BOOL succeed);
/// Replaces the last run, which is no longer reported.
- (void)beginRun:(id)run;
/// The run goes on as this task. NO: it is not the current one any more.
- (BOOL)continueRun:(id)run withTask:(NSURLSessionTask *)task;
/// Performs a file commit while this run is current and has not been stopped.
- (BOOL)performWhileRunning:(id)run block:(dispatch_block_t)block;
/// Ends a run on the main queue: accessories, filter, delegate, then the blocks. Does nothing for an old run.
- (void)finishRun:(id)run succeed:(BOOL)succeed;
@end


/// Calls the method of HJRequestAccessory for all accessories that have it. They can change the array meanwhile.
FOUNDATION_EXTERN void HJNotifyAccessories(NSArray<id<HJRequestAccessory>> *_Nullable accessories, SEL selector, id request);


@interface HJBaseRequest (CachePreparation)
- (nullable HJCacheReadBlock)prepareCacheForRequest:(NSURLRequest *)request
                                      cacheRequest:(nullable NSURLRequest *)cacheRequest
                                        logicalURL:(nullable NSString *)logicalURL
                                             write:(HJCacheWriteBlock _Nullable *_Nonnull)write;
@end

@interface HJNetworkAgent (Private)
- (nullable NSURLRequest *)buildURLRequest:(HJCoreRequest *)request
                               logicalURL:(NSString *_Nullable *_Nullable)logicalURL
                             cacheRequest:(NSURLRequest *_Nullable *_Nullable)cacheRequest
                                    error:(NSError *_Nullable *_Nullable)error;
- (AFHTTPSessionManager *)manager;
@end

NS_ASSUME_NONNULL_END

