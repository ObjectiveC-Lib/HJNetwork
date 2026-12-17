//
//  HJUploadPrivate.h
//  HJNetwork
//
//  Internal: what the files of this module share. Not a public header.
//

#import <CommonCrypto/CommonDigest.h>
#import "HJUploadConfig.h"
#import "HJUploadFileBlock.h"
#import "HJUploadFileFragment.h"
#import "HJUploadFileSource.h"

NS_ASSUME_NONNULL_BEGIN

/// The values of `config` at this moment, with the default value for what it doesn't implement. An upload keeps them, so that
/// later changes of the config don't reach it. The crypto methods are not part of it: they belong to the app's own object.
FOUNDATION_EXPORT HJUploadConfig *HJUploadSettingsOfConfig(id<HJUploadConfig> _Nullable config);

/// 0 and nil if the config doesn't implement them
FOUNDATION_EXPORT unsigned long long HJUploadCryptoDataSize(id<HJUploadConfig> _Nullable config, unsigned long long size);
FOUNDATION_EXPORT NSData *_Nullable HJUploadCryptoData(id<HJUploadConfig> _Nullable config, NSData *data);

/// A new identifier with each call
FOUNDATION_EXPORT NSString *HJUploadCreateId(NSString *name);

/// Ends the calculation; lower case hex
FOUNDATION_EXPORT NSString *HJUploadFinalMD5String(CC_MD5_CTX *context);

@interface HJUploadFileBasic ()
@property (nonatomic, assign) BOOL isSingle;
@property (nonatomic, assign) BOOL cryptoEnable;
@property (nonatomic, assign) unsigned long long size;
@property (nonatomic, assign) unsigned long long cryptoSize;
@property (nonatomic, assign) unsigned long long bufferSize;
/// What MD5 and cryptoMD5 have found so far. Unlike them, these never read the file.
@property (atomic, copy, nullable) NSString *knownMD5;
@property (atomic, copy, nullable) NSString *knownCryptoMD5;
@end

@interface HJUploadFileBlock ()
@property (nonatomic, copy, nullable) NSString *blockId;
@property (nonatomic, copy, nullable) NSString *name;
@property (nonatomic, copy) NSString *originalPath;
@property (nonatomic, copy, nullable) NSString *path;
@property (nonatomic, assign) HJFileType fileType;
@property (nonatomic, assign) HJDirectoryType dirType;
@property (nonatomic, copy) NSArray<HJUploadFileFragment *> *fragments;
@property (nonatomic, weak, nullable) HJUploadFileSource *source;
@property (atomic, strong, nullable) id<HJUploadConfig> config;
/// Size, dates and number of the file when the upload was made. Other content, even of the same size, changes it.
@property (nonatomic, copy, nullable) NSString *fileStamp;

/// An error if the file can't be uploaded (any more). Does not read it.
- (nullable NSError *)checkFile;
@end

@interface HJUploadFileFragment ()
@property (nonatomic, copy) NSString *fragmentId;
@property (nonatomic, assign) NSUInteger index;
@property (nonatomic, assign) unsigned long long offset;
@property (nonatomic, weak, nullable) HJUploadFileBlock *block;
@end

@interface HJUploadFileSource ()
@property (nonatomic, copy) NSString *sourceId;
@property (nonatomic, copy) NSArray<HJUploadFileBlock *> *blocks;
/// See HJUploadSettingsOfConfig; set with the config
@property (atomic, strong) HJUploadConfig *settings;
@end

NS_ASSUME_NONNULL_END
