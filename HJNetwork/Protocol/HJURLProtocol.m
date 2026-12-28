//
//  HJURLProtocol.m
//  HJNetwork
//
//  Created by navy on 2022/5/27.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJURLProtocol.h"
#import "HJURLProtocolPrivate.h"
#import "HJNetworkCommon.h"
#import "HJDNSCookieIsolation.h"
#import "HJNetworkConfigPrivate.h"
#import "HJCanonicalRequest.h"
#import "HJCacheStoragePolicy.h"
#import "HJURLSessionDemux.h"
#import "HJCustomScheme.h"
#import <time.h>

/// Stands still while the device sleeps, or a body that waited then would have timed out when it wakes up
static NSTimeInterval HJProtocolNow(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / (NSTimeInterval)NSEC_PER_SEC;
}

typedef void (^HJChallengeCompletionHandler)(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential * credential);

@interface HJURLProtocol () <NSURLSessionDataDelegate>

@property (atomic, strong, readwrite) NSThread *clientThread;   ///< The thread on which we should call the client.
@property (atomic, copy,   readwrite) NSArray *modes;
@property (atomic, assign, readwrite) NSTimeInterval startTime; ///< The start time of the request; written by client thread only; read by any thread.
@property (atomic, strong, readwrite) NSURLSessionDataTask *task;   ///< The NSURLSession task for that request; client thread only.
@property (atomic, strong, readwrite) NSURLAuthenticationChallenge *pendingChallenge;
@property (atomic, copy,   readwrite) HJChallengeCompletionHandler pendingChallengeCompletionHandler; ///< The completion handler that matches pendingChallenge; client thread only.
@property (atomic, assign, readwrite) BOOL loadingStopped; ///< -stopLoading was called; written by client thread only; read by any thread.
@property (atomic, copy,   readwrite) NSURLRequest *bodyRequest; ///< The request once its body was read into memory.
@property (atomic, assign, readwrite) NSTimeInterval bodyTimeout; ///< Of the request whose body is read; client thread only.
@property (atomic, assign, readwrite) NSTimeInterval bodyProgressTime; ///< When the stream of the body delivered data for the last time.
@property (atomic, strong, readwrite) NSURLRequest *redirectedClientRequest; ///< That of the client's task when it was told about a redirect; client thread only.
@property (atomic, assign, readwrite) BOOL ended; ///< The client was told the result before the task was cancelled; client thread only.

@end


@implementation HJURLProtocol

#pragma mark * Subclass specific additions

/*! The values shared by all subclasses.  They are protected by @synchronized on HJURLProtocol.
 */
static id<HJURLProtocolDelegate> sDelegate;
static id<HJURLProtocolDelegate> sDefaultDelegate;
static NSURLSessionConfiguration *sSessionConfig;
static NSDictionary *sRequestHeaderField;
static NSMutableDictionary<NSString *, HJURLSessionDemux *> *sDemuxByClass;

+ (void)registerProtocol {
    [NSURLProtocol registerClass:self];
}

+ (void)unregisterProtocol {
    [NSURLProtocol unregisterClass:self];
}

+ (void)setDelegate:(id<HJURLProtocolDelegate>)newValue {
    // Not self: subclasses share the values, so they need the same lock
    @synchronized ([HJURLProtocol class]) {
        sDelegate = newValue;
    }
}

+ (void)setDefaultDelegate:(id<HJURLProtocolDelegate>)delegate {
    @synchronized ([HJURLProtocol class]) {
        sDefaultDelegate = delegate;
    }
}

+ (void)setSessionConfiguration:(NSURLSessionConfiguration *)config {
    @synchronized ([HJURLProtocol class]) {
        if (!sSessionConfig && !config) return;
        sSessionConfig = [config copy];
        // The running tasks go on, the next one gets a session with the new configuration
        for (HJURLSessionDemux *demux in sDemuxByClass.allValues) {
            [demux.session finishTasksAndInvalidate];
        }
        [sDemuxByClass removeAllObjects];
    }
}

+ (void)setRequestHeaderField:(NSDictionary *)field {
    @synchronized ([HJURLProtocol class]) {
        sRequestHeaderField = [field copy];
    }
}

+ (id<HJURLProtocolDelegate>)delegate {
    @synchronized ([HJURLProtocol class]) {
        return sDelegate ?: sDefaultDelegate;
    }
}

+ (NSURLSessionConfiguration *)sessionConfiguration {
    @synchronized ([HJURLProtocol class]) {
        return [sSessionConfig copy];
    }
}

+ (NSDictionary *)requestHeaderField {
    @synchronized ([HJURLProtocol class]) {
        return sRequestHeaderField;
    }
}

+ (void)registerCustomScheme:(NSString *)scheme selector:(SEL)selector {
    [HJCustomScheme registerScheme:scheme selector:selector];
}

+ (void)unregisterCustomScheme:(NSString *)scheme {
    [HJCustomScheme unregisterScheme:scheme];
}

/*! Creates a task in the session used by all the protocol instances.
 *  \details There is a single NSURLSession, with a session delegate that routes its callbacks
 *  to the correct protocol instance on the correct thread in the correct modes.  It's created on
 *  demand and replaced when the configuration changes.  Can be called on any thread.
 */
+ (NSURLSessionDataTask *)dataTaskWithRequest:(NSURLRequest *)request delegate:(id<NSURLSessionDataDelegate>)delegate modes:(NSArray *)modes {
    // Creating the task belongs under the lock: an invalidated session throws
    @synchronized ([HJURLProtocol class]) {
        if (!sDemuxByClass) sDemuxByClass = [NSMutableDictionary dictionary];
        NSString *key = NSStringFromClass(self);
        HJURLSessionDemux *demux = sDemuxByClass[key];
        if (!demux) {
            NSURLSessionConfiguration *config = [sSessionConfig copy] ?: [NSURLSessionConfiguration defaultSessionConfiguration];
            NSMutableArray *classes = [NSMutableArray arrayWithArray:config.protocolClasses];
            [classes removeObject:self];
            // You have to explicitly configure the session to use your own protocol subclass here otherwise you don't see redirects <rdar://problem/17384498>.
            [classes insertObject:self atIndex:0];
            config.protocolClasses = classes;
            demux = [[HJURLSessionDemux alloc] initWithConfiguration:config];
            sDemuxByClass[key] = demux;
        }
        NSURLRequest *wireRequest = request;
        if (HJDNSCookieLogicalURLForRequest(request)) {
            NSMutableURLRequest *mutableRequest = [request mutableCopy];
            HJDNSCookieInjectForMarkedRequest(mutableRequest, demux.configuration);
            wireRequest = mutableRequest;
        }
        NSURLSessionDataTask *task = [demux dataTaskWithRequest:wireRequest delegate:delegate modes:modes];
        HJDNSCookieAttachToTask(task, wireRequest);
        return task;
    }
}

/*! Called by by both class code and instance code to log various bits of information. Can be called on any thread.
 *  \param protocol The protocol instance; nil if it's the class doing the logging.
 *  \param format A standard NSString-style format string; will not be nil.
 */
+ (void)HJURLProtocol:(HJURLProtocol *)protocol logWithFormat:(NSString *)format, ... NS_FORMAT_FUNCTION(2, 3) {
    // All internal logging calls this routine, which routes the log message to the delegate.
    // protocol may be nil
    id<HJURLProtocolDelegate> strongDelegate = [self delegate];
    if ([strongDelegate respondsToSelector:@selector(HJURLProtocol:logWithFormat:arguments:)]) {
        va_list arguments;
        va_start(arguments, format);
        [strongDelegate HJURLProtocol:protocol logWithFormat:format arguments:arguments];
        va_end(arguments);
    }
}

#pragma mark * NSURLProtocol overrides

/*! Used to mark our recursive requests so that we don't try to handle them (and thereby suffer an infinite recursive death).
 */
static NSString * kOurRecursiveRequestFlagProperty = @"com.apple.dts.HJURLProtocol";
static NSString * kOurCustomSchemeFlagProperty = @"com.apple.domain.HJURLProtocol";
/*! What the DNS has replaced: a dictionary with the keys below. The app can copy the canonical request, it is the currentRequest of
 *  its task, and change it. So it says what it belongs to, see +requestWithoutOldProperties:.
 */
static NSString * kOurDNSProperty = @"com.hj.dns.HJURLProtocol";
static NSString * kOurDNSLogicalURL = @"logical";   ///< The original URL
static NSString * kOurDNSNodeURL = @"node";         ///< The URL that replaced it
static NSString * kOurDNSNodeHost = @"nodeHost";     ///< The host of the node, missing if it has none
static NSString * kOurDNSHostHeader = @"header";    ///< The Host header of the canonical request
static NSString * kOurDNSAddedHost = @"added";      ///< Whether that is from the node, not from the app
static NSString * kOurDNSAppHost = @"app";          ///< The Host header the app has set, missing if it has not
/*! For a redirect that keeps the Host header of the app: its URL and that header. The answer must not be cached for the URL, other
 *  requests that are redirected there have another Host header.
 */
static NSString * kOurKeptHostProperty = @"com.hj.keptHost.HJURLProtocol";
/*! Set by +canonicalRequestForRequest:.
 */
static NSString * kOurCanonicalProperty = @"com.hj.canonical.HJURLProtocol";
/*! The timeout of a request with a body, before it was replaced for the system.
 */
static NSString * kOurTimeoutProperty = @"com.hj.timeout.HJURLProtocol";
static const NSTimeInterval kOurLongTimeout = 7 * 24 * 60 * 60;
/*! How long the client has to follow a redirect before it gets an error, see -failRefusedRedirect. A client without a task, such as a
 *  web view, does not show whether it has followed, and that takes as long as the main thread is busy.
 */
static const NSTimeInterval kOurRedirectDelay = 0.1;
static const NSTimeInterval kOurLongRedirectDelay = 3;

+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    // Check the basics.  This routine is extremely defensive because experience has shown that
    // it can be called with some very odd requests <rdar://problem/15197355>.
    
    NSURL *url;
    NSString *scheme;
    
    BOOL shouldAccept = (request != nil);
    if (shouldAccept) {
        url = [request URL];
        shouldAccept = (url != nil);
    }
    if (!shouldAccept) {
        [self HJURLProtocol:nil logWithFormat:@"decline request (malformed)"];
    }
    
    // Decline our recursive requests.
    if (shouldAccept) {
        shouldAccept = ([self propertyForKey:kOurRecursiveRequestFlagProperty inRequest:request] == nil);
        if (!shouldAccept) {
            [self HJURLProtocol:nil logWithFormat:@"decline request %@ (recursive)", url];
        }
    }
    
    // Get the scheme.
    if (shouldAccept) {
        scheme = [[url scheme] lowercaseString];
        shouldAccept = (scheme != nil);
        
        if (!shouldAccept) {
            [self HJURLProtocol:nil logWithFormat:@"decline request %@ (no scheme)", url];
        }
    }
    
    // Look for "http" , "https" or custom scheme.
    // Flip either or both of the following to YESes to control which schemes go through this custom
    // NSURLProtocol subclass.
    if (shouldAccept) {
        shouldAccept = ([scheme isEqual:@"http"] || [scheme isEqual:@"https"] || [HJCustomScheme containsScheme:[url absoluteString]]);
        if (!shouldAccept) {
            [self HJURLProtocol:nil logWithFormat:@"decline request %@ (scheme mismatch)", url];
        } else {
            [self HJURLProtocol:nil logWithFormat:@"accept request %@", url];
        }
    }
    
    return shouldAccept;
}

/// Whether only the user name of the original URL names the domain, as in http://a.test@1.2.3.4/path. The URL of the node does not
/// have it, so the DNS can't find the domain again.
static BOOL HJIsDomainInUserName(NSDictionary *dns) {
    NSURL *logicalURL = [NSURL URLWithString:dns[kOurDNSLogicalURL]];
    return HJNetworkIsDomainInUserName(logicalURL, dns[kOurDNSNodeHost]) &&
           HJNetworkIsSameServer(logicalURL, [NSURL URLWithString:dns[kOurDNSNodeURL]]);
}

/// Whether a redirect stays on the server that the Host header of the app was set for: that of the original URL, or its node
static BOOL HJIsRedirectOnSameServer(NSURL *URL, NSDictionary *dns) {
    NSURL *logicalURL = [NSURL URLWithString:dns[kOurDNSLogicalURL]];
    if (!HJNetworkIsSameServer(URL, logicalURL) && !HJNetworkIsSameServer(URL, [NSURL URLWithString:dns[kOurDNSNodeURL]])) return NO;
    // With an address the user name is a domain, http://b.test@1.2.3.4/path. It has to be the one that was asked for.
    if (URL.user.length == 0 || URL.password || !HJNetworkIsIPAddress(URL.host)) return YES;
    if (!HJNetworkIsIPAddress(logicalURL.host)) return HJNetworkIsDomainInUserName(URL, logicalURL.host);
    return !logicalURL.password && HJNetworkIsDomainInUserName(URL, logicalURL.user);
}

/// The canonical request gets here again, from the system or as a copy the app has changed. What was derived from another URL must
/// not be used for this one.
+ (NSURLRequest *)requestWithoutOldProperties:(NSURLRequest *)request {
    // After a redirect it has only the property of the DNS
    if ([self propertyForKey:kOurCanonicalProperty inRequest:request] == nil && [self propertyForKey:kOurDNSProperty inRequest:request] == nil) return request;
    
    NSMutableURLRequest *result = [request mutableCopy];
    NSNumber *timeout = [self propertyForKey:kOurTimeoutProperty inRequest:request];
    if (timeout) {
        if (result.timeoutInterval == kOurLongTimeout) result.timeoutInterval = timeout.doubleValue;
        [self removePropertyForKey:kOurTimeoutProperty inRequest:result];
    }
    
    NSDictionary *dns = [self propertyForKey:kOurDNSProperty inRequest:request];
    if (!dns) {
        // Found again if the URL still has one
        [self removePropertyForKey:kOurCustomSchemeFlagProperty inRequest:result];
        return result;
    }
    NSURL *nodeURL = [NSURL URLWithString:dns[kOurDNSNodeURL]], *logicalURL = [NSURL URLWithString:dns[kOurDNSLogicalURL]];
    NSString *host = [request valueForHTTPHeaderField:@"Host"], *oldHost = dns[kOurDNSHostHeader];
    BOOL isSameURL = [request.URL.absoluteString isEqualToString:nodeURL.absoluteString];
    BOOL isSameHost = host == oldHost || [host isEqualToString:oldHost ?: @""];
    
    // The Cookie header is that of the app, those of the storage are added later. The next mark takes it as it is now.
    if (HJDNSCookieLogicalURLForRequest(request)) {
        NSString *cookie = [request valueForHTTPHeaderField:@"Cookie"];
        HJDNSCookieRestoreRequestForClientRedirect(result, request);
        [result setValue:cookie forHTTPHeaderField:@"Cookie"];
    }
    
    // Another page of the same node still belongs to the domain, unless the app asks for another one with its Host header
    BOOL isOtherPage = HJNetworkIsSameServer(request.URL, nodeURL) &&
                       (!HJNetworkIsSameServer(logicalURL, nodeURL) || (HJIsDomainInUserName(dns) && !request.URL.user));
    if (isSameHost && (isSameURL || isOtherPage)) {
        if (!isSameURL) {
            NSURLComponents *logical = [NSURLComponents componentsWithURL:logicalURL resolvingAgainstBaseURL:YES];
            NSURLComponents *current = [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:YES];
            logical.percentEncodedPath = current.percentEncodedPath;
            logical.percentEncodedQuery = current.percentEncodedQuery;
            logical.percentEncodedFragment = current.percentEncodedFragment;
            logicalURL = logical.URL;
            NSMutableDictionary *next = [dns mutableCopy];
            next[kOurDNSLogicalURL] = logicalURL.absoluteString;
            next[kOurDNSNodeURL] = request.URL.absoluteString;
            [self setProperty:next forKey:kOurDNSProperty inRequest:result];
        }
        HJDNSCookieMarkRequest(result, logicalURL);
        return result;
    }
    
    // A new request, so the DNS is asked for it
    [self removePropertyForKey:kOurDNSProperty inRequest:result];
    [self removePropertyForKey:kOurCustomSchemeFlagProperty inRequest:result];
    if ([dns[kOurDNSAddedHost] boolValue] && isSameHost) [result setValue:nil forHTTPHeaderField:@"Host"];
    return result;
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request {
    // can be called on any thread
    // Canonicalising a request is quite complex, so all the heavy lifting has
    // been shuffled off to a separate module.
    // The body is not read here: the system waits for this method, and so do the other requests of the session.
    NSURLRequest *result = HJCanonicalRequestForRequest([self requestWithoutOldProperties:request]);
    NSMutableURLRequest *newRequest = result.mutableCopy;
    
    // DNS
    HJDNSNode *node = nil;
    NSMutableDictionary *dns = nil;
    BOOL addsHost = NO;
    id<HJURLProtocolDelegate> strongeDelegate = [[self class] delegate];
    // Only once: the second time the host would be the IP address, and replace the real one in the Host header
    if ([self propertyForKey:kOurDNSProperty inRequest:result] == nil &&
        [strongeDelegate respondsToSelector:@selector(HJURLProtocol:generateDNSNodeWithOriginalURL:)]) {
        node = [strongeDelegate HJURLProtocol:nil generateDNSNodeWithOriginalURL:result.URL];
    }
    if (node) {
        NSURL *url = HJNetworkURLOfNode(node);
        if (url) {
            newRequest.URL = url;
            addsHost = node.host.length > 0 && ![newRequest valueForHTTPHeaderField:@"Host"];
            if (addsHost) [newRequest setValue:node.host forHTTPHeaderField:@"host"];
            HJDNSCookieMarkRequest(newRequest, result.URL);
            
            dns = [NSMutableDictionary dictionary];
            dns[kOurDNSLogicalURL] = result.URL.absoluteString;
            dns[kOurDNSNodeURL] = url.absoluteString;
            dns[kOurDNSNodeHost] = node.host;
            dns[kOurDNSAppHost] = [result valueForHTTPHeaderField:@"Host"];
        }
    }
    
    // Custom Scheme
    HJSchemeItem *item = [HJCustomScheme objectSchemeForKey:[[result URL] absoluteString]];
    if (item) {
        [NSURLProtocol setProperty:NSStringFromSelector(item.selector) forKey:kOurCustomSchemeFlagProperty inRequest:newRequest];
    }
    
    // The system does not learn from us that a body is being sent: it would end the request after the timeout, however
    // well that goes.  So it gets a long one, and the timeout is up to the session that sends the request.
    if (!item && (result.HTTPBody || result.HTTPBodyStream) && result.timeoutInterval > 0) {
        [self setProperty:@(result.timeoutInterval) forKey:kOurTimeoutProperty inRequest:newRequest];
        newRequest.timeoutInterval = kOurLongTimeout;
    }
    
    // Request Header Field
    NSDictionary *headers = [self requestHeaderField];
    [headers enumerateKeysAndObjectsUsingBlock:^(id  _Nonnull field, id  _Nonnull value, BOOL * _Nonnull stop) {
        if (![result valueForHTTPHeaderField:field]) {
            [newRequest setValue:value forHTTPHeaderField:field];
        }
    }];
    
    if (dns) {
        dns[kOurDNSHostHeader] = [newRequest valueForHTTPHeaderField:@"Host"];
        dns[kOurDNSAddedHost] = @(addsHost);
        [self setProperty:dns forKey:kOurDNSProperty inRequest:newRequest];
    }
    
    [self setProperty:@YES forKey:kOurCanonicalProperty inRequest:newRequest];
    [self HJURLProtocol:nil logWithFormat:@"canonicalized %@ to %@", [request URL], [newRequest URL]];
    
    return [newRequest copy];
}

- (id)initWithRequest:(NSURLRequest *)request cachedResponse:(NSCachedURLResponse *)cachedResponse client:(id <NSURLProtocolClient>)client {
    // can be called on any thread
    self = [super initWithRequest:request cachedResponse:cachedResponse client:client];
    if (self != nil) {
        // All we do here is log the call.
        [[self class] HJURLProtocol:self logWithFormat:@"init for %@ from <%@ %p>", [request URL], [client class], client];
    }
    return self;
}

- (void)dealloc {
    // can be called on any thread
    [[self class] HJURLProtocol:self logWithFormat:@"dealloc"];
    // -stopLoading has done this already, unless the client never called it
    if (_pendingChallengeCompletionHandler) _pendingChallengeCompletionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
}

- (NSURLRequest *)request {
    return self.bodyRequest ?: [super request];
}

- (void)startLoading {
    // At this point we kick off the process of loading the URL via NSURLSession.
    // The thread that calls this method becomes the client thread.
    NSParameterAssert(self.clientThread == nil); // you can't call -startLoading twice
    NSParameterAssert(self.task == nil);
    
    // Calculate our effective run loop modes.  In some circumstances (yes I'm looking at
    // you UIWebView!) we can be called from a non-standard thread which then runs a
    // non-standard run loop mode waiting for the request to finish.  We detect this
    // non-standard mode and add it to the list of run loop modes we use when scheduling
    // our callbacks.  Exciting huh?
    //
    // For debugging purposes the non-standard mode is "WebCoreSynchronousLoaderRunLoopMode"
    // but it's better not to hard-code that here.
    NSParameterAssert(self.modes == nil);
    
    NSMutableArray *calculatedModes = [NSMutableArray array];
    [calculatedModes addObject:NSDefaultRunLoopMode];
    
    NSString *currentMode = [[NSRunLoop currentRunLoop] currentMode];
    if ((currentMode != nil) && ! [currentMode isEqual:NSDefaultRunLoopMode] ) {
        [calculatedModes addObject:currentMode];
    }
    
    self.modes = calculatedModes;
    
    // Create new request that's a clone of the request we were initialised with,
    // except that it has our 'recursive request flag' property set on it.
    NSURLRequest *request = [self request];
    // The app can have changed the request of the redirect
    NSString *keptHost = [request valueForHTTPHeaderField:@"Host"];
    if (!keptHost || ![[[self class] propertyForKey:kOurKeptHostProperty inRequest:request] isEqual:@[request.URL.absoluteString ?: @"", keptHost]]) keptHost = nil;
    if ([[self class] propertyForKey:kOurCanonicalProperty inRequest:request] == nil) {
        // The system does not ask for the canonical request after a redirect
        request = [[self class] canonicalRequestForRequest:request];
    }
    NSMutableURLRequest *recursiveRequest = [request mutableCopy];
    
    NSDictionary *dns = [[self class] propertyForKey:kOurDNSProperty inRequest:request];
    NSURL *logicalURL = dns ? [NSURL URLWithString:dns[kOurDNSLogicalURL]] : keptHost ? request.URL : nil;
    if (logicalURL && !HJNetworkCanUseNode(request.cachePolicy, [[self class] sessionConfiguration])) {
        // Nothing is sent, and what the cache has for the URL of the node can belong to another domain
        recursiveRequest.URL = logicalURL;
    } else if (logicalURL) {
        HJNetworkIsolateURLCache(recursiveRequest, logicalURL, request.URL, keptHost ?: dns[kOurDNSNodeHost]);
    }
    
    NSNumber *timeout = [[self class] propertyForKey:kOurTimeoutProperty inRequest:request];
    if (timeout) {
        recursiveRequest.timeoutInterval = timeout.doubleValue;
        [[self class] removePropertyForKey:kOurTimeoutProperty inRequest:recursiveRequest];
    }
    
    [[self class] setProperty:@YES forKey:kOurRecursiveRequestFlagProperty inRequest:recursiveRequest];
    
    self.startTime = [NSDate timeIntervalSinceReferenceDate];
    if (currentMode == nil) {
        [[self class] HJURLProtocol:self logWithFormat:@"start %@", [recursiveRequest URL]];
    } else {
        [[self class] HJURLProtocol:self logWithFormat:@"start %@ (mode %@)", [recursiveRequest URL], currentMode];
    }
    
    // Latch the thread we were called on, primarily for debugging purposes.
    self.clientThread = [NSThread currentThread];
    
    if (HJShouldReadBodyOfRequest(recursiveRequest)) {
        [self readBodyOfRequest:recursiveRequest];
    } else {
        [self startRequest:recursiveRequest];
    }
}

/// The stream can take any time to deliver its data, so it is not read on the client thread, which the session uses for
/// other requests too. The queue is its own as well: streams that wait must not use up the threads of a shared one.
- (void)readBodyOfRequest:(NSMutableURLRequest *)request {
    NSInputStream *stream = request.HTTPBodyStream;
    self.bodyProgressTime = HJProtocolNow();
    self.bodyTimeout = request.timeoutInterval;
    if (self.bodyTimeout > 0) [self checkBodyProgress];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_queue_create("com.hj.protocol.body", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INITIATED, 0)), ^{
        NSData *body = HJReadBodyStream(stream, ^BOOL {
            HJURLProtocol *protocol = weakSelf;
            return !protocol || protocol.loadingStopped;
        }, ^{
            weakSelf.bodyProgressTime = HJProtocolNow();
        });
        HJURLProtocol *protocol = weakSelf;
        if (!protocol || protocol.loadingStopped) return;
        [protocol performOnThread:protocol.clientThread modes:protocol.modes block:^{
            if (protocol.loadingStopped) return;
            [protocol stopCheckingBodyProgress];
            // If it can't be read, the request keeps the stream and fails, instead of sending a part of the body
            if (body) {
                request.HTTPBody = body;
                NSMutableURLRequest *bodyRequest = [protocol.request mutableCopy];
                bodyRequest.HTTPBody = body;
                protocol.bodyRequest = bodyRequest;
            } else if (![NSURLProtocol propertyForKey:kOurCustomSchemeFlagProperty inRequest:request]) {
                [protocol failWithExhaustedStream];
                return;
            }
            [protocol startRequest:request];
        }];
    });
}

/// Fails if the stream delivers nothing for this long, like a session does while it sends a body
- (void)checkBodyProgress {
    NSTimeInterval rest = self.bodyProgressTime + self.bodyTimeout - HJProtocolNow();
    if (rest > 0) {
        [self performSelector:_cmd withObject:nil afterDelay:rest inModes:self.modes];
        return;
    }
    self.loadingStopped = YES;  // the thread that reads the stream closes it
    [[self client] URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil]];
}

- (void)stopCheckingBodyProgress {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(checkBodyProgress) object:nil];
}

- (void)startRequest:(NSURLRequest *)recursiveRequest {
    NSString *name = [NSURLProtocol propertyForKey:kOurCustomSchemeFlagProperty inRequest:recursiveRequest];
    SEL selector = name ? NSSelectorFromString(name) : NULL;
    if (selector && [self respondsToSelector:selector]) {
        // Custom Scheme Selector
        ((void (*)(id, SEL))[self methodForSelector:selector])(self, selector);
    } else {
        // Once everything is ready to go, create a data task with the new request.
        self.task = [[self class] dataTaskWithRequest:recursiveRequest delegate:self modes:self.modes];
        [self.task resume];
    }
}

- (void)stopLoading {
    // The implementation just cancels the current load (if it's still running).
    [[self class] HJURLProtocol:self logWithFormat:@"stop (elapsed %.1f)", [NSDate timeIntervalSinceReferenceDate] - self.startTime];
    
    // Check that we're being stopped on the same thread that we were started
    // on.  Without this invariant things are going to go badly (for example,
    // run loop sources that got attached during -startLoading may not get
    // detached here).
    //
    // I originally had code here to bounce over to the client thread but that
    // actually gets complex when you consider run loop modes, so I've nixed it.
    // Rather, I rely on our client calling us on the right thread, which is what
    // the following assert is about.
    NSParameterAssert([NSThread currentThread] == self.clientThread);
    
    self.loadingStopped = YES;  // the thread that reads the body closes the stream: it can be in the middle of a read
    [self stopCheckingBodyProgress];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(failRefusedRedirect) object:nil];
    [self cancelPendingChallenge];
    if (self.task != nil) {
        [self.task cancel];
        self.task = nil;
        // The following ends up calling -URLSession:task:didCompleteWithError: with NSURLErrorDomain / NSURLErrorCancelled,
        // which specificallys traps and ignores the error.
    }
    // Don't nil out self.modes; see property declaration comments for a a discussion of this.
}

#pragma mark * Authentication challenge handling

/*! Performs the block on the specified thread in one of specified modes.
 *  \param thread The thread to target; nil implies the main thread.
 *  \param modes The modes to target; nil or an empty array gets you the default run loop mode.
 *  \param block The block to run.
 */
- (void)performOnThread:(NSThread *)thread modes:(NSArray *)modes block:(dispatch_block_t)block {
    NSParameterAssert(block != nil);
    
    if (thread == nil) {
        thread = [NSThread mainThread];
    }
    if ([modes count] == 0) {
        modes = @[ NSDefaultRunLoopMode ];
    }
    [self performSelector:@selector(onThreadPerformBlock:) onThread:thread withObject:[block copy] waitUntilDone:NO modes:modes];
}

/*! A helper method used by -performOnThread:modes:block:. Runs in the specified context
 *  and simply calls the block.
 *  \param block The block to run.
 */
- (void)onThreadPerformBlock:(dispatch_block_t)block {
    NSParameterAssert(block != nil);
    block();
}

/*! Called by our NSURLSession delegate callback to pass the challenge to our delegate.
 *  \description This simply passes the challenge over to the main thread.
 *  We do this so that all accesses to pendingChallenge are done from the main thread,
 *  which avoids the need for extra synchronisation.
 *
 *  By the time this runes, the NSURLSession delegate callback has already confirmed with
 *  the delegate that it wants the challenge.
 *
 *  Note that we use the default run loop mode here, not the common modes.  We don't want
 *  an authorisation dialog showing up on top of an active menu (-:
 *
 *  Also, we implement our own 'perform block' infrastructure because Cocoa doesn't have
 *  one <rdar://problem/17232344> and CFRunLoopPerformBlock is inadequate for the
 *  return case (where we need to pass in an array of modes; CFRunLoopPerformBlock only takes
 *  one mode).
 *  \param challenge The authentication challenge to process; must not be nil.
 *  \param completionHandler The associated completion handler; must not be nil.
 */
- (void)didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
                                  session:(NSURLSession *)session
                                     task:(NSURLSessionTask *)task
                        completionHandler:(HJChallengeCompletionHandler)completionHandler {
    NSParameterAssert(challenge != nil);
    NSParameterAssert(completionHandler != nil);
    NSParameterAssert([NSThread currentThread] == self.clientThread);
    
    if (self.loadingStopped || self.ended) {
        completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
        return;
    }
    
    [[self class] HJURLProtocol:self logWithFormat:@"challenge %@ received", [[challenge protectionSpace] authenticationMethod]];
    
    if (self.pendingChallenge != nil) {
        [[self class] HJURLProtocol:self logWithFormat:@"challenge %@ cancelled; other challenge pending", [[challenge protectionSpace] authenticationMethod]];
        completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
    } else {
        id<HJURLProtocolDelegate> strongDelegate = [[self class] delegate];
        
        if (![strongDelegate respondsToSelector:@selector(HJURLProtocol:session:task:didReceiveChallenge:completionHandler:)]) {
            [[self class] HJURLProtocol:self logWithFormat:@"challenge %@ cancelled; no delegate method", [[challenge protectionSpace] authenticationMethod]];
            completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
        } else {
            self.pendingChallenge = challenge;
            self.pendingChallengeCompletionHandler = completionHandler;
            
            [[self class] HJURLProtocol:self logWithFormat:@"challenge %@ passed to delegate", [[challenge protectionSpace] authenticationMethod]];
            [strongDelegate HJURLProtocol:self
                                  session:session
                                     task:task
                      didReceiveChallenge:self.pendingChallenge
                        completionHandler:^(NSURLSessionAuthChallengeDisposition disposition, NSURLCredential *credential) {
                [self resolveAuthenticationChallenge:challenge disposition:disposition credential:credential];
            }];
        }
    }
}

/*! Cancels an authentication challenge that /has/ made it to the pending challenge state.
 *  \details Called synchronously on the client thread by -stopLoading.
 */
- (void)cancelPendingChallenge {
    NSParameterAssert([NSThread currentThread] == self.clientThread);
    
    if (self.pendingChallenge == nil) return;
    
    id<HJURLProtocolDelegate> strongDelegate = [[self class] delegate];
    NSURLAuthenticationChallenge *challenge = self.pendingChallenge;
    HJChallengeCompletionHandler completionHandler = self.pendingChallengeCompletionHandler;
    self.pendingChallenge = nil;
    self.pendingChallengeCompletionHandler = nil;
    completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
    
    if ([strongDelegate respondsToSelector:@selector(HJURLProtocol:didCancelChallenge:)]) {
        [[self class] HJURLProtocol:self logWithFormat:@"challenge %@ cancellation passed to delegate", [[challenge protectionSpace] authenticationMethod]];
        [strongDelegate HJURLProtocol:self didCancelChallenge:challenge];
    } else {
        [[self class] HJURLProtocol:self logWithFormat:@"challenge %@ cancelled; no delegate method", [[challenge protectionSpace] authenticationMethod]];
    }
}

- (void)resolveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
                           disposition:(NSURLSessionAuthChallengeDisposition)disposition
                            credential:(NSURLCredential *)credential {
    dispatch_block_t resolve = ^{
        if (self.pendingChallenge == nil || challenge != self.pendingChallenge) {
            // Answered twice, or the load was stopped in the meantime.
            [[self class] HJURLProtocol:self logWithFormat:@"challenge resolution ignored (%@ / %@)", challenge, self.pendingChallenge];
            return;
        }
        HJChallengeCompletionHandler completionHandler = self.pendingChallengeCompletionHandler;
        self.pendingChallenge = nil;
        self.pendingChallengeCompletionHandler = nil;
        
        if (credential == nil) {
            [[self class] HJURLProtocol:self logWithFormat:@"challenge %@ resolved without credential", [[challenge protectionSpace] authenticationMethod]];
        } else {
            [[self class] HJURLProtocol:self logWithFormat:@"challenge %@ resolved with <%@ %p>", [[challenge protectionSpace] authenticationMethod], [credential class], credential];
        }
        completionHandler(disposition, credential);
    };
    if ([NSThread currentThread] == self.clientThread) {
        resolve();
    } else {
        // Over to the client thread, so that the pending challenge is used on that thread only.
        [self performOnThread:self.clientThread modes:self.modes block:resolve];
    }
}

#pragma mark * NSURLSession delegate callbacks

/// Whether a redirect to the node names another domain with its user name, http://b.test@1.2.3.4/path. That can be an account as well:
/// it is a domain if it looks like one, and if the DNS takes it for one.
+ (BOOL)isURL:(NSURL *)URL ofAnotherDomainThan:(NSURL *)originalURL {
    if (URL.user.length == 0 || URL.password || !HJNetworkIsIPAddress(URL.host) || HJNetworkIsIPAddress(originalURL.host)) return NO;
    if (HJNetworkIsDomainInUserName(URL, originalURL.host)) return NO;
    NSURLComponents *name = [NSURLComponents componentsWithString:[@"http://" stringByAppendingString:URL.user.stringByRemovingPercentEncoding ?: @""]];
    if (![name.host containsString:@"."] || HJNetworkIsIPAddress(name.host) || name.user || name.path.length || name.query || name.fragment) return NO;

    id<HJURLProtocolDelegate> delegate = [self delegate];
    if (![delegate respondsToSelector:@selector(HJURLProtocol:generateDNSNodeWithOriginalURL:)]) return NO;
    return HJNetworkIsDomainInUserName(URL, [delegate HJURLProtocol:nil generateDNSNodeWithOriginalURL:URL].host);
}

/*! The DNS is asked again for the new request.  A relative redirect leads to the IP address of the old one,
 *  so put the domain back; the Host header must not be sent to another host. That of the app stays for the same server, as
 *  without DNS. If the URL can't name the domain, the request keeps the Host header and what belongs to it.
 */
- (void)undoDNSInRedirectRequest:(NSMutableURLRequest *)redirectRequest from:(NSURLRequest *)request {
    HJDNSCookieRestoreRequestForClientRedirect(redirectRequest, request);
    HJNetworkRestoreURLCache(redirectRequest);
    [[self class] removePropertyForKey:kOurKeptHostProperty inRequest:redirectRequest];
    NSDictionary *dns = [[self class] propertyForKey:kOurDNSProperty inRequest:request];
    NSString *keptHost = [[[self class] propertyForKey:kOurKeptHostProperty inRequest:request] lastObject];
    if (!dns && keptHost && [keptHost isEqualToString:[request valueForHTTPHeaderField:@"Host"] ?: @""]) {
        // The DNS had no node this time, but the header must not get to another server either
        NSString *address = request.URL.absoluteString;
        dns = @{ kOurDNSLogicalURL: address, kOurDNSNodeURL: address, kOurDNSAppHost: keptHost };
    }
    if (!dns) return;
    NSURLComponents *original = [NSURLComponents componentsWithString:dns[kOurDNSLogicalURL]];
    
    [[self class] removePropertyForKey:kOurDNSProperty inRequest:redirectRequest];
    NSString *appHost = HJIsRedirectOnSameServer(redirectRequest.URL, dns) ? dns[kOurDNSAppHost] : nil;
    [redirectRequest setValue:appHost forHTTPHeaderField:@"Host"];
    
    NSURLComponents *components = [NSURLComponents componentsWithURL:redirectRequest.URL resolvingAgainstBaseURL:YES];
    if (original.percentEncodedHost && HJNetworkIsSameServer(redirectRequest.URL, request.URL) &&
        ![[self class] isURL:redirectRequest.URL ofAnotherDomainThan:original.URL]) {
        components.percentEncodedHost = original.percentEncodedHost;
        components.port = original.port;
        redirectRequest.URL = components.URL;
        
        // Another user name in the Location can be another domain, http://b.test@1.2.3.4/path
        if (HJIsDomainInUserName(dns) && !components.user) {
            NSMutableDictionary *next = [dns mutableCopy];
            next[kOurDNSNodeURL] = components.string;
            components.percentEncodedUser = original.percentEncodedUser;
            next[kOurDNSLogicalURL] = components.string;
            [[self class] setProperty:next forKey:kOurDNSProperty inRequest:redirectRequest];
            [redirectRequest setValue:dns[kOurDNSHostHeader] forHTTPHeaderField:@"Host"];
        }
    }
    if (appHost) [[self class] setProperty:@[redirectRequest.URL.absoluteString ?: @"", appHost] forKey:kOurKeptHostProperty inRequest:redirectRequest];
}

/// The stream was sent already. Another request would wait for its body until the timeout.
- (void)failWithExhaustedStream {
    self.ended = YES;
    [self.task cancel];
    [[self client] URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain
                                                                         code:NSURLErrorRequestBodyStreamExhausted
                                                                     userInfo:nil]];
}

/// For example after a login. Not called for a body that was read into memory.
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task needNewBodyStream:(void (^)(NSInputStream *))completionHandler {
    completionHandler(nil);
    if (self.loadingStopped || self.task == nil || self.ended) return;  // stopped, or already reported
    [self failWithExhaustedStream];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)newRequest
 completionHandler:(void (^)(NSURLRequest *))completionHandler {
    
    if (self.loadingStopped || self.ended) {
        completionHandler(nil);
        return;
    }
    
    [[self class] HJURLProtocol:self logWithFormat:@"will redirect from %@ to %@", [response URL], [newRequest URL]];
    HJDNSCookieStoreResponseForTask(task, response, session.configuration);
    
    // The new request was copied from our old request, so it has our magic property.  We actually
    // have to remove that so that, when the client starts the new request, we see it.  If we
    // don't do this then we never see the new request and thus don't get a chance to change
    // its caching behaviour.
    //
    // We also cancel our current connection because the client is going to start a new request for
    // us anyway.
    NSMutableURLRequest *redirectRequest = [newRequest mutableCopy];
    [[self class] removePropertyForKey:kOurRecursiveRequestFlagProperty inRequest:redirectRequest];
    [[self class] removePropertyForKey:kOurCustomSchemeFlagProperty inRequest:redirectRequest];
    [[self class] removePropertyForKey:kOurCanonicalProperty inRequest:redirectRequest];
    [self undoDNSInRedirectRequest:redirectRequest from:task.originalRequest];
    
    // The new request has a stream in both cases
    if (redirectRequest.HTTPBodyStream && task.originalRequest.HTTPBody) {
        redirectRequest.HTTPBody = task.originalRequest.HTTPBody;
    } else if (redirectRequest.HTTPBodyStream) {
        [self failWithExhaustedStream];
        completionHandler(nil);
        return;
    }
    self.ended = YES;
    
    // Tell the client about the redirect. Its task gets another request when it follows.
    self.redirectedClientRequest = [super task].currentRequest;
    [[self client] URLProtocol:self wasRedirectedToRequest:redirectRequest redirectResponse:response];
    
    // Always answer NSURLSession's redirect completionHandler and stop our load.
    // The CFNetwork infrastructure will create a new NSURLProtocol instance to run the load of the redirect.
    completionHandler(nil);
    [self.task cancel];
    
    // The following ends up calling -URLSession:task:didCompleteWithError: with NSURLErrorDomain / NSURLErrorCancelled,
    // which is ignored because self.ended is YES.
    // If the client refuses the redirect, it waits for an error until the timeout. If it follows, it calls -stopLoading, and an error
    // that gets there before that would fail the request.
    if (self.loadingStopped) return;
    [self performSelector:@selector(failRefusedRedirect) withObject:nil
               afterDelay:self.redirectedClientRequest ? kOurRedirectDelay : kOurLongRedirectDelay inModes:self.modes];
}

/// While the client is still deciding, it keeps the error for the case that it refuses
- (void)failRefusedRedirect {
    // Followed, -stopLoading is on its way
    if (self.redirectedClientRequest && ![[super task].currentRequest isEqual:self.redirectedClientRequest]) return;
    [[self client] URLProtocol:self didFailWithError:[NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
 completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))completionHandler {
    
    if (self.loadingStopped || self.ended) {
        completionHandler(NSURLSessionAuthChallengeCancelAuthenticationChallenge, nil);
        return;
    }
    
    BOOL result = NO;
    id<HJURLProtocolDelegate> strongeDelegate = [[self class] delegate];
    if ([strongeDelegate respondsToSelector:@selector(HJURLProtocol:canAuthenticateAgainstProtectionSpace:)]) {
        result = [strongeDelegate HJURLProtocol:self canAuthenticateAgainstProtectionSpace:[challenge protectionSpace]]
              && [strongeDelegate respondsToSelector:@selector(HJURLProtocol:session:task:didReceiveChallenge:completionHandler:)];
    }
    
    // If the client wants the challenge, kick off that process.  If not, resolve it by doing the default thing.
    if (result) {
        [[self class] HJURLProtocol:self logWithFormat:@"challenge can authenticate %@", [[challenge protectionSpace] authenticationMethod]];
        [self didReceiveAuthenticationChallenge:challenge session:session task:task completionHandler:completionHandler];
    } else {
        [[self class] HJURLProtocol:self logWithFormat:@"challenge cannot authenticate %@", [[challenge protectionSpace] authenticationMethod]];
        completionHandler(NSURLSessionAuthChallengePerformDefaultHandling, nil);
    }
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    
    if (self.loadingStopped || self.ended) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    
    HJDNSCookieStoreResponseForTask(dataTask, response, session.configuration);
    
    // Pass the call on to our client.  The only tricky thing is that we have to decide on a
    // cache storage policy, which is based on the actual request we issued, not the request
    // we were given.
    NSURLCacheStoragePolicy cacheStoragePolicy;
    NSInteger statusCode;
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        cacheStoragePolicy = HJCacheStoragePolicyForRequestAndResponse(self.task.originalRequest, (NSHTTPURLResponse *)response);
        statusCode = [((NSHTTPURLResponse *) response) statusCode];
    } else {
        // For example a registered scheme that the system loads
        cacheStoragePolicy = NSURLCacheStorageNotAllowed;
        statusCode = 42;
    }
    
    [[self class] HJURLProtocol:self logWithFormat:@"received response %zd / %@ with cache storage policy %zu", (ssize_t) statusCode, [response URL], (size_t) cacheStoragePolicy];
    
    [[self client] URLProtocol:self didReceiveResponse:response cacheStoragePolicy:cacheStoragePolicy];
    
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    if (self.loadingStopped || self.ended) return;
    
    // Just pass the call on to our client.
    [[self class] HJURLProtocol:self logWithFormat:@"received %zu bytes of data", (size_t) [data length]];
    
    [[self client] URLProtocol:self didLoadData:data];
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
 willCacheResponse:(NSCachedURLResponse *)proposedResponse
 completionHandler:(void (^)(NSCachedURLResponse *))completionHandler {
    if (self.loadingStopped || self.ended) {
        completionHandler(nil);
        return;
    }
    
    // Only our own session, the client decides for itself. Both go by the URL of the node, but what the client has stored is
    // never used here.
    BOOL isIsolated = HJNetworkIsURLCacheIsolated(dataTask);
    [[self class] HJURLProtocol:self logWithFormat:isIsolated ? @"will not cache response of a DNS node" : @"will cache response"];
    
    completionHandler(isIsolated ? nil : proposedResponse);
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    // An NSURLSession delegate callback.  We pass this on to the client.
    if (self.loadingStopped || self.ended) return;
    
    // Just log and then, in most cases, pass the call on to our client.
    if (error == nil) {
        [[self class] HJURLProtocol:self logWithFormat:@"success"];
        
        [[self client] URLProtocolDidFinishLoading:self];
    } else if ([[error domain] isEqual:NSURLErrorDomain] && ([error code] == NSURLErrorCancelled) &&
               self.task == nil) {
        // Do nothing when cancelled by -stopLoading. A refused certificate gives the same error, the client has to hear about that one.
    } else {
        [[self class] HJURLProtocol:self logWithFormat:@"error %@ / %d", [error domain], (int) [error code]];
        
        [[self client] URLProtocol:self didFailWithError:error];
    }
    
    // We don't need to clean up the connection here; the system will call, or has already called,
    // -stopLoading to do that.
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)metrics {
    
    id<HJURLProtocolDelegate> strongDelegate = [[self class] delegate];
    if ([strongDelegate respondsToSelector:@selector(HJURLProtocol:session:task:didFinishCollectingMetrics:)]) {
        [strongDelegate HJURLProtocol:self session:session task:task didFinishCollectingMetrics:metrics];
    }
}

@end
