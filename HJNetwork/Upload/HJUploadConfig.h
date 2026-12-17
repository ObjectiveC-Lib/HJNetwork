//
//  HJUploadConfig.h
//  HJNetwork
//
//  Created by navy on 2022/9/5.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 标识一次上传，用于取消
typedef NSString *HJUploadKey;

@class HJCoreRequest;

/// 上传表单类型
typedef NS_ENUM(NSUInteger, HJUploadFormType) {
    HJUploadFormTypeData = 0,
    HJUploadFormTypeURL = 1,
    HJUploadFormTypeStream = 2,
};

/// 没有实现的方法使用默认值。
/// 创建上传时读取一次，之后修改属性只影响新的上传。加密的两个方法例外：上传期间一直调用这个对象，cryptoData: 在后台线程调用。
@protocol HJUploadConfig <NSObject>
@optional
@property (nonatomic, assign) BOOL fragmentEnable;              // default: NO;
@property (nonatomic, assign) unsigned long long fragmentSize;  // default: 2MB=2*1024*1024Bytes;

@property (nonatomic, assign) BOOL retryEnable;                 // default: NO;
@property (nonatomic, assign) NSUInteger retryCount;            // default: 3;
@property (nonatomic, assign) NSUInteger retryInterval;         // default: 1s;

/// 分片失败后是否值得重试，次数仍受 retryEnable 和 retryCount 限制。在主线程调用。
/// default: nil，只重试连接类错误以及 408、425、429、5xx（见 +[HJRetryPolicy isTemporaryError:statusCode:]）。
@property (nonatomic, copy, nullable) BOOL (^shouldRetryBlock)(__kindof HJCoreRequest *request, NSError *error);

@property (nonatomic, assign) BOOL allowBackground;             // default: NO
/// 同时上传的文件数，只和 maxConcurrentCount 相同的上传一起计算，不影响其他上传
@property (nonatomic, assign) NSInteger maxConcurrentCount;     // default: -1; no limit
/// 一个文件同时上传的分片数。HJUploadFormTypeData 时，这些分片的数据都在内存里。<= 0: no limit
@property (nonatomic, assign) NSInteger maxConcurrentFragmentCount; // default: 6，和系统对一个主机的连接数相同；在 App 扩展里是 2
@property (nonatomic, assign) HJUploadFormType formType;        // default: HJUploadFormTypeData;

@property (nonatomic, assign) BOOL cryptoEnable;                // default: NO;
@property (nonatomic, assign) unsigned long long bufferSize;    // default: 8KB=8*1024Bytes;

@property (nonatomic, strong) NSMutableDictionary *_Nullable payload; // custom information

/// size 字节加密后的大小，每 bufferSize 字节加密一次
- (unsigned long long)cryptoDataSize:(unsigned long long)size;
/// 返回 nil 或空数据时，用 HJUploadInputStream 的上传会失败
- (nullable NSData *)cryptoData:(NSData *)data;
@end

@interface HJUploadConfig : NSObject <HJUploadConfig>
+ (instancetype)defaultConfig;
@end

NS_ASSUME_NONNULL_END
