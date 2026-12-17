//
//  HJNetworkCacheStorage.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 一条响应缓存，创建后不可变。
@interface HJNetworkCacheItem : NSObject

/// 响应内容
@property (nonatomic, copy, readonly) NSData *data;
/// 判断缓存是否有效所需的信息，由 HJBaseRequest 生成。存储时原样保存即可，不要解析。
@property (nonatomic, copy, readonly) NSData *metadata;

- (instancetype)initWithData:(NSData *)data metadata:(NSData *)metadata NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// 请求的响应存在哪里。HJNetworkCache 是自带的实现；要换成自己的存储，实现这两个方法，
/// 并在请求类的 networkCache 中返回。
///
/// 这些方法都可能在任意线程、同时被多个请求调用。同一键的后台变更应按调用顺序生效。
/// HJBaseRequest 写入同一个存储实例的同一键时，每次只有一个线程调用，调用时不持有锁。
@protocol HJNetworkCacheStorage <NSObject>

/// 同步返回，没有或读取失败时返回 nil。start 在后台线程上调用，读取期间请求还没有发出，应尽快返回；
/// 手动调用 loadCacheWithError: 时在当前线程上调用。
/// data 和 metadata 必须来自同一次写入。
- (nullable HJNetworkCacheItem *)itemForKey:(NSString *)key;

/// 覆盖已有的内容，可以在后台写入。写入失败时直接忽略，之后的读取返回 nil 或原来的内容。
- (void)setItem:(HJNetworkCacheItem *)item forKey:(NSString *)key;

@optional
/// 使旧响应失效，包括已排队、尚未完成的写入。建议后台写入的存储实现此方法。
/// 未实现时，HJBaseRequest 用 data 和 metadata 均为空的占位项覆盖可能存在的旧响应。
- (void)invalidateItemForKey:(NSString *)key;

@end

NS_ASSUME_NONNULL_END
