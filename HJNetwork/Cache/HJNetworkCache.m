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
#import <sys/param.h>

static const NSUInteger kHJMemoryCostLimit = 20 << 20;
static const NSUInteger kHJExtensionMemoryCostLimit = 2 << 20;
static const NSUInteger kHJMemoryCountLimit = 1000;

static dispatch_queue_t HJNetworkCacheCallbackQueue(void) {
    return dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
}

/// The same for all paths to one folder, also through links. The folder is made first: before, there is nothing to resolve.
static NSString *HJFolderKey(NSString *path) {
    char real[PATH_MAX];
    [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    if (!realpath(path.fileSystemRepresentation, real)) return path;   // HJCache fails too, and says why
    return [NSFileManager.defaultManager stringWithFileSystemRepresentation:real length:strlen(real)];
}

/// What is stored for a key; immutable.
@interface HJNetworkCacheEntry : NSObject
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

@end

@interface HJNetworkCache ()
@property (nonatomic, strong, readonly) HJMemoryCache *memoryCache;
@property (nonatomic, strong, readonly) HJDiskCache *diskCache;
@end

@implementation HJNetworkCache {
    /// Memory and disk. With several processes it knows what the others have changed since it was read.
    HJCommonCache *_cache;
    /// Makes a change and its place in the disk queue one step. Never held while waiting for the disk.
    NSLock *_lock;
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
    return [self cacheWithPath:path multiProcess:NO];
}

+ (HJNetworkCache *)cacheWithPath:(NSString *)path multiProcess:(BOOL)multiProcess {
    if (path.length == 0) return nil;
    path = path.stringByStandardizingPath;
    NSString *key = HJFolderKey(path);
    
    // Two instances on one path would not see each other's changes in memory
    static NSMapTable<NSString *, HJNetworkCache *> *instances;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instances = [NSMapTable strongToWeakObjectsMapTable];
    });
    @synchronized (instances) {
        HJNetworkCache *cache = [instances objectForKey:key];
        if (!cache) {
            cache = [[HJNetworkCache alloc] initWithPath:path multiProcess:multiProcess];
            if (cache) [instances setObject:cache forKey:key];
        }
        // The other processes would not learn of its changes
        return multiProcess && !cache.diskCache.multiProcess ? nil : cache;
    }
}

- (nullable instancetype)initWithPath:(NSString *)path multiProcess:(BOOL)multiProcess {
    HJCommonCache *cache = [[HJCommonCache alloc] initWithPath:path threshold:0 multiProcess:multiProcess];
    if (!cache) return nil;
    
    self = [super init];
    if (self) {
        _lock = [NSLock new];
        _pendingChanges = [NSMutableDictionary dictionary];
        _name = [path lastPathComponent];
        
        // A thread that waits for the queue raises its priority meanwhile
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        attr = dispatch_queue_attr_make_with_autorelease_frequency(attr, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
        _diskQueue = dispatch_queue_create("com.hj.hjrequest.caching", attr);
        
        _cache = cache;
        _diskCache = cache.diskCache;
        _memoryCache = cache.memoryCache;
        _memoryCache.shouldRemoveAllObjectsOnMemoryWarning = YES;
        _memoryCache.shouldRemoveAllObjectsWhenEnteringBackground = YES;
        _memoryCache.countLimit = kHJMemoryCountLimit;
        // The system ends an app extension that uses more than its small share of the memory
        BOOL isExtension = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
        _memoryCache.costLimit = isExtension ? kHJExtensionMemoryCostLimit : kHJMemoryCostLimit;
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

/// Reads find the change from now on, memory and disk have it in turn. entry without object: removes the key.
- (void)changeKey:(NSString *)key to:(HJNetworkCacheEntry *)entry completion:(nullable dispatch_block_t)completion {
    key = [key copy];
    [_lock lock];
    _pendingChanges[key] = entry;
    dispatch_async(_diskQueue, ^{
        [self->_cache storeObject:entry.object forKey:key extendedData:entry.extendedData];
        [self->_lock lock];
        if (self->_pendingChanges[key] == entry) [self->_pendingChanges removeObjectForKey:key];
        [self->_lock unlock];
        if (completion) completion();
    });
    [_lock unlock];
}

/// Reads find nothing from now on, the block clears memory and disk in turn.
- (void)clearWithBlock:(dispatch_block_t)block {
    [_lock lock];
    _pendingClears += 1;
    [_pendingChanges removeAllObjects];
    dispatch_async(_diskQueue, ^{
        block();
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

/// What the changes on their way to the disk say about the key. NO: ask the cache.
- (BOOL)findPendingEntry:(HJNetworkCacheEntry **)entry forKey:(NSString *)key {
    [_lock lock];
    HJNetworkCacheEntry *pending = _pendingChanges[key];
    BOOL cleared = _pendingClears > 0;
    [_lock unlock];
    *entry = pending.object ? pending : nil;
    return pending || cleared;
}

- (HJNetworkCacheEntry *)entryForKey:(NSString *)key {
    if (!key) return nil;
    
    HJNetworkCacheEntry *entry = nil;
    if ([self findPendingEntry:&entry forKey:key]) return entry;
    // On the thread of the caller: reads do not wait for the writes in the queue. A damaged file is removed.
    NSData *extendedData = nil;
    id<NSCoding> object = [_cache objectForKey:key extendedData:&extendedData];
    return object ? [[HJNetworkCacheEntry alloc] initWithObject:object extendedData:extendedData] : nil;
}

#pragma mark - Access Methods

- (BOOL)containsObjectForKey:(NSString *)key {
    if (!key) return NO;
    HJNetworkCacheEntry *entry = nil;
    if ([self findPendingEntry:&entry forKey:key]) return entry != nil;
    return [_cache containsObjectForKey:key];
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

/// Recursively snapshots mutable Foundation values and collections into immutable copies so the caller cannot mutate
/// them before background disk archiving runs. Guards against cycles with `visited`.
static id HJImmutableSnapshot(id object, NSHashTable *visited) {
    if (!object) return nil;
    if ([object isKindOfClass:[NSData class]]) return [(NSData *)object copy];
    if ([object isKindOfClass:[NSString class]]) return [(NSString *)object copy];
    if ([object isKindOfClass:[NSAttributedString class]]) return [(NSAttributedString *)object copy];
    if ([object isKindOfClass:[NSIndexSet class]]) return [(NSIndexSet *)object copy];
    if ([object isKindOfClass:[NSCharacterSet class]]) return [(NSCharacterSet *)object copy];

    BOOL isArray = [object isKindOfClass:[NSArray class]];
    BOOL isDict = !isArray && [object isKindOfClass:[NSDictionary class]];
    BOOL isSet = !isArray && !isDict && [object isKindOfClass:[NSSet class]];
    BOOL isOrderedSet = !isArray && !isDict && !isSet && [object isKindOfClass:[NSOrderedSet class]];
    if (!isArray && !isDict && !isSet && !isOrderedSet) return object;

    if ([visited containsObject:object]) return object;
    [visited addObject:object];

    id result = object;
    if (isArray) {
        NSArray *array = object;
        NSMutableArray *copied = [NSMutableArray arrayWithCapacity:array.count];
        for (id item in array) [copied addObject:HJImmutableSnapshot(item, visited)];
        result = [copied copy];
    } else if (isDict) {
        NSDictionary *dict = object;
        NSMutableDictionary *copied = [NSMutableDictionary dictionaryWithCapacity:dict.count];
        [dict enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
            id keyCopy = [key conformsToProtocol:@protocol(NSCopying)] ? [key copy] : key;
            copied[keyCopy] = HJImmutableSnapshot(value, visited);
        }];
        result = [copied copy];
    } else if (isSet) {
        NSSet *set = object;
        NSMutableSet *copied = [NSMutableSet setWithCapacity:set.count];
        for (id item in set) [copied addObject:HJImmutableSnapshot(item, visited)];
        result = [copied copy];
    } else if (isOrderedSet) {
        NSOrderedSet *orderedSet = object;
        NSMutableOrderedSet *copied = [NSMutableOrderedSet orderedSetWithCapacity:orderedSet.count];
        for (id item in orderedSet) [copied addObject:HJImmutableSnapshot(item, visited)];
        result = [copied copy];
    }

    [visited removeObject:object];
    return result;
}

static NSSet<Class> *HJExtendedDataAllowedClasses(void) {
    static NSSet<Class> *classes = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        classes = [NSSet setWithObjects:
                   [NSDictionary class], [NSArray class], [NSSet class], [NSOrderedSet class],
                   [NSString class], [NSNumber class], [NSDate class], [NSData class],
                   [NSURL class], [NSUUID class], [NSNull class], [NSError class],
                   [NSIndexSet class], [NSValue class], [NSLocale class], [NSAttributedString class], nil];
    });
    return classes;
}

- (nullable id)extendedDataForKey:(NSString *)key {
    NSData *data = [self entryForKey:key].extendedData;
    if (!data) return nil;
    
    NSError *error = nil;
    NSKeyedUnarchiver *unarchiver = [[NSKeyedUnarchiver alloc] initForReadingFromData:data error:&error];
    unarchiver.requiresSecureCoding = YES;
    id extendedData = [unarchiver decodeTopLevelObjectOfClasses:HJExtendedDataAllowedClasses()
                                                         forKey:NSKeyedArchiveRootObjectKey
                                                          error:&error];
    [unarchiver finishDecoding];
    if (!extendedData) HJLog(nil, @"Cache: the extended data of %@ cannot be read, error = %@", key, error);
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
    
    // The disk is written later, the caller may change mutable values or nested collections before
    object = HJImmutableSnapshot(object, [NSHashTable hashTableWithOptions:NSPointerFunctionsObjectPointerPersonality]);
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
    [self clearWithBlock:^{
        [self->_cache removeAllObjects];
        if (block) dispatch_async(HJNetworkCacheCallbackQueue(), block);
    }];
}

- (void)removeAllObjectsWithProgressBlock:(nullable void(^)(int removedCount, int totalCount))progress
                                 endBlock:(nullable void(^)(BOOL error))end {
    dispatch_queue_t callbackQueue = dispatch_queue_create("com.hj.hjrequest.caching.progress", DISPATCH_QUEUE_SERIAL);
    [self clearWithBlock:^{
        // Removes on another queue: wait, or the next write could be removed as well
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [self->_cache removeAllObjectsWithProgressBlock:^(int removedCount, int totalCount) {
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

- (void)invalidateItemForKey:(NSString *)key {
    [self removeObjectForKey:key withBlock:nil];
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
