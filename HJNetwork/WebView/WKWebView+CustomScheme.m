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

/// Passes on what the session receives, as it comes. An object of its own, because the session retains its delegate: the
/// handler has to be released with its configuration. Main thread only, like the methods of WKURLSchemeHandler.
@interface HJWebViewSchemeLoader : NSObject <NSURLSessionDataDelegate>
@end

@implementation HJWebViewSchemeLoader {
    NSMapTable<id<WKURLSchemeTask>, NSURLSessionTask *> *_tasks;
    NSMutableDictionary<NSNumber *, id<WKURLSchemeTask>> *_schemeTasks;     // by the identifier of the session task
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _tasks = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                     valueOptions:NSPointerFunctionsStrongMemory];
        _schemeTasks = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)start:(id<WKURLSchemeTask>)schemeTask in:(NSURLSession *)session {
    NSURLSessionDataTask *task = [session dataTaskWithRequest:schemeTask.request];
    [_tasks setObject:task forKey:schemeTask];
    _schemeTasks[@(task.taskIdentifier)] = schemeTask;
    [task resume];
}

/// WebKit throws an exception if a task is used after this
- (void)stop:(id<WKURLSchemeTask>)schemeTask {
    NSURLSessionTask *task = [_tasks objectForKey:schemeTask];
    if (!task) return;
    [_tasks removeObjectForKey:schemeTask];
    [_schemeTasks removeObjectForKey:@(task.taskIdentifier)];
    [task cancel];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    NSString *originalScheme = task.originalRequest.URL.scheme.lowercaseString;
    NSString *targetScheme = request.URL.scheme.lowercaseString;
    // Refuse cross-scheme redirects (especially to http/https) to prevent custom-scheme origin bypass.
    if (originalScheme.length == 0 || ![originalScheme isEqualToString:targetScheme]) {
        completionHandler(nil);
        return;
    }
    completionHandler(request);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    [_schemeTasks[@(dataTask.taskIdentifier)] didReceiveResponse:response];
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    [_schemeTasks[@(dataTask.taskIdentifier)] didReceiveData:data];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    id<WKURLSchemeTask> schemeTask = _schemeTasks[@(task.taskIdentifier)];
    if (!schemeTask) return;    // stopped
    [_schemeTasks removeObjectForKey:@(task.taskIdentifier)];
    [_tasks removeObjectForKey:schemeTask];
    if (!error && !task.response) error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorBadServerResponse userInfo:nil];
    if (error) {
        [schemeTask didFailWithError:error];
    } else {
        [schemeTask didFinish];
    }
}

@end

@interface HJWebViewSchemeHandler : NSObject <WKURLSchemeHandler>
- (instancetype)initWithProtocolClass:(Class)protocolClass;
@end

@implementation HJWebViewSchemeHandler {
    NSURLSession *_session;
    HJWebViewSchemeLoader *_loader;
}

- (instancetype)initWithProtocolClass:(Class)protocolClass {
    self = [super init];
    if (self) {
        [HJProtocolManager sharedManager];
        NSURLSessionConfiguration *configuration = [HJProtocolManager configurationWithProtocol:protocolClass];
        _loader = [HJWebViewSchemeLoader new];
        _session = [NSURLSession sessionWithConfiguration:configuration delegate:_loader delegateQueue:NSOperationQueue.mainQueue];
    }
    return self;
}

- (void)dealloc {
    [_session invalidateAndCancel];
}

- (void)webView:(WKWebView *)webView startURLSchemeTask:(id<WKURLSchemeTask>)schemeTask {
    [_loader start:schemeTask in:_session];
}

- (void)webView:(WKWebView *)webView stopURLSchemeTask:(id<WKURLSchemeTask>)schemeTask {
    [_loader stop:schemeTask];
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
