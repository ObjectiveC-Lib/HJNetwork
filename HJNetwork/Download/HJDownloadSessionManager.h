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

/// Errors of the files. NSUnderlyingErrorKey has the error of the system, if there is one.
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
 The directory must exist, or the download will fail.
 */
@property (atomic, copy) NSString *targetPath;

/**
 The path given for the incomplete file, nil for a file in the temporary directory.
 */
@property (atomic, copy, readonly, nullable) NSString *cachePath;

/**
 Whether an existing file at targetPath is replaced. Default is `NO`: the download fails.
 A directory is never replaced.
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
 
 Returns `NO` if an error happened, `YES` if the file is removed or did not exist in the first place.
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
@interface HJDownloadSessionManager : AFHTTPSessionManager

/**
 The downloads that have not ended yet, in the order of their creation.
 */
@property (atomic, copy, readonly) NSArray<HJDownloadSessionTask *> *afDownloadTasks;

/// nil: the default config. The DNS settings of `config` are read for each download, the others only here.
+ (instancetype)manager:(nullable HJNetworkConfig *)config;

/**
 Creates a download. Call `resume` on the result to start it, or cancel its task if it is no longer wanted: until it
 ends, no other download can use the same incomplete file.
 
 The data is written to the incomplete file, which is moved to targetPath at the end. If the download fails it stays,
 except for deleteTempFileOnCancel and for a file the server can't continue. An answer with an error status is not written.
 
 @param request With a Range header of its own, only that part is downloaded, and shouldResume has no effect.
 @param targetPath The target path, or an existing directory
 @param cachePath The path of the incomplete file, or nil. Use the same one to continue the download.
 @param shouldResume Continues an earlier download of the same URL if the server sent a strong ETag. With only a
 Last-Modified date, the headers have to be the same too, and the session must have no cookies for the URL. Otherwise, or
 if the file has changed on the server, the download starts from the beginning.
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
