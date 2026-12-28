//
//  WKWebView+HTTPIntercept.m
//  HJNetwork
//

#import "WKWebView+HTTPIntercept.h"
#import <pthread/pthread.h>
#if __has_include(<HJNetwork/HJNetworkLog.h>)
#import <HJNetwork/HJNetworkLog.h>
#else
#import "HJNetworkLog.h"
#endif

static pthread_mutex_t _interceptLock = PTHREAD_MUTEX_INITIALIZER;
static NSMutableSet<NSString *> *_interceptedSchemes;

/// Calls the private class method `name` of WebKit. NO if it doesn't exist.
static BOOL HJCallBrowsingContext(NSString *name, NSString *scheme) {
    // By name: reading the class from a web view throws on systems without the property
    Class cls = NSClassFromString(@"WKBrowsingContextController");
    SEL selector = NSSelectorFromString(name);
    if (![cls respondsToSelector:selector]) return NO;
    
    ((void (*)(Class, SEL, NSString *))[cls methodForSelector:selector])(cls, selector, scheme);
    return YES;
}

@implementation WKWebView (HTTPIntercept)

+ (BOOL)registerHTTPInterceptForScheme:(NSString *)scheme {
    NSString *name = scheme.lowercaseString;
    if (![@[@"http", @"https"] containsObject:name]) {
        HJLog(nil, @"%@ is not intercepted, only http and https can be. Use HJNetwork/WebView for other schemes", scheme);
        return NO;
    }
    pthread_mutex_lock(&_interceptLock);
    if ([_interceptedSchemes containsObject:name]) {
        pthread_mutex_unlock(&_interceptLock);
        return YES;
    }
    BOOL ok = HJCallBrowsingContext(@"registerSchemeForCustomProtocol:", name);
    if (ok) {
        if (!_interceptedSchemes) _interceptedSchemes = [NSMutableSet set];
        [_interceptedSchemes addObject:name];
    }
    pthread_mutex_unlock(&_interceptLock);
    if (!ok) {
        HJLog(nil, @"%@ is not intercepted, this system does not support it", name);
    }
    return ok;
}

+ (void)unregisterHTTPInterceptForScheme:(NSString *)scheme {
    NSString *name = scheme.lowercaseString;
    if (!name) return;
    pthread_mutex_lock(&_interceptLock);
    if (![_interceptedSchemes containsObject:name]) {
        pthread_mutex_unlock(&_interceptLock);
        return;
    }
    HJCallBrowsingContext(@"unregisterSchemeForCustomProtocol:", name);
    [_interceptedSchemes removeObject:name];
    pthread_mutex_unlock(&_interceptLock);
}

@end
