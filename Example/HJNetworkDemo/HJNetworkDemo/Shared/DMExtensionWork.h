//
//  DMExtensionWork.h
//  HJNetworkDemo
//
//  What all the extensions of the example do, and how the app finds the results. Both use one cache at the same time.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The widget and the custom extension are written in Swift, and are the same in both examples. They use this class here, and
/// the one of the same name in Example-Swift. The blocks are called on the main thread.
NS_SWIFT_NAME(ExtensionWork)
@interface DMExtensionWork : NSObject

#pragma mark - In the app

/// Before an extension is started: caches a response, and stores the address of the server for the extension.
/// nil if the app has no access to the app group, or if the request failed.
+ (void)prepareWithServer:(NSString *)server completion:(void (^)(DMExtensionWork * _Nullable work))completion;

/// Waits until the extension has stored its results, for at most `seconds`. `name` is the one that the extension uses.
- (void)waitForExtension:(NSString *)name seconds:(NSTimeInterval)seconds completion:(void (^)(NSArray<NSString *> *lines))completion;

#pragma mark - In an extension

/// Finds the response that the app has cached and replaces it, then retries a request and uploads a file. The results go to the
/// shared cache too. `cacheRead` is called before the retry and the upload.
+ (void)runAs:(NSString *)name cacheRead:(nullable dispatch_block_t)cacheRead completion:(void (^)(NSArray<NSString *> *lines))completion NS_SWIFT_NAME(run(as:cacheRead:completion:));

@end

NS_ASSUME_NONNULL_END
