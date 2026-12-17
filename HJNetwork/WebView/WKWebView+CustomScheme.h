//
//  WKWebView+CustomScheme.h
//  HJNetwork
//

#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Registers app-defined schemes for new WKWebView configurations, with the public WKURLSchemeHandler. Main thread only.
@interface WKWebView (CustomScheme)

/// Default NO. Setting it to NO clears the scheme registrations for future configurations.
@property (class, nonatomic, assign) BOOL customSchemeEnabled;

/// Accepts a custom scheme or a URL with that scheme. Returns NO while disabled, for invalid names,
/// and for schemes WebKit handles itself, including HTTP and HTTPS: see HJNetwork/WebViewIntercept for those.
+ (BOOL)registerCustomScheme:(NSString *)scheme;
+ (void)unregisterCustomScheme:(NSString *)scheme;

/// Call before creating the web view. Existing handlers on configuration take precedence.
/// Pass the HJURLProtocol subclass that implements the schemes, or nil to use HJURLProtocol.
+ (void)configureCustomSchemesInConfiguration:(WKWebViewConfiguration *)configuration
                                protocolClass:(nullable Class)protocolClass;

@end

NS_ASSUME_NONNULL_END
