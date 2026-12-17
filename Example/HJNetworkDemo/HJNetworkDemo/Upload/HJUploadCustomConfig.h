//
//  HJUploadCustomConfig.h
//  HJNetworkDemo
//
//  Created by navy on 2024/4/9.
//

#import <HJNetwork/HJUpload.h>

NS_ASSUME_NONNULL_BEGIN

/// Fragments of 1 MB, sent with a stream. With cryptoEnable, each bufferSize bytes are encrypted with AES.
@interface HJUploadCustomConfig : HJUploadConfig

@end

NS_ASSUME_NONNULL_END
