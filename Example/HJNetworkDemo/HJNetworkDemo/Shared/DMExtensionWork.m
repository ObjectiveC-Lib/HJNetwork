//
//  DMExtensionWork.m
//  HJNetworkDemo
//

#import "DMExtensionWork.h"
#import <HJNetwork/HJRetryRequestManager.h>
#import "DMSharedRequest.h"

/// In sharedCache: the address of the server and the id of the last work
static NSString * const DMWorkKey = @"extension work";

@implementation DMExtensionWork {
    NSString *_identifier;
    NSString *_server;
    NSString *_name;
    NSString *_uuid;    // the response that the app has cached
    NSMutableArray<NSString *> *_lines;
    NSInteger _running;
    void (^_completion)(NSArray<NSString *> *lines);
}

- (instancetype)initWithIdentifier:(NSString *)identifier server:(NSString *)server {
    self = [super init];
    if (self) {
        _identifier = [identifier copy];
        _server = [server copy];
        _lines = [NSMutableArray array];
    }
    return self;
}

- (DMSharedRequest *)uuidRequest {
    return [[DMSharedRequest alloc] initWithUrl:[_server stringByAppendingString:@"uuid"]];
}

/// Each run has its own, so that the app does not take the result of an earlier one: the system runs a widget when it wants
- (NSString *)resultKeyForName:(NSString *)name {
    return [NSString stringWithFormat:@"extension result %@ %@", name, _identifier];
}

#pragma mark - In the app

+ (void)prepareWithServer:(NSString *)server completion:(void (^)(DMExtensionWork *))completion {
    HJNetworkCache *cache = [DMSharedRequest sharedCache];
    if (!cache) {
        completion(nil);
        return;
    }
    DMExtensionWork *work = [[self alloc] initWithIdentifier:NSUUID.UUID.UUIDString server:server];
    DMSharedRequest *request = [work uuidRequest];
    [request setCompletionBlockWithSuccess:^(__kindof HJCoreRequest *request) {
        work->_uuid = request.responseJSONObject[@"uuid"];
        [cache setObject:@{ @"id": work->_identifier, @"server": server } forKey:DMWorkKey withExtendedData:@1];
        (void)cache.totalCost;  // waits until it is written, and the extension can read it
        completion(work);
    } failure:^(__kindof HJCoreRequest *request) {
        completion(nil);
    }];
    [request startWithoutCache];
}

- (void)waitForExtension:(NSString *)name seconds:(NSTimeInterval)seconds completion:(void (^)(NSArray<NSString *> *))completion {
    [self waitForExtension:name until:[NSDate dateWithTimeIntervalSinceNow:seconds] completion:completion];
}

- (void)waitForExtension:(NSString *)name until:(NSDate *)limit completion:(void (^)(NSArray<NSString *> *))completion {
    HJNetworkCache *cache = [DMSharedRequest sharedCache];
    NSString *key = [self resultKeyForName:name];
    NSArray<NSString *> *lines = (NSArray *)[cache objectForKey:key];
    if (!lines && limit.timeIntervalSinceNow > 0) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [self waitForExtension:name until:limit completion:completion]; });
        return;
    }
    if (!lines) {
        completion(@[[name stringByAppendingString:@"没有结果：没有运行，或被系统结束"]]);
        return;
    }
    [cache removeObjectForKey:key];
    // The app has its own response in memory. The extension has replaced it.
    void (^finish)(HJCoreRequest *) = ^(HJCoreRequest *request) {
        BOOL isNew = [(HJBaseRequest *)request isDataFromCache] && ![request.responseJSONObject[@"uuid"] isEqual:self->_uuid];
        completion([lines arrayByAddingObject:[NSString stringWithFormat:@"App 读到%@更新的缓存：%@", name, isNew ? @"是" : @"否"]]);
    };
    [[self uuidRequest] startWithCompletionBlockWithSuccess:finish failure:finish];
}

#pragma mark - In an extension

+ (void)runAs:(NSString *)name cacheRead:(dispatch_block_t)cacheRead completion:(void (^)(NSArray<NSString *> *))completion {
    NSDictionary<NSString *, NSString *> *stored = (NSDictionary *)[[DMSharedRequest sharedCache] objectForKey:DMWorkKey];
    if (!stored) {
        if (cacheRead) cacheRead();
        completion(@[@"请先在 App 里运行一次"]);
        return;
    }
    DMExtensionWork *work = [[self alloc] initWithIdentifier:stored[@"id"] server:stored[@"server"]];
    work->_name = [name copy];
    work->_completion = [completion copy];
    [work readCacheWithCompletion:^{
        work->_running = 2;
        [work retry];
        [work upload];
        if (cacheRead) cacheRead();
    }];
}

- (void)readCacheWithCompletion:(dispatch_block_t)completion {
    void (^update)(HJCoreRequest *) = ^(HJCoreRequest *request) {
        [self->_lines addObject:[NSString stringWithFormat:@"%@读到 App 的缓存：%@", self->_name, [(HJBaseRequest *)request isDataFromCache] ? @"是" : @"否"]];
        // Loads a new response, which replaces that of the app
        DMSharedRequest *next = [self uuidRequest];
        [next setCompletionBlockWithSuccess:^(HJCoreRequest *request) { completion(); } failure:^(HJCoreRequest *request) { completion(); }];
        [next startWithoutCache];
    };
    [[self uuidRequest] startWithCompletionBlockWithSuccess:update failure:update];
}

/// The first 2 answers are 503
- (void)retry {
    NSString *url = [NSString stringWithFormat:@"%@flaky/2?id=%@", _server, NSUUID.UUID.UUIDString];
    HJRetryRequestConfig *config = [HJRetryRequestConfig defaultConfig];   // allowBackground is YES
    config.retryInterval = 1;
    __block NSInteger attempts = 0;
    [HJRetryRequestManager requestWithConfig:config retryRequest:^HJCoreRequest *{
        attempts++;
        return [[DMSharedRequest alloc] initWithUrl:url];
    } requestProgress:nil requestCompletion:^(HJRetryRequestStatus status, id callbackInfo, NSError *error) {
        [self finish:[NSString stringWithFormat:@"%@重试%@：第 %ld 次", self->_name, status == HJRetryRequestStatusSuccess ? @"成功" : @"失败", (long)attempts]];
    }];
}

- (void)upload {
    NSString *url = [_server stringByAppendingString:@"delay/1"];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [[NSMutableData dataWithLength:1 << 20] writeToFile:path atomically:YES];
    HJUploadConfig *config = [HJUploadConfig defaultConfig];
    config.fragmentEnable = YES;
    config.fragmentSize = 256 << 10;
    config.allowBackground = YES;
    [HJUploadManager uploadWithFilePath:path url:nil config:config preprocess:nil uploadRequest:^HJCoreRequest *(HJUploadFileFragment *fragment) {
        return [[DMSharedRequest alloc] initWithUrl:url fragment:fragment];
    } uploadProgress:nil uploadCompletion:^(HJUploadStatus status, HJUploadKey key, id callbackInfo, NSError *error) {
        [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
        [self finish:[NSString stringWithFormat:@"%@上传%@：%lu 片", self->_name, status == HJUploadStatusSuccess ? @"成功" : @"失败", (unsigned long)[callbackInfo count]]];
    }];
}

/// On the main thread, in the completion of a task: the time that the system gives ends after the last one returns.
- (void)finish:(NSString *)line {
    [_lines addObject:line];
    if (--_running > 0) return;
    HJNetworkCache *cache = [DMSharedRequest sharedCache];
    [cache setObject:[_lines copy] forKey:[self resultKeyForName:_name] withExtendedData:@1];
    (void)cache.totalCost;  // waits until it is written, and the app can read it
    _completion([_lines copy]);
}

@end
