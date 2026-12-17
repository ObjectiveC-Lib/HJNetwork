//
//  HJCoreRequest.m
//  HJNetwork
//
//  Created by navy on 2018/7/4.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import "HJCoreRequest.h"
#import "HJNetworkAgent.h"
#import "HJNetworkPrivate.h"
#import <os/lock.h>

NSErrorDomain const HJRequestValidationErrorDomain = @"com.hj.request.validation";

@interface HJCoreRequest ()
@property (atomic, strong, readwrite) NSURLSessionTask *requestTask;
@property (nonatomic, strong, readwrite) NSData *responseData;
@property (nonatomic, strong, readwrite) id responseJSONObject;
@property (nonatomic, strong, readwrite) id responseObject;
@property (nonatomic, strong, readwrite) NSString *responseString;
@property (nonatomic, strong, readwrite) NSError *error;
@property (atomic, strong, readwrite) id currentRun;
@property (nonatomic, strong) id startedRun;
@property (atomic, weak) HJNetworkAgent *runningAgent;
@property (atomic, assign) BOOL stopped;
@property (atomic, copy) void (^groupCompletionBlock)(__kindof HJCoreRequest *request, BOOL succeed);
@end

@implementation HJCoreRequest {
    /// Changes of the run: started again on one thread while another one has just made the task. Zero is unlocked.
    os_unfair_lock _runLock;
}

#pragma mark - Request and Response Information

- (void)dealloc {
    if (self.debugLogEnabled) HJLog(nil, @"Dealloc Request: %@", self);
}

- (NSHTTPURLResponse *)response {
    return (NSHTTPURLResponse *)self.requestTask.response;
}

- (NSInteger)responseStatusCode {
    return self.response.statusCode;
}

- (NSDictionary *)responseHeaders {
    return self.response.allHeaderFields;
}

- (NSURLRequest *)currentRequest {
    return self.requestTask.currentRequest;
}

- (NSURLRequest *)originalRequest {
    return self.requestTask.originalRequest;
}

- (BOOL)isCancelled {
    NSURLSessionTask *task = self.requestTask;
    if (task) return task.state == NSURLSessionTaskStateCanceling;
    return self.currentRun != nil && self.stopped;  // the cache is read
}

- (BOOL)isExecuting {
    NSURLSessionTask *task = self.requestTask;
    if (task) return task.state == NSURLSessionTaskStateRunning;
    return self.currentRun != nil && !self.stopped;  // the cache is read
}

#pragma mark - Request Configuration

- (void)setCompletionBlockWithSuccess:(HJRequestCompletionBlock)success
                              failure:(HJRequestCompletionBlock)failure {
    self.successCompletionBlock = success;
    self.failureCompletionBlock = failure;
}

- (void)clearCompletionBlock {
    // nil out to break the retain cycle.
    self.successCompletionBlock = nil;
    self.failureCompletionBlock = nil;
    self.uploadProgressBlock = nil;
}

- (void)addAccessory:(id<HJRequestAccessory>)accessory {
    if (!self.requestAccessories) {
        self.requestAccessories = [NSMutableArray array];
    }
    [self.requestAccessories addObject:accessory];
}

#pragma mark - Request Action

- (void)start {
    id run = [NSObject new];
    [self beginRun:run];
    HJNotifyAccessories(self.requestAccessories, @selector(requestWillStart:), self);
    if (self.currentRun != run) return;  // started again by an accessory
    self.startedRun = run;
    [self.networkAgent addRequest:self];
}

- (void)stop {
    // Nothing to tell when the request has ended or is already being stopped
    os_unfair_lock_lock(&_runLock);
    BOOL running = self.currentRun != nil && !self.stopped;
    if (running) self.stopped = YES;
    os_unfair_lock_unlock(&_runLock);
    if (running) {
        HJNotifyAccessories(self.requestAccessories, @selector(requestWillStop:), self);
    }
    self.loadMore = NO;
    self.delegate = nil;
    [self.runningAgent cancelRequest:self];
    if (running) HJNotifyAccessories(self.requestAccessories, @selector(requestDidStop:), self);
}

- (void)beginRun:(id)run {
    os_unfair_lock_lock(&_runLock);
    self.requestTask = nil;
    self.currentRun = run;
    self.stopped = NO;
    os_unfair_lock_unlock(&_runLock);
}

- (BOOL)continueRun:(id)run withTask:(NSURLSessionTask *)task {
    os_unfair_lock_lock(&_runLock);
    BOOL current = self.currentRun == run;
    if (current) {
        self.requestTask = task;
        self.currentRun = task;
    }
    os_unfair_lock_unlock(&_runLock);
    return current;
}

- (BOOL)performWhileRunning:(id)run block:(dispatch_block_t)block {
    os_unfair_lock_lock(&_runLock);
    BOOL current = self.currentRun == run && !self.stopped;
    if (current) block();
    os_unfair_lock_unlock(&_runLock);
    return current;
}

- (void)finishRun:(id)run succeed:(BOOL)succeed {
    NSAssert(NSThread.isMainThread, @"callbacks belong on the main queue");
    os_unfair_lock_lock(&_runLock);
    BOOL current = self.currentRun == run;
    if (current) self.currentRun = nil;
    os_unfair_lock_unlock(&_runLock);
    if (!current) return;
    
    BOOL stopped = self.stopped;
    if (stopped && succeed) {
        // The answer was there already, but nobody wants it any more
        succeed = NO;
        self.error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
    }
    
    if (!stopped) HJNotifyAccessories(self.requestAccessories, @selector(requestWillStop:), self);
    if (succeed) {
        [self requestCompleteFilter];
    } else {
        [self requestFailedFilter];
    }
    
    // Cleared before they are called: this breaks the retain cycle, and a callback can
    // start the request again with new blocks.
    HJRequestCompletionBlock completion = succeed ? self.successCompletionBlock : self.failureCompletionBlock;
    void (^groupCompletion)(HJCoreRequest *, BOOL) = self.groupCompletionBlock;
    self.groupCompletionBlock = nil;
    self.resumableDownloadProgressBlock = nil;
    [self clearCompletionBlock];
    
    id<HJRequestDelegate> delegate = self.delegate;
    if (succeed) {
        if ([delegate respondsToSelector:@selector(requestFinished:)]) [delegate requestFinished:self];
    } else {
        if ([delegate respondsToSelector:@selector(requestFailed:)]) [delegate requestFailed:self];
    }
    if (groupCompletion) groupCompletion(self, succeed);
    if (completion) completion(self);
    
    if (!stopped) HJNotifyAccessories(self.requestAccessories, @selector(requestDidStop:), self);
}

- (void)startWithCompletionBlockWithSuccess:(HJRequestCompletionBlock)success
                                    failure:(HJRequestCompletionBlock)failure {
    [self startWithCompletionBlockWithSuccess:success failure:failure loadMore:NO];
}

- (void)startWithCompletionBlockWithSuccess:(HJRequestCompletionBlock)success
                                    failure:(HJRequestCompletionBlock)failure
                                   loadMore:(BOOL)loadMore {
    self.loadMore = loadMore;
    [self setCompletionBlockWithSuccess:success failure:failure];
    [self start];
}

#pragma mark - Subclass Override

- (HJNetworkAgent *)networkAgent {
    return _networkAgent ?: [[[self class] agentClass] sharedAgent];
}

+ (Class)agentClass {
    return [HJNetworkAgent class];
}

- (void)requestCompletePreprocessor {
}

- (void)requestCompleteFilter {
}

- (void)requestFailedPreprocessor {
}

- (void)requestFailedFilter {
}

- (NSString *)requestUrl {
    return @"";
}

- (NSString *)cdnUrl {
    return @"";
}

- (HJDNSNode *)dnsNode {
    return nil;
}

- (NSString *)baseUrl {
    return @"";
}

- (NSTimeInterval)requestTimeoutInterval {
    return 60;
}

- (id)requestArgument {
    return nil;
}

- (id)cacheFileNameFilterForRequestArgument:(id)argument {
    return argument;
}

- (HJRequestMethod)requestMethod {
    return HJRequestMethodGET;
}

- (HJRequestSerializerType)requestSerializerType {
    return HJRequestSerializerTypeHTTP;
}

- (HJResponseSerializerType)responseSerializerType {
    return HJResponseSerializerTypeJSON;
}

- (NSArray *)requestAuthorizationHeaderFieldArray {
    return nil;
}

- (NSDictionary *)requestHeaderFieldValueDictionary {
    return nil;
}

- (NSURLRequest *)buildCustomUrlRequest {
    return nil;
}

- (BOOL)useCDN {
    return NO;
}

- (BOOL)useDNS {
    return NO;
}

- (BOOL)allowsCellularAccess {
    return YES;
}

- (BOOL)HTTPShouldHandleCookies {
    return YES;
}

- (BOOL)removesKeysWithNullValues {
    return NO;
}

- (id)jsonValidator {
    return nil;
}

- (BOOL)statusCodeValidator {
    NSInteger statusCode = [self responseStatusCode];
    return (statusCode >= 200 && statusCode <= 299);
}

/// Custom
- (BOOL)customErrorValidator:(NSError * _Nullable __autoreleasing *)error {
    if (error) *error = nil;
    return NO;
}

#pragma mark - NSObject

- (NSString *)description {
    return [NSString stringWithFormat:@"<%@: %p>{ URL: %@ } { method: %@ } { arguments: %@ }",
            NSStringFromClass([self class]), self,
            self.currentRequest.URL, self.currentRequest.HTTPMethod, self.requestArgument];
}

@end
