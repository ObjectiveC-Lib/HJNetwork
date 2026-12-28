//
//  DMUploadRequest.m
//  HJNetworkDemo
//
//  Created by navy on 2022/7/27.
//

#import "DMUploadRequest.h"

#import <HJNetwork/HJUpload.h>

@implementation DMUploadRequest {
    NSString *_path;
}

@synthesize taskKey = _taskKey, taskProgress = _taskProgress, taskCompletion = _taskCompletion;

- (instancetype)initWithPath:(nullable NSString *)path {
    self = [super init];
    if (self) {
        _path = [path copy];
        _taskKey = NSUUID.UUID.UUIDString;
    }
    return self;
}

- (HJRequestMethod)requestMethod {
    return HJRequestMethodPOST;
}

- (NSString *)requestUrl {
    return @"anything";
}

- (AFConstructingBlock)constructingBodyBlock {
    return ^(id<AFMultipartFormData> formData) {
        NSString *name = self->_path.lastPathComponent;
        [formData appendPartWithFileData:[NSData dataWithContentsOfFile:self->_path] ?: [NSData data]
                                    name:name
                                fileName:name
                                mimeType:HJUploadContentTypeForPathExtension(self->_path.pathExtension)];
    };
}

#pragma mark - HJTaskProtocol

- (BOOL)taskAllowBackground {
    return YES;
}

- (void)startTask {
    // 在这里取出：对象再次提交后，这两个属性属于新的一轮，旧的结果不能交给它
    HJTaskProgressHandler taskProgress = self.taskProgress;
    HJTaskCompletionHandler taskCompletion = self.taskCompletion;
    
    self.uploadProgressBlock = ^(NSProgress * _Nonnull progress) {
        if (taskProgress) taskProgress(progress);
    };
    
    [self startWithCompletionBlockWithSuccess:^(__kindof HJCoreRequest * _Nonnull request) {
        if (taskCompletion) taskCompletion(request.responseJSONObject, nil);
    } failure:^(__kindof HJCoreRequest * _Nonnull request) {
        if (taskCompletion) taskCompletion(nil, request.error);
    }];
}

- (void)cancelTask {
    [self stop];
}

@end
