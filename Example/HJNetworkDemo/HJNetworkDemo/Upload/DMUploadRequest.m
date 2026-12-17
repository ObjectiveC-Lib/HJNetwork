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
    __weak typeof(self) _self = self;
    
    self.uploadProgressBlock = ^(NSProgress * _Nonnull progress) {
        __strong typeof(_self) self = _self;
        if (self.taskProgress) {
            self.taskProgress(progress);
        }
    };
    
    [self startWithCompletionBlockWithSuccess:^(__kindof HJCoreRequest * _Nonnull request) {
        __strong typeof(_self) self = _self;
        if (self.taskCompletion) {
            self.taskCompletion(request.responseJSONObject, nil);
        }
    } failure:^(__kindof HJCoreRequest * _Nonnull request) {
        __strong typeof(_self) self = _self;
        if (self.taskCompletion) {
            self.taskCompletion(nil, request.error);
        }
    }];
}

- (void)cancelTask {
    [self stop];
}

@end
