//
//  HJUploadFileBlock.h
//  HJNetwork
//
//  Created by navy on 2022/9/2.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "HJUploadFileBasic.h"
#import "HJUploadFileFragment.h"

NS_ASSUME_NONNULL_BEGIN

@class HJUploadFileSource;

/// 一个文件
@interface HJUploadFileBlock : HJUploadFileBasic
/// 文件块ID
@property (nonatomic, copy, readonly, nullable) NSString *blockId;
/// 文件名带后缀
@property (nonatomic, copy, readonly, nullable) NSString *name;
/// 文件原始路径
@property (nonatomic, copy, readonly) NSString *originalPath;
/// 文件相对路径
@property (nonatomic, copy, readonly, nullable) NSString *path;
/// 文件绝对路径
@property (nonatomic, copy, readonly, nullable) NSString *absolutePath;
/// 文件绝对路径URL
@property (nonatomic, copy, readonly, nullable) NSURL *absolutePathURL;
/// 文件类型，按扩展名判断
@property (nonatomic, assign, readonly) HJFileType fileType;
/// 文件所在文件夹类型
@property (nonatomic, assign, readonly) HJDirectoryType dirType;
/// 分片数组。空文件有一个大小为 0 的分片；文件不存在或不能读取时没有分片，原因在 error 里。
@property (nonatomic, copy, readonly) NSArray <HJUploadFileFragment*> *fragments;
/// 该块所处的文件资源
@property (nonatomic, weak, readonly, nullable) HJUploadFileSource *source;

/// 创建时传入的对象。归档后没有，设置 source 的 config 时会一起设置
@property (atomic, strong, readonly, nullable) id<HJUploadConfig> config;

- (instancetype)initWithFilePath:(NSString *)path url:(nullable NSString *)url config:(nullable id <HJUploadConfig>)config;

@end

NS_ASSUME_NONNULL_END
