//
//  HJURLProtocol.h
//  HJNetwork
//
//  Created by navy on 2022/5/27.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class HJDNSNode;

@protocol HJURLProtocolDelegate;

/*! An NSURLProtocol subclass that overrides the built-in HTTP/HTTPS protocol to intercept
 *  authentication challenges for subsystems, like WKWebView, that don't otherwise allow it.
 *  To use this class, set it in the protocolClasses of a session configuration, or call +registerProtocol,
 *  which applies to the shared session and NSURLConnection of the whole app.  Until then it does nothing.
 *  The delegate (+setDelegate:) is optional.
 *
 *  A subclass that answers a custom scheme finds a body that is read into memory in self.request.HTTPBody
 *  when its selector is called.
 *
 *  A body that is a stream (HTTPBodyStream) is treated according to its Content-Length header:
 *  - Up to 10 MiB it is read into memory first, so that it can be sent again after a 307 or 308 redirect.
 *  - Above that it is sent while it is read.
 *  - Without the header a POST is read into memory too, and fails with NSURLErrorRequestBodyStreamExhausted if it has
 *    more than 10 MiB. So set Content-Length for a large POST. Other methods are sent while they are read.
 *  The stream is opened, read and closed on one background thread. Cancelling and the timeout are reported at once, but a
 *  stream of the app whose -read:maxLength: waits is only closed, and its thread only ends, when that returns.
 */
@interface HJURLProtocol : NSURLProtocol

+ (void)registerProtocol;
+ (void)unregisterProtocol;

/// These values are shared by all subclasses.
/// A copy, changes have no effect until it is set.
+ (nullable NSURLSessionConfiguration *)sessionConfiguration;
+ (nullable NSDictionary<NSString *, NSString *> *)requestHeaderField;

/// Retained. nil, the default: the settings of HJProtocolManager apply, once it is in use. With a delegate they do not.
+ (void)setDelegate:(nullable id<HJURLProtocolDelegate>)newValue;
/// Copied, and used for the requests that start after this call; nil for the default configuration.
+ (void)setSessionConfiguration:(nullable NSURLSessionConfiguration *)config;
+ (void)setRequestHeaderField:(nullable NSDictionary<NSString *, NSString *> *)field;

/// See +[HJProtocolManager registerCustomScheme:selector:].
+ (void)registerCustomScheme:(NSString *)scheme selector:(SEL)selector;
+ (void)unregisterCustomScheme:(NSString *)scheme;

///< The current authentication challenge; nil if there is none.
@property (atomic, strong, readonly, nullable) NSURLAuthenticationChallenge *pendingChallenge;

///< Call this method, or the completionHandler of the delegate method, to resolve an authentication challenge.
///< Any thread; only the first answer counts, and none after the load was stopped.
- (void)resolveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
                           disposition:(NSURLSessionAuthChallengeDisposition)disposition
                            credential:(nullable NSURLCredential *)credential;

@end


@protocol HJURLProtocolDelegate <NSObject>

@optional
/// Return YES to get the challenge with the next method. Otherwise the system decides.
- (BOOL)HJURLProtocol:(HJURLProtocol *)protocol canAuthenticateAgainstProtectionSpace:(NSURLProtectionSpace *)protectionSpace;
- (void)HJURLProtocol:(HJURLProtocol *)protocol didCancelChallenge:(NSURLAuthenticationChallenge *)challenge;
- (void)HJURLProtocol:(HJURLProtocol *)protocol
              session:(NSURLSession *)session
                 task:(NSURLSessionTask *)task
  didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *_Nullable credential))completionHandler;

/// `protocol` is nil, the URL is replaced before there is an instance. About the URL cache see dnsNodeBlock of HJProtocolManager.
- (HJDNSNode *_Nullable)HJURLProtocol:(nullable HJURLProtocol *)protocol generateDNSNodeWithOriginalURL:(NSURL *)originalURL;
- (void)HJURLProtocol:(HJURLProtocol *)protocol
              session:(NSURLSession *)session
                 task:(NSURLSessionTask *)task
didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)metrics;

- (void)HJURLProtocol:(nullable HJURLProtocol *)protocol logWithFormat:(NSString *)format arguments:(va_list)arguments;
@end

NS_ASSUME_NONNULL_END
