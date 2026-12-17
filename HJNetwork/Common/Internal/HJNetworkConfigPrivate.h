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

/// The request for a redirect. A Host header belongs to the server it was set for: NSURLSession would send it to every other
/// one too, and the certificate would be checked for the wrong domain. It stays for the same scheme, host and port.
FOUNDATION_EXPORT NSURLRequest *HJNetworkRequestForRedirect(NSURLRequest *newRequest, NSURLSessionTask *task, NSURLResponse *_Nullable response);

/// The headers a request is sent with, those of the session included, under their lower case names. Without Cache-Control:
/// it controls whether an answer is used again, but does not identify it.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *HJNetworkRequestHeaders(NSURLRequest *request,
                                                                                NSURLSessionConfiguration *configuration);

/// Resume data replays the original headers, including Cache-Control.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *HJNetworkDownloadHeaders(NSURLRequest *request,
                                                                                 NSURLSessionConfiguration *configuration);
/// A single byte range with a known total size.
FOUNDATION_EXPORT BOOL HJParseContentRange(NSString *_Nullable header, long long *start, long long *end, long long *total);

/// Bind Vary to the actual fields before the app filters them, without persisting credentials.
FOUNDATION_EXPORT NSString *_Nullable HJNetworkVaryIdentity(NSString *vary, NSDictionary<NSString *, NSString *> *headers);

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
