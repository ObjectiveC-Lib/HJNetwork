//
//  HJHTTPSessionManager.h
//  HJNetwork
//
//  Created by navy on 2022/8/9.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#if __has_include(<HJNetwork/HJNetworkCommon.h>)
#import <HJNetwork/HJNetworkCommon.h>
#else
#import "HJNetworkCommon.h"
#endif

NS_ASSUME_NONNULL_BEGIN

/// AFHTTPSessionManager with the settings of a HJNetworkConfig: certificates, metrics and DNS.
///
/// Each call creates a new manager with a session of its own. Keep it and use it for many requests. A session retains
/// its manager: call invalidateSessionCancelingTasks:resetSession: when it is no longer needed. After a
/// reset, new requests use a new session, and the running ones still call their own blocks.
///
/// The DNS applies to GET:, POST: and the other methods with a URL string, not to tasks created with an NSURLRequest.
/// Requests with a node neither read nor write the URL cache of the system, see HJDNSNode.
@interface HJHTTPSessionManager : AFHTTPSessionManager

/// nil: the default config. The DNS settings of `config` are read for each request, the others only here.
+ (instancetype)manager:(nullable HJNetworkConfig *)config;
/// Called once for a new manager. Subclasses can change the serializers here, and call super.
- (void)setupDefaultConfig;

@end

NS_ASSUME_NONNULL_END
