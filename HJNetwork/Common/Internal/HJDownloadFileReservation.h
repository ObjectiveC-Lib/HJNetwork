#import <Foundation/Foundation.h>
#import <sys/stat.h>

NS_ASSUME_NONNULL_BEGIN

/// Also protects operations that must open a file and claim its identity together.
FOUNDATION_EXPORT NSObject *HJDownloadFilesLock(void);
FOUNDATION_EXPORT NSString *HJPathKey(NSString *path);
FOUNDATION_EXPORT NSArray<NSNumber *> *HJFileIdentity(const struct stat *info);
FOUNDATION_EXPORT NSArray<NSNumber *> * _Nullable HJFileIdentityAtPath(NSString *path);

/// What identifies `path` within the sandbox at `home`, nil if it is somewhere else. The system can move the sandbox, for
/// example when the app is updated, but not what is in it.
FOUNDATION_EXPORT NSString * _Nullable HJPathInSandbox(NSString *path, NSString *home);

/// The folder in the temporary directory for files that are not finished
FOUNDATION_EXPORT NSString *HJIncompleteFilesFolder(void);
/// A new name that no other process knows, on the volume of `path`, so the file can be renamed to `path`. In the temporary
/// directory, where the system removes it if the app is ended meanwhile: nobody could find it any more. Next to `path` if
/// that is on another volume, or its folder doesn't exist.
FOUNDATION_EXPORT NSString *HJPrivatePathForPath(NSString *path);

@interface HJDownloadFileReservation : NSObject

- (BOOL)claimFile:(id)file;
/// Claims the new path and releases all previous claims in the same operation.
- (BOOL)replaceClaimsWithFile:(id)file;
- (BOOL)isFileUsedByAnother:(id)file;
- (void)releaseFiles;

/// Returns NO if another download owns the path or the file at it. While the block runs, no download can claim the
/// destination as an incomplete file. Two downloads can still commit to the same destination.
+ (BOOL)performWithTargetPath:(NSString *)path
                      owner:(nullable HJDownloadFileReservation *)owner
                      block:(NS_NOESCAPE dispatch_block_t)block;

@end

NS_ASSUME_NONNULL_END
