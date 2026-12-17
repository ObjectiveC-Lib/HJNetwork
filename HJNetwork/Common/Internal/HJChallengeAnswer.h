//
//  HJChallengeAnswer.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//
//  Not public. The rules for a sessionAuthenticationChallengeHandler, the same for all managers.
//

#import "HJNetworkConfig.h"

NS_ASSUME_NONNULL_BEGIN

/// Asks `handler`, and makes sure that the connection goes on or ends in every case.
///
/// Returns nil if completionHandler has been called or will be: by the handler, or with a refusal when the handler drops
/// its block. Otherwise the caller has to act on the result: an NSURLCredential, an NSError, or an NSNumber with
/// PerformDefaultHandling, CancelAuthenticationChallenge or RejectProtectionSpace.
FOUNDATION_EXPORT id _Nullable HJNetworkAskChallengeHandler(HJURLSessionTaskAuthenticationChallengeBlock handler,
                                                            NSURLSession *session,
                                                            NSURLSessionTask *task,
                                                            NSURLAuthenticationChallenge *challenge,
                                                            void (^completionHandler)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *_Nullable credential));

NS_ASSUME_NONNULL_END
