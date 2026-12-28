//
//  HJUploadFileSource.h
//  HJNetwork
//
//  Created by navy on 2022/9/5.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#import <HJTask/HJTask.h>
#if __has_include(<HJNetwork/HJRequest.h>)
#import <HJNetwork/HJRequest.h>
#else
#import "HJRequest.h"
#endif
#import "HJUploadFileBlock.h"

NS_ASSUME_NONNULL_BEGIN

/// 上传前对每个文件调用一次，在后台线程，不要修改文件。设置 block.error 会停止整个上传，不会重试，返回值作为 callbackInfo。
/// 把已经上传过的分片的 status 设为 HJUploadStatusSuccess 可以跳过它们。
typedef NSDictionary * _Nullable (^HJUploadPreprocessBlock)(HJUploadFileBlock * _Nullable block);
/// 每个分片的每次尝试调用一次，在后台线程，返回要发送的请求。请求的成功和失败回调会被替换，
/// 自己的 uploadProgressBlock 照常调用。
/// 返回 nil 时上传以失败结束。
typedef HJCoreRequest * _Nullable (^HJUploadRequestBlock)(HJUploadFileFragment * _Nullable fragment);

/// 一次上传，由 HJUploadManager 创建，也可以用自己的 HJTaskManager 运行。再次运行时只发送还没有成功的分片。
/// 每次运行使用 startTask 时的 taskProgress 和 taskCompletion，之后再设置只用于下一次运行。
/// 自己的 HJTaskManager 默认优先级较低，设备忙时可能晚几秒才开始，用户在等结果时把 qualityOfService 设为 NSQualityOfServiceUserInitiated。
/// 可以归档，在应用重新启动后继续：解档后重新设置 config、preprocess 和 request，再用 HJTaskManager 运行。
/// 创建后文件不能变：大小、修改时间、状态变更时间（ctime）或文件编号不同时以失败结束，错误码是 NSFileReadCorruptFileError，
/// 需要重新创建上传。重命名、改权限或扩展属性（例如设置不备份）也会改变 ctime，要在创建上传之前做。不计算内容摘要。
/// 复制得到的是独立的上传，有自己的 sourceId、文件块和分片。
@interface HJUploadFileSource : HJUploadFileBasic <HJTaskProtocol>
/// 文件资源ID，也是默认的 taskKey，每个对象都不同
@property (nonatomic, copy, readonly) NSString *sourceId;
/// 该资源下的所有文件块
@property (nonatomic, copy, readonly) NSArray <HJUploadFileBlock *> *blocks;

@property (atomic,   copy, nullable) HJUploadPreprocessBlock preprocess;

@property (atomic,   copy, nullable) HJUploadRequestBlock request;

/// 也会设置给所有文件块。设置时读取它的值，之后修改 config 不影响这次上传，见 HJUploadConfig。不要在上传期间设置。
/// 分片和加密大小在创建时已经确定，重新设置不会改变。
@property (atomic, strong, nullable) id<HJUploadConfig> config;

/// urls 可以比 paths 少，对应的 requestUrl 为 nil
- (instancetype)initWithFilePaths:(NSArray <NSString *>*)paths urls:(nullable NSArray <NSString *>*)urls config:(nullable id <HJUploadConfig>)config;

@end

NS_ASSUME_NONNULL_END
