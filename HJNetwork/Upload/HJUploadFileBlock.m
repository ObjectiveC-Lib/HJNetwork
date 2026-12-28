//
//  HJUploadFileBlock.m
//  HJNetwork
//
//  Created by navy on 2022/9/2.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJUploadFileBlock.h"
#import "HJFileManager.h"
#import "HJUploadPrivate.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sys/stat.h>

static NSString *HJStampOfFile(NSString *path) {
    struct stat info;
    if (path.length == 0 || stat(path.fileSystemRepresentation, &info) != 0) return nil;
    // st_ctimespec too: an app can set the modification date back after it has changed the content, but not this one
    return [NSString stringWithFormat:@"%lld %ld.%09ld %ld.%09ld %llu", (long long)info.st_size, (long)info.st_mtimespec.tv_sec,
            (long)info.st_mtimespec.tv_nsec, (long)info.st_ctimespec.tv_sec, (long)info.st_ctimespec.tv_nsec,
            (unsigned long long)info.st_ino];
}

@implementation HJUploadFileBlock

- (instancetype)initWithFilePath:(NSString *)path url:(NSString *)url config:(id <HJUploadConfig>)config {
    self = [super init];
    if (self) {
        _config = config;
        self.requestUrl = url;
        _originalPath = [path copy];
        _fragments = @[];
        
        NSError *error = [self errorOfFile:path];
        if (error) {
            self.error = error;
            self.status = HJUploadStatusFailure;
        } else {
            HJUploadConfig *settings = HJUploadSettingsOfConfig(config);
            if ([self fetchFileInfo:path settings:settings]) {
                [self cutFragmentsWithSettings:settings];
            } else {
                self.error = [NSError errorWithDomain:NSCocoaErrorDomain
                                                 code:NSFileReadNoSuchFileError
                                             userInfo:@{ NSFilePathErrorKey: path ?: @"" }];
                self.status = HJUploadStatusFailure;
            }
        }
    }
    return self;
}

- (NSError *)errorOfFile:(NSString *)path {
    NSInteger code = 0;
    if (![HJFileManager isFileAndExistsAtPath:path]) {
        code = NSFileReadNoSuchFileError;
    } else if (![[NSFileManager defaultManager] isReadableFileAtPath:path]) {
        code = NSFileReadNoPermissionError;
    } else {
        return nil;
    }
    return [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:@{ NSFilePathErrorKey: path ?: @"" }];
}

- (NSError *)checkFile {
    if (self.fragments.count == 0) return self.error;
    
    NSString *path = self.absolutePath;
    NSError *error = [self errorOfFile:path];
    if (!error && ![HJStampOfFile(path) isEqual:self.fileStamp]) {
        error = [NSError errorWithDomain:NSCocoaErrorDomain
                                    code:NSFileReadCorruptFileError
                                userInfo:@{ NSFilePathErrorKey: path, NSLocalizedDescriptionKey: @"The file has changed since the upload was created" }];
    }
    return error;
}

/// 获取文件信息；文件在校验后失效时返回 NO
- (BOOL)fetchFileInfo:(NSString *)path settings:(HJUploadConfig *)settings {
    /// 存取文件路径：相对于所在文件夹，因为应用容器的路径会变。Caches 在 Library 里，所以要先判断。
    self.dirType = HJDirectoryTypeNone;
    self.path = path;
    for (NSNumber *type in @[@(HJDirectoryTypeTemporary), @(HJDirectoryTypeDocument), @(HJDirectoryTypeCaches),
                             @(HJDirectoryTypeLibrary), @(HJDirectoryTypeMainBundle)]) {
        NSString *relativePath = [self pathOf:path inDirectory:[self directoryOfType:type.unsignedIntegerValue]];
        if (relativePath) {
            self.dirType = type.unsignedIntegerValue;
            self.path = relativePath;
            break;
        }
    }
    
    /// 文件大小
    NSString *stamp = HJStampOfFile(path);
    if (!stamp) return NO;
    self.fileStamp = stamp;
    self.size = (unsigned long long)stamp.longLongValue;
    self.bufferSize = settings.bufferSize;
    self.cryptoEnable = settings.cryptoEnable;
    self.cryptoSize = self.cryptoEnable ? HJUploadCryptoDataSize(self.config, self.size) : 0;
    
    /// 文件名
    self.name = [path lastPathComponent];
    
    /// 文件类型
    self.fileType = [self fileTypeOfExtension:self.name.pathExtension.lowercaseString];
    
    self.blockId = HJUploadCreateId(self.path);
    return YES;
}

- (HJFileType)fileTypeOfExtension:(NSString *)extension {
    UTType *type = extension.length > 0 ? [UTType typeWithFilenameExtension:extension] : nil;
    if ([type conformsToType:UTTypeImage]) return HJFileTypeImage;
    if ([type conformsToType:UTTypeAudio]) return HJFileTypeAudio;
    if ([type conformsToType:UTTypeAudiovisualContent]) return HJFileTypeVideo;
    // Not known to every system
    if ([@[@"avi", @"wmv", @"flv", @"mkv", @"webm"] containsObject:extension]) return HJFileTypeVideo;
    if ([@[@"amr", @"flac", @"ogg", @"alac"] containsObject:extension]) return HJFileTypeAudio;
    return HJFileTypeUnknown;
}

- (void)cutFragmentsWithSettings:(HJUploadConfig *)settings {
    unsigned long long fragmentSize = settings.fragmentSize;    // 0 if it is off
    if (fragmentSize == 0) fragmentSize = MAX(self.size, 1);
    // An empty file is sent too, as one empty fragment
    NSUInteger fragmentCount = self.size == 0 ? 1 : (NSUInteger)((self.size - 1) / fragmentSize + 1);
    NSMutableArray<HJUploadFileFragment *> *fragments = [[NSMutableArray alloc] initWithCapacity:fragmentCount];
    for (NSUInteger i = 0; i < fragmentCount; i++) {
        HJUploadFileFragment *fragment = [[HJUploadFileFragment alloc] init];
        fragment.requestUrl = self.requestUrl;
        fragment.fragmentId = HJUploadCreateId([NSString stringWithFormat:@"%@_%lu", self.name, (unsigned long)i]);
        fragment.index = i;
        fragment.offset = i * fragmentSize;
        if (i != fragmentCount - 1) {
            fragment.size = fragmentSize;
        } else {
            fragment.size = self.size - fragment.offset;
        }
        fragment.bufferSize = settings.bufferSize;
        fragment.cryptoEnable = settings.cryptoEnable;
        fragment.cryptoSize = fragment.cryptoEnable ? HJUploadCryptoDataSize(self.config, fragment.size) : 0;
        fragment.isSingle = (fragmentCount==1)?YES:NO;
        fragment.status = HJUploadStatusWaiting;
        fragment.block = self;
        [fragments addObject:fragment];
    }
    
    self.fragments = fragments.copy;
    self.isSingle = (fragmentCount==1)?YES:NO;
}

- (NSString *)directoryOfType:(HJDirectoryType)type {
    switch (type) {
        case HJDirectoryTypeDocument: return [HJFileManager documentsDir];
        case HJDirectoryTypeLibrary: return [HJFileManager libraryDir];
        case HJDirectoryTypeCaches: return [HJFileManager cachesDir];
        case HJDirectoryTypeTemporary: return [HJFileManager tmpDir];
        case HJDirectoryTypeMainBundle: return [HJFileManager mainBundleDir];
        default: return nil;
    }
}

/// nil if the file is not in the directory. /private/var and /var are the same.
- (NSString *)pathOf:(NSString *)path inDirectory:(NSString *)directory {
    NSString *(^normalize)(NSString *) = ^(NSString *path) {
        path = path.stringByStandardizingPath;
        return [path hasPrefix:@"/private/var/"] ? [path substringFromIndex:@"/private".length] : path;
    };
    if (directory.length == 0) return nil;
    path = normalize(path);
    directory = [normalize(directory) stringByAppendingString:@"/"];
    return [path hasPrefix:directory] ? [path substringFromIndex:directory.length] : nil;
}

- (NSString *)absolutePath {
    NSString *directory = [self directoryOfType:self.dirType];
    return directory ? [directory stringByAppendingPathComponent:self.path ?: @""] : self.path;
}

- (NSURL *)absolutePathURL {
    NSString *path = self.absolutePath;
    return path ? [NSURL fileURLWithPath:path isDirectory:NO] : nil;
}

- (NSString *)MD5 {
    NSString *md5 = self.knownMD5;
    if (!md5) {
        md5 = HJFileMD5String(self.absolutePath, (NSInteger)self.bufferSize);
        self.knownMD5 = md5;
    }
    return md5;
}

- (NSString *)cryptoMD5 {
    return self.knownCryptoMD5 ?: (self.isSingle ? self.fragments.firstObject.cryptoMD5 : nil);
}

#pragma mark - NSSecureCoding

// The source sets itself when it is decoded or copied. The absolute path is not kept: the container of the app can move.

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if (self = [super initWithCoder:coder]) {
        self.blockId = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(blockId))];
        self.name = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(name))];
        self.path = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(path))];
        self.fileStamp = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(fileStamp))];
        self.originalPath = [coder decodeObjectOfClass:[NSString class] forKey:NSStringFromSelector(@selector(originalPath))];
        self.fileType = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(fileType))] unsignedIntegerValue];
        self.dirType = [[coder decodeObjectOfClass:[NSNumber class] forKey:NSStringFromSelector(@selector(dirType))] unsignedIntegerValue];
        self.fragments = [coder decodeArrayOfObjectsOfClass:[HJUploadFileFragment class] forKey:NSStringFromSelector(@selector(fragments))] ?: @[];
        for (HJUploadFileFragment *fragment in self.fragments) fragment.block = self;
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [super encodeWithCoder:coder];
    [coder encodeObject:self.blockId forKey:NSStringFromSelector(@selector(blockId))];
    [coder encodeObject:self.name forKey:NSStringFromSelector(@selector(name))];
    [coder encodeObject:self.path forKey:NSStringFromSelector(@selector(path))];
    [coder encodeObject:self.fileStamp forKey:NSStringFromSelector(@selector(fileStamp))];
    [coder encodeObject:self.originalPath forKey:NSStringFromSelector(@selector(originalPath))];
    [coder encodeObject:[NSNumber numberWithUnsignedInteger:self.fileType] forKey:NSStringFromSelector(@selector(fileType))];
    [coder encodeObject:[NSNumber numberWithUnsignedInteger:self.dirType] forKey:NSStringFromSelector(@selector(dirType))];
    [coder encodeObject:self.fragments forKey:NSStringFromSelector(@selector(fragments))];
}

#pragma mark - NSCopying

- (id)copyWithZone:(NSZone *)zone {
    HJUploadFileBlock *block = [super copyWithZone:zone];
    block.blockId = self.blockId;
    block.name = self.name;
    block.path = self.path;
    block.originalPath = self.originalPath;
    block.fileStamp = self.fileStamp;
    block.fileType = self.fileType;
    block.dirType = self.dirType;
    block.config = self.config;
    block.fragments = [[NSArray alloc] initWithArray:self.fragments copyItems:YES];
    for (HJUploadFileFragment *fragment in block.fragments) fragment.block = block;
    return block;
}

@end
