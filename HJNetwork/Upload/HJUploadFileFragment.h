//
//  HJUploadFileFragment.h
//  HJNetwork
//
//  Created by navy on 2022/9/2.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#import "HJUploadFileBasic.h"

@class HJUploadFileBlock;

NS_ASSUME_NONNULL_BEGIN

/// 文件的一片，不强引用所处的文件块
@interface HJUploadFileFragment : HJUploadFileBasic
/// 文件片ID
@property (nonatomic, copy, readonly) NSString *fragmentId;
/// 文件片的索引
@property (nonatomic, assign, readonly) NSUInteger index;
/// 文件片的偏移量
@property (nonatomic, assign, readonly) unsigned long long offset;
/// 该片所处的文件块
@property (nonatomic, weak, readonly, nullable) HJUploadFileBlock *block;

/// 获取片Data，每次从文件读取，不会留在内存里。文件不能读取或变短时返回 nil。
- (nullable NSData *)fetchData;
/// offset 从该片的开头算起
- (nullable NSData *)fetchData:(NSUInteger)length offset:(unsigned long long)offset;
/// 用 config 加密
- (nullable NSData *)cryptoData:(NSData *)data;

@end

NS_ASSUME_NONNULL_END
