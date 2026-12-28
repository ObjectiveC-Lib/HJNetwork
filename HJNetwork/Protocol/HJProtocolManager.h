//
//  HJProtocolManager.h
//  HJNetwork
//
//  Created by navy on 2022/5/30.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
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
#import "HJURLProtocol.h"

NS_ASSUME_NONNULL_BEGIN

/// The settings of HJURLProtocol and its subclasses. They apply to the whole app, so there is one manager.
/// They can be changed at any time and on any thread, for the requests that start afterwards.
/// They have no effect while the app has its own delegate, see +[HJURLProtocol setDelegate:].
@interface HJProtocolManager : NSObject

///  See HJDNSNode for addresses that can be used. The currentRequest of the task gets the URL of the node, except after a redirect:
///  then it has the original domain. The system stores the response under that URL, in the cache of the session of the app. A request
///  for a domain does not use what is stored: domains with the same node do not get the answers of each other, and
///  NSURLRequestReturnCacheDataDontLoad fails. One for the address of the node itself can get the answer of a domain if it uses the
///  same URLCache, whether it goes through HJURLProtocol or not.
@property (atomic,   copy, nullable) HJDNSNodeBlock dnsNodeBlock;
///  Added to requests that don't have these fields yet.
@property (atomic,   copy, nullable) NSDictionary <NSString *, NSString *>*requestHeaderField;
///  Additional rules for certificates, see HJCredentialChallenge. nil: the default policy.
@property (atomic, strong, nullable) AFSecurityPolicy *securityPolicy;
///  nil: the default configuration. The getter returns a copy, changes have no effect until it is set.
@property (atomic,   copy, nullable) NSURLSessionConfiguration *sessionConfiguration;
///  Return
///  - an NSURLCredential to accept the certificate,
///  - an NSError, or @(NSURLSessionAuthChallengeCancelAuthenticationChallenge), to refuse it,
///  - @(NSURLSessionAuthChallengePerformDefaultHandling) for the check that is done without a handler,
///  - nil to answer with completionHandler, at once or later, on any thread. If the block is released without
///    an answer, the certificate is refused.
///  Anything else refuses it, too.
@property (atomic,   copy, nullable) HJURLSessionTaskAuthenticationChallengeBlock sessionAuthenticationChallengeHandler;
@property (atomic,   copy, nullable) HJURLSessionTaskDidFinishCollectingMetricsBlock collectingMetricsBlock;
@property (atomic, assign) BOOL useDNS;
///  Logs what happens to each request, if HJNetworkLog.enabled is YES as well. Default NO.
@property (atomic, assign) BOOL debugLogEnabled;

+ (instancetype)sharedManager;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// A new default configuration whose requests go through `protocol`, for `sessionConfiguration` or a session of the app.
+ (NSURLSessionConfiguration *)configurationWithProtocol:(Class)protocol;

+ (void)registerProtocol:(Class)protocol;
+ (void)unregisterProtocol:(Class)protocol;

/// `selector` is a method of the HJURLProtocol subclass that answers the request; nothing is registered without it.
/// @param scheme A scheme, such as `myapp`, or a URL with it. To answer the http and https requests of a host, pass a
/// URL, such as `https://www.example.com`: `www.example.com` alone is taken as a scheme and matches none of them.
+ (void)registerCustomScheme:(NSString *)scheme selector:(nullable SEL)selector;
+ (void)unregisterCustomScheme:(NSString *)scheme;

@end

NS_ASSUME_NONNULL_END
