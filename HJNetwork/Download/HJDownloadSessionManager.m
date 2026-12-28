//
//  HJDownloadSessionManager.m
//  HJNetwork
//
//  Created by navy on 2022/5/18.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJDownloadSessionManager.h"
#if __has_include(<HJNetwork/HJNetworkUtility.h>)
#import <HJNetwork/HJNetworkUtility.h>
#else
#import "HJNetworkUtility.h"
#endif
#import "HJNetworkConfigPrivate.h"
#import "HJDNSCookieIsolation.h"
#import "HJDownloadFileReservation.h"
#import <copyfile.h>
#import <fcntl.h>
#import <sys/clonefile.h>
#import <sys/param.h>
#import <sys/stat.h>
#import <sys/xattr.h>

NSErrorDomain const HJDownloadErrorDomain = @"com.hj.download";
static const NSUInteger HJDownloadErrorBodyLimit = 64 * 1024;

/// What an incomplete file is a part of, see HJResumeInfoOfResponse
static const char *const kHJResumeAttribute = "com.hj.download.resume";

typedef void (^HJDownloadProgressBlock)(HJDownloadSessionTask *task,
                                        NSInteger bytes,
                                        long long totalBytes,
                                        long long totalBytesExpected,
                                        long long totalBytesReadForFile,
                                        long long totalBytesExpectedToReadForFile);

#pragma mark - Functions

static BOOL HJIsSpecialFile(NSString *path);

static NSError *HJDownloadError(NSString *reason, NSError *underlying) {
    HJDownloadSessionTaskError code = HJDownloadSessionTaskErrorOther;
    for (NSError *error = underlying; error; error = error.userInfo[NSUnderlyingErrorKey]) {
        if (([error.domain isEqualToString:NSPOSIXErrorDomain] && (error.code == ENOSPC || error.code == EDQUOT)) ||
            ([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileWriteOutOfSpaceError)) {
            code = HJDownloadSessionTaskErrorNoSpace;
        }
    }
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:reason forKey:NSLocalizedDescriptionKey];
    info[NSUnderlyingErrorKey] = underlying;
    return [NSError errorWithDomain:HJDownloadErrorDomain code:code userInfo:info];
}

/// The same after the app was updated or restored, when the system has moved its sandbox
static NSString *HJDefaultCachePath(NSString *targetPath) {
    NSString *name = HJPathInSandbox(targetPath, NSHomeDirectory()) ?: targetPath;
    return [HJIncompleteFilesFolder() stringByAppendingPathComponent:HJNetworkMD5String(name)];
}

/// Gives a file that an earlier version has left the name it is looked for now. That was made from the whole path.
static void HJMoveOldCacheFile(NSString *targetPath, NSString *path, HJDownloadFileReservation *reservation) {
    NSString *oldPath = [HJIncompleteFilesFolder() stringByAppendingPathComponent:HJNetworkMD5String(targetPath)];
    if ([oldPath isEqualToString:path]) return;
    @synchronized (HJDownloadFilesLock()) {
        NSArray *identity = HJFileIdentityAtPath(oldPath);
        // It can be the cachePath of another download
        if (!identity || HJIsSpecialFile(oldPath) || [reservation isFileUsedByAnother:HJPathKey(oldPath)] ||
            [reservation isFileUsedByAnother:identity]) return;
        renamex_np(oldPath.fileSystemRepresentation, path.fileSystemRepresentation, RENAME_EXCL);
    }
}

static unsigned long long HJFileSize(NSString *path) {
    return [[NSFileManager new] attributesOfItemAtPath:path error:nil].fileSize;
}

static NSString *HJStrongETag(NSHTTPURLResponse *response) {
    NSString *tag = [response valueForHTTPHeaderField:@"ETag"];
    return tag.length >= 2 && [tag hasPrefix:@"\""] && [tag hasSuffix:@"\""] ? tag : nil;
}

static NSDate *HJDateOfHeader(NSHTTPURLResponse *response, NSString *name) {
    NSString *value = [response valueForHTTPHeaderField:name];
    if (!value) return nil;
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss 'GMT'";
    return [formatter dateFromString:value];
}

/// Last-Modified if it identifies the content, see RFC 9110 8.8.2.2: the file can change again within the same second.
/// With a weak ETag the server says itself that the bytes can be different.
static NSString *HJStrongDate(NSHTTPURLResponse *response) {
    if ([response valueForHTTPHeaderField:@"ETag"]) return nil;
    NSDate *modified = HJDateOfHeader(response, @"Last-Modified"), *sent = HJDateOfHeader(response, @"Date");
    return modified && sent && [sent timeIntervalSinceDate:modified] >= 1 ? [response valueForHTTPHeaderField:@"Last-Modified"] : nil;
}

/// What has to be the same to continue a file, nil if that is not possible.
/// A strong ETag identifies the content of one resource, whatever the headers and cookies are. The date is less exact, so
/// it only counts for the same request. `resource` is where the redirects have led to, nil without one.
static NSDictionary *HJResumeInfoOfResponse(NSHTTPURLResponse *response, NSString *source, NSString *request, NSString *resource) {
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    NSString *tag = HJStrongETag(response), *date = HJStrongDate(response);
    if (tag && source) {
        info[@"source"] = source;
        info[@"validator"] = tag;
    } else if (date && request) {
        info[@"request"] = request;
        info[@"validator"] = date;
    } else {
        return nil;
    }
    info[@"resource"] = resource;
    if (response.expectedContentLength >= 0) info[@"total"] = @(response.expectedContentLength);
    return info;
}

/// `host` is one of the domains, or in one of them
static BOOL HJIsInDomains(NSString *host, NSArray<NSString *> *domains) {
    for (NSString *domain in domains) {
        NSString *name = domain.lowercaseString;
        if (name.length > 0 && ([host isEqualToString:name] || [host hasSuffix:[@"." stringByAppendingString:name]])) return YES;
    }
    return NO;
}

/// The parameters that only prove that an address may be used, with lower case names. They are different each time the
/// address is signed. Empty unless all those of one cloud storage are there, and the host belongs to it or is one of
/// `signedDomains`: for another server names like `policy` or `expires` can mean anything.
static NSSet<NSString *> *HJSignatureParameters(NSSet<NSString *> *names, NSString *host, NSArray<NSString *> *signedDomains) {
    // Each with the domains, the required ones, then the optional ones
    static NSArray<NSArray<NSArray<NSString *> *> *> *formats = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *amazon = @[@"amazonaws.com", @"amazonaws.com.cn"], *cloudFront = @[@"cloudfront.net"];
        NSArray *google = @[@"storage.googleapis.com"], *alibaba = @[@"aliyuncs.com"], *tencent = @[@"myqcloud.com"];
        NSArray *azure = @[@"blob.core.windows.net", @"blob.core.chinacloudapi.cn"];
        formats = @[
            // Amazon S3, version 4 and 2
            @[amazon, @[@"x-amz-algorithm", @"x-amz-credential", @"x-amz-date", @"x-amz-expires", @"x-amz-signedheaders", @"x-amz-signature"],
              @[@"x-amz-security-token"]],
            @[amazon, @[@"awsaccesskeyid", @"expires", @"signature"], @[@"x-amz-security-token"]],
            // Amazon CloudFront
            @[cloudFront, @[@"key-pair-id", @"expires", @"signature"], @[]],
            @[cloudFront, @[@"key-pair-id", @"policy", @"signature"], @[]],
            // Google Cloud Storage, version 4 and 2
            @[google, @[@"x-goog-algorithm", @"x-goog-credential", @"x-goog-date", @"x-goog-expires", @"x-goog-signedheaders", @"x-goog-signature"], @[]],
            @[google, @[@"googleaccessid", @"expires", @"signature"], @[]],
            // Alibaba Cloud OSS, version 4 and 1
            @[alibaba, @[@"x-oss-signature-version", @"x-oss-credential", @"x-oss-date", @"x-oss-expires", @"x-oss-signature"],
              @[@"x-oss-additional-headers", @"x-oss-security-token"]],
            @[alibaba, @[@"ossaccesskeyid", @"expires", @"signature"], @[@"security-token"]],
            // Tencent Cloud COS
            @[tencent, @[@"q-sign-algorithm", @"q-ak", @"q-sign-time", @"q-key-time", @"q-header-list", @"q-url-param-list", @"q-signature"],
              @[@"x-cos-security-token"]],
            // Azure Blob Storage. What is the same each time, such as `sp`, is compared.
            @[azure, @[@"sv", @"se", @"sig"], @[@"st", @"skoid", @"sktid", @"skt", @"ske", @"sks", @"skv"]],
        ];
    });
    BOOL isSigned = HJIsInDomains(host, signedDomains);
    for (NSArray<NSArray<NSString *> *> *format in formats) {
        NSSet *required = [NSSet setWithArray:format[1]];
        if ([required isSubsetOfSet:names] && (isSigned || HJIsInDomains(host, format[0]))) {
            return [required setByAddingObjectsFromArray:format[2]];
        }
    }
    return [NSSet set];
}

/// The same for all signed addresses of one file
static NSString *HJResourceIdentity(NSURL *url, NSArray<NSString *> *signedDomains) {
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    if (!components) return nil;
    components.fragment = nil;
    NSArray<NSURLQueryItem *> *items = components.percentEncodedQueryItems;
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (NSURLQueryItem *item in items) [names addObject:item.name.lowercaseString];
    NSSet<NSString *> *signature = HJSignatureParameters(names, components.host.lowercaseString ?: @"", signedDomains);
    NSMutableArray<NSURLQueryItem *> *kept = [NSMutableArray array];
    for (NSURLQueryItem *item in items) {
        if (![signature containsObject:item.name.lowercaseString]) [kept addObject:item];
    }
    components.percentEncodedQueryItems = kept.count > 0 ? kept : nil;
    NSURL *resource = components.URL;
    return resource ? HJNetworkRequestIdentity([NSURLRequest requestWithURL:resource], nil, resource.absoluteString) : nil;
}

static NSDictionary *HJResumeInfoOfValue(const char *value, ssize_t length) {
    if (length <= 0) return nil;
    NSData *data = [NSData dataWithBytes:value length:(NSUInteger)length];
    id info = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    return [info isKindOfClass:NSDictionary.class] ? info : nil;
}

static NSDictionary *HJResumeInfo(NSString *path) {
    char value[8192];
    return HJResumeInfoOfValue(value, getxattr(path.fileSystemRepresentation, kHJResumeAttribute, value, sizeof(value), 0, XATTR_NOFOLLOW));
}

static NSDictionary *HJResumeInfoOfOpenFile(int descriptor) {
    char value[8192];
    return HJResumeInfoOfValue(value, fgetxattr(descriptor, kHJResumeAttribute, value, sizeof(value), 0, 0));
}

/// Foundation can leave a dangling leaf link unresolved. Creating the cache file could make that link readable.
static NSString *HJPathResolvingLeafLinks(NSString *path) {
    for (NSUInteger links = 0; links < MAXSYMLINKS; links++) {
        path = path.stringByResolvingSymlinksInPath;
        NSString *destination = [NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:path error:nil];
        if (!destination) break;
        NSString *parent = path.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath;
        path = destination.isAbsolutePath ? destination : [parent stringByAppendingPathComponent:destination];
    }
    return path;
}

static BOOL HJPathsReferToSameFile(NSString *first, NSString *second) {
    if (!first.length || !second.length) return NO;
    if ([first isEqual:second]) return YES;
    NSString *firstResolved = HJPathResolvingLeafLinks(first);
    NSString *secondResolved = HJPathResolvingLeafLinks(second);
    return [HJPathKey(firstResolved) isEqual:HJPathKey(secondResolved)] ||
           [HJFileIdentityAtPath(firstResolved) isEqual:HJFileIdentityAtPath(secondResolved)];
}

/// Without blocking on a FIFO or a device: only a regular file is opened. -1: see errno, EEXIST for something else.
static int HJOpenRegularFile(const char *path) {
    int descriptor = open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (descriptor < 0) return -1;
    struct stat info;
    if (fstat(descriptor, &info) != 0 || !S_ISREG(info.st_mode)) {
        close(descriptor);
        errno = EEXIST;
        return -1;
    }
    fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) & ~O_NONBLOCK);
    return descriptor;
}

/// Puts a file that was taken back, or removes it if there is a new one meanwhile: nobody would find it any more.
static void HJPutFileBack(NSString *takenPath, NSString *path) {
    const char *from = takenPath.fileSystemRepresentation, *to = path.fileSystemRepresentation;
    if (renamex_np(from, to, RENAME_EXCL) == 0) return;
    struct stat info;
    // Some network volumes can't tell
    if (errno == ENOTSUP && lstat(to, &info) != 0 && rename(from, to) == 0) return;
    if (lstat(to, &info) == 0) unlink(from);
}

/// Gives the file with this identity a name that no other process knows, so it can't be replaced before it is moved or
/// removed. nil: see errno, EEXIST if it isn't at the path any more. Without a lock: an app that is suspended while there
/// is one on a file of an app group is ended by the system.
static NSString *HJTakeFile(NSString *path, NSArray<NSNumber *> *identity) {
    NSString *takenPath = HJPrivatePathForPath(path);
    if (![identity isEqual:HJFileIdentityAtPath(path)]) {
        errno = EEXIST;
        return nil;
    }
    if (rename(path.fileSystemRepresentation, takenPath.fileSystemRepresentation) != 0) {
        if (errno == ENOENT) errno = EEXIST;
        return nil;
    }
    if ([identity isEqual:HJFileIdentityAtPath(takenPath)]) return takenPath;
    // Another process has replaced it in between
    HJPutFileBack(takenPath, path);
    errno = EEXIST;
    return nil;
}

/// A copy of an open file, also of one that was removed or replaced by another process. It takes no space where the volume
/// can clone files. nil: see errno.
static NSString *HJCopyOpenFile(int descriptor, NSString *path) {
    NSString *copyPath = HJPrivatePathForPath(path);
    const char *to = copyPath.fileSystemRepresentation;
    if (fclonefileat(descriptor, AT_FDCWD, to, 0) == 0) return copyPath;
    int copy = open(to, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0666);
    if (copy < 0) return nil;
    BOOL isCopied = lseek(descriptor, 0, SEEK_SET) == 0 && fcopyfile(descriptor, copy, NULL, COPYFILE_DATA | COPYFILE_XATTR) == 0;
    int reason = errno;
    if (close(copy) == 0 && isCopied) return copyPath;
    if (isCopied) reason = errno;
    unlink(to);
    errno = reason;
    return nil;
}

/// Whether there is something that isn't a regular file
static BOOL HJIsSpecialFile(NSString *path) {
    struct stat info;
    return lstat(path.fileSystemRepresentation, &info) == 0 && !S_ISREG(info.st_mode);
}

#pragma mark - HJDownloadSessionTask

@interface HJDownloadSessionTask ()
@property (nonatomic, strong, readwrite) NSURLSessionDataTask *task;
@property (atomic, copy, readwrite, nullable) NSString *cachePath;
@property (atomic, assign, readwrite) BOOL shouldResume;
@property (atomic, assign, readwrite) long long totalContentLength;
@property (atomic, assign, readwrite) long long offsetContentLength;
@property (atomic, copy) HJDownloadProgressBlock progressBlock;

/// Can change until the file is opened
@property (atomic, copy) NSString *tempPath;
@property (nonatomic, strong, readonly) HJDownloadFileReservation *reservation;
/// Of the file at tempPath that belongs to this download: the one it was created with, then the one it writes. nil if there
/// was none yet. Another file can be there meanwhile.
@property (atomic, copy) NSArray<NSNumber *> *fileIdentity;
/// Counts the downloads of a manager
@property (nonatomic, assign) NSUInteger number;
/// tempPath is not the one that was asked for, and can't be found again
@property (nonatomic, assign) BOOL isTempPathUnique;
/// First byte that was asked for, 0 for the whole file
@property (nonatomic, assign) unsigned long long requestedOffset;
/// The URL, method and body that were asked for; nil if the file can't be continued later
@property (nonatomic, copy) NSString *sourceIdentity;
/// With the headers too; nil also if there are cookies, which can belong to another account next time
@property (nonatomic, copy) NSString *requestIdentity;
@property (nonatomic, copy) NSDictionary *resumeInfo;
/// First byte to ask for where the incomplete file came from, 0 if there is nothing to continue
@property (nonatomic, assign) unsigned long long resumeOffset;
/// See HJResourceIdentity; nil before the first redirect. Only used on the delegate queue.
@property (nonatomic, copy) NSString *resource;
/// See signedRedirectDomains
@property (nonatomic, copy) NSArray<NSString *> *signedDomains;
@property (nonatomic, assign) BOOL hasCallerRange;

// Only used on the delegate queue
@property (nonatomic, strong) NSFileHandle *file;           ///< nil until there is an answer that can be saved
@property (nonatomic, strong) NSError *fileError;
@property (nonatomic, assign) long long receivedBytes;
@property (nonatomic, assign) long long expectedBytes;
@property (nonatomic, assign) BOOL isEncoded;               ///< Compressed: the server counts other bytes than the file has
@property (nonatomic, assign) BOOL isFinished;
@property (nonatomic, assign) NSUInteger bufferedErrorBytes;
/// Where the file was moved, see targetPath
@property (atomic, copy) NSString *finishedPath;

- (instancetype)initPrivate;
@end

@implementation HJDownloadSessionTask {
    /// Guards targetPath and the opening of the file. Not `self`: the app can lock the task for its own purposes.
    NSObject *_lock;
}

@synthesize targetPath = _targetPath;

- (instancetype)initPrivate {
    self = [super init];
    if (self) {
        _reservation = [HJDownloadFileReservation new];
        _lock = [NSObject new];
    }
    return self;
}

- (NSString *)targetPath {
    @synchronized (_lock) {
        return _targetPath;
    }
}

- (void)setTargetPath:(NSString *)targetPath {
    @synchronized (_lock) {
        // An open file or a file already selected for a Range request cannot be switched to another cache path.
        if ((self.file || self.resumeOffset > 0) && HJPathsReferToSameFile(self.tempPath, targetPath)) return;
        _targetPath = [targetPath copy];
    }
}

/// NO: another download uses it
- (BOOL)claimFile:(id)file {
    return [self.reservation claimFile:file];
}

/// A new file on the volume of the one that was asked for, which can't be used
- (void)useUniqueTempPath:(NSString *)path {
    // Its folder can be made later
    NSString *folder = path.stringByDeletingLastPathComponent;
    while (folder.length > 1 && access(folder.fileSystemRepresentation, F_OK) != 0) {
        path = folder;
        folder = path.stringByDeletingLastPathComponent;
    }
    @synchronized (HJDownloadFilesLock()) {
        NSString *uniquePath;
        do {
            uniquePath = HJPrivatePathForPath(path);
        } while (![self.reservation replaceClaimsWithFile:HJPathKey(uniquePath)]);
        self.fileIdentity = nil;
        self.tempPath = uniquePath;
        self.isTempPathUnique = YES;
    }
}

- (void)setProgressiveDownloadProgressBlock:(HJDownloadProgressBlock)block {
    self.progressBlock = block;
}

- (BOOL)deleteTempFileWithError:(NSError **)error {
    @synchronized (HJDownloadFilesLock()) {
        if (![self ownsTempFile] || [self.reservation isFileUsedByAnother:self.fileIdentity]) return YES;
        NSString *takenPath = HJTakeFile(self.tempPath, self.fileIdentity);
        if (!takenPath && errno == EEXIST) return YES;
        // Fails with the reason if it couldn't be renamed
        return [[NSFileManager new] removeItemAtPath:takenPath ?: self.tempPath error:error];
    }
}

/// Whether the file at tempPath is the one of this download
- (BOOL)ownsTempFile {
    NSArray *identity = self.fileIdentity;
    return identity && [identity isEqual:HJFileIdentityAtPath(self.tempPath)];
}

- (void)resume {
    [self.task resume];
}

/// Asks for the rest of the file only where its first part came from: another resource can have the same ETag, and its
/// answer would be added to the wrong file. Without Range the download starts from the beginning.
- (void)setRangeOfRequest:(NSMutableURLRequest *)request {
    if (self.resumeOffset == 0) return;
    NSString *resource = self.resumeInfo[@"resource"];
    BOOL isSame = resource == self.resource || [resource isEqual:self.resource];
    self.requestedOffset = isSame ? self.resumeOffset : 0;
    [request setValue:isSame ? [NSString stringWithFormat:@"bytes=%llu-", self.resumeOffset] : nil forHTTPHeaderField:@"Range"];
    [request setValue:isSame ? self.resumeInfo[@"validator"] : nil forHTTPHeaderField:@"If-Range"];
}

#pragma mark Delegate queue

- (NSURLRequest *)requestForRedirect:(NSURLRequest *)request {
    self.resource = HJResourceIdentity(request.URL, self.signedDomains) ?: @"";
    NSMutableURLRequest *redirect = [request mutableCopy];
    [self setRangeOfRequest:redirect];
    return redirect;
}

/// Opens the file for an answer with a valid status. NO: the answer can't be used, see fileError.
- (BOOL)prepareForResponse:(NSURLResponse *)response {
    NSHTTPURLResponse *httpResponse = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
    NSString *encoding = [httpResponse valueForHTTPHeaderField:@"Content-Encoding"];
    self.isEncoded = encoding.length > 0 && [encoding caseInsensitiveCompare:@"identity"] != NSOrderedSame;
    
    long long offset = 0;
    long long total = response.expectedContentLength;
    self.expectedBytes = self.isEncoded ? NSURLResponseUnknownLength : total;
    NSDictionary *info = self.isEncoded ? nil : HJResumeInfoOfResponse(httpResponse, self.sourceIdentity, self.requestIdentity, self.resource);

    if (httpResponse.statusCode == 206 && (self.requestedOffset > 0 || !self.hasCallerRange)) {
        long long end = 0;
        // Not every server compares If-Range, so the answer has to show that it is the same file. An ETag has to be there,
        // but a server that has compared the date can leave it out, see RFC 9110 15.3.7. Then the length has to be known.
        NSString *validator = self.resumeInfo[@"validator"];
        NSNumber *knownTotal = self.resumeInfo[@"total"];
        BOOL isTag = [validator hasPrefix:@"\""];
        NSString *current = [httpResponse valueForHTTPHeaderField:isTag ? @"ETag" : @"Last-Modified"];
        BOOL isDateOmitted = !isTag && !current && ![httpResponse valueForHTTPHeaderField:@"ETag"] && knownTotal;
        BOOL valid = self.requestedOffset > 0 && !self.isEncoded &&
                     HJParseContentRange([httpResponse valueForHTTPHeaderField:@"Content-Range"], &offset, &end, &total) &&
                     (unsigned long long)offset == self.requestedOffset &&
                     end == total - 1 &&
                     (isDateOmitted || [current isEqual:validator]) && (!knownTotal || knownTotal.longLongValue == total);
        if (!valid) {
            [self deleteUnusableTempFile];
            self.fileError = HJDownloadError(@"The server can't continue the download", nil);
            return NO;
        }
        self.expectedBytes = total - offset;
        info = self.resumeInfo;
    }

    self.offsetContentLength = offset;
    self.totalContentLength = total;
    return [self openAtOffset:(unsigned long long)offset resumeInfo:info];
}

/// Not if it is longer now: then another process writes to it
- (void)deleteUnusableTempFile {
    if (HJFileSize(self.tempPath) <= self.requestedOffset + 1) [self deleteTempFileWithError:NULL];
}

/// Creates the file, in place of the one this download was created with: another process can still write to that one.
/// -1: see errno, EEXIST for the file of somebody else, which is not changed. It can be in use, or the finished file of
/// another download.
- (int)openTempFile {
    const char *path = self.tempPath.fileSystemRepresentation;
    struct stat info;
    int descriptor = -1;
    // Another download that is created meanwhile through another path must not claim the new file first
    @synchronized (HJDownloadFilesLock()) {
        // The folders can have been made, or replaced by links, since it was claimed
        if (![self claimFile:HJPathKey(self.tempPath)]) {
            errno = EEXIST;
            return -1;
        }
        if ([self ownsTempFile]) {
            NSString *takenPath = HJTakeFile(self.tempPath, self.fileIdentity);
            if (!takenPath || unlink(takenPath.fileSystemRepresentation) != 0) return -1;
        }
        descriptor = open(path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0666);
        if (descriptor >= 0) {
            if (fstat(descriptor, &info) == 0 && [self claimFile:HJFileIdentity(&info)]) {
                self.fileIdentity = HJFileIdentity(&info);
                return descriptor;
            }
            // Empty, and it is not ours
            close(descriptor);
            errno = EEXIST;
            return -1;
        }
    }
    return -1;
}

/// A clone of the incomplete file, which takes its place: another process can still write to that one, or move it to its
/// target. It can also have made a new file since this download was created. That has the same content if the resume info is
/// the same, and can be longer. -1 if there is none.
- (int)openResumedFileOfLength:(unsigned long long)length {
    NSString *path = self.tempPath;
    int descriptor = HJOpenRegularFile(path.fileSystemRepresentation);
    if (descriptor < 0) return -1;
    struct stat info;
    if (fstat(descriptor, &info) == 0 && (unsigned long long)info.st_size >= length &&
        [HJResumeInfoOfOpenFile(descriptor) isEqual:self.resumeInfo]) {
        NSString *clonePath = HJPrivatePathForPath(path);
        const char *clone = clonePath.fileSystemRepresentation;
        if (fclonefileat(descriptor, AT_FDCWD, clone, 0) == 0) {
            int own = HJOpenRegularFile(clone);
            struct stat ownInfo;
            @synchronized (HJDownloadFilesLock()) {
                if (own >= 0 && fstat(own, &ownInfo) == 0 && [self claimFile:HJFileIdentity(&ownInfo)] &&
                    rename(clone, path.fileSystemRepresentation) == 0) {
                    self.fileIdentity = HJFileIdentity(&ownInfo);
                    close(descriptor);
                    return own;
                }
            }
            if (own >= 0) close(own);
            unlink(clone);
        }
    }
    // The volume can't clone: only the file this download was created with, if nobody has written to it since
    if (fstat(descriptor, &info) == 0 && [HJFileIdentity(&info) isEqual:self.fileIdentity] &&
        (unsigned long long)info.st_size == length) {
        return descriptor;
    }
    close(descriptor);
    return -1;
}

- (BOOL)openAtOffset:(unsigned long long)offset resumeInfo:(NSDictionary *)info {
    @synchronized (_lock) {
        if (HJPathsReferToSameFile(self.tempPath, _targetPath)) {
            if (offset > 0) {
                self.fileError = HJDownloadError(@"The incomplete file is at targetPath", nil);
                return NO;
            }
            [self useUniqueTempPath:_targetPath];
        }
        if (offset > 0) {
            // Removed or changed since it was checked: a new file would be filled with zeros up to the offset
            int descriptor = [self openResumedFileOfLength:offset + 1];
            if (descriptor < 0) {
                [self deleteUnusableTempFile];
                self.fileError = HJDownloadError(@"The incomplete file was removed or replaced", nil);
                return NO;
            }
            return [self useFile:descriptor atOffset:offset resumeInfo:info];
        }
        [[NSFileManager new] createDirectoryAtPath:self.tempPath.stringByDeletingLastPathComponent
                       withIntermediateDirectories:YES attributes:nil error:NULL];
        int descriptor = [self openTempFile];
        if (descriptor < 0 && errno == EEXIST) {
            [self useUniqueTempPath:self.tempPath];
            descriptor = [self openTempFile];
        }
        if (descriptor < 0) {
            NSError *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
            self.fileError = HJDownloadError(@"The incomplete file can't be opened", error);
            return NO;
        }
        return [self useFile:descriptor atOffset:0 resumeInfo:info];
    }
}

/// Takes the descriptor. The file is never cut off: what is after the offset has the same validator.
- (BOOL)useFile:(int)descriptor atOffset:(unsigned long long)offset resumeInfo:(NSDictionary *)info {
    NSError *error = nil;
    NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:descriptor closeOnDealloc:YES];
    if ([file seekToOffset:offset error:&error]) {
        NSData *value = info ? [NSPropertyListSerialization dataWithPropertyList:info format:NSPropertyListBinaryFormat_v1_0
                                                                        options:0 error:nil] : nil;
        if (!value || fsetxattr(descriptor, kHJResumeAttribute, value.bytes, value.length, 0, 0) != 0) {
            fremovexattr(descriptor, kHJResumeAttribute, 0);
        }
        self.file = file;
        return YES;
    }
    self.fileError = HJDownloadError(@"The incomplete file can't be opened", error);
    return NO;
}

/// NO: see fileError
- (BOOL)writeData:(NSData *)data {
    if (self.fileError) return NO;
    
    NSError *error = nil;
    if (![self.file writeData:data error:&error]) {
        self.fileError = HJDownloadError(@"The data can't be written", error);
        return NO;
    }
    self.receivedBytes += (long long)data.length;
    return YES;
}

/// Closes the file, and moves it to targetPath if there was no error. Returns the error to report.
- (NSError *)finishWithError:(NSError *)error {
    NSError *fileError = nil;
    // Keeps the data if another process has removed or replaced the file. -1 without one, or if too many files are open.
    int descriptor = self.file ? fcntl(self.file.fileDescriptor, F_DUPFD_CLOEXEC, 0) : -1;
    if (self.file && ![self.file closeAndReturnError:&fileError] && !self.fileError) {
        self.fileError = HJDownloadError(@"The data can't be written", fileError);
    }
    
    if (self.fileError) {
        error = self.fileError;
    } else if (error) {
        if (self.isDeletingTempFileOnCancel && [error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) {
            if (![self deleteTempFileWithError:&fileError]) error = fileError;
        }
    } else if (self.file) {
        unsigned long long expectedSize = (unsigned long long)self.offsetContentLength + (unsigned long long)self.receivedBytes;
        struct stat info;
        unsigned long long size = descriptor >= 0 && fstat(descriptor, &info) == 0 ? (unsigned long long)info.st_size : HJFileSize(self.tempPath);
        if ((self.expectedBytes >= 0 && self.receivedBytes != self.expectedBytes) || size != expectedSize) {
            error = HJDownloadError(@"The downloaded file has an incorrect length", nil);
            [self deleteTempFileWithError:NULL];
        } else if ([self moveFile:descriptor toTarget:&fileError]) {
            self.isFinished = YES;
        } else {
            error = fileError;
        }
    }
    if (descriptor >= 0) close(descriptor);
    self.file = nil;
    if (!self.isFinished && (self.isEncoded || self.isTempPathUnique)) [self deleteTempFileWithError:NULL];
    return error;
}

- (BOOL)moveFile:(int)descriptor toTarget:(NSError **)error {
    NSString *takenPath = HJTakeFile(self.tempPath, self.fileIdentity);
    if (!takenPath && errno == EEXIST && descriptor >= 0) {
        takenPath = HJCopyOpenFile(descriptor, self.tempPath);
        if (takenPath) self.fileIdentity = HJFileIdentityAtPath(takenPath);
    }
    if (!takenPath) {
        NSError *reason = errno == EEXIST ? nil : [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        if (error) *error = HJDownloadError(reason ? @"The incomplete file can't be moved" : @"The incomplete file was removed or replaced", reason);
        return NO;
    }
    NSString *targetPath = self.targetPath;
    self.finishedPath = targetPath;
    __block BOOL moved = NO;
    __block NSError *moveError = nil;
    BOOL available = [HJDownloadFileReservation performWithTargetPath:targetPath owner:self.reservation block:^{
        moved = [self replaceTarget:targetPath withFile:takenPath error:&moveError];
    }];
    if (!moved) HJPutFileBack(takenPath, self.tempPath);
    if (!available) moveError = HJDownloadError(@"Another download uses targetPath for its incomplete file", nil);
    if (!moved && error) *error = moveError;
    return moved;
}

- (BOOL)replaceTarget:(NSString *)targetPath withFile:(NSString *)path error:(NSError **)error {
    NSFileManager *fileManager = [NSFileManager new];
    BOOL isDirectory = NO;
    BOOL exists = [fileManager fileExistsAtPath:targetPath isDirectory:&isDirectory];
    
    if (exists && !isDirectory && self.shouldOverwrite) {
        // The old file stays if this fails
        BOOL replaced = [fileManager replaceItemAtURL:[NSURL fileURLWithPath:targetPath]
                                          withItemAtURL:[NSURL fileURLWithPath:path]
                                         backupItemName:nil
                                                options:NSFileManagerItemReplacementUsingNewMetadataOnly
                                       resultingItemURL:NULL
                                                  error:error];
        if (replaced) removexattr(targetPath.fileSystemRepresentation, kHJResumeAttribute, XATTR_NOFOLLOW);
        return replaced;
    }
    struct stat st;
    BOOL isDanglingSymlink = !exists && targetPath.length > 0 && lstat(targetPath.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode);
    if (isDanglingSymlink && self.shouldOverwrite) {
        if (rename(path.fileSystemRepresentation, targetPath.fileSystemRepresentation) == 0) {
            removexattr(targetPath.fileSystemRepresentation, kHJResumeAttribute, XATTR_NOFOLLOW);
            return YES;
        }
        if (errno != EXDEV) {
            if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
            return NO;
        }
        if (![fileManager removeItemAtPath:targetPath error:error]) return NO;
    }
    // Fails if there is something at targetPath
    BOOL moved = [fileManager moveItemAtPath:path toPath:targetPath error:error];
    if (moved) removexattr(targetPath.fileSystemRepresentation, kHJResumeAttribute, XATTR_NOFOLLOW);
    return moved;
}

@end

#pragma mark - HJDownloadSessionManager

@interface HJDownloadSessionManager ()
@property (nonatomic, strong) HJNetworkConfig *config;
@end

@implementation HJDownloadSessionManager {
    /// By task, not by its identifier: that is only unique within one session. Guarded by @synchronized.
    NSMapTable<NSURLSessionTask *, HJDownloadSessionTask *> *_downloadTasks;
    NSUInteger _createdCount;
}

+ (instancetype)manager:(HJNetworkConfig *)config {
    config = config ?: [HJNetworkConfig config];
    NSString *baseUrl = config.baseUrl;
    return [[self alloc] initWithBaseURL:baseUrl.length ? [NSURL URLWithString:baseUrl] : nil config:config];
}

- (instancetype)initWithBaseURL:(NSURL *)url sessionConfiguration:(NSURLSessionConfiguration *)configuration {
    self = [super initWithBaseURL:url sessionConfiguration:configuration];
    if (self) {
        _downloadTasks = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality
                                               valueOptions:NSPointerFunctionsStrongMemory];
    }
    return self;
}

- (instancetype)initWithBaseURL:(NSURL *)url config:(HJNetworkConfig *)config {
    self = [self initWithBaseURL:url sessionConfiguration:config.sessionConfiguration];
    if (self) {
        _config = config;
        HJNetworkSetupManager(self, config);
    }
    return self;
}

- (instancetype)copyWithZone:(NSZone *)zone {
    HJDownloadSessionManager *manager = nil;
    if (self.config) {
        manager = [[[self class] allocWithZone:zone] initWithBaseURL:self.baseURL config:self.config];
        manager.requestSerializer = [self.requestSerializer copyWithZone:zone];
        manager.responseSerializer = [self.responseSerializer copyWithZone:zone];
    } else {
        manager = [super copyWithZone:zone];
    }
    manager.signedRedirectDomains = self.signedRedirectDomains;
    return manager;
}

#pragma mark - Downloads

- (NSArray<HJDownloadSessionTask *> *)afDownloadTasks {
    @synchronized (_downloadTasks) {
        return [_downloadTasks.objectEnumerator.allObjects sortedArrayUsingComparator:^(HJDownloadSessionTask *one, HJDownloadSessionTask *two) {
            return [@(one.number) compare:@(two.number)];
        }];
    }
}

- (HJDownloadSessionTask *)downloadTaskForTask:(NSURLSessionTask *)task {
    @synchronized (_downloadTasks) {
        return [_downloadTasks objectForKey:task];
    }
}

- (HJDownloadSessionTask *)downloadTaskBreakPointsWithRequest:(NSURLRequest *)request
                                                   targetPath:(NSString *)targetPath
                                                    cachePath:(NSString *)cachePath
                                                 shouldResume:(BOOL)shouldResume
                                            completionHandler:(void (^)(NSURLResponse *response, id responseObject, NSError *error))completionHandler {
    BOOL isDirectory = NO;
    if ([[NSFileManager new] fileExistsAtPath:targetPath isDirectory:&isDirectory] && isDirectory) {
        // Without a name the target would be the directory itself
        NSString *fileName = request.URL.lastPathComponent;
        BOOL hasName = fileName.length > 0 && ![fileName containsString:@"/"] && ![@[@".", @".."] containsObject:fileName];
        targetPath = [targetPath stringByAppendingPathComponent:hasName ? fileName : @"download"];
    }
    
    HJDownloadSessionTask *downloadTask = [[HJDownloadSessionTask alloc] initPrivate];
    downloadTask.targetPath = targetPath;
    downloadTask.cachePath = cachePath;
    downloadTask.shouldResume = shouldResume;
    downloadTask.signedDomains = self.signedRedirectDomains;
    
    NSString *tempPath = (cachePath ?: HJDefaultCachePath(targetPath)).stringByStandardizingPath;
    if (!cachePath) HJMoveOldCacheFile(targetPath, tempPath, downloadTask.reservation);
    BOOL isClaimed = NO;
    if (!HJPathsReferToSameFile(tempPath, targetPath)) {
        @synchronized (HJDownloadFilesLock()) {
            NSArray *identity = HJFileIdentityAtPath(tempPath);
            // A FIFO, for example, is not touched
            isClaimed = !HJIsSpecialFile(tempPath) && (!identity || ![identity isEqual:HJFileIdentityAtPath(targetPath)]) &&
                        [downloadTask claimFile:HJPathKey(tempPath)] && (!identity || [downloadTask claimFile:identity]);
            if (isClaimed) {
                downloadTask.tempPath = tempPath;
                downloadTask.fileIdentity = identity;
            }
        }
    }
    if (!isClaimed) [downloadTask useUniqueTempPath:tempPath];
    
    NSMutableURLRequest *mutableRequest = [request mutableCopy];
    [self resolveRequest:mutableRequest];
    downloadTask.hasCallerRange = [request valueForHTTPHeaderField:@"Range"] != nil;
    NSURLSessionConfiguration *configuration = self.session.configuration;
    if (shouldResume && !downloadTask.hasCallerRange) {
        NSString *logicalURL = request.URL.absoluteString;
        downloadTask.sourceIdentity = HJNetworkRequestIdentity(mutableRequest, nil, logicalURL);
        if (!HJNetworkHasSessionCookies(request, configuration) && !HJNetworkHasSessionCookies(mutableRequest, configuration)) {
            downloadTask.requestIdentity = HJNetworkRequestIdentity(mutableRequest, HJNetworkDownloadHeaders(mutableRequest, configuration), logicalURL);
        }
    }
    if (shouldResume) [self continueDownload:downloadTask withRequest:mutableRequest];
    HJDNSCookieInjectForMarkedRequest(mutableRequest, configuration);
    
    // The session can be invalidated on another thread: the task must not end before it is in the table
    @synchronized (_downloadTasks) {
        NSURLSessionDataTask *dataTask = nil;
        @try {
            dataTask = [self dataTaskWithRequest:mutableRequest
                                  uploadProgress:nil
                                downloadProgress:nil
                               completionHandler:^(NSURLResponse *response, id responseObject, NSError *error) {
                if (completionHandler) completionHandler(response, error || !downloadTask.isFinished ? nil : downloadTask.finishedPath, error);
            }];
        } @catch (NSException *exception) {
            // Only an invalidated session is expected here. Anything else, such as an invalid request, is an error of the caller.
            BOOL isInvalidated = [exception.name isEqualToString:NSGenericException] && [exception.reason containsString:@"invalidated"];
            if (!isInvalidated) {
                [downloadTask.reservation releaseFiles];
                @throw;
            }
            dataTask = nil;
        }
        if (dataTask) {
            HJDNSCookieAttachToTask(dataTask, mutableRequest);
            downloadTask.task = dataTask;
            downloadTask.number = _createdCount++;
            [_downloadTasks setObject:downloadTask forKey:dataTask];
        }
    }
    if (!downloadTask.task) {
        [downloadTask.reservation releaseFiles];
        if (completionHandler) {
            NSError *error = HJDownloadError(@"The session has been invalidated", nil);
            dispatch_async(self.completionQueue ?: dispatch_get_main_queue(), ^{
                completionHandler(nil, nil, error);
            });
        }
    }
    return downloadTask;
}

/// Asks for the rest of the incomplete file, if there is one
- (void)continueDownload:(HJDownloadSessionTask *)downloadTask withRequest:(NSMutableURLRequest *)request {
    // The offset counts the bytes the server sends, the file has the decoded ones
    if (![request valueForHTTPHeaderField:@"Accept-Encoding"]) {
        [request setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    }
    if (!downloadTask.sourceIdentity) return;

    unsigned long long size = HJFileSize(downloadTask.tempPath);
    if (size <= 1) return;
    NSDictionary *info = HJResumeInfo(downloadTask.tempPath);
    NSString *validator = info[@"validator"];
    BOOL isSame = info[@"source"] ? [downloadTask.sourceIdentity isEqual:info[@"source"]] : [downloadTask.requestIdentity isEqual:info[@"request"]];
    if (!isSame || ![validator isKindOfClass:NSString.class]) return;

    // Request the final local byte too, in case a completed file could not be moved.
    downloadTask.resumeInfo = info;
    downloadTask.resumeOffset = size - 1;
    [downloadTask setRangeOfRequest:request];
}

- (void)resolveRequest:(NSMutableURLRequest *)request {
    NSURL *originalURL = request.URL;
    NSString *originalURLString = originalURL.absoluteString;
    if (!self.config.useDNS || !HJNetworkCanUseNode(request.cachePolicy, self.session.configuration)) return;
    HJDNSNode *node = HJNetworkDNSNode(self.config, originalURLString);
    NSURL *resolvedURL = HJNetworkURLOfNode(node);
    if (!resolvedURL) return;
    
    request.URL = resolvedURL;
    if (node.host.length > 0 && ![request valueForHTTPHeaderField:@"host"]) {
        [request setValue:node.host forHTTPHeaderField:@"host"];
    }
    HJNetworkIsolateURLCache(request, originalURL, resolvedURL, node.host);
    HJDNSCookieMarkRequest(request, originalURL);
}

#pragma mark - NSObject

/// AFURLSessionManager answers NO for these unless their blocks are set, and NSURLSession then skips the methods below.
- (BOOL)respondsToSelector:(SEL)selector {
    if (selector == @selector(URLSession:dataTask:didReceiveResponse:completionHandler:) ||
        selector == @selector(URLSession:dataTask:willCacheResponse:completionHandler:) ||
        selector == @selector(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)) return YES;
    return [super respondsToSelector:selector];
}

#pragma mark - NSURLSessionDataDelegate

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition disposition))completionHandler {
    HJDNSCookieStoreResponseForTask(dataTask, response, session.configuration);
    HJDownloadSessionTask *downloadTask = [self downloadTaskForTask:dataTask];
    if (!downloadTask) {
        [super URLSession:session dataTask:dataTask didReceiveResponse:response completionHandler:completionHandler];
        return;
    }
    [super URLSession:session dataTask:dataTask didReceiveResponse:response completionHandler:^(NSURLSessionResponseDisposition disposition) {
        // Only the original data task owns the file and its reservation. Decide before opening or truncating it.
        if (disposition != NSURLSessionResponseAllow) {
            if (disposition != NSURLSessionResponseCancel) {
                downloadTask.fileError = HJDownloadError(@"A resumable download cannot change task type", nil);
            }
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
        NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]] ? ((NSHTTPURLResponse *)response).statusCode : 200;
        NSIndexSet *acceptable = self.responseSerializer.acceptableStatusCodes;
        if (!acceptable || [acceptable containsIndex:(NSUInteger)status]) {
            if (![downloadTask prepareForResponse:response]) {
                completionHandler(NSURLSessionResponseCancel);
                return;
            }
        } else if (status == 416 && downloadTask.requestedOffset > 0) {
            // The file on the server is shorter now. The next download starts from the beginning.
            [downloadTask deleteTempFileWithError:NULL];
        }
        completionHandler(NSURLSessionResponseAllow);
    }];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    HJDownloadSessionTask *downloadTask = [self downloadTaskForTask:dataTask];
    if (!downloadTask) {
        [super URLSession:session dataTask:dataTask didReceiveData:data];
        return;
    }
    if (!downloadTask.file) {
        // AFNetworking keeps every byte forwarded here in memory. Preserve only the diagnostic prefix.
        NSUInteger length = MIN(data.length, HJDownloadErrorBodyLimit - downloadTask.bufferedErrorBytes);
        if (length > 0) {
            downloadTask.bufferedErrorBytes += length;
            NSData *prefix = length == data.length ? data : [data subdataWithRange:NSMakeRange(0, length)];
            [super URLSession:session dataTask:dataTask didReceiveData:prefix];
        }
        return;
    }
    if (![downloadTask writeData:data]) {
        [dataTask cancel];
        return;
    }
    
    HJDownloadProgressBlock block = downloadTask.progressBlock;
    if (block) {
        NSInteger bytes = (NSInteger)data.length;
        long long received = downloadTask.receivedBytes;
        long long expected = dataTask.response.expectedContentLength;
        dispatch_async(downloadTask.progressiveDownloadCallbackQueue ?: dispatch_get_main_queue(), ^{
            block(downloadTask, bytes, received, expected, received + downloadTask.offsetContentLength, downloadTask.totalContentLength);
        });
    }
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
 willCacheResponse:(NSCachedURLResponse *)proposedResponse
 completionHandler:(void (^)(NSCachedURLResponse *_Nullable))completionHandler {
    [super URLSession:session dataTask:dataTask willCacheResponse:proposedResponse completionHandler:^(NSCachedURLResponse *response) {
        completionHandler(HJNetworkCacheResponse(session, dataTask, response));
    }];
}

#pragma mark - NSURLSessionTaskDelegate

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler {
    HJDownloadSessionTask *downloadTask = [self downloadTaskForTask:task];
    request = HJNetworkRequestForRedirect(request, task, response);
    request = HJDNSCookieHandleRedirectForTask(task, response, request, session.configuration);
    [super URLSession:session task:task willPerformHTTPRedirection:response newRequest:request completionHandler:^(NSURLRequest *appRequest) {
        NSURLRequest *redirect = HJNetworkRequestOfAppForRedirect(appRequest, request);
        completionHandler(downloadTask && redirect ? [downloadTask requestForRedirect:redirect] : redirect);
    }];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    HJDownloadSessionTask *downloadTask = [self downloadTaskForTask:task];
    if (downloadTask) {
        error = [downloadTask finishWithError:error];
        downloadTask.progressBlock = nil;
        [downloadTask.reservation releaseFiles];
        @synchronized (_downloadTasks) {
            [_downloadTasks removeObjectForKey:task];
        }
    }
    
    [super URLSession:session task:task didCompleteWithError:error];
}

@end
