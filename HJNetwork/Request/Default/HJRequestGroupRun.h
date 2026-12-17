//
//  HJRequestGroupRun.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

/// Internal, not a public header.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One run of a batch or chain, from `start` until its result is reported. `stop` can be called on any thread, also at
/// the moment the run ends: exactly one of the two counts.
@interface HJRequestGroupRun : NSObject

/// Stopped, but not reported yet
@property (atomic, readonly, getter=isStopped) BOOL stopped;

/// NO if the run was stopped before or has ended
- (BOOL)stop;
/// NO if the run has ended before. `stopped` can not change any more.
- (BOOL)end;

@end

FOUNDATION_EXTERN NSError *HJCancelledError(void);

NS_ASSUME_NONNULL_END
