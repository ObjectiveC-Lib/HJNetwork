//
//  HJNetworkCache.m
//  HJNetwork
//
//  Created by navy on 2019/3/7.
//  Copyright © 2019 HJNetwork. All rights reserved.
//

#import "HJNetworkCache.h"
#if __has_include(<HJCache/HJCache.h>)
#import <HJCache/HJCache.h>
#else
#import "HJCache.h"
#endif
#if __has_include(<HJNetwork/HJNetworkLog.h>)
#import <HJNetwork/HJNetworkLog.h>
#else
#import "HJNetworkLog.h"
#endif

static const NSUInteger kHJMemoryCostLimit = 20 << 20;
static const NSUInteger kHJMemoryCountLimit = 1000;

static dispatch_queue_t HJNetworkCacheCallbackQueue(void) {
    return dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
}

/// What is stored for a key; immutable.
///
/// HJDiskCache takes and returns the extended data attached to the object it stores. With an entry as this object, that
/// is never the object of the caller, which can be shared: there is only one empty NSData.
@interface HJNetworkCacheEntry : NSObject <NSCoding>
@property (nonatomic, strong, readonly, nullable) id<NSCoding> object;
@property (nonatomic, strong, readonly, nullable) NSData *extendedData;  // archived
@end

@implementation HJNetworkCacheEntry

- (instancetype)initWithObject:(nullable id<NSCoding>)object extendedData:(nullable NSData *)extendedData {
    self = [super init];
    if (self) {
        _object = object;
        _extendedData = extendedData;
    }
    return self;
}

- (NSUInteger)cost {
    NSUInteger size = [(id)_object isKindOfClass:[NSData class]] ? [(NSData *)_object length] : 0;
    return size + _extendedData.length;
}

#pragma mark - File format: the archived object, without the entry

+ (NSData *)archivedObject:(id)object {
    if ([object isKindOfClass:[HJNetworkCacheEntry class]]) object = ((HJNetworkCacheEntry *)object).object;
    NSError *error = nil;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:object requiringSecureCoding:NO error:&error];
    if (!data) HJLog(nil, @"Cache: the object cannot be archived, error = %@", error);
    return data;
}

/// The object is nil if the file is damaged
+ (instancetype)entryWithArchivedObject:(NSData *)data {
    NSKeyedUnarchiver *unarchiver = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:nil];
    unarchiver.requiresSecureCoding = NO;
    id object = [unarchiver decodeTopLevelObjectForKey:NSKeyedArchiveRootObjectKey error:nil];
    [unarchiver finishDecoding];
    return [[self alloc] initWithObject:object extendedData:nil];
}

#pragma mark - NSCoding

// HJDiskCache asks for it, but leaves the archiving to the methods above

- (instancetype)initWithCoder:(NSCoder *)coder {
    return [self initWithObject:[coder decodeObject] extendedData:nil];
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_object];
}

@end

@interface HJNetworkCache ()
@property (nonatomic, strong, readonly) HJMemoryCache *memoryCache;
@property (nonatomic, strong, readonly) HJDiskCache *diskCache;
@end

@implementation HJNetworkCache {
    /// Makes a change of the memory cache and the matching disk work one step. Never held while waiting for the disk.
    NSLock *_lock;
    /// Counts the changes: what was read from the disk is kept in memory only if nothing changed meanwhile.
    NSUInteger _changes;
    /// The last change of each key that has not reached the disk, an entry without object for a removed key.
    /// Together with the clears below it lets a read answer without waiting for the disk queue.
    NSMutableDictionary<NSString *, HJNetworkCacheEntry *> *_pendingChanges;
    /// How often the disk still has to be cleared. Until then its content does not count.
    NSUInteger _pendingClears;
    /// The changes of the disk, in the order they were asked for. An instance stays alive until its work is done.
    dispatch_queue_t _diskQueue;
}

#pragma mark - Initializer

+ (HJNetworkCache *)sharedCache {
    static HJNetworkCache *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *cachePath = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
        instance = [self cacheWithPath:[cachePath stringByAppendingPathComponent:@"HJNetworkCache"]];
    });
    return instance;
}

+ (HJNetworkCache *)cacheWithPath:(NSString *)path {
    if (path.length == 0) return nil;
    path = path.stringByStandardizingPath;
    
    // Two instances on one path would not see each other's changes in memory
    static NSMapTable<NSString *, HJNetworkCache *> *instances;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instances = [NSMapTable strongToWeakObjectsMapTable];
    });
    @synchronized (instances) {
        HJNetworkCache *cache = [instances objectForKey:path];
        if (!cache) {
            cache = [[HJNetworkCache alloc] initWithPath:path];
            if (cache) [instances setObject:cache forKey:path];
        }
        return cache;
    }
}

- (nullable instancetype)initWithPath:(NSString *)path {
    HJDiskCache *diskCache = [[HJDiskCache alloc] initWithPath:path inlineThreshold:0];
    if (!diskCache) return nil;
    
    self = [super init];
    if (self) {
        _lock = [NSLock new];
        _pendingChanges = [NSMutableDictionary dictionary];
        _name = [path lastPathComponent];
        
        // A thread that waits for the queue raises its priority meanwhile
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        attr = dispatch_queue_attr_make_with_autorelease_frequency(attr, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
        _diskQueue = dispatch_queue_create("com.hj.hjrequest.caching", attr);
        
        diskCache.customArchiveBlock = ^(id object) { return [HJNetworkCacheEntry archivedObject:object]; };
        diskCache.customUnarchiveBlock = ^(NSData *data) { return (id)[HJNetworkCacheEntry entryWithArchivedObject:data]; };
        _diskCache = diskCache;
        
        _memoryCache = [HJMemoryCache new];
        _memoryCache.name = _name;
        _memoryCache.shouldRemoveAllObjectsOnMemoryWarning = YES;
        _memoryCache.shouldRemoveAllObjectsWhenEnteringBackground = YES;
        _memoryCache.countLimit = kHJMemoryCountLimit;
        _memoryCache.costLimit = kHJMemoryCostLimit;
        _memoryCache.ageLimit = 12 * 60 * 60;
        
        [self addDoNotBackupAttribute:path];
    }
    return self;
}

- (void)addDoNotBackupAttribute:(NSString *)path {
    NSURL *url = [NSURL fileURLWithPath:path];
    NSError *error = nil;
    [url setResourceValue:[NSNumber numberWithBool:YES] forKey:NSURLIsExcludedFromBackupKey error:&error];
    if (error) {
        HJLog(nil, @"Cache: cannot exclude %@ from the backup, error = %@", path, error);
    }
}

#pragma mark - Limits

- (NSUInteger)memoryCostLimit { return _memoryCache.costLimit; }
- (void)setMemoryCostLimit:(NSUInteger)limit { _memoryCache.costLimit = limit; }

- (NSUInteger)memoryCountLimit { return _memoryCache.countLimit; }
- (void)setMemoryCountLimit:(NSUInteger)limit { _memoryCache.countLimit = limit; }

- (NSUInteger)diskCostLimit { return _diskCache.costLimit; }
- (void)setDiskCostLimit:(NSUInteger)limit { _diskCache.costLimit = limit; }

#pragma mark - Entries

/// Changes the memory cache now and the disk cache in turn. entry without object: removes the key.
- (void)changeKey:(NSString *)key to:(HJNetworkCacheEntry *)entry completion:(nullable dispatch_block_t)completion {
    key = [key copy];
    [_lock lock];
    _changes += 1;
    _pendingChanges[key] = entry;
    if (entry.object) {
        [_memoryCache setObject:entry forKey:key withCost:entry.cost];
    } else {
        [_memoryCache removeObjectForKey:key];
    }
    dispatch_async(_diskQueue, ^{
        if (entry.object) {
            [HJDiskCache setExtendedData:entry.extendedData toObject:entry];
            [self->_diskCache setObject:entry forKey:key];
        } else {
            [self->_diskCache removeObjectForKey:key];
        }
        [self->_lock lock];
        if (self->_pendingChanges[key] == entry) [self->_pendingChanges removeObjectForKey:key];
        [self->_lock unlock];
        if (completion) completion();
    });
    [_lock unlock];
}

/// Clears the memory cache now and the disk cache, with the block, in turn.
- (void)clearWithDiskBlock:(dispatch_block_t)diskBlock {
    [_lock lock];
    _changes += 1;
    _pendingClears += 1;
    [_pendingChanges removeAllObjects];
    [_memoryCache removeAllObjects];
    dispatch_async(_diskQueue, ^{
        diskBlock();
        [self->_lock lock];
        self->_pendingClears -= 1;
        [self->_lock unlock];
    });
    [_lock unlock];
}

/// Waits for the disk work asked for so far
- (void)waitForDisk {
    dispatch_sync(_diskQueue, ^{});
}

/// What the memory or the changes on their way to the disk say about the key. NO: the disk is up to date, ask it.
- (BOOL)findEntry:(HJNetworkCacheEntry **)entry forKey:(NSString *)key changes:(NSUInteger *)changes {
    *entry = [_memoryCache objectForKey:key];
    if (*entry) return YES;
    
    [_lock lock];
    HJNetworkCacheEntry *pending = _pendingChanges[key];
    BOOL cleared = _pendingClears > 0;
    if (changes) *changes = _changes;
    [_lock unlock];
    if (pending.object) *entry = pending;
    return pending || cleared;
}

- (HJNetworkCacheEntry *)entryForKey:(NSString *)key {
    if (!key) return nil;
    
    HJNetworkCacheEntry *entry = nil;
    NSUInteger changes = 0;
    if ([self findEntry:&entry forKey:key changes:&changes]) return entry;
    
    // On the thread of the caller: HJDiskCache is thread-safe, and reads do not wait for the writes in the queue
    HJNetworkCacheEntry *stored = (HJNetworkCacheEntry *)[_diskCache objectForKey:key];
    if (!stored) return nil;
    if (!stored.object) {
        [self removeDamagedFileForKey:key changes:changes];
        return nil;
    }
    entry = [[HJNetworkCacheEntry alloc] initWithObject:stored.object extendedData:[HJDiskCache getExtendedDataFromObject:stored]];
    
    [_lock lock];
    if (changes == _changes) {
        [_memoryCache setObject:entry forKey:key withCost:entry.cost];
    }
    [_lock unlock];
    return entry;
}

/// Not if something changed since the file was read: it can be a new one by now. The next read finds it again otherwise.
- (void)removeDamagedFileForKey:(NSString *)key changes:(NSUInteger)changes {
    dispatch_async(_diskQueue, ^{
        [self->_lock lock];
        BOOL unchanged = changes == self->_changes;
        [self->_lock unlock];
        // A change asked for from now on comes later in this queue
        if (unchanged) [self->_diskCache removeObjectForKey:key];
    });
}

#pragma mark - Access Methods

- (BOOL)containsObjectForKey:(NSString *)key {
    if (!key) return NO;
    HJNetworkCacheEntry *entry = nil;
    if ([self findEntry:&entry forKey:key changes:NULL]) return entry != nil;
    return [_diskCache containsObjectForKey:key];
}

- (void)containsObjectForKey:(NSString *)key withBlock:(nullable void(^)(NSString *key, BOOL contains))block {
    if (!block) return;
    
    dispatch_async(HJNetworkCacheCallbackQueue(), ^{
        block(key, [self containsObjectForKey:key]);
    });
}

- (nullable id<NSCoding>)objectForKey:(NSString *)key {
    return [self entryForKey:key].object;
}

- (void)objectForKey:(NSString *)key withBlock:(nullable void(^)(NSString *key, id<NSCoding> object))block {
    if (!key || !block) return;
    
    dispatch_async(HJNetworkCacheCallbackQueue(), ^{
        id<NSCoding> object = [self objectForKey:key];
        dispatch_async(dispatch_get_main_queue(), ^{
            block(key, object);
        });
    });
}

- (nullable id)extendedDataForKey:(NSString *)key {
    NSData *data = [self entryForKey:key].extendedData;
    if (!data) return nil;
    
    // Any class is possible here. Unlike unarchiveObjectWithData: this does not throw on damaged data.
    NSKeyedUnarchiver *unarchiver = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:nil];
    unarchiver.requiresSecureCoding = NO;
    id extendedData = [unarchiver decodeTopLevelObjectForKey:NSKeyedArchiveRootObjectKey error:nil];
    [unarchiver finishDecoding];
    return extendedData;
}

- (nullable id)extendedDataOfClass:(Class)cls forKey:(NSString *)key {
    NSData *data = [self entryForKey:key].extendedData;
    if (!data) return nil;
    // The unarchiver lets strings, numbers and the like through whatever the class
    id extendedData = [NSKeyedUnarchiver unarchivedObjectOfClass:cls fromData:data error:nil];
    return [extendedData isKindOfClass:cls] ? extendedData : nil;
}

- (void)setObject:(nullable id<NSCoding>)object forKey:(NSString *)key withExtendedData:(id)extendedData {
    if (!key || !object || !extendedData) return;
    
    NSError *error = nil;
    NSData *archivedData = [NSKeyedArchiver archivedDataWithRootObject:extendedData requiringSecureCoding:YES error:&error];
    if (!archivedData) {
        HJLog(nil, @"Cache: the extended data cannot be archived, error = %@", error);
        return;
    }
    
    // The disk is written later, the caller may change its mutable data before
    if ([(id)object isKindOfClass:[NSData class]]) object = [(NSData *)object copy];
    [self changeKey:key to:[[HJNetworkCacheEntry alloc] initWithObject:object extendedData:archivedData] completion:nil];
}

- (void)removeObjectForKey:(NSString *)key {
    if (!key) return;
    [self removeObjectForKey:key withBlock:nil];
    [self waitForDisk];
}

- (void)removeObjectForKey:(NSString *)key withBlock:(nullable void(^)(NSString *key))block {
    dispatch_block_t completion = !block ? nil : ^{
        dispatch_async(HJNetworkCacheCallbackQueue(), ^{ block(key); });
    };
    if (key) {
        [self changeKey:key to:[[HJNetworkCacheEntry alloc] initWithObject:nil extendedData:nil] completion:completion];
    } else if (completion) {
        completion();
    }
}

- (void)removeAllObjects {
    [self removeAllObjectsWithBlock:nil];
    [self waitForDisk];
}

- (void)removeAllObjectsWithBlock:(void(^)(void))block {
    [self clearWithDiskBlock:^{
        [self->_diskCache removeAllObjects];
        if (block) dispatch_async(HJNetworkCacheCallbackQueue(), block);
    }];
}

- (void)removeAllObjectsWithProgressBlock:(nullable void(^)(int removedCount, int totalCount))progress
                                 endBlock:(nullable void(^)(BOOL error))end {
    dispatch_queue_t callbackQueue = dispatch_queue_create("com.hj.hjrequest.caching.progress", DISPATCH_QUEUE_SERIAL);
    [self clearWithDiskBlock:^{
        // Removes on the queue of the disk cache: wait, or the next write could be removed as well
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [self->_diskCache removeAllObjectsWithProgressBlock:^(int removedCount, int totalCount) {
            if (progress) dispatch_async(callbackQueue, ^{ progress(removedCount, totalCount); });
        } endBlock:^(BOOL error) {
            if (end) dispatch_async(callbackQueue, ^{ end(error); });
            dispatch_semaphore_signal(done);
        }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    }];
}

#pragma mark - HJNetworkCacheStorage

- (HJNetworkCacheItem *)itemForKey:(NSString *)key {
    HJNetworkCacheEntry *entry = [self entryForKey:key];
    id object = entry.object;
    if (!entry.extendedData || ![object isKindOfClass:[NSData class]]) return nil;
    return [[HJNetworkCacheItem alloc] initWithData:object metadata:entry.extendedData];
}

- (void)setItem:(HJNetworkCacheItem *)item forKey:(NSString *)key {
    if (!key || !item.data || !item.metadata) return;
    [self changeKey:key to:[[HJNetworkCacheEntry alloc] initWithObject:item.data extendedData:item.metadata] completion:nil];
}

#pragma mark -

- (NSInteger)totalCost {
    [self waitForDisk];
    return [_diskCache totalCost];
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<%@: %p> (%@)", self.class, self, _name];
}

@end
