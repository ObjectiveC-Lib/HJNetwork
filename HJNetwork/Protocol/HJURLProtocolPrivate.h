//
//  HJURLProtocolPrivate.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

/// Internal, not a public header.

#import "HJURLProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@interface HJURLProtocol (Private)

/// Used as long as the app has not set a delegate
+ (void)setDefaultDelegate:(id<HJURLProtocolDelegate>)delegate;

@end

NS_ASSUME_NONNULL_END
