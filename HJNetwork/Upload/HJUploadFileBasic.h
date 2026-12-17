//
//  HJUploadFileBasic.h
//  HJNetwork
//
//  Created by navy on 2022/9/7.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "HJUploadConfig.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, HJDirectoryType) {
    HJDirectoryTypeNone = 0,
    HJDirectoryTypeDocument,
    HJDirectoryTypeLibrary,
    HJDirectoryTypeCaches,
    HJDirectoryTypeTemporary,
    HJDirectoryTypeMainBundle
};

/// 上传状态
typedef NS_ENUM(NSUInteger, HJUploadStatus) {
    HJUploadStatusWaiting = 0,    /// 准备
    HJUploadStatusProcessing = 1, /// 进行中
    HJUploadStatusSuccess = 2,    /// 成功
    HJUploadStatusFailure = 3,    /// 失败
    HJUploadStatusCancel = 4,     /// 取消
};

/// 文件类型
typedef NS_ENUM(NSInteger, HJFileType) {
    HJFileTypeUnknown = 0,
    HJFileTypeImage = 1,    /// 图片
    HJFileTypeVideo = 2,    /// 视频
    HJFileTypeAudio = 3,    /// 音频
};

/// 扩展名（"jpg"，不是路径）对应的 MIME 类型，未知时返回 application/octet-stream
FOUNDATION_EXPORT NSString *HJUploadContentTypeForPathExtension(NSString * _Nullable extension);

/// 分段读取，不会把整个文件放进内存。文件不能读取时返回 nil。bufferSize <= 0 时使用默认值。
FOUNDATION_EXPORT NSString * _Nullable HJFileMD5String(NSString * _Nullable filePath, NSInteger bufferSize);

typedef void (^HJUploadProgressBlock)(NSProgress * _Nullable progress);
typedef void (^HJUploadCompletionBlock)(HJUploadStatus status, HJUploadKey key, id _Nullable callbackInfo, NSError *_Nullable error);

/// 归档时，callbackInfo 不支持安全归档的话会被忽略，error 只保留 domain、code 和描述，进行中的状态变为准备。
/// 由上传创建。可以修改的属性用在 HJUploadPreprocessBlock 里，上传开始后不要修改。
@interface HJUploadFileBasic : NSObject <NSSecureCoding, NSCopying>
/// 文件只有一个fragment
@property (nonatomic, assign, readonly) BOOL isSingle;
/// 是否加密
@property (nonatomic, assign, readonly) BOOL cryptoEnable;
/// 原始大小
@property (nonatomic, assign, readonly) unsigned long long size;
/// 加密后大小
@property (nonatomic, assign, readonly) unsigned long long cryptoSize;
/// Buffer Size
@property (nonatomic, assign, readonly) unsigned long long bufferSize;
/// 文件块或分片的 MD5，文件不能读取时为 nil。第一次读取这个属性时才计算，会把内容读一遍，大文件不要放在主线程。
/// HJUploadFileSource 没有。
@property (atomic, copy, readonly, nullable) NSString *MD5;
/// 加密后MD5，用 HJUploadInputStream 读完后才有
@property (atomic, copy, readonly, nullable) NSString *cryptoMD5;
/// 上传url，库里不使用
@property (atomic, copy, nullable) NSString *requestUrl;
/// 状态
@property (atomic, assign) HJUploadStatus status;
/// 回调信息
@property (atomic, strong, nullable) id callbackInfo;
/// 错误
@property (atomic, strong, nullable) NSError *error;

@end

NS_ASSUME_NONNULL_END
