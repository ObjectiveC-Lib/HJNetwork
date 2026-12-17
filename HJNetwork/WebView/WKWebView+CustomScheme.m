//
//  WKWebView+CustomScheme.m
//  HJNetwork
//

#import "WKWebView+CustomScheme.h"
#if __has_include(<HJNetwork/HJProtocolManager.h>)
#import <HJNetwork/HJProtocolManager.h>
#import <HJNetwork/HJURLProtocol.h>
#else
#import "HJProtocolManager.h"
#import "HJURLProtocol.h"
#endif

@interface HJWebViewSchemeHandler : NSObject <WKURLSchemeHandler>
- (instancetype)initWithProtocolClass:(Class)protocolClass;
@end

@implementation HJWebViewSchemeHandler {
    NSURLSession *_session;
    NSMapTable<id<WKURLSchemeTask>, NSURLSessionDataTask *> *_tasks;
}

- (instancetype)initWithProtocolClass:(Class)protocolClass {
    self = [super init];
    if (self) {
        [HJProtocolManager sharedManager];
        NSURLSessionConfiguration *configuration = [HJProtocolManager configurationWithProtocol:protocolClass];
        _session = [NSURLSession sessionWithConfiguration:configuration];
        _tasks = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                     valueOptions:NSPointerFunctionsStrongMemory];
    }
    return self;
}

- (void)dealloc {
    [_session invalidateAndCancel];
}

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)schemeTask {
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:schemeTask.request
                                           completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf completeTask:schemeTask data:data response:response error:error];
        });
    }];
    [_tasks setObject:task forKey:schemeTask];
    [task resume];
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)schemeTask {
    NSURLSessionDataTask *task = [_tasks objectForKey:schemeTask];
    [_tasks removeObjectForKey:schemeTask];
    [task cancel];
}

- (void)completeTask:(id<WKURLSchemeTask>)task data:(NSData *)data response:(NSURLResponse *)response error:(NSError *)error {
    if (![_tasks objectForKey:task]) return;
    if (error || !response) {
        [_tasks removeObjectForKey:task];
        [task didFailWithError:error ?: [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil]];
        return;
    }
    [task didReceiveResponse:response];
    if (![_tasks objectForKey:task]) return;
    if (data.length) [task didReceiveData:data];
    if (![_tasks objectForKey:task]) return;
    [_tasks removeObjectForKey:task];
    [task didFinish];
}

@end

static BOOL _customSchemeEnabled;
static NSMutableSet<NSString *> *_registeredSchemes;

static NSString *HJSchemeName(NSString *schemeOrURL) {
    NSString *name = ([NSURL URLWithString:schemeOrURL].scheme ?: schemeOrURL).lowercaseString;
    if ([name rangeOfString:@"^[a-z][a-z0-9+.-]*$" options:NSRegularExpressionSearch].location == NSNotFound) return nil;
    return name;
}

@implementation WKWebView (CustomScheme)

+ (BOOL)customSchemeEnabled {
    return _customSchemeEnabled;
}

+ (void)setCustomSchemeEnabled:(BOOL)enabled {
    if (!enabled) [_registeredSchemes removeAllObjects];
    _customSchemeEnabled = enabled;
}

+ (BOOL)registerCustomScheme:(NSString *)scheme {
    NSString *name = HJSchemeName(scheme);
    if (!_customSchemeEnabled || !name || [self handlesURLScheme:name]) return NO;
    if (!_registeredSchemes) _registeredSchemes = [NSMutableSet set];
    [_registeredSchemes addObject:name];
    return YES;
}

+ (void)unregisterCustomScheme:(NSString *)scheme {
    NSString *name = HJSchemeName(scheme);
    if (name) [_registeredSchemes removeObject:name];
}

+ (void)configureCustomSchemesInConfiguration:(WKWebViewConfiguration *)configuration protocolClass:(Class)protocolClass {
    HJWebViewSchemeHandler *handler = nil;
    for (NSString *scheme in _registeredSchemes) {
        if ([configuration urlSchemeHandlerForURLScheme:scheme]) continue;
        if (!handler) handler = [[HJWebViewSchemeHandler alloc] initWithProtocolClass:protocolClass ?: HJURLProtocol.class];
        [configuration setURLSchemeHandler:handler forURLScheme:scheme];
    }
}

@end
