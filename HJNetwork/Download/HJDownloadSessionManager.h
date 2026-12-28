//
//  HJDownloadSessionManager.h
//  HJNetwork
//
//  Created by navy on 2022/5/18.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#if __has_include(<AFNetworking/AFNetworking.h>)
#import <AFNetworking/AFNetworking.h>
#else
#import "AFNetworking.h"
#endif
#if __has_include(<HJNetwork/HJNetworkCommon.h>)
#import <HJNetwork/HJNetworkCommon.h>
#else
#import "HJNetworkCommon.h"
#endif

NS_ASSUME_NONNULL_BEGIN

/// Download errors. NSUnderlyingErrorKey has the error of the system, if there is one.
FOUNDATION_EXPORT NSErrorDomain const HJDownloadErrorDomain;

typedef NS_ERROR_ENUM(HJDownloadErrorDomain, HJDownloadSessionTaskError) {
    HJDownloadSessionTaskErrorNoSpace = 3,
    HJDownloadSessionTaskErrorOther
};

/// Created by HJDownloadSessionManager. The properties can be used on any thread.
@interface HJDownloadSessionTask : NSObject
/**
 The path of the finished file; the responseObject of the completionHandler if the download succeeds.
 
 If a directory was given, this is a file in it, named like the last part of the URL.
 The directory must exist, or the download will fail. A change after the file was moved there doesn't change the
 responseObject.
 Before the cache file is opened, a target that matches it uses a separate temporary file. Once the cache has been
 opened or selected for a Range request, an assignment that points to that cache file is ignored.
 */
@property (atomic, copy) NSString *targetPath;

/**
 The path given for the incomplete file, nil for a file in the temporary directory.
 */
@property (atomic, copy, readonly, nullable) NSString *cachePath;

/**
 Whether an existing file at targetPath is replaced. Default is `NO`: the download fails.
 A directory is never replaced, and neither is the incomplete file of another download.
 */
@property (atomic, assign) BOOL shouldOverwrite;

/**
 Whether an incomplete file of an earlier download is continued.
 */
@property (atomic, assign, readonly) BOOL shouldResume;

/**
 Deletes the incomplete file if the download is cancelled. Default is `NO`.
 */
@property (atomic, assign, getter=isDeletingTempFileOnCancel) BOOL deleteTempFileOnCancel;

/**
 Expected length of the whole file, including the part of an earlier download.
 
 0 or NSURLResponseUnknownLength (-1) if the server doesn't send it.
 */
@property (atomic, assign, readonly) long long totalContentLength;

/**
 Length of the part of an earlier download that is continued.
 */
@property (atomic, assign, readonly) long long offsetContentLength;

/**
 The queue of the progress block. If `NULL` (default), the main queue is used.
 */
@property (atomic, strong, nullable) dispatch_queue_t progressiveDownloadCallbackQueue;

/// The task of the session, for example to cancel it
@property (nonatomic, strong, readonly) NSURLSessionDataTask *task;

+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)init NS_UNAVAILABLE;

/**
 Deletes the incomplete file.
 
 Returns `NO` if an error happened, `YES` if the file is removed or did not exist in the first place. Also `YES`, without
 deleting it, if the file at that path now is not the one of this download.
 */
- (BOOL)deleteTempFileWithError:(NSError **)error;

/// Called for each piece of data. The block is released when the download ends.
/// bytes: of this piece. totalBytes, totalBytesExpected: of this request.
/// totalBytesReadForFile, totalBytesExpectedToReadForFile: of the file, including the part of an earlier download.
- (void)setProgressiveDownloadProgressBlock:(nullable void (^)(HJDownloadSessionTask *task,
                                                               NSInteger bytes,
                                                               long long totalBytes,
                                                               long long totalBytesExpected,
                                                               long long totalBytesReadForFile,
                                                               long long totalBytesExpectedToReadForFile))block;

- (void)resume;
@end

/// Downloads to a file, and continues incomplete downloads.
///
/// Each call creates a new manager with a session of its own. Keep it and use it for many downloads. A session retains
/// its manager: call invalidateSessionCancelingTasks:resetSession: when it is no longer needed. After a
/// reset, new downloads use a new session, and the running ones still call their own blocks.
/// For breakpoint downloads, return NSURLSessionResponseAllow or NSURLSessionResponseCancel from
/// setDataTaskDidReceiveResponseBlock:. Changing task type fails with HJDownloadSessionTaskErrorOther.
@interface HJDownloadSessionManager : AFHTTPSessionManager

/**
 The downloads that have not ended yet, in the order of their creation.
 */
@property (atomic, copy, readonly) NSArray<HJDownloadSessionTask *> *afDownloadTasks;

/**
 Domains of your own that serve files of a cloud storage with signed addresses, such as `cdn.example.com`; their
 subdomains are included. Read for each download. Default is nil.

 If a download is redirected, it is only continued at the same address. The signature can be different, but only for the
 domains of Amazon S3 and CloudFront, Google Cloud Storage, Alibaba Cloud OSS, Tencent Cloud COS and Azure Blob Storage,
 and for these: elsewhere the same parameters could select another file. Downloads from other domains with a signature
 that changes start from the beginning.
 */
@property (atomic, copy, nullable) NSArray<NSString *> *signedRedirectDomains;

/// nil: the default config. The DNS settings of `config` are read for each download, the others only here.
+ (instancetype)manager:(nullable HJNetworkConfig *)config;

/**
 Creates a download. Call `resume` on the result to start it, or cancel its task if it is no longer wanted: until it
 ends, no other download can use the same incomplete file.
 
 The data is written to the incomplete file, which is moved to targetPath at the end. If the download fails it stays,
 except for deleteTempFileOnCancel and for a file the server can't continue. For an error status, the response body is
 not written to the file. The error retains at most its first 64 KiB.
 
 @param request With a Range header of its own, only that part is downloaded, and shouldResume has no effect.
 @param targetPath The target path, or an existing directory
 @param cachePath The path of the incomplete file, or nil. Use the same one to continue the download. While another
 download uses the same file, also through another path, this one starts from the beginning with a file of its own
 in the temporary directory, which is deleted if it fails. The same if it is targetPath. With nil, the place of targetPath
 within the sandbox identifies the file, so it is found after the system has moved the sandbox, for example with an update of the app. Another process, such as an app
 extension, can use the same path too: each writes a file of its own, and only the progress of one of them is kept for later. A download can fail in one case: it wants to continue the
 file, and the other process finishes or removes it before the server has answered.
 @param shouldResume Continues an earlier download of the same URL if the server sent a strong ETag. Without any ETag, a
 Last-Modified date that is at least one second older than the answer will do; then the headers have to be the same too,
 and the session must have no cookies for the URL. Redirects have to lead to the same address. Only the
 signature of a cloud storage can be different, see signedRedirectDomains. Otherwise, or if the file has changed on the server, the
 download starts from the beginning. If the server sends a part without its ETag, or of another file, the download fails,
 and the next one starts from the beginning. The date can be missing if the file still has the same length.
 @param completionHandler Called once on completionQueue, by default the main queue. responseObject is targetPath, or nil
 if there is an error.
 */
- (HJDownloadSessionTask *)downloadTaskBreakPointsWithRequest:(NSURLRequest *)request
                                                   targetPath:(NSString *)targetPath
                                                    cachePath:(nullable NSString *)cachePath
                                                 shouldResume:(BOOL)shouldResume
                                            completionHandler:(nullable void (^)(NSURLResponse *_Nullable response, id _Nullable responseObject, NSError *_Nullable error))completionHandler;

@end

NS_ASSUME_NONNULL_END
