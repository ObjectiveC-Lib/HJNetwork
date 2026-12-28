//
//  HJDNSCookieIsolation.h
//  HJNetwork
//
//  Internal helper for logical-URL cookie isolation when HTTPDNS rewrites a host to an IP address.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns YES when `rewrittenURL` replaced a different logical host in `originalURL` with an IP address.
FOUNDATION_EXPORT BOOL HJDNSDidRewriteHostToIP(NSURL * _Nullable originalURL, NSURL * _Nullable rewrittenURL);

/// Marks `request` for logical-URL cookie isolation without injecting cookies yet.
/// When `request.HTTPShouldHandleCookies` is YES and `HJDNSDidRewriteHostToIP(originalURL, request.URL)` is YES,
/// records the original logical URL and caller's original Cookie header, and sets `request.HTTPShouldHandleCookies = NO`.
FOUNDATION_EXPORT BOOL HJDNSCookieMarkRequest(NSMutableURLRequest *request, NSURL * _Nullable originalURL);

/// Injects logical-URL cookies from `configuration` into a request previously marked by `HJDNSCookieMarkRequest`.
FOUNDATION_EXPORT void HJDNSCookieInjectForMarkedRequest(NSMutableURLRequest *request,
                                                         NSURLSessionConfiguration * _Nullable configuration);

/// Marks `request` (if applicable) and immediately injects logical-URL cookies from `configuration`.
FOUNDATION_EXPORT BOOL HJDNSCookiePrepareRequest(NSMutableURLRequest *request,
                                                 NSURL * _Nullable originalURL,
                                                 NSURLSessionConfiguration * _Nullable configuration);

/// Returns the original logical URL recorded on `request` if DNS cookie isolation is active, or nil.
FOUNDATION_EXPORT NSURL * _Nullable HJDNSCookieLogicalURLForRequest(NSURLRequest * _Nullable request);

/// Attaches DNS cookie isolation metadata from `request` to `task`.
FOUNDATION_EXPORT void HJDNSCookieAttachToTask(NSURLSessionTask * _Nullable task, NSURLRequest * _Nullable request);

/// Returns the current logical URL attached to `task` (updated across redirects), or nil.
FOUNDATION_EXPORT NSURL * _Nullable HJDNSCookieLogicalURLForTask(NSURLSessionTask * _Nullable task);

/// Stores Set-Cookie headers from `response` into `configuration.HTTPCookieStorage` under the task's logical URL.
FOUNDATION_EXPORT void HJDNSCookieStoreResponseForTask(NSURLSessionTask * _Nullable task,
                                                       NSURLResponse * _Nullable response,
                                                       NSURLSessionConfiguration * _Nullable configuration);

/// Handles a 3xx redirect for a task with DNS cookie isolation:
/// - Writes Set-Cookie from `response` under the task's current logical URL.
/// - Same IP host/scheme/port redirect: updates logical URL path/query/fragment and re-injects logical-URL cookies.
/// - Different host/scheme/port redirect: restores caller's original Cookie header and HTTPShouldHandleCookies = YES,
///   clears DNS cookie metadata on the task and redirect request.
FOUNDATION_EXPORT NSURLRequest *HJDNSCookieHandleRedirectForTask(NSURLSessionTask * _Nullable task,
                                                                 NSURLResponse * _Nullable response,
                                                                 NSURLRequest *newRequest,
                                                                 NSURLSessionConfiguration * _Nullable configuration);

/// Restores caller's original Cookie header and HTTPShouldHandleCookies = YES on a redirect request handed back
/// to an outer client (e.g. HJURLProtocol), and removes DNS cookie metadata properties.
FOUNDATION_EXPORT void HJDNSCookieRestoreRequestForClientRedirect(NSMutableURLRequest *redirectRequest,
                                                                  NSURLRequest * _Nullable originalRequest);

NS_ASSUME_NONNULL_END
