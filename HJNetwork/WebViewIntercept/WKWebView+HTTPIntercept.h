//
//  WKWebView+HTTPIntercept.h
//  HJNetwork
//

#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Sends the http or https requests of all web views through NSURLProtocol, see +[HJProtocolManager registerProtocol:].
///
/// This uses a private API of WebKit, so it is a module of its own (HJNetwork/WebViewIntercept, HJNetworkWebViewIntercept),
/// and nothing is called before a scheme is registered. Apple can reject an app because of it, and it can stop working
/// with any iOS version. For schemes of the app use HJNetwork/WebView, which has only public API.
///
/// WebKit drops the body of the POST requests of the page (forms, fetch, XMLHttpRequest) while its scheme is registered.
///
/// Global for the process. Main thread only.
@interface WKWebView (HTTPIntercept)

/// `scheme` is "http" or "https".
/// @return NO for other schemes, or if this iOS version doesn't have the private API any more.
+ (BOOL)registerHTTPInterceptForScheme:(NSString *)scheme;
+ (void)unregisterHTTPInterceptForScheme:(NSString *)scheme;

@end

NS_ASSUME_NONNULL_END
