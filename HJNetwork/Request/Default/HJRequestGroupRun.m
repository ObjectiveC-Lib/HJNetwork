//
//  HJRequestGroupRun.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJRequestGroupRun.h"

@implementation HJRequestGroupRun {
    BOOL _stopped;
    BOOL _ended;
}

- (BOOL)isStopped {
    @synchronized (self) {
        return _stopped;
    }
}

- (BOOL)stop {
    @synchronized (self) {
        if (_stopped || _ended) return NO;
        _stopped = YES;
        return YES;
    }
}

- (BOOL)end {
    @synchronized (self) {
        if (_ended) return NO;
        _ended = YES;
        return YES;
    }
}

@end

NSError *HJCancelledError(void) {
    return [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
}
