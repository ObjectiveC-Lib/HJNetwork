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
#import <fcntl.h>
#import <sys/xattr.h>

NSErrorDomain const HJDownloadErrorDomain = @"com.hj.download";

static NSString *const kHJSessionIncompleteDownloadFolderName = @"HJSessionIncomplete";

/// What an incomplete file is a part of, see HJResumeInfoOfResponse
static const char *const kHJResumeAttribute = "com.hj.download.resume";

typedef void (^HJDownloadProgressBlock)(HJDownloadSessionTask *task,
                                        NSInteger bytes,
                                        long long totalBytes,
                                        long long totalBytesExpected,
                                        long long totalBytesReadForFile,
                                        long long totalBytesExpectedToReadForFile);

#pragma mark - Functions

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

static NSString *HJDefaultCachePath(NSString *targetPath) {
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:kHJSessionIncompleteDownloadFolderName];
    return [folder stringByAppendingPathComponent:HJNetworkMD5String(targetPath)];
}

static unsigned long long HJFileSize(NSString *path) {
    return [[NSFileManager new] attributesOfItemAtPath:path error:nil].fileSize;
}

static NSString *HJStrongETag(NSHTTPURLResponse *response) {
    NSString *tag = [response valueForHTTPHeaderField:@"ETag"];
    return tag.length >= 2 && [tag hasPrefix:@"\""] && [tag hasSuffix:@"\""] ? tag : nil;
}

/// What has to be the same to continue a file, nil if that is not possible.
/// A strong ETag identifies the content, whatever the headers and cookies are. The date is less exact, so it only counts
/// for the same request.
static NSDictionary *HJResumeInfoOfResponse(NSHTTPURLResponse *response, NSString *source, NSString *request) {
    NSString *tag = HJStrongETag(response);
    if (tag && source) return @{@"source": source, @"validator": tag};
    NSString *date = [response valueForHTTPHeaderField:@"Last-Modified"];
    if (date.length > 0 && request) return @{@"request": request, @"validator": date};
    return nil;
}

static NSDictionary *HJResumeInfo(NSString *path) {
    char value[8192];
    ssize_t length = getxattr(path.fileSystemRepresentation, kHJResumeAttribute, value, sizeof(value), 0, XATTR_NOFOLLOW);
    if (length <= 0) return nil;
    NSData *data = [NSData dataWithBytes:value length:(NSUInteger)length];
    id info = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    return [info isKindOfClass:NSDictionary.class] ? info : nil;
}

static BOOL HJParseContentRange(NSString *header, long long *start, long long *end, long long *total) {
    if (![header.lowercaseString hasPrefix:@"bytes "]) return NO;
    NSScanner *scanner = [NSScanner scannerWithString:header];
    scanner.charactersToBeSkipped = nil;
    scanner.scanLocation = 6;
    return [scanner scanLongLong:start] && [scanner scanString:@"-" intoString:NULL] &&
           [scanner scanLongLong:end] && [scanner scanString:@"/" intoString:NULL] &&
           [scanner scanLongLong:total] && scanner.isAtEnd && *start >= 0 && *end >= *start && *end < *total;
}

/// The incomplete files that are being written, so that no two downloads use the same one
static NSMutableSet<NSString *> *HJPathsInUse(void) {
    static NSMutableSet *paths = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        paths = [NSMutableSet set];
    });
    return paths;
}

#pragma mark - HJDownloadSessionTask

@interface HJDownloadSessionTask ()
@property (nonatomic, strong, readwrite) NSURLSessionDataTask *task;
@property (atomic, copy, readwrite, nullable) NSString *cachePath;
@property (atomic, assign, readwrite) BOOL shouldResume;
@property (atomic, assign, readwrite) long long totalContentLength;
@property (atomic, assign, readwrite) long long offsetContentLength;
@property (atomic, copy) HJDownloadProgressBlock progressBlock;

@property (nonatomic, copy) NSString *tempPath;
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
@property (nonatomic, assign) BOOL hasCallerRange;

// Only used on the delegate queue
@property (nonatomic, strong) NSFileHandle *file;           ///< nil until there is an answer that can be saved
@property (nonatomic, strong) NSError *fileError;
@property (nonatomic, assign) long long receivedBytes;
@property (nonatomic, assign) long long expectedBytes;
@property (nonatomic, assign) BOOL isEncoded;               ///< Compressed: the server counts other bytes than the file has
@property (nonatomic, assign) BOOL isFinished;

- (instancetype)initPrivate;
@end

@implementation HJDownloadSessionTask

- (instancetype)initPrivate {
    return [super init];
}

- (void)setProgressiveDownloadProgressBlock:(HJDownloadProgressBlock)block {
    self.progressBlock = block;
}

- (BOOL)deleteTempFileWithError:(NSError **)error {
    NSFileManager *fileManager = [NSFileManager new];
    return ![fileManager fileExistsAtPath:self.tempPath] || [fileManager removeItemAtPath:self.tempPath error:error];
}

- (void)resume {
    [self.task resume];
}

#pragma mark Delegate queue

/// Opens the file for an answer with a valid status. NO: the answer can't be used, see fileError.
- (BOOL)prepareForResponse:(NSURLResponse *)response {
    NSHTTPURLResponse *httpResponse = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
    NSString *encoding = [httpResponse valueForHTTPHeaderField:@"Content-Encoding"];
    self.isEncoded = encoding.length > 0 && [encoding caseInsensitiveCompare:@"identity"] != NSOrderedSame;
    
    long long offset = 0;
    long long total = response.expectedContentLength;
    self.expectedBytes = self.isEncoded ? NSURLResponseUnknownLength : total;
    NSDictionary *info = self.isEncoded ? nil : HJResumeInfoOfResponse(httpResponse, self.sourceIdentity, self.requestIdentity);

    if (httpResponse.statusCode == 206 && (self.requestedOffset > 0 || !self.hasCallerRange)) {
        long long end = 0;
        // The URL is not compared: redirects can lead to another signed address each time. A server can leave out the
        // validator, it has compared it because of If-Range.
        NSString *validator = self.resumeInfo[@"validator"];
        NSString *current = [httpResponse valueForHTTPHeaderField:[validator hasPrefix:@"\""] ? @"ETag" : @"Last-Modified"];
        BOOL valid = self.requestedOffset > 0 && !self.isEncoded &&
                     HJParseContentRange([httpResponse valueForHTTPHeaderField:@"Content-Range"], &offset, &end, &total) &&
                     (unsigned long long)offset == self.requestedOffset &&
                     HJFileSize(self.tempPath) == self.requestedOffset + 1 && end == total - 1 &&
                     (!current || [current isEqual:validator]);
        if (!valid) {
            [self deleteTempFileWithError:NULL];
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

- (BOOL)openAtOffset:(unsigned long long)offset resumeInfo:(NSDictionary *)info {
    [[NSFileManager new] createDirectoryAtPath:self.tempPath.stringByDeletingLastPathComponent
                   withIntermediateDirectories:YES attributes:nil error:NULL];
    NSError *error = nil;
    int descriptor = open(self.tempPath.fileSystemRepresentation, O_CREAT | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0666);
    if (descriptor < 0) {
        error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
    } else {
        NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:descriptor closeOnDealloc:YES];
        if ([file truncateAtOffset:offset error:&error]) {
            NSData *value = info ? [NSPropertyListSerialization dataWithPropertyList:info format:NSPropertyListBinaryFormat_v1_0
                                                                            options:0 error:nil] : nil;
            if (!value || fsetxattr(descriptor, kHJResumeAttribute, value.bytes, value.length, 0, 0) != 0) {
                fremovexattr(descriptor, kHJResumeAttribute, 0);
            }
            self.file = file;
            return YES;
        }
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
        if ((self.expectedBytes >= 0 && self.receivedBytes != self.expectedBytes) || HJFileSize(self.tempPath) != expectedSize) {
            error = HJDownloadError(@"The downloaded file has an incorrect length", nil);
            [self deleteTempFileWithError:NULL];
        } else if ([self moveToTarget:&fileError]) {
            self.isFinished = YES;
        } else {
            error = fileError;
        }
    }
    if (!self.isFinished && (self.isEncoded || self.isTempPathUnique)) [self deleteTempFileWithError:NULL];
    return error;
}

- (BOOL)moveToTarget:(NSError **)error {
    NSFileManager *fileManager = [NSFileManager new];
    NSString *targetPath = self.targetPath;
    BOOL isDirectory = NO;
    BOOL exists = [fileManager fileExistsAtPath:targetPath isDirectory:&isDirectory];
    
    if (exists && !isDirectory && self.shouldOverwrite) {
        // The old file stays if this fails
        BOOL replaced = [fileManager replaceItemAtURL:[NSURL fileURLWithPath:targetPath]
                                          withItemAtURL:[NSURL fileURLWithPath:self.tempPath]
                                         backupItemName:nil
                                                options:NSFileManagerItemReplacementUsingNewMetadataOnly
                                       resultingItemURL:NULL
                                                  error:error];
        if (replaced) removexattr(targetPath.fileSystemRepresentation, kHJResumeAttribute, XATTR_NOFOLLOW);
        return replaced;
    }
    // Fails if there is something at targetPath
    BOOL moved = [fileManager moveItemAtPath:self.tempPath toPath:targetPath error:error];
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
    if (!self.config) return [super copyWithZone:zone];
    
    HJDownloadSessionManager *manager = [[[self class] allocWithZone:zone] initWithBaseURL:self.baseURL config:self.config];
    manager.requestSerializer = [self.requestSerializer copyWithZone:zone];
    manager.responseSerializer = [self.responseSerializer copyWithZone:zone];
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
    
    NSString *tempPath = (cachePath ?: HJDefaultCachePath(targetPath)).stringByStandardizingPath;
    if ([tempPath.stringByResolvingSymlinksInPath isEqual:targetPath.stringByStandardizingPath.stringByResolvingSymlinksInPath]) {
        tempPath = [targetPath stringByAppendingFormat:@".hj-incomplete-%@", NSUUID.UUID.UUIDString];
        downloadTask.isTempPathUnique = YES;
    }
    NSMutableSet *paths = HJPathsInUse();
    @synchronized (paths) {
        if ([paths containsObject:tempPath]) {
            tempPath = [tempPath stringByAppendingFormat:@"-%@", NSUUID.UUID.UUIDString];
            downloadTask.isTempPathUnique = YES;
        }
        [paths addObject:tempPath];
    }
    downloadTask.tempPath = tempPath;
    
    NSMutableURLRequest *mutableRequest = [request mutableCopy];
    [self resolveRequest:mutableRequest];
    downloadTask.hasCallerRange = [request valueForHTTPHeaderField:@"Range"] != nil;
    NSURLSessionConfiguration *configuration = self.session.configuration;
    if (shouldResume && !downloadTask.hasCallerRange) {
        NSString *logicalURL = request.URL.absoluteString;
        downloadTask.sourceIdentity = HJNetworkRequestIdentity(mutableRequest, nil, logicalURL);
        if (!HJNetworkHasSessionCookies(request, configuration) && !HJNetworkHasSessionCookies(mutableRequest, configuration)) {
            downloadTask.requestIdentity = HJNetworkRequestIdentity(mutableRequest, HJNetworkRequestHeaders(mutableRequest, configuration), logicalURL);
        }
    }
    if (shouldResume) [self continueDownload:downloadTask withRequest:mutableRequest];
    
    // The session can be invalidated on another thread: the task must not end before it is in the table
    @synchronized (_downloadTasks) {
        downloadTask.task = [self dataTaskWithRequest:mutableRequest
                                       uploadProgress:nil
                                     downloadProgress:nil
                                    completionHandler:^(NSURLResponse *response, id responseObject, NSError *error) {
            if (completionHandler) completionHandler(response, error || !downloadTask.isFinished ? nil : downloadTask.targetPath, error);
        }];
        downloadTask.number = _createdCount++;
        [_downloadTasks setObject:downloadTask forKey:downloadTask.task];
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
    downloadTask.requestedOffset = size - 1;
    [request setValue:[NSString stringWithFormat:@"bytes=%llu-", size - 1] forHTTPHeaderField:@"Range"];
    [request setValue:validator forHTTPHeaderField:@"If-Range"];
}

- (void)resolveRequest:(NSMutableURLRequest *)request {
    NSString *originalURLString = request.URL.absoluteString;
    HJDNSNode *node = HJNetworkDNSNode(self.config, originalURLString);
    if (!node) return;
    
    request.URL = [NSURL URLWithString:HJNetworkURLStringWithNode(node, originalURLString)];
    if (node.host.length > 0 && ![request valueForHTTPHeaderField:@"host"]) {
        [request setValue:node.host forHTTPHeaderField:@"host"];
    }
}

#pragma mark - NSObject

/// AFURLSessionManager answers NO for didReceiveResponse unless its block is set, and NSURLSession then
/// skips the method below.
- (BOOL)respondsToSelector:(SEL)selector {
    if (selector == @selector(URLSession:dataTask:didReceiveResponse:completionHandler:)) return YES;
    return [super respondsToSelector:selector];
}

#pragma mark - NSURLSessionDataDelegate

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition disposition))completionHandler {
    HJDownloadSessionTask *downloadTask = [self downloadTaskForTask:dataTask];
    if (downloadTask) {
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
    }
    
    [super URLSession:session dataTask:dataTask didReceiveResponse:response completionHandler:completionHandler];
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    HJDownloadSessionTask *downloadTask = [self downloadTaskForTask:dataTask];
    if (!downloadTask.file) {
        // Another request, or an error page: that one belongs to the error
        [super URLSession:session dataTask:dataTask didReceiveData:data];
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

#pragma mark - NSURLSessionTaskDelegate

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    HJDownloadSessionTask *downloadTask = [self downloadTaskForTask:task];
    if (downloadTask) {
        error = [downloadTask finishWithError:error];
        downloadTask.progressBlock = nil;
        NSMutableSet *paths = HJPathsInUse();
        @synchronized (paths) {
            [paths removeObject:downloadTask.tempPath];
        }
        @synchronized (_downloadTasks) {
            [_downloadTasks removeObjectForKey:task];
        }
    }
    
    [super URLSession:session task:task didCompleteWithError:error];
}

@end
