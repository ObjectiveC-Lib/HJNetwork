//
//  HJUploadManager.h
//  HJNetwork
//
//  Created by navy on 2023/7/28.
//  Copyright © 2023 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "HJUploadFileSource.h"

NS_ASSUME_NONNULL_BEGIN

/// 上传文件，按 config 分片和重试。
///
/// 用类方法开始的上传共用一个内部实例，在主线程回调。需要自己的回调队列，或者要一起取消时，创建一个实例并保存它：
/// 实例之间互不影响，同时上传的文件数（config 的 maxConcurrentCount）也分开计算；实例释放时，它的上传会被取消并回调。
/// 可以在任意线程使用。
@interface HJUploadManager : NSObject

/// uploadProgress 和 uploadCompletion 在这个队列调用，只影响之后开始的上传。默认是主队列，设为 nil 恢复默认。
@property (atomic, strong, null_resettable) dispatch_queue_t callbackQueue;

/// 上传一个文件
/// @param path 文件路径。空文件会发送一个空的分片；文件不存在或不能读取时，以失败结束，不发送请求。
/// @param url 放在 block 和 fragment 的 requestUrl 里，本身不使用
/// @param config nil 时使用默认配置。在这里读取，之后修改不影响这次上传，见 HJUploadConfig。
/// @param preprocess 见 HJUploadPreprocessBlock
/// @param uploadRequest 见 HJUploadRequestBlock
/// @param uploadProgress 文件的字节数。不会后退，服务器全部应答后才到 100%。空文件没有进度。
/// @param uploadCompletion 成功、失败或取消后调用一次。成功时 callbackInfo 是 fragmentId 对应的 responseObject。
/// @return 取消时使用的 key
- (HJUploadKey)uploadWithFilePath:(NSString *)path
                              url:(nullable NSString *)url
                           config:(nullable id <HJUploadConfig>)config
                       preprocess:(nullable HJUploadPreprocessBlock)preprocess
                    uploadRequest:(HJUploadRequestBlock)uploadRequest
                   uploadProgress:(nullable HJUploadProgressBlock)uploadProgress
                 uploadCompletion:(nullable HJUploadCompletionBlock)uploadCompletion;

/// 停止进行中的请求或等待中的重试。未知的 key 和其他实例的 key 没有作用。
- (void)cancelUpload:(nullable HJUploadKey)key;

/// 只取消这个实例的上传
- (void)cancelAllUpload;

#pragma mark - 共用的实例

/// 和实例方法相同
+ (HJUploadKey)uploadWithFilePath:(NSString *)path
                              url:(nullable NSString *)url
                           config:(nullable id <HJUploadConfig>)config
                       preprocess:(nullable HJUploadPreprocessBlock)preprocess
                    uploadRequest:(HJUploadRequestBlock)uploadRequest
                   uploadProgress:(nullable HJUploadProgressBlock)uploadProgress
                 uploadCompletion:(nullable HJUploadCompletionBlock)uploadCompletion;

/// 只能取消用类方法开始的上传
+ (void)cancelUpload:(nullable HJUploadKey)key;

/// 取消所有用类方法开始的上传
+ (void)cancelAllUpload;

@end

NS_ASSUME_NONNULL_END
