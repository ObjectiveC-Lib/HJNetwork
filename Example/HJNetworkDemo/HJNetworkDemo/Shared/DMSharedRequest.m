//
//  DMSharedRequest.m
//  HJNetworkDemo
//

#import "DMSharedRequest.h"
#import <AFNetworking/AFNetworking.h>

/// Has a class of its own: the class is part of the key of a cached response, so it must be the same in both processes.
@interface DMSharedAgent : HJNetworkAgent
@end

@implementation DMSharedAgent

+ (instancetype)sharedAgent {
    static id instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        HJNetworkConfig *config = [HJNetworkConfig config];
        config.cacheStorage = [DMSharedRequest sharedCache];
        instance = [self agentWithConfig:config];
    });
    return instance;
}

@end

@implementation DMSharedRequest {
    NSString *_url;
    HJUploadFileFragment *_fragment;
}

+ (HJNetworkCache *)sharedCache {
    static HJNetworkCache *cache = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *group = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:@"group.navy.HJNetworkDemo"];
        // YES in every process that uses this folder
        if (group) cache = [HJNetworkCache cacheWithPath:[group.path stringByAppendingPathComponent:@"Library/Caches/HJNetworkCache"] multiProcess:YES];
    });
    return cache;
}

+ (Class)agentClass {
    return [DMSharedAgent class];
}

- (instancetype)initWithUrl:(NSString *)url {
    return [self initWithUrl:url fragment:nil];
}

- (instancetype)initWithUrl:(NSString *)url fragment:(HJUploadFileFragment *)fragment {
    self = [super init];
    if (self) {
        _url = [url copy];
        _fragment = fragment;
    }
    return self;
}

- (NSString *)requestUrl {
    return _url;
}

- (HJRequestMethod)requestMethod {
    return _fragment ? HJRequestMethodPOST : HJRequestMethodGET;
}

- (NSInteger)cacheTimeInSeconds {
    return _fragment ? -1 : 60;
}

/// The default User-Agent has the name of the app or the extension. With it, neither would find the responses of the other.
- (NSDictionary<NSString *, NSString *> *)cacheFileNameFilterForRequestHeaders:(NSDictionary<NSString *, NSString *> *)headers {
    NSMutableDictionary *kept = [[super cacheFileNameFilterForRequestHeaders:headers] mutableCopy];
    [kept removeObjectForKey:@"user-agent"];
    return kept;
}

- (AFConstructingBlock)constructingBodyBlock {
    HJUploadFileFragment *fragment = _fragment;
    if (!fragment) return nil;
    return ^(id<AFMultipartFormData> formData) {
        // Not fetchData: the system frees the data late, and an extension has little memory
        HJUploadInputStream *stream = [[HJUploadInputStream alloc] initWithFragment:fragment];
        [formData appendPartWithInputStream:stream name:@"file" fileName:fragment.block.name length:(int64_t)fragment.size mimeType:@"application/octet-stream"];
    };
}

@end
