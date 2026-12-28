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

@class AFHTTPSessionManager, AFJSONResponseSerializer, AFXMLParserResponseSerializer;

@interface HJNetworkUtils : NSObject
+ (BOOL)validateResumeData:(NSData *)data;
+ (BOOL)validateJSON:(id)json withValidator:(id)jsonValidator;
/// jsonValidator and customErrorValidator:
/// @param run If set, NO without an error and without calling them once this run was stopped or replaced
+ (BOOL)validateContentOfRequest:(HJCoreRequest *)request run:(nullable id)run error:(NSError * _Nullable __autoreleasing *)error;
+ (NSString *)appVersionString;
+ (NSString *)md5StringFromString:(NSString *)string;
+ (NSStringEncoding)stringEncodingWithResponse:(nullable NSURLResponse *)response;
@end


/// What one run of a request has got. Each run has its own: a request can be started again while the answer of the last
/// run is still being processed.
@interface HJRequestResult : NSObject
/// nil for an answer of the cache
@property (atomic, strong, nullable) NSURLSessionTask *task;
@property (atomic, strong, nullable) NSData *data;
@property (atomic, strong, nullable) NSString *string;
@property (atomic, strong, nullable) id JSONObject;
@property (atomic, strong, nullable) id object;
@property (atomic, strong, nullable) NSError *error;
/// Read from the cache
@property (atomic, assign, getter=isCached) BOOL cached;
/// By `loadCacheWithError:`. The request shows its content instead of the one above, the rest stays.
@property (atomic, strong, nullable) HJRequestResult *loadedAnswer;
/// Where HJBaseRequest saves it, while it does that
@property (atomic, strong, nullable) id cacheContext;
- (HJRequestResult *)copyWithoutLoadedAnswer;
@end


/// Looks for an answer in the cache, called on a background thread. nil: the request has to be sent.
typedef HJRequestResult *_Nullable (^HJCacheReadBlock)(__kindof HJCoreRequest *request, id run);
/// Stores the answer of a task, if that is allowed
typedef void (^HJCacheWriteBlock)(__kindof HJCoreRequest *request, NSData *data, NSURLSessionTask *task);

/// How a request reports to a batch or chain
typedef void (^HJGroupCompletionBlock)(__kindof HJCoreRequest *request, BOOL succeed);

typedef NS_ENUM(NSInteger, HJRequestRunState) {
    HJRequestRunStateActive = 0,
    HJRequestRunStateStopped,
    HJRequestRunStateReplaced,
};

@protocol HJRequestAccessoryHost <NSObject>
- (nullable NSArray<id<HJRequestAccessory>> *)accessoriesSnapshot;
- (void)removeAccessory:(id<HJRequestAccessory>)accessory;
- (void)replaceSingleRunAccessory:(id<HJRequestAccessory>)accessory ofClass:(Class)cls;
@end

@interface HJCoreRequest (Run) <HJRequestAccessoryHost>
/// Identifies the current run: the task, or any object when there is no task (yet).
/// A request can be started again before the last run has ended, the old run is then no longer reported.
@property (atomic, strong, readonly, nullable) id currentRun;
/// The agent that carries out the current run, also when `networkAgent` has changed since
@property (atomic, weak, nullable) HJNetworkAgent *runningAgent;
/// Set by `stop`: the accessories know already, and the run ends as cancelled.
@property (atomic, assign) BOOL stopped;
/// Reports to a batch or chain the request belongs to. Unlike the delegate it survives `stop`. Released when it is called,
/// once, by the first run that ends. Several groups can wait for the same request, they all get that answer.
- (void)addGroupCompletion:(HJGroupCompletionBlock)block;
/// What the properties of the request show on all threads
@property (atomic, strong, nullable) HJRequestResult *result;
/// The task of the current run. Unlike `requestTask` it is the same within performWithResult:block:.
@property (atomic, strong, readonly, nullable) NSURLSessionTask *currentTask;
/// Sets `result`, unless the run is an old one
- (void)setResult:(HJRequestResult *)result ofRun:(id)run;
/// While the block runs, the properties of the request show this result on this thread, whatever run is the current one.
/// For the methods of the app that look at an answer on a background thread.
- (void)performWithResult:(HJRequestResult *)result block:(NS_NOESCAPE dispatch_block_t)block;
/// The same before the run has ended: `stop` within the block is only for this run, even if the request was started again.
- (void)performWithResult:(HJRequestResult *)result run:(nullable id)run block:(NS_NOESCAPE dispatch_block_t)block;
/// The result of performWithResult:block: on this thread
- (nullable HJRequestResult *)resultOfThread;
/// Calls `stop`, if the request was not started again since this method was called. Otherwise only the task of the old run
/// is cancelled. To stop several requests: an accessory of one can start the others again.
- (dispatch_block_t)blockToStopCurrentRun;
/// Whether this is still the run with this number, see HJNetworkAgent (Private); with its task and run if it is.
- (BOOL)isRunNumber:(NSUInteger)number task:(NSURLSessionTask *_Nullable *_Nonnull)task run:(id _Nullable *_Nonnull)run;
/// The same for this run. nil if it is not the current one.
- (nullable dispatch_block_t)blockToStopRun:(id)run;
/// Starts a new run directly passing `bypassCacheRead` instead of mutating shared state.
- (void)startWithBypassCacheRead:(BOOL)bypassCacheRead;
/// Called atomically inside `beginRun:` while holding `_runLock`.
- (void)lockedWillBeginRun;
/// Replaces the last run, which is no longer reported.
- (void)beginRun:(id)run;
/// Checks whether `run` is still current and not stopped, atomically under `_runLock`.
- (HJRequestRunState)stateOfRun:(id)run;
/// Sets `runningAgent` only if `run` is still the current run.
- (void)setRunningAgent:(nullable HJNetworkAgent *)agent forRun:(id)run;
/// The run goes on as this task. NO: it is not the current one any more.
- (BOOL)continueRun:(id)run withTask:(NSURLSessionTask *)task;
/// Runs the file commit only if the run is current and has not been stopped. A successful commit prevents cancellation.
/// Returns whether the block ran.
- (BOOL)commitDownloadForRun:(id)run block:(NS_NOESCAPE BOOL (^)(void))block;
/// Ends a run on the main queue: accessories, filter, delegate, then the blocks. Does nothing for an old run.
- (void)finishRun:(id)run succeed:(BOOL)succeed;
@end


/// Calls the method of HJRequestAccessory for all accessories in an already-copied snapshot.
FOUNDATION_EXTERN void HJNotifyAccessories(NSArray<id<HJRequestAccessory>> *_Nullable accessories, SEL selector, id request);


@interface HJBaseRequest (CachePreparation)
- (nullable HJCacheReadBlock)prepareCacheForRequest:(NSURLRequest *)request
                                       cacheRequest:(nullable NSURLRequest *)cacheRequest
                                         logicalURL:(nullable NSString *)logicalURL
                                      configuration:(NSURLSessionConfiguration *)configuration
                                    bypassCacheRead:(BOOL)bypassCacheRead
                                              write:(HJCacheWriteBlock _Nullable *_Nonnull)write;
@end

@interface HJNetworkAgent (Private)
- (void)addRequest:(HJCoreRequest *)request run:(nullable id)run bypassCacheRead:(BOOL)bypassCacheRead;
- (nullable NSURLRequest *)buildURLRequest:(HJCoreRequest *)request
                                logicalURL:(NSString *_Nullable *_Nullable)logicalURL
                              cacheRequest:(NSURLRequest *_Nullable *_Nullable)cacheRequest
                                     error:(NSError *_Nullable *_Nullable)error;
- (AFHTTPSessionManager *)manager;
- (AFJSONResponseSerializer *)jsonResponseSerializerForRequest:(HJCoreRequest *)request;
- (AFXMLParserResponseSerializer *)xmlParserResponseSerializer;
/// Cancels a task of an earlier run. The data of a download is kept, as with `stop`.
- (void)cancelTask:(nullable NSURLSessionTask *)task ofRequest:(HJCoreRequest *)request;
/// Cancels the run with this number, as long as it is the current one; otherwise only `task`, the one it had.
- (void)cancelRunNumber:(NSUInteger)number ofRequest:(HJCoreRequest *)request task:(nullable NSURLSessionTask *)task;
@end

NS_ASSUME_NONNULL_END

