//
//  HJNetworkConfigPrivate.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//
//  Not public. How Request, Default and Download use a HJNetworkConfig.
//

#import <Foundation/Foundation.h>

@class AFHTTPSessionManager;
@class HJDNSNode;
@class HJNetworkConfig;

NS_ASSUME_NONNULL_BEGIN

/// Sets the certificate rules and the metrics of `config` on a new manager.
FOUNDATION_EXPORT void HJNetworkSetupManager(AFHTTPSessionManager *manager, HJNetworkConfig *config);

/// Asks the dnsNodeBlock of `config`; nil if useDNS is NO.
FOUNDATION_EXPORT HJDNSNode *_Nullable HJNetworkDNSNode(HJNetworkConfig *_Nullable config, NSString *_Nullable URLString);

/// The URL of the node, or `URLString` if the node has none that can be used.
FOUNDATION_EXPORT NSString *_Nullable HJNetworkURLStringWithNode(HJDNSNode *_Nullable node, NSString *_Nullable URLString);

/// The headers a request is sent with, those of the session included, under their lower case names. Without Cache-Control:
/// it controls whether an answer is used again, but does not identify it.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *HJNetworkRequestHeaders(NSURLRequest *request,
                                                                                NSURLSessionConfiguration *configuration);

/// A stable identity for a serialized request. Credentials and bodies are stored only as part of the digest.
/// @param headers The headers that belong to the identity, with lower case names
/// @param logicalURL The URL before a DNS node replaced its address. The node can be another one next time, so it is
/// not part of the identity. nil if there is none.
FOUNDATION_EXPORT NSString *_Nullable HJNetworkRequestIdentity(NSURLRequest *request,
                                                               NSDictionary<NSString *, NSString *> *_Nullable headers,
                                                               NSString *_Nullable logicalURL);
/// Cookie state supplied by the session can change independently of an NSURLRequest.
FOUNDATION_EXPORT BOOL HJNetworkHasSessionCookies(NSURLRequest *request, NSURLSessionConfiguration *configuration);

NS_ASSUME_NONNULL_END
