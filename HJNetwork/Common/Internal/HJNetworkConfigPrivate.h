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

/// The URL of the node, nil if it isn't an http or https URL with a host: then the original one is used, and neither is the
/// `host` of the node. Logs an address that can't be used.
FOUNDATION_EXPORT NSURL *_Nullable HJNetworkURLOfNode(HJDNSNode *_Nullable node);

/// The same scheme, host and port. NO if one of them is missing.
FOUNDATION_EXPORT BOOL HJNetworkIsSameServer(NSURL *_Nullable one, NSURL *_Nullable two);

/// Whether the user name of the original URL is the domain that the `host` of the node names, as in http://a.test@1.2.3.4/path.
/// Whatever the case and the port of `host` are. Any other user name says nothing about the domain.
FOUNDATION_EXPORT BOOL HJNetworkIsDomainInUserName(NSURL *_Nullable URL, NSString *_Nullable nodeHost);

/// For a request whose URL is that of a node: keeps it out of the URL cache of the system, which goes by the URL only. Domains
/// with the same node would get the answers of each other, also those an earlier version has stored. Its answer is stored under
/// the original URL instead, see HJNetworkCacheResponse.
/// Does nothing if the node has the scheme, host, port and path of `logicalURL`, and no other domain in its `host`. With another
/// one, as for http://a.test@1.2.3.4/path, the answer is not stored at all: only the user name tells the domains apart.
/// @param request Complete: with its parameters and its Host header
/// @param nodeURL The URL that replaced `logicalURL`, before parameters were added to it
/// @param nodeHost The `host` of the node
FOUNDATION_EXPORT void HJNetworkIsolateURLCache(NSMutableURLRequest *request, NSURL *_Nullable logicalURL, NSURL *_Nullable nodeURL,
                                                NSString *_Nullable nodeHost);
/// Undoes it, for a request that goes on without the node.
FOUNDATION_EXPORT void HJNetworkRestoreURLCache(NSMutableURLRequest *request);
/// Whether the system must not store the answer of the task under its URL.
FOUNDATION_EXPORT BOOL HJNetworkIsURLCacheIsolated(NSURLSessionTask *task);
/// For URLSession:dataTask:willCacheResponse:completionHandler:, returns what the system may store. The answer of a node is stored
/// here, under the original URL, and nil is returned. It is not stored at all if the original URL is not certain, for example
/// because the app has replaced the request in a redirect.
/// @param response What the system wants to store and the app has not refused, nil if it has
FOUNDATION_EXPORT NSCachedURLResponse *_Nullable HJNetworkCacheResponse(NSURLSession *session, NSURLSessionDataTask *task,
                                                                        NSCachedURLResponse *_Nullable response);
/// With NSURLRequestReturnCacheDataDontLoad nothing is sent, so a node is of no use: the request keeps its URL and only finds what belongs to that.
/// @param configuration Its policy applies to a request that was made without one, nil if the request has one of its own.
FOUNDATION_EXPORT BOOL HJNetworkCanUseNode(NSURLRequestCachePolicy cachePolicy, NSURLSessionConfiguration *_Nullable configuration);

/// The request for a redirect. A Host header belongs to the server it was set for: NSURLSession would send it to every other
/// one too, and the certificate would be checked for the wrong domain. It stays for the same scheme, host and port, and so
/// does the isolation from the URL cache.
FOUNDATION_EXPORT NSURLRequest *HJNetworkRequestForRedirect(NSURLRequest *newRequest, NSURLSessionTask *task, NSURLResponse *_Nullable response);
/// What the block of the app for redirects has returned. It can be a new request to the same node: that one is kept out of the
/// URL cache too, and its answer is not stored.
/// @param redirect The request the app was asked about
FOUNDATION_EXPORT NSURLRequest *_Nullable HJNetworkRequestOfAppForRedirect(NSURLRequest *_Nullable appRequest, NSURLRequest *redirect);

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
/// YES if cookies are handled automatically by the session or via DNS logical-URL isolation.
FOUNDATION_EXPORT BOOL HJNetworkRequestHandlesCookies(NSURLRequest *request);

NS_ASSUME_NONNULL_END
