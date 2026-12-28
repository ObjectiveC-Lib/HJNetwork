#import "HJDownloadFileReservation.h"
#import <sys/param.h>
#import <unistd.h>

/// The incomplete files of the downloads that have not ended, so that no two use the same one: their paths, and their
/// identities once they exist. Different paths can lead to one file, for example through links. Guarded by @synchronized.
static NSMutableSet *HJFilesInUse(void) {
    static NSMutableSet *files = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        files = [NSMutableSet set];
    });
    return files;
}

/// The targets that are being replaced, with their identities if they existed: an incomplete file must not be there
/// meanwhile. Guarded by HJFilesInUse.
static NSCountedSet *HJTargetsInUse(void) {
    static NSCountedSet *targets = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        targets = [NSCountedSet set];
    });
    return targets;
}

/// The same for all paths through links to the folder, and for all names of one file on its volume: there the case of
/// the letters doesn't matter, unless the volume is case-sensitive. Folders that don't exist yet go by the nearest one
/// that does, so the key stays the same once they are made.
NSString *HJPathKey(NSString *path) {
    NSString *standardized = path.stringByStandardizingPath;
    NSString *existing = standardized.stringByDeletingLastPathComponent;
    NSMutableArray<NSString *> *missing = [NSMutableArray arrayWithObject:standardized.lastPathComponent];
    char resolved[PATH_MAX];
    while (!realpath(existing.fileSystemRepresentation, resolved)) {
        NSString *parent = existing.stringByDeletingLastPathComponent;
        if (errno != ENOENT || [parent isEqualToString:existing]) return standardized;
        [missing insertObject:existing.lastPathComponent atIndex:0];
        existing = parent;
    }
    NSString *folder = [NSFileManager.defaultManager stringWithFileSystemRepresentation:resolved length:strlen(resolved)];
    NSString *key = [folder stringByAppendingPathComponent:[NSString pathWithComponents:missing]].decomposedStringWithCanonicalMapping;
    if (pathconf(resolved, _PC_CASE_SENSITIVE) == 0) {
        key = [key stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil];
    }
    return key;
}

NSArray<NSNumber *> *HJFileIdentity(const struct stat *info) {
    return @[@(info->st_dev), @(info->st_ino)];
}

/// nil if there is no file
NSArray<NSNumber *> *HJFileIdentityAtPath(NSString *path) {
    struct stat info;
    return path.length > 0 && lstat(path.fileSystemRepresentation, &info) == 0 ? HJFileIdentity(&info) : nil;
}

NSString *HJPathInSandbox(NSString *path, NSString *home) {
    // The system uses both /var and /private/var for the same folder
    NSString *(^normalized)(NSString *) = ^(NSString *path) {
        NSString *standardized = path.stringByStandardizingPath;
        return [standardized hasPrefix:@"/private/var/"] ? [standardized substringFromIndex:@"/private".length] : standardized;
    };
    NSString *folder = normalized(home), *file = normalized(path);
    if (folder.length <= 1 || ![file hasPrefix:[folder stringByAppendingString:@"/"]]) return nil;
    return [@"sandbox:" stringByAppendingString:[file substringFromIndex:folder.length]];
}

NSString *HJIncompleteFilesFolder(void) {
    return [NSTemporaryDirectory() stringByAppendingPathComponent:@"HJSessionIncomplete"];
}

NSString *HJPrivatePathForPath(NSString *path) {
    NSString *folder = HJIncompleteFilesFolder(), *pathFolder = path.stringByDeletingLastPathComponent;
    [[NSFileManager new] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    struct stat info, pathInfo;
    BOOL isSameVolume = stat(folder.fileSystemRepresentation, &info) == 0 &&
                        stat(pathFolder.fileSystemRepresentation, &pathInfo) == 0 && info.st_dev == pathInfo.st_dev;
    NSString *name = [NSUUID.UUID.UUIDString stringByAppendingString:@".hj-incomplete"];
    return [isSameVolume ? folder : pathFolder stringByAppendingPathComponent:name];
}

NSObject *HJDownloadFilesLock(void) {
    return HJFilesInUse();
}

@implementation HJDownloadFileReservation {
    NSMutableSet *_claims;
}

- (instancetype)init {
    self = [super init];
    if (self) _claims = [NSMutableSet set];
    return self;
}

- (void)dealloc {
    [self releaseFiles];
}

- (BOOL)claimFile:(id)file {
    NSMutableSet *files = HJFilesInUse();
    @synchronized (files) {
        if ([_claims containsObject:file]) return YES;
        if ([files containsObject:file] || [HJTargetsInUse() containsObject:file]) return NO;
        [files addObject:file];
        [_claims addObject:file];
        return YES;
    }
}

- (BOOL)replaceClaimsWithFile:(id)file {
    NSMutableSet *files = HJFilesInUse();
    @synchronized (files) {
        if (![self claimFile:file]) return NO;
        [_claims removeObject:file];
        [files minusSet:_claims];
        [_claims setSet:[NSSet setWithObject:file]];
        return YES;
    }
}

- (BOOL)isFileUsedByAnother:(id)file {
    NSMutableSet *files = HJFilesInUse();
    @synchronized (files) {
        return [files containsObject:file] && ![_claims containsObject:file];
    }
}

- (void)releaseFiles {
    NSMutableSet *files = HJFilesInUse();
    @synchronized (files) {
        [files minusSet:_claims];
        [_claims removeAllObjects];
    }
}

+ (BOOL)performWithTargetPath:(NSString *)path
                      owner:(HJDownloadFileReservation *)owner
                      block:(NS_NOESCAPE dispatch_block_t)block {
    NSMutableSet *files = HJFilesInUse();
    NSCountedSet *targets = HJTargetsInUse();
    NSArray *keys = nil;
    @synchronized (files) {
        NSString *key = HJPathKey(path);
        NSArray *identity = HJFileIdentityAtPath(path);
        keys = identity ? @[key, identity] : @[key];
        NSSet *ownerClaims = owner ? owner->_claims : nil;
        for (id file in keys) {
            if ([files containsObject:file] && ![ownerClaims containsObject:file]) return NO;
        }
        for (id file in keys) [targets addObject:file];
    }
    @try {
        block();
    } @finally {
        @synchronized (files) {
            for (id file in keys) [targets removeObject:file];
        }
    }
    return YES;
}

@end
