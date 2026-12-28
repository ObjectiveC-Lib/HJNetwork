//
//  HJNetworkCache.h
//  HJNetwork
//
//  Created by navy on 2019/3/7.
//  Copyright © 2019 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#if __has_include(<HJNetwork/HJNetworkCacheStorage.h>)
#import <HJNetwork/HJNetworkCacheStorage.h>
#else
#import "HJNetworkCacheStorage.h"
#endif

NS_ASSUME_NONNULL_BEGIN

/// 内存 + 磁盘缓存，线程安全。请求默认用它保存响应。
///
/// - 写入立即对读取可见，磁盘在后台写入；删除之后，之前还没写完的数据不会再出现。
/// - 同步读取命中内存或还没写完的内容时立即返回，否则在当前线程读磁盘，不等待排队中的写入和清空。
/// - 没有 block 的 removeObjectForKey:、removeAllObjects，以及 totalCost，会等待这个实例排队中的磁盘操作完成。
/// - 进入后台或内存警告时清空内存，内存中的内容最多保留 12 小时。
/// - 所有 block 都不在内部队列上执行，可以在其中继续使用缓存。
@interface HJNetworkCache : NSObject <HJNetworkCacheStorage>

#pragma mark - Attribute

@property (copy, readonly) NSString *name;
/// 内存上限，单位字节，默认 20 MB，在 App 扩展里默认 2 MB。超出时先删除最久没有使用的内容，磁盘中仍然保留。
@property (assign) NSUInteger memoryCostLimit;
/// 内存中最多保留的条数，默认 1000。
@property (assign) NSUInteger memoryCountLimit;
/// 磁盘上限，单位字节，默认 NSUIntegerMax，即不限制。超出后在后台删除最久没有使用的内容。
@property (assign) NSUInteger diskCostLimit;

#pragma mark - Initializer

- (instancetype)init UNAVAILABLE_ATTRIBUTE;
+ (instancetype)new UNAVAILABLE_ATTRIBUTE;

/// 默认缓存，位于 Library/Caches/HJNetworkCache
+ (HJNetworkCache *)sharedCache;

/// 独立的缓存，例如每个用户一个，退出登录时可以单独清空。目录不存在时会创建，失败时返回 nil。
/// 同一个目录返回同一个实例，不论路径怎么写（例如经过符号链接）；调用方需要持有它，否则释放后内存缓存随之丢失。
/// 一个目录同时只能由一个进程使用。App 和扩展要共用目录时，用 cacheWithPath:multiProcess:。
+ (nullable HJNetworkCache *)cacheWithPath:(NSString *)path;

/// multiProcess 为 YES 时，App 和扩展可以同时使用同一个目录（在 App Group 容器里）：
/// - 使用这个目录的每个进程都要传 YES，否则会丢失写入，或读到旧数据。
/// - 一个进程的写入、删除和清空到达磁盘后，其他进程就能读到；没有 block 的 removeObjectForKey:、removeAllObjects 返回时已经完成。
/// - 本进程还没写完的内容，读到的是本进程的新值，它写完后会覆盖其他进程在此之前的写入。
/// - 各项上限由每个进程各自设置，应设成一样。
/// 路径已经在本进程里用 cacheWithPath: 打开时返回 nil。
+ (nullable HJNetworkCache *)cacheWithPath:(NSString *)path multiProcess:(BOOL)multiProcess;

#pragma mark - Access Methods

- (BOOL)containsObjectForKey:(NSString *)key;
- (void)containsObjectForKey:(NSString *)key withBlock:(nullable void(^)(NSString *key, BOOL contains))block;

- (nullable id<NSCoding>)objectForKey:(NSString *)key;
- (void)objectForKey:(NSString *)key withBlock:(nullable void(^)(NSString *key, id<NSCoding> _Nullable object))block;

/// 读取附加数据，按 NSSecureCoding 解码，只支持下面的类型（包括放在容器里）：
/// NSDictionary、NSArray、NSSet、NSOrderedSet、NSString、NSAttributedString、NSNumber、NSValue、NSDate、NSData、
/// NSURL、NSUUID、NSNull、NSError、NSIndexSet、NSLocale。
/// 含有其他类型或数据损坏时返回 nil，并输出日志。其他 NSSecureCoding 类型用 extendedDataOfClass:forKey:。
- (nullable id)extendedDataForKey:(NSString *)key;
/// 读取附加数据，只接受 cls 类型（NSSecureCoding），其他类型返回 nil
- (nullable id)extendedDataOfClass:(Class)cls forKey:(NSString *)key;

/// extendedData 需要支持 NSSecureCoding；object 和 extendedData 都不能为 nil，否则不写入。
/// object 里的可变数据、字符串和容器（包括嵌套的）保存为不可变的副本，之后修改原来的对象不影响缓存。
/// 所以读回的也不可变，例如存入 NSMutableArray，读回的是 NSArray。需要修改时先 mutableCopy，嵌套的容器也要逐层复制。
- (void)setObject:(nullable id<NSCoding>)object forKey:(NSString *)key withExtendedData:(id)extendedData;

- (void)removeObjectForKey:(NSString *)key;
- (void)removeObjectForKey:(NSString *)key withBlock:(nullable void(^)(NSString *key))block;

- (void)removeAllObjects;
- (void)removeAllObjectsWithBlock:(nullable void(^)(void))block;

- (void)removeAllObjectsWithProgressBlock:(nullable void(^)(int removedCount, int totalCount))progress
                                 endBlock:(nullable void(^)(BOOL error))end;

/// The size on the disk. Waits until all changes asked for so far are written: an app extension calls it before it ends.
- (NSInteger)totalCost;

@end

NS_ASSUME_NONNULL_END
