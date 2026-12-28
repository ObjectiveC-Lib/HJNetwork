//
//  HJFileManager.m
//  HJNetwork
//
//  Created by navy on 2022/9/5.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJFileManager.h"
#import <UIKit/UIKit.h>

static BOOL HJFileFail(NSError **error, NSInteger code, NSString *path) {
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:path ? @{ NSFilePathErrorKey: path } : nil];
    return NO;
}

/// nil 和空路径不能交给系统：删除 nil 会返回成功，深遍历 nil 会抛异常，空路径指向当前目录
static BOOL HJCheckPath(NSString *path, NSError **error) {
    return path.length > 0 || HJFileFail(error, NSFileNoSuchFileError, path);
}

@implementation HJFileManager

#pragma mark - 沙盒目录相关

+ (NSString *)homeDir {
    return NSHomeDirectory();
}

+ (NSString *)documentsDir {
    return [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
}

+ (NSString *)libraryDir {
    return [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) lastObject];
}

+ (NSString *)preferencesDir {
    NSString *libraryDir = [self libraryDir];
    return [libraryDir stringByAppendingPathComponent:@"Preferences"];
}

+ (NSString *)cachesDir {
    return [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject];
}

+ (NSString *)tmpDir {
    return NSTemporaryDirectory();
}

+ (NSString *)mainBundleDir {
    return [[NSBundle mainBundle] bundlePath];
}

#pragma mark - 遍历文件夹

+ (NSArray *)listFilesInDirectoryAtPath:(NSString *)path deep:(BOOL)deep {
    if (!HJCheckPath(path, nil)) return nil;
    NSFileManager *manager = [NSFileManager defaultManager];
    return deep ? [manager subpathsOfDirectoryAtPath:path error:nil] : [manager contentsOfDirectoryAtPath:path error:nil];
}

+ (NSArray *)listFilesInHomeDirectoryByDeep:(BOOL)deep {
    return [self listFilesInDirectoryAtPath:[self homeDir] deep:deep];
}

+ (NSArray *)listFilesInLibraryDirectoryByDeep:(BOOL)deep {
    return [self listFilesInDirectoryAtPath:[self libraryDir] deep:deep];
}

+ (NSArray *)listFilesInDocumentDirectoryByDeep:(BOOL)deep {
    return [self listFilesInDirectoryAtPath:[self documentsDir] deep:deep];
}

+ (NSArray *)listFilesInTmpDirectoryByDeep:(BOOL)deep {
    return [self listFilesInDirectoryAtPath:[self tmpDir] deep:deep];
}

+ (NSArray *)listFilesInCachesDirectoryByDeep:(BOOL)deep {
    return [self listFilesInDirectoryAtPath:[self cachesDir] deep:deep];
}

+ (NSArray *)listFilesInCustomDirectoryAtPath:(NSString *)path deep:(BOOL)deep {
    if (![HJFileManager isExistsAtPath:path]) {
        return @[];
    }
    return [self listFilesInDirectoryAtPath:path deep:deep];
}

+ (NSArray *)listFilesInCoustomDirectoryByDeep:(NSString *)path deepBool:(BOOL)deep {
    return [self listFilesInCustomDirectoryAtPath:path deep:deep];
}

#pragma mark - 获取文件属性

+ (id)attributeOfItemAtPath:(NSString *)path forKey:(NSString *)key {
    return [[self attributesOfItemAtPath:path] objectForKey:key];
}

+ (id)attributeOfItemAtPath:(NSString *)path forKey:(NSString *)key error:(NSError *__autoreleasing *)error {
    return [[self attributesOfItemAtPath:path error:error] objectForKey:key];
}

+ (NSDictionary *)attributesOfItemAtPath:(NSString *)path {
    return [self attributesOfItemAtPath:path error:nil];
}

+ (NSDictionary *)attributesOfItemAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    if (!HJCheckPath(path, error)) return nil;
    return [[NSFileManager defaultManager] attributesOfItemAtPath:path error:error];
}

#pragma mark - 创建文件(夹)

+ (BOOL)createDirectoryAtPath:(NSString *)path {
    return [self createDirectoryAtPath:path error:nil];
}

+ (BOOL)createDirectoryAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    if (!HJCheckPath(path, error)) return NO;
    NSFileManager *manager = [NSFileManager defaultManager];
    BOOL isSuccess = [manager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:error];
    return isSuccess;
}

+ (BOOL)createFileAtPath:(NSString *)path {
    return [self createFileAtPath:path content:nil overwrite:YES error:nil];
}

+ (BOOL)createFileAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    return [self createFileAtPath:path content:nil overwrite:YES error:error];
}

+ (BOOL)createFileAtPath:(NSString *)path overwrite:(BOOL)overwrite {
    return [self createFileAtPath:path content:nil overwrite:overwrite error:nil];
}

+ (BOOL)createFileAtPath:(NSString *)path overwrite:(BOOL)overwrite error:(NSError *__autoreleasing *)error {
    return [self createFileAtPath:path content:nil overwrite:overwrite error:error];
}

+ (BOOL)createFileAtPath:(NSString *)path content:(NSObject *)content {
    return [self createFileAtPath:path content:content overwrite:YES error:nil];
}

+ (BOOL)createFileAtPath:(NSString *)path content:(NSObject *)content error:(NSError *__autoreleasing *)error {
    return [self createFileAtPath:path content:content overwrite:YES error:error];
}

+ (BOOL)createFileAtPath:(NSString *)path content:(NSObject *)content overwrite:(BOOL)overwrite {
    return [self createFileAtPath:path content:content overwrite:overwrite error:nil];
}

+ (BOOL)createFileAtPath:(NSString *)path content:(NSObject *)content overwrite:(BOOL)overwrite error:(NSError *__autoreleasing *)error {
    // 如果文件夹路径不存在，那么先创建文件夹
    NSString *directoryPath = [self directoryAtPath:path];
    if (![self isExistsAtPath:directoryPath]) {
        // 创建文件夹
        if (![self createDirectoryAtPath:directoryPath error:error]) {
            return NO;
        }
    }
    // 如果文件存在，并不想覆盖，那么直接返回YES。
    if (!overwrite) {
        if ([self isExistsAtPath:path]) {
            return YES;
        }
    }
    // 创建文件
    NSData *data = content ? [self dataWithContent:content error:error] : [NSData data];
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

+ (NSDate *)creationDateOfItemAtPath:(NSString *)path {
    return [self creationDateOfItemAtPath:path error:nil];
}

+ (NSDate *)creationDateOfItemAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    return (NSDate *)[self attributeOfItemAtPath:path forKey:NSFileCreationDate error:error];
}

+ (NSDate *)modificationDateOfItemAtPath:(NSString *)path {
    return [self modificationDateOfItemAtPath:path error:nil];
}

+ (NSDate *)modificationDateOfItemAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    return (NSDate *)[self attributeOfItemAtPath:path forKey:NSFileModificationDate error:error];
}

#pragma mark - 删除文件(夹)

+ (BOOL)removeItemAtPath:(NSString *)path {
    return [self removeItemAtPath:path error:nil];
}

+ (BOOL)removeItemAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    if (!HJCheckPath(path, error)) return NO;
    return [[NSFileManager defaultManager] removeItemAtPath:path error:error];
}

+ (BOOL)clearCachesDirectory {
    NSArray *subFiles = [self listFilesInCachesDirectoryByDeep:NO];
    BOOL isSuccess = YES;
    
    for (NSString *file in subFiles) {
        NSString *absolutePath = [[self cachesDir] stringByAppendingPathComponent:file];
        isSuccess &= [self removeItemAtPath:absolutePath];
    }
    return isSuccess;
}

+ (BOOL)clearTmpDirectory {
    NSArray *subFiles = [self listFilesInTmpDirectoryByDeep:NO];
    BOOL isSuccess = YES;
    
    for (NSString *file in subFiles) {
        NSString *absolutePath = [[self tmpDir] stringByAppendingPathComponent:file];
        isSuccess &= [self removeItemAtPath:absolutePath];
    }
    return isSuccess;
}

#pragma mark - 复制文件(夹)

+ (BOOL)copyItemAtPath:(NSString *)path toPath:(NSString *)toPath {
    return [self copyItemAtPath:path toPath:toPath overwrite:NO error:nil];
}

+ (BOOL)copyItemAtPath:(NSString *)path toPath:(NSString *)toPath error:(NSError *__autoreleasing *)error {
    return [self copyItemAtPath:path toPath:toPath overwrite:NO error:error];
}

+ (BOOL)copyItemAtPath:(NSString *)path toPath:(NSString *)toPath overwrite:(BOOL)overwrite {
    return [self copyItemAtPath:path toPath:toPath overwrite:overwrite error:nil];
}

+ (BOOL)copyItemAtPath:(NSString *)path toPath:(NSString *)toPath overwrite:(BOOL)overwrite error:(NSError *__autoreleasing *)error {
    if (![self isExistsAtPath:path]) {
        return HJFileFail(error, NSFileReadNoSuchFileError, path);
    }
    NSString *toDirPath = [self directoryAtPath:toPath];
    if (![self isExistsAtPath:toDirPath]) {
        // 创建复制路径
        if (![self createDirectoryAtPath:toDirPath error:error]) {
            return NO;
        }
    }
    // 复制文件
    return [self replaceItemAtPath:toPath withItemAtPath:path overwrite:overwrite error:error usingBlock:^BOOL(NSError **blockError) {
        return [[NSFileManager defaultManager] copyItemAtPath:path toPath:toPath error:blockError];
    }];
}

#pragma mark - 移动文件(夹)

+ (BOOL)moveItemAtPath:(NSString *)path toPath:(NSString *)toPath {
    return [self moveItemAtPath:path toPath:toPath overwrite:NO error:nil];
}

+ (BOOL)moveItemAtPath:(NSString *)path toPath:(NSString *)toPath error:(NSError *__autoreleasing *)error {
    return [self moveItemAtPath:path toPath:toPath overwrite:NO error:error];
}

+ (BOOL)moveItemAtPath:(NSString *)path toPath:(NSString *)toPath overwrite:(BOOL)overwrite {
    return [self moveItemAtPath:path toPath:toPath overwrite:overwrite error:nil];
}

+ (BOOL)moveItemAtPath:(NSString *)path toPath:(NSString *)toPath overwrite:(BOOL)overwrite error:(NSError *__autoreleasing *)error {
    if (![self isExistsAtPath:path]) {
        return HJFileFail(error, NSFileReadNoSuchFileError, path);
    }
    NSString *toDirPath = [self directoryAtPath:toPath];
    if (![self isExistsAtPath:toDirPath]) {
        // 创建移动路径
        if (![self createDirectoryAtPath:toDirPath error:error]) {
            return NO;
        }
    }
    // 移动文件
    return [self replaceItemAtPath:toPath withItemAtPath:path overwrite:overwrite error:error usingBlock:^BOOL(NSError **blockError) {
        return [[NSFileManager defaultManager] moveItemAtPath:path toPath:toPath error:blockError];
    }];
}

#pragma mark - 根据URL获取文件名

+ (NSString *)fileNameAtPath:(NSString *)path suffix:(BOOL)suffix {
    NSString *fileName = [path lastPathComponent];
    if (!suffix) {
        fileName = [fileName stringByDeletingPathExtension];
    }
    return fileName;
}

+ (NSString *)directoryAtPath:(NSString *)path {
    return [path stringByDeletingLastPathComponent];
}

+ (NSString *)suffixAtPath:(NSString *)path {
    return [path pathExtension];
}

#pragma mark - 判断文件(夹)是否存在

+ (BOOL)isExistsAtPath:(NSString *)path {
    return [[NSFileManager defaultManager] fileExistsAtPath:path];
}

+ (BOOL)isFileAndExistsAtPath:(NSString *)path {
    BOOL isDirectory = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDirectory] && !isDirectory) {
        return YES;
    }
    return NO;
}

+ (BOOL)isEmptyItemAtPath:(NSString *)path {
    return [self isEmptyItemAtPath:path error:nil];
}

+ (BOOL)isEmptyItemAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    NSDictionary *attributes = [self attributesOfItemAtPath:path error:error];
    if (!attributes) return NO;
    NSString *type = attributes[NSFileType];
    if ([type isEqualToString:NSFileTypeRegular]) {
        return [attributes[NSFileSize] unsignedLongLongValue] == 0;
    }
    if ([type isEqualToString:NSFileTypeDirectory]) {
        NSArray *contents = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:error];
        return contents != nil && contents.count == 0;
    }
    return NO;
}

+ (BOOL)isDirectoryAtPath:(NSString *)path {
    return [self isDirectoryAtPath:path error:nil];
}

+ (BOOL)isDirectoryAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    return [[self attributeOfItemAtPath:path forKey:NSFileType error:error] isEqualToString:NSFileTypeDirectory];
}

+ (BOOL)isFileAtPath:(NSString *)path {
    return [self isFileAtPath:path error:nil];
}

+ (BOOL)isFileAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    return [[self attributeOfItemAtPath:path forKey:NSFileType error:error] isEqualToString:NSFileTypeRegular];
}

+ (BOOL)isExecutableItemAtPath:(NSString *)path {
    return [[NSFileManager defaultManager] isExecutableFileAtPath:path];
}

+ (BOOL)isReadableItemAtPath:(NSString *)path {
    return [[NSFileManager defaultManager] isReadableFileAtPath:path];
}
+ (BOOL)isWritableItemAtPath:(NSString *)path {
    return [[NSFileManager defaultManager] isWritableFileAtPath:path];
}

#pragma mark - 获取文件(夹)大小

+ (NSNumber *)sizeOfItemAtPath:(NSString *)path {
    return [self sizeOfItemAtPath:path error:nil];
}

+ (NSNumber *)sizeOfItemAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    return (NSNumber *)[self attributeOfItemAtPath:path forKey:NSFileSize error:error];
}

+ (NSNumber *)sizeOfFileAtPath:(NSString *)path {
    return [self sizeOfFileAtPath:path error:nil];
}

+ (NSNumber *)sizeOfFileAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    if ([self isFileAtPath:path error:error]) {
        return [self sizeOfItemAtPath:path error:error];
    }
    return nil;
}

+ (NSNumber *)sizeOfDirectoryAtPath:(NSString *)path {
    return [self sizeOfDirectoryAtPath:path error:nil];
}

+ (NSNumber *)sizeOfDirectoryAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    if (![self isDirectoryAtPath:path error:error]) return nil;
    NSFileManager *fileManager = [NSFileManager defaultManager];
    if (![fileManager contentsOfDirectoryAtPath:path error:error]) return nil;

    __block NSError *enumerationError = nil;
    NSURL *dirURL = [NSURL fileURLWithPath:path isDirectory:YES];
    NSArray<NSURLResourceKey> *keys = @[NSURLIsRegularFileKey, NSURLIsSymbolicLinkKey, NSURLFileSizeKey];
    NSDirectoryEnumerator<NSURL *> *enumerator = [fileManager enumeratorAtURL:dirURL
                                                   includingPropertiesForKeys:keys
                                                                      options:0
                                                                 errorHandler:^BOOL(NSURL *url, NSError *err) {
        enumerationError = err;
        return NO;
    }];
    unsigned long long folderSize = 0;
    for (NSURL *itemURL in enumerator) {
        @autoreleasepool {
            NSNumber *isRegular = nil;
            if (![itemURL getResourceValue:&isRegular forKey:NSURLIsRegularFileKey error:&enumerationError]) {
                break;
            }
            NSNumber *isSymlink = nil;
            if (![itemURL getResourceValue:&isSymlink forKey:NSURLIsSymbolicLinkKey error:&enumerationError]) {
                break;
            }
            if (!isRegular.boolValue || isSymlink.boolValue) continue;
            NSNumber *fileSize = nil;
            if (![itemURL getResourceValue:&fileSize forKey:NSURLFileSizeKey error:&enumerationError]) {
                break;
            }
            folderSize += fileSize.unsignedLongLongValue;
        }
    }
    if (enumerationError) {
        if (error) *error = enumerationError;
        return nil;
    }
    return @(folderSize);
}

+ (NSString *)sizeFormattedOfItemAtPath:(NSString *)path {
    return [self sizeFormattedOfItemAtPath:path error:nil];
}

+ (NSString *)sizeFormattedOfItemAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    NSNumber *size = [self sizeOfItemAtPath:path error:error];
    if (size) {
        return [self sizeFormatted:size];
    }
    return nil;
}

+ (NSString *)sizeFormattedOfFileAtPath:(NSString *)path {
    return [self sizeFormattedOfFileAtPath:path error:nil];
}

+ (NSString *)sizeFormattedOfFileAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    NSNumber *size = [self sizeOfFileAtPath:path error:error];
    if (size) {
        return [self sizeFormatted:size];
    }
    return nil;
}

+ (NSString *)sizeFormattedOfDirectoryAtPath:(NSString *)path {
    return [self sizeFormattedOfDirectoryAtPath:path error:nil];
}

+ (NSString *)sizeFormattedOfDirectoryAtPath:(NSString *)path error:(NSError *__autoreleasing *)error {
    NSNumber *size = [self sizeOfDirectoryAtPath:path error:error];
    if (size) {
        return [self sizeFormatted:size];
    }
    return nil;
}

#pragma mark - 写入文件内容

+ (BOOL)writeFileAtPath:(NSString *)path content:(NSObject *)content {
    return [self writeFileAtPath:path content:content error:nil];
}

+ (BOOL)writeFileAtPath:(NSString *)path content:(NSObject *)content error:(NSError *__autoreleasing *)error {
    if (![self isExistsAtPath:path]) {
        return HJFileFail(error, NSFileNoSuchFileError, path);
    }
    NSData *data = [self dataWithContent:content error:error];
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

#pragma mark - private methods

/// 文件内容转换为 NSData，内容为 nil、类型不支持或转换失败时返回 nil 和错误信息
+ (NSData *)dataWithContent:(NSObject *)content error:(NSError *__autoreleasing *)error {
    NSData *data = nil;
    if ([content isKindOfClass:[NSData class]]) {
        data = (NSData *)content;
    } else if ([content isKindOfClass:[NSArray class]] || [content isKindOfClass:[NSDictionary class]]) {
        return [NSPropertyListSerialization dataWithPropertyList:content format:NSPropertyListXMLFormat_v1_0 options:0 error:error];
    } else if ([content isKindOfClass:[NSString class]]) {
        data = [(NSString *)content dataUsingEncoding:NSUTF8StringEncoding];
    } else if ([content isKindOfClass:[UIImage class]]) {
        data = UIImagePNGRepresentation((UIImage *)content);
    } else if ([content conformsToProtocol:@protocol(NSCoding)]) {
        return [NSKeyedArchiver archivedDataWithRootObject:content requiringSecureCoding:NO error:error];
    }
    if (!data && error) {
        NSString *reason = [NSString stringWithFormat:@"Cannot write content of the type %@", [content class]];
        *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:@{ NSLocalizedFailureReasonErrorKey: reason }];
    }
    return data;
}

/// 执行复制或移动。覆盖时先把目标文件改名，成功后再删除，失败则还原
+ (BOOL)replaceItemAtPath:(NSString *)toPath
           withItemAtPath:(NSString *)path
                overwrite:(BOOL)overwrite
                    error:(NSError *__autoreleasing *)error
               usingBlock:(BOOL (NS_NOESCAPE ^)(NSError **error))block {
    // 目标不存在时直接执行；不覆盖时由系统返回“文件已存在”的错误
    if (!overwrite || ![self isExistsAtPath:toPath]) {
        return block(error);
    }
    // 源文件和目标是同一个文件
    if ([path.stringByResolvingSymlinksInPath isEqualToString:toPath.stringByResolvingSymlinksInPath]) {
        return YES;
    }
    
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *backupPath = [[self directoryAtPath:toPath] stringByAppendingPathComponent:[@"." stringByAppendingString:[NSUUID UUID].UUIDString]];
    if (![fileManager moveItemAtPath:toPath toPath:backupPath error:error]) {
        return NO;
    }
    if (!block(error)) {
        // 复制中途失败可能留下不完整的文件
        [fileManager removeItemAtPath:toPath error:nil];
        [fileManager moveItemAtPath:backupPath toPath:toPath error:nil];
        return NO;
    }
    [fileManager removeItemAtPath:backupPath error:nil];
    return YES;
}

+ (NSString *)sizeFormatted:(NSNumber *)size {
    return [NSByteCountFormatter stringFromByteCount:[size unsignedLongLongValue] countStyle:NSByteCountFormatterCountStyleFile];
}

@end
