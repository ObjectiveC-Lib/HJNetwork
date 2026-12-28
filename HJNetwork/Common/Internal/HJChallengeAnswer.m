//
//  HJChallengeAnswer.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJChallengeAnswer.h"
#import "HJNetworkLog.h"
#import <CoreFoundation/CoreFoundation.h>

typedef void (^HJChallengeCompletion)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential);

/// Takes the first answer only, and refuses when nobody can answer any more: the request would wait until the timeout
@interface HJChallengeAnswer : NSObject
@end

@implementation HJChallengeAnswer {
    HJChallengeCompletion _completion;
}

- (instancetype)initWithCompletion:(HJChallengeCompletion)completion {
    self = [super init];
    if (self) {
        _completion = [completion copy];
    }
    return self;
}

/// nil for everyone but the first
- (HJChallengeCompletion)takeCompletion {
    @synchronized (self) {
        HJChallengeCompletion completion = _completion;
        _completion = nil;
        return completion;
    }
}

- (void)dealloc {
    if (_completion) _completion(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}

@end

id HJNetworkAskChallengeHandler(HJURLSessionTaskAuthenticationChallengeBlock handler,
                                NSURLSession *session,
                                NSURLSessionTask *task,
                                NSURLAuthenticationChallenge *challenge,
                                HJChallengeCompletion completionHandler) {
    HJChallengeAnswer *answer = [[HJChallengeAnswer alloc] initWithCompletion:completionHandler];
    id result = handler(session, task, challenge, ^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
        HJChallengeCompletion completion = [answer takeCompletion];
        if (completion) completion(disposition, credential);
    });
    // Not nil: the result counts, unless the handler has called its block as well
    if (!result || ![answer takeCompletion]) return nil;
    
    if ([result isKindOfClass:NSURLCredential.class] || [result isKindOfClass:NSError.class]) return result;
    if ([result isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)result) != CFBooleanGetTypeID()) {
        NSArray<NSNumber *> *dispositions = @[@(NSURLSessionAuthChallengePerformDefaultHandling),
                                              @(NSURLSessionAuthChallengeCancelAuthenticationChallenge),
                                              @(NSURLSessionAuthChallengeRejectProtectionSpace)];
        if ([dispositions containsObject:result]) return result;
    }
    
    HJLog(nil, @"The certificate is refused, sessionAuthenticationChallengeHandler must not return %@", result);
    return @(NSURLSessionAuthChallengeCancelAuthenticationChallenge);
}
