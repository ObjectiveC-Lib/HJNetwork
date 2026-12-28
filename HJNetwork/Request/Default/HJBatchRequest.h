//
//  HJBatchRequest.h
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class HJBaseRequest;
@class HJBatchRequest;
@protocol HJRequestAccessory;

///  All delegate methods are called on the main queue.
@protocol HJBatchRequestDelegate <NSObject>
@optional
- (void)batchRequestFinished:(HJBatchRequest *)batchRequest;
- (void)batchRequestFailed:(HJBatchRequest *)batchRequest;
@end


@interface HJBatchRequest : NSObject

@property (nonatomic) NSInteger tag;
@property (nonatomic, strong, readonly) NSArray<HJBaseRequest *> *requestArray;
///  Thread-safe. Getter returns a copy and setter copies the array; use `addAccessory:` or assign this property to modify.
///  `requestWillStart:` runs synchronously on the calling thread of `start`; `requestWillStop:` / `requestDidStop:` run
///  synchronously on the calling thread of `stop`, or on the main queue when the batch finishes normally.
@property (nonatomic, strong, nullable) NSMutableArray<id<HJRequestAccessory>> *requestAccessories;

@property (nonatomic, weak, nullable) id<HJBatchRequestDelegate> delegate;

/// Note this will be called only if all the requests are finished.
@property (nonatomic, copy, nullable) void (^successCompletionBlock)(HJBatchRequest *);

/// Note this will be called if one of the requests fails.
@property (nonatomic, copy, nullable) void (^failureCompletionBlock)(HJBatchRequest *);

///  Why the batch failed: `NSURLErrorCancelled` after `stop`, otherwise the error of `failedRequest`.
@property (nonatomic, strong, readonly, nullable) NSError *error;

///  The first request that failed (and causing the batch request to fail). nil if the batch was stopped before one did.
@property (nonatomic, strong, readonly, nullable) HJBaseRequest *failedRequest;

@property (nonatomic, strong, readonly, nullable) NSArray<HJBaseRequest *> *failedRequestArray;

@property (nonatomic, readwrite, getter=isLoadMore) BOOL loadMore;


- (nullable instancetype)initWithRequestArray:(NSArray<HJBaseRequest *> *)requestArray;

- (void)addAccessory:(id<HJRequestAccessory>)accessory;

- (void)setCompletionBlockWithSuccess:(nullable void (^)(HJBatchRequest *batchRequest))success
                              failure:(nullable void (^)(HJBatchRequest *batchRequest))failure;

- (void)clearCompletionBlock;

///  A batch can be started again after it has ended, also in its callbacks.
///  An empty batch finishes successfully. The batch is kept while it runs.
///  If another batch or chain runs the same request, it is started again, and both get the last answer, also if one of
///  them stops it.
///  `requestWillStart:` runs synchronously on the calling thread; completion and delegate callbacks run on the main queue.
///  While the batch runs, this and the methods below do nothing. The methods below call `start`, also that of a subclass,
///  after the blocks and `loadMore` have been set.
- (void)start;

///  Cancels the requests that have not ended. The accessories are told synchronously on the calling thread, if the batch
///  was running. Then the delegate and the failure block are called once on the main queue, with `NSURLErrorCancelled` as
///  `error`; not if the batch is started again before.
- (void)stop;

- (void)startWithCompletionBlockWithSuccess:(nullable void (^)(HJBatchRequest *batchRequest))success
                                    failure:(nullable void (^)(HJBatchRequest *batchRequest))failure;

- (void)startWithCompletionBlockWithSuccess:(nullable void (^)(HJBatchRequest *batchRequest))success
                                    failure:(nullable void (^)(HJBatchRequest *batchRequest))failure
                                   loadMore:(BOOL)loadMore;

///  Whether all response data is from local cache.
- (BOOL)isDataFromCache;

@end

NS_ASSUME_NONNULL_END
