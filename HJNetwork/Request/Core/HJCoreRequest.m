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
#import <objc/runtime.h>
#import <os/lock.h>

NSErrorDomain const HJRequestValidationErrorDomain = @"com.hj.request.validation";

@implementation HJRequestResult

- (HJRequestResult *)copyWithoutLoadedAnswer {
    HJRequestResult *copy = [HJRequestResult new];
    copy.task = self.task;
    copy.data = self.data;
    copy.string = self.string;
    copy.JSONObject = self.JSONObject;
    copy.object = self.object;
    copy.error = self.error;
    copy.cached = self.isCached;
    return copy;
}

@end

/// See performWithResult:block:
@interface HJRequestResultOfThread : NSObject
@property (nonatomic, strong) HJCoreRequest *request;
@property (nonatomic, strong) HJRequestResult *result;
/// nil once the run has ended
@property (nonatomic, strong) id run;
/// The one before, if a method of the app has led to another one
@property (nonatomic, strong) HJRequestResultOfThread *outer;
@end

@implementation HJRequestResultOfThread
@end

static NSString *const HJResultOfThreadKey = @"com.hj.request.result";

@interface HJCoreRequest ()
@property (atomic, strong) HJRequestResult *result;
@property (atomic, strong, readwrite) NSURLSessionTask *currentTask;
@property (atomic, strong, readwrite) id currentRun;
@property (atomic, weak) HJNetworkAgent *runningAgent;
@property (atomic, assign) BOOL stopped;
@end

@implementation HJCoreRequest {
    /// Changes of the run: started again on one thread while another one has just made the task. Zero is unlocked.
    os_unfair_lock _runLock;
    /// Guards _requestAccessories independently of _runLock (never nested).
    os_unfair_lock _accessoriesLock;
    /// Counts the runs: unlike currentRun it stays the same when a run gets its task
    NSUInteger _runCount;
    /// The current run has replaced the target file, guarded by _runLock.
    BOOL _downloadCommitted;
    /// Of the batches and chains that wait for this request, guarded by _runLock
    NSMutableArray<HJGroupCompletionBlock> *_groupCompletions;
    /// Count the changes of delegate and of loadMore, guarded by _runLock: `stop` only clears what nobody set since
    NSUInteger _delegateCount;
    NSUInteger _loadMoreCount;
}

@synthesize delegate = _delegate;
@synthesize loadMore = _loadMore;
@synthesize requestAccessories = _requestAccessories;

- (void)setDelegate:(id<HJRequestDelegate>)delegate {
    os_unfair_lock_lock(&_runLock);
    _delegate = delegate;
    _delegateCount++;
    os_unfair_lock_unlock(&_runLock);
}

- (id<HJRequestDelegate>)delegate {
    os_unfair_lock_lock(&_runLock);
    id<HJRequestDelegate> delegate = _delegate;
    os_unfair_lock_unlock(&_runLock);
    return delegate;
}

- (void)setLoadMore:(BOOL)loadMore {
    os_unfair_lock_lock(&_runLock);
    _loadMore = loadMore;
    _loadMoreCount++;
    os_unfair_lock_unlock(&_runLock);
}

- (BOOL)isLoadMore {
    os_unfair_lock_lock(&_runLock);
    BOOL loadMore = _loadMore;
    os_unfair_lock_unlock(&_runLock);
    return loadMore;
}

#pragma mark - Request and Response Information

- (void)dealloc {
    if (self.debugLogEnabled) HJLog(nil, @"Dealloc Request: %@", self);
}

- (void)performWithResult:(HJRequestResult *)result block:(NS_NOESCAPE dispatch_block_t)block {
    [self performWithResult:result run:nil block:block];
}

- (void)performWithResult:(HJRequestResult *)result run:(id)run block:(NS_NOESCAPE dispatch_block_t)block {
    NSMutableDictionary *threadDictionary = NSThread.currentThread.threadDictionary;
    HJRequestResultOfThread *entry = [HJRequestResultOfThread new];
    entry.request = self;
    entry.result = result;
    entry.run = run;
    entry.outer = threadDictionary[HJResultOfThreadKey];
    threadDictionary[HJResultOfThreadKey] = entry;
    block();
    threadDictionary[HJResultOfThreadKey] = entry.outer;
}

- (HJRequestResult *)resultOfThread {
    HJRequestResultOfThread *entry = NSThread.currentThread.threadDictionary[HJResultOfThreadKey];
    while (entry && entry.request != self) entry = entry.outer;
    return entry.result;
}

/// The run whose answer this thread is looking at
- (id)runOfThread {
    HJRequestResultOfThread *entry = NSThread.currentThread.threadDictionary[HJResultOfThreadKey];
    while (entry && !(entry.request == self && entry.run)) entry = entry.outer;
    return entry.run;
}

- (HJRequestResult *)visibleResult {
    return [self resultOfThread] ?: self.result;
}

- (HJRequestResult *)visibleContent {
    HJRequestResult *result = [self visibleResult];
    return result.loadedAnswer ?: result;
}

- (NSData *)responseData {
    return [self visibleContent].data;
}

- (NSString *)responseString {
    return [self visibleContent].string;
}

- (id)responseJSONObject {
    return [self visibleContent].JSONObject;
}

- (id)responseObject {
    return [self visibleContent].object;
}

- (NSError *)error {
    return [self visibleResult].error;
}

- (NSURLSessionTask *)requestTask {
    HJRequestResult *result = [self resultOfThread];
    return result ? result.task : self.currentTask;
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
    self.resumableDownloadProgressBlock = nil;
}

- (NSMutableArray<id<HJRequestAccessory>> *)requestAccessories {
    os_unfair_lock_lock(&_accessoriesLock);
    NSMutableArray<id<HJRequestAccessory>> *copy = [_requestAccessories mutableCopy];
    os_unfair_lock_unlock(&_accessoriesLock);
    return copy;
}

- (void)setRequestAccessories:(NSMutableArray<id<HJRequestAccessory>> *)requestAccessories {
    NSMutableArray<id<HJRequestAccessory>> *copy = requestAccessories ? [requestAccessories mutableCopy] : nil;
    // Released after the lock, here and below: the dealloc of an accessory is code of the app and can use the request
    NS_VALID_UNTIL_END_OF_SCOPE NSMutableArray<id<HJRequestAccessory>> *old = nil;
    os_unfair_lock_lock(&_accessoriesLock);
    old = _requestAccessories;
    _requestAccessories = copy;
    os_unfair_lock_unlock(&_accessoriesLock);
}

- (void)addAccessory:(id<HJRequestAccessory>)accessory {
    if (!accessory) return;
    os_unfair_lock_lock(&_accessoriesLock);
    if (!_requestAccessories) _requestAccessories = [NSMutableArray array];
    [_requestAccessories addObject:accessory];
    os_unfair_lock_unlock(&_accessoriesLock);
}

- (NSArray<id<HJRequestAccessory>> *)accessoriesSnapshot {
    os_unfair_lock_lock(&_accessoriesLock);
    NSArray<id<HJRequestAccessory>> *snapshot = [_requestAccessories copy];
    os_unfair_lock_unlock(&_accessoriesLock);
    return snapshot;
}

- (void)removeAccessory:(id<HJRequestAccessory>)accessory {
    if (!accessory) return;
    NS_VALID_UNTIL_END_OF_SCOPE id<HJRequestAccessory> removed = accessory;
    os_unfair_lock_lock(&_accessoriesLock);
    [_requestAccessories removeObjectIdenticalTo:removed];
    os_unfair_lock_unlock(&_accessoriesLock);
}

- (void)replaceSingleRunAccessory:(id<HJRequestAccessory>)accessory ofClass:(Class)cls {
    if (!accessory) return;
    NS_VALID_UNTIL_END_OF_SCOPE NSArray<id<HJRequestAccessory>> *old = nil;
    os_unfair_lock_lock(&_accessoriesLock);
    old = [_requestAccessories copy];
    if (!_requestAccessories) {
        _requestAccessories = [NSMutableArray array];
    } else if (cls) {
        for (NSInteger i = (NSInteger)_requestAccessories.count - 1; i >= 0; i--) {
            if ([_requestAccessories[(NSUInteger)i] isKindOfClass:cls]) {
                [_requestAccessories removeObjectAtIndex:(NSUInteger)i];
            }
        }
    }
    [_requestAccessories addObject:accessory];
    os_unfair_lock_unlock(&_accessoriesLock);
}

#pragma mark - Request Action

- (void)start {
    [self startWithBypassCacheRead:NO];
}

- (void)startWithBypassCacheRead:(BOOL)bypassCacheRead {
    id run = [NSObject new];
    [self beginRun:run];
    HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStart:), self);
    if (self.currentRun != run) return;  // started again by an accessory
    [self.networkAgent addRequest:self run:run bypassCacheRead:bypassCacheRead];
}

- (void)stop {
    [self stopRunNumber:0 isCurrent:YES task:nil];
}

/// Stops this run, or the current one. Only cancels `task` if the request was started again since then.
- (void)stopRunNumber:(NSUInteger)number isCurrent:(BOOL)isCurrent task:(NSURLSessionTask *)oldTask {
    id runOfThread = isCurrent ? [self runOfThread] : nil;
    os_unfair_lock_lock(&_runLock);
    // A method of the app can still look at the answer of a run that was stopped or replaced meanwhile
    if (runOfThread && (self.currentRun != runOfThread || self.stopped)) {
        os_unfair_lock_unlock(&_runLock);
        return;
    }
    if (isCurrent) number = _runCount;
    BOOL same = _runCount == number;
    if (same && self.currentRun && _downloadCommitted) {
        os_unfair_lock_unlock(&_runLock);
        return;
    }
    BOOL running = same && self.currentRun != nil && !self.stopped;
    if (running) self.stopped = YES;
    NSURLSessionTask *task = same ? self.currentTask : oldTask;
    HJNetworkAgent *agent = self.runningAgent;
    NSUInteger delegateCount = _delegateCount;
    NSUInteger loadMoreCount = _loadMoreCount;
    os_unfair_lock_unlock(&_runLock);
    if (!same) {
        // Started again: the new run goes on
        [agent cancelTask:task ofRequest:self];
        return;
    }

    if (running) HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStop:), self);
    // An accessory or another thread can have started it again or set them for the next run: the agent compares the
    // run again
    os_unfair_lock_lock(&_runLock);
    if (_runCount == number) {
        if (_loadMoreCount == loadMoreCount) _loadMore = NO;
        if (_delegateCount == delegateCount) _delegate = nil;
    }
    os_unfair_lock_unlock(&_runLock);
    [agent cancelRunNumber:number ofRequest:self task:task];
    if (running) HJNotifyAccessories([self accessoriesSnapshot], @selector(requestDidStop:), self);
}

- (BOOL)isRunNumber:(NSUInteger)number {
    os_unfair_lock_lock(&_runLock);
    BOOL same = _runCount == number;
    os_unfair_lock_unlock(&_runLock);
    return same;
}

- (BOOL)isRunNumber:(NSUInteger)number task:(NSURLSessionTask **)task run:(id *)run {
    os_unfair_lock_lock(&_runLock);
    BOOL same = _runCount == number;
    if (same) {
        *task = self.currentTask;
        *run = self.currentRun;
    }
    os_unfair_lock_unlock(&_runLock);
    return same;
}

- (dispatch_block_t)blockToStopRun:(id)run {
    os_unfair_lock_lock(&_runLock);
    BOOL current = self.currentRun == run;
    dispatch_block_t block = current ? [self lockedBlockToStopCurrentRun] : nil;
    os_unfair_lock_unlock(&_runLock);
    return block;
}

- (dispatch_block_t)blockToStopCurrentRun {
    os_unfair_lock_lock(&_runLock);
    dispatch_block_t block = [self lockedBlockToStopCurrentRun];
    os_unfair_lock_unlock(&_runLock);
    return block;
}

/// Called with _runLock
- (dispatch_block_t)lockedBlockToStopCurrentRun {
    NSUInteger number = _runCount;
    NSURLSessionTask *task = self.currentTask;
    // `stop` of a subclass has to be called, without knowing the run
    IMP stop = [self methodForSelector:@selector(stop)];
    BOOL isOverridden = stop != class_getMethodImplementation(HJCoreRequest.class, @selector(stop));
    return ^{
        if (isOverridden && [self isRunNumber:number]) {
            [self stop];
        } else {
            [self stopRunNumber:number isCurrent:NO task:task];
        }
    };
}

- (void)lockedWillBeginRun {
}

- (void)beginRun:(id)run {
    // Released after the lock, also in the methods below: an answer can have objects of the app, whose dealloc can use
    // this request
    NS_VALID_UNTIL_END_OF_SCOPE HJRequestResult *oldResult = nil;
    NS_VALID_UNTIL_END_OF_SCOPE id oldRun = nil;
    NS_VALID_UNTIL_END_OF_SCOPE NSURLSessionTask *oldTask = nil;
    os_unfair_lock_lock(&_runLock);
    oldResult = self.result;
    oldRun = self.currentRun;
    oldTask = self.currentTask;
    self.currentTask = nil;
    self.currentRun = run;
    _runCount++;
    _downloadCommitted = NO;
    self.stopped = NO;
    [self lockedWillBeginRun];
    os_unfair_lock_unlock(&_runLock);
}

- (HJRequestRunState)stateOfRun:(id)run {
    os_unfair_lock_lock(&_runLock);
    HJRequestRunState state;
    if (self.currentRun != run) {
        state = HJRequestRunStateReplaced;
    } else if (self.stopped) {
        state = HJRequestRunStateStopped;
    } else {
        state = HJRequestRunStateActive;
    }
    os_unfair_lock_unlock(&_runLock);
    return state;
}

- (void)setRunningAgent:(HJNetworkAgent *)agent forRun:(id)run {
    os_unfair_lock_lock(&_runLock);
    if (self.currentRun == run) self.runningAgent = agent;
    os_unfair_lock_unlock(&_runLock);
}

- (BOOL)continueRun:(id)run withTask:(NSURLSessionTask *)task {
    NS_VALID_UNTIL_END_OF_SCOPE id oldRun = nil;
    NS_VALID_UNTIL_END_OF_SCOPE NSURLSessionTask *oldTask = nil;
    os_unfair_lock_lock(&_runLock);
    BOOL current = self.currentRun == run;
    if (current) {
        oldRun = self.currentRun;
        oldTask = self.currentTask;
        self.currentTask = task;
        self.currentRun = task;
    }
    os_unfair_lock_unlock(&_runLock);
    return current;
}

- (void)setResult:(HJRequestResult *)result ofRun:(id)run {
    NS_VALID_UNTIL_END_OF_SCOPE HJRequestResult *oldResult = nil;
    os_unfair_lock_lock(&_runLock);
    if (self.currentRun == run) {
        oldResult = self.result;
        self.result = result;
    }
    os_unfair_lock_unlock(&_runLock);
}

- (BOOL)commitDownloadForRun:(id)run block:(NS_NOESCAPE BOOL (^)(void))block {
    os_unfair_lock_lock(&_runLock);
    BOOL current = self.currentRun == run && !self.stopped;
    if (current) _downloadCommitted = block();
    os_unfair_lock_unlock(&_runLock);
    return current;
}

- (void)addGroupCompletion:(HJGroupCompletionBlock)block {
    os_unfair_lock_lock(&_runLock);
    if (!_groupCompletions) _groupCompletions = [NSMutableArray array];
    [_groupCompletions addObject:[block copy]];
    os_unfair_lock_unlock(&_runLock);
}

- (void)finishRun:(id)run succeed:(BOOL)succeed {
    NSAssert(NSThread.isMainThread, @"callbacks belong on the main queue");
    NS_VALID_UNTIL_END_OF_SCOPE id oldRun = nil;
    os_unfair_lock_lock(&_runLock);
    BOOL current = self.currentRun == run;
    BOOL stopped = self.stopped;
    NSUInteger count = _runCount;
    HJRequestResult *result = self.result;
    NSArray<HJGroupCompletionBlock> *groupCompletions = nil;
    if (current) {
        oldRun = self.currentRun;
        self.currentRun = nil;
        groupCompletions = _groupCompletions;
        _groupCompletions = nil;
    }
    os_unfair_lock_unlock(&_runLock);
    if (!current) return;
    
    if (stopped && !(result.error.code == NSURLErrorCancelled && [result.error.domain isEqualToString:NSURLErrorDomain])) {
        // The answer was there already, but nobody wants it any more: as `stop` says, it ends as cancelled
        NSError *underlying = succeed ? nil : result.error;
        succeed = NO;
        result.error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled
                                       userInfo:underlying ? @{ NSUnderlyingErrorKey: underlying } : nil];
    }
    
    // Cleared before any method of the app is called: this breaks the retain cycle, and each of them can start the
    // request again with new blocks, which belong to the new run.
    HJRequestCompletionBlock completion = succeed ? self.successCompletionBlock : self.failureCompletionBlock;
    [self clearCompletionBlock];
    id<HJRequestDelegate> lastDelegate = self.delegate;
    
    // Once the request was started again, the others still get the answer of this run
    void (^report)(dispatch_block_t) = ^(dispatch_block_t block) {
        os_unfair_lock_lock(&self->_runLock);
        BOOL startedAgain = self->_runCount != count;
        os_unfair_lock_unlock(&self->_runLock);
        if (startedAgain && result) {
            [self performWithResult:result block:block];
        } else {
            block();
        }
    };

    if (!stopped) HJNotifyAccessories([self accessoriesSnapshot], @selector(requestWillStop:), self);
    report(^{
        if (succeed) {
            [self requestCompleteFilter];
        } else {
            [self requestFailedFilter];
        }
    });

    // nil if it was removed meanwhile. A stopped run tells no delegate, also not one set for the next run.
    id<HJRequestDelegate> delegate = !stopped && self.delegate ? lastDelegate : nil;
    report(^{
        if (succeed) {
            if ([delegate respondsToSelector:@selector(requestFinished:)]) [delegate requestFinished:self];
        } else {
            if ([delegate respondsToSelector:@selector(requestFailed:)]) [delegate requestFailed:self];
        }
    });
    for (HJGroupCompletionBlock groupCompletion in groupCompletions) report(^{ groupCompletion(self, succeed); });
    if (completion) report(^{ completion(self); });
    
    if (!stopped) HJNotifyAccessories([self accessoriesSnapshot], @selector(requestDidStop:), self);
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
