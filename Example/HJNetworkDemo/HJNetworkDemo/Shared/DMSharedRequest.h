//
//  DMSharedRequest.h
//  HJNetworkDemo
//
//  Used by the app and by its extensions.
//

#import <HJNetwork/HJNetwork.h>
#import <HJNetwork/HJNetworkCache.h>
#import <HJNetwork/HJUpload.h>

NS_ASSUME_NONNULL_BEGIN

/// Its responses are cached for 60 seconds, in a folder of the app group: the app and its extensions find those of each other.
@interface DMSharedRequest : HJBaseRequest

/// In the app group. nil if the app has no access to it.
+ (nullable HJNetworkCache *)sharedCache;

- (instancetype)initWithUrl:(NSString *)url;
- (instancetype)initWithUrl:(NSString *)url fragment:(nullable HJUploadFileFragment *)fragment;

@end

NS_ASSUME_NONNULL_END
