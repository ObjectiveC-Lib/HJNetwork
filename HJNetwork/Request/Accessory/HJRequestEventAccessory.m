//
//  HJRequestEventAccessory.m
//  HJNetwork
//
//  Created by navy on 2020/12/25.
//  Copyright © 2020 HJNetwork. All rights reserved.
//

#import "HJRequestEventAccessory.h"
#import "HJNetworkPrivate.h"

@interface HJBatchRequest (HJBatchStartPrivate) <HJRequestAccessoryHost>
- (void)startAfterPreparing:(NS_NOESCAPE dispatch_block_t)prepare;
@end

@implementation HJRequestEventAccessory

- (void)requestWillStart:(id)request {
    void (^block)(id) = nil;
    @synchronized (self) {
        block = self.willStartBlock;
        self.willStartBlock = nil;
    }
    if (block) block(request);
}

- (void)requestWillStop:(id)request {
    void (^block)(id) = nil;
    @synchronized (self) {
        block = self.willStopBlock;
        self.willStopBlock = nil;
    }
    if (block) block(request);
}

- (void)requestDidStop:(id)request {
    void (^block)(id) = nil;
    @synchronized (self) {
        block = self.didStopBlock;
        self.didStopBlock = nil;
    }
    if (block) block(request);
}

@end

/// Added by the start methods below, for one run
@interface HJSingleRunEventAccessory : HJRequestEventAccessory
@end

@implementation HJSingleRunEventAccessory

- (void)requestDidStop:(id)request {
    if ([request respondsToSelector:@selector(removeAccessory:)]) {
        [(id<HJRequestAccessoryHost>)request removeAccessory:self];
    }
    [super requestDidStop:request];
}

@end

static HJSingleRunEventAccessory *HJMakeSingleRunAccessory(void (^willStart)(id), void (^willStop)(id), void (^didStop)(id)) {
    HJSingleRunEventAccessory *accessory = [HJSingleRunEventAccessory new];
    accessory.willStartBlock = willStart;
    accessory.willStopBlock = willStop;
    accessory.didStopBlock = didStop;
    return accessory;
}

@implementation HJCoreRequest (HJRequestEventAccessory)

- (void)startWithWillStart:(nullable HJRequestCompletionBlock)willStart
                  willStop:(nullable HJRequestCompletionBlock)willStop
                   success:(nullable HJRequestCompletionBlock)success
                   failure:(nullable HJRequestCompletionBlock)failure
                   didStop:(nullable HJRequestCompletionBlock)didStop {
    HJSingleRunEventAccessory *accessory = HJMakeSingleRunAccessory(willStart, willStop, didStop);
    [self replaceSingleRunAccessory:accessory ofClass:[HJSingleRunEventAccessory class]];
    [self startWithCompletionBlockWithSuccess:success
                                      failure:failure];
}

@end

@implementation HJBatchRequest (HJRequestEventAccessory)

- (void)startWithWillStart:(nullable void (^)(HJBatchRequest *batchRequest))willStart
                  willStop:(nullable void (^)(HJBatchRequest *batchRequest))willStop
                   success:(nullable void (^)(HJBatchRequest *batchRequest))success
                   failure:(nullable void (^)(HJBatchRequest *batchRequest))failure
                   didStop:(nullable void (^)(HJBatchRequest *batchRequest))didStop {
    HJSingleRunEventAccessory *accessory = HJMakeSingleRunAccessory(willStart, willStop, didStop);
    [self startAfterPreparing:^{
        [self setCompletionBlockWithSuccess:success failure:failure];
        [self replaceSingleRunAccessory:accessory ofClass:[HJSingleRunEventAccessory class]];
    }];
}

@end
