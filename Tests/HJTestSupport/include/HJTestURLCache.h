//
//  HJTestURLCache.h
//  HJNetwork
//
//  What every way to send a request has to do with the URL cache of the system when a DNS node replaces the domain
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// An ephemeral configuration whose URL cache is empty and its own
FOUNDATION_EXPORT NSURLSessionConfiguration *HJTestCachingConfiguration(void);

/// Sends the request and returns the JSON object of the answer
typedef NSDictionary *_Nullable (^HJTestURLCacheGet)(NSString *url);

/// Domains that end with .test have to be mapped to the node, everything else to nothing.
/// Returns what is wrong, so nothing if it is empty.
/// @param useNode Gets the address that all these domains have to be mapped to, with the path of the original URL
/// @param cache The one of the session that connects to the server
/// @param usesCache NO for downloads by the system, which are not stored
FOUNDATION_EXPORT NSArray<NSString *> *HJTestURLCacheProblems(NSURLCache *cache, BOOL usesCache,
                                                             void (^useNode)(NSString *baseUrl), HJTestURLCacheGet get);

/// Sends the request with this policy and these headers. Returns the JSON object of the answer, or the code of the error as "code".
typedef NSDictionary *_Nullable (^HJTestURLCacheLoad)(NSString *url, NSURLRequestCachePolicy policy, NSDictionary<NSString *, NSString *> *headers);

/// What a request that sends nothing finds of the answers of a node: those of its own domain. The rest is as above.
FOUNDATION_EXPORT NSArray<NSString *> *HJTestURLCacheOfDomainProblems(void (^useNode)(NSString *baseUrl), HJTestURLCacheLoad load);

/// http://a.test@ip/path, which stands for this ip with that Host header: only the host of the node says that there is one.
/// The DNS has to be HJTestNodeOfHostInURL or that of HJDNSResolveManager.
/// @param cache The one of the session that connects to the server
/// @param clientCache Only for HJURLProtocol, that of the session of the app, can be the same: the system stores the answers of
/// the protocol there, under the URL of the node.
FOUNDATION_EXPORT NSArray<NSString *> *HJTestURLCacheOfHostInURLProblems(NSURLCache *cache, NSURLCache *_Nullable clientCache, HJTestURLCacheLoad load);
/// What HJDNSResolveManager answers for `url` without a map: the address, and in `host` the Host header if there is one.
FOUNDATION_EXPORT NSString *HJTestNodeOfHostInURL(NSString *url, NSString *_Nullable *_Nonnull host);

NS_ASSUME_NONNULL_END
