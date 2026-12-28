//
//  HJChainRequest.h
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class HJChainRequest;
@class HJCoreRequest;
@protocol HJRequestAccessory;

typedef void (^HJChainCallback)(HJChainRequest *chainRequest, HJCoreRequest *coreRequest);

///  All delegate methods are called on the main queue.
@protocol HJChainRequestDelegate <NSObject>
@optional
- (void)chainRequestFinished:(HJChainRequest *)chainRequest;
- (void)chainRequestFailed:(HJChainRequest *)chainRequest failedCoreRequest:(HJCoreRequest*)request;
@end


@interface HJChainRequest : NSObject

@property (nonatomic,   weak, nullable) id<HJChainRequestDelegate> delegate;
///  Thread-safe. Getter returns a copy and setter copies the array; use `addAccessory:` or assign this property to modify.
///  `requestWillStart:` runs synchronously on the calling thread of `start`; `requestWillStop:` / `requestDidStop:` run
///  synchronously on the calling thread of `stop`, or on the main queue when the chain finishes normally.
@property (nonatomic, strong, nullable) NSMutableArray<id<HJRequestAccessory>> *requestAccessories;
///  The requests of the current run, or of the last one until new ones are added and started
@property (nonatomic, copy, readonly) NSArray<HJCoreRequest *> *requestArray;
///  Why the chain failed: `NSURLErrorCancelled` after `stop`, otherwise the error of the failed request.
@property (nonatomic, strong, readonly, nullable) NSError *error;

- (void)addAccessory:(id<HJRequestAccessory>)accessory;
- (void)addRequest:(HJCoreRequest *)request callback:(nullable HJChainCallback)callback;

///  Runs the requests one after the other, up to the first one that fails.
///  A callback can add further requests. An empty chain finishes successfully. The chain is kept while it runs.
///  If another batch or chain runs the same request, it is started again, and both get the last answer, also if one of
///  them stops it.
///
///  Each request runs once. After the chain has ended, `start` runs the requests added since; without any it reports the
///  last result again. To repeat the requests, make a new chain.
///  `requestWillStart:` runs synchronously on the calling thread; delegate callbacks run on the main queue.
- (void)start;
///  Removes the requests and cancels the current one. The accessories are told synchronously on the calling thread, if the
///  chain was running. Then `chainRequestFailed:failedCoreRequest:` is called once on the main queue, with
///  `NSURLErrorCancelled` as `error` and the request the chain had reached; not if the chain is started again before.
///  New requests can be added and started afterwards.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
