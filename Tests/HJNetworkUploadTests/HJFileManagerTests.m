//
//  HJFileManagerTests.m
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <UIKit/UIKit.h>
#import <sys/stat.h>
#import <HJNetwork/HJUpload.h>

static NSString *HJTestRoot;

/// Keeps the clear... methods inside the test folder
@interface HJTestFileManager : HJFileManager
@end

@implementation HJTestFileManager
+ (NSString *)cachesDir { return [HJTestRoot stringByAppendingPathComponent:@"caches"]; }
+ (NSString *)tmpDir { return [HJTestRoot stringByAppendingPathComponent:@"tmp"]; }
@end

@interface HJFileManagerTests : XCTestCase
@end

@implementation HJFileManagerTests

- (void)setUp {
    HJTestRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [[NSFileManager defaultManager] createDirectoryAtPath:HJTestRoot withIntermediateDirectories:YES attributes:nil error:nil];
}

- (void)tearDown {
    [[NSFileManager defaultManager] removeItemAtPath:HJTestRoot error:nil];
}

- (NSString *)path:(NSString *)name {
    return [HJTestRoot stringByAppendingPathComponent:name];
}

- (NSString *)write:(NSString *)text to:(NSString *)name {
    NSString *path = [self path:name];
    XCTAssertTrue([text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    return path;
}

- (NSString *)read:(NSString *)path {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

#pragma mark - Directories

- (void)testDirectories {
    XCTAssertEqualObjects([HJFileManager homeDir], NSHomeDirectory());
    XCTAssertEqualObjects([HJFileManager tmpDir], NSTemporaryDirectory());
    XCTAssertEqualObjects([HJFileManager mainBundleDir], NSBundle.mainBundle.bundlePath);
    XCTAssertTrue([[HJFileManager documentsDir] hasSuffix:@"/Documents"]);
    XCTAssertTrue([[HJFileManager libraryDir] hasSuffix:@"/Library"]);
    XCTAssertTrue([[HJFileManager cachesDir] hasSuffix:@"/Library/Caches"]);
    XCTAssertTrue([[HJFileManager preferencesDir] hasSuffix:@"/Library/Preferences"]);
}

- (void)testListFiles {
    [HJFileManager createFileAtPath:[self path:@"a/b/c.txt"]];
    NSArray *shallow = [HJFileManager listFilesInDirectoryAtPath:HJTestRoot deep:NO];
    XCTAssertEqualObjects(shallow, @[@"a"]);
    NSSet *deep = [NSSet setWithArray:[HJFileManager listFilesInDirectoryAtPath:HJTestRoot deep:YES]];
    NSSet *expected = [NSSet setWithArray:@[@"a", @"a/b", @"a/b/c.txt"]];
    XCTAssertEqualObjects(deep, expected);
    XCTAssertNil([HJFileManager listFilesInDirectoryAtPath:[self path:@"missing"] deep:NO]);
    XCTAssertNil([HJFileManager listFilesInDirectoryAtPath:[self path:@"missing"] deep:YES]);
    // [N-L21] Correctly spelled API and deprecated forwarding alias
    XCTAssertEqualObjects([HJFileManager listFilesInCustomDirectoryAtPath:[self path:@"missing"] deep:NO], @[]);
    XCTAssertEqualObjects([HJFileManager listFilesInCustomDirectoryAtPath:HJTestRoot deep:NO], @[@"a"]);
    XCTAssertEqualObjects([NSSet setWithArray:[HJFileManager listFilesInCustomDirectoryAtPath:HJTestRoot deep:YES]], expected);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations" // Intentionally verifying deprecated alias forwarding behavior
    XCTAssertEqualObjects([HJFileManager listFilesInCoustomDirectoryByDeep:[self path:@"missing"] deepBool:NO], @[]);
    XCTAssertEqualObjects([HJFileManager listFilesInCoustomDirectoryByDeep:HJTestRoot deepBool:NO], @[@"a"]);
#pragma clang diagnostic pop
}

- (void)testClearDirectories {
    for (NSString *name in @[@"caches/a/b.txt", @"caches/c.txt", @"tmp/d.txt"]) [HJFileManager createFileAtPath:[self path:name]];
    XCTAssertTrue([HJTestFileManager clearCachesDirectory]);
    XCTAssertEqualObjects([HJTestFileManager listFilesInCachesDirectoryByDeep:YES], @[]);
    XCTAssertEqualObjects([HJTestFileManager listFilesInTmpDirectoryByDeep:YES], @[@"d.txt"]);
    XCTAssertTrue([HJTestFileManager clearTmpDirectory]);
    XCTAssertEqualObjects([HJTestFileManager listFilesInTmpDirectoryByDeep:YES], @[]);
}

#pragma mark - Create and write

- (void)testCreateFile {
    NSString *path = [self path:@"new/dir/a.txt"];
    XCTAssertTrue([HJFileManager createFileAtPath:path content:@"one" error:nil]);
    XCTAssertEqualObjects([self read:path], @"one");
    XCTAssertTrue([HJFileManager createFileAtPath:path content:@"two" overwrite:NO]);
    XCTAssertEqualObjects([self read:path], @"one");
    XCTAssertTrue([HJFileManager createFileAtPath:path content:@"two" overwrite:YES]);
    XCTAssertEqualObjects([self read:path], @"two");
    XCTAssertTrue([HJFileManager createFileAtPath:path]);
    XCTAssertEqualObjects([self read:path], @"");
}

- (void)testWritesEverySupportedType {
    NSString *path = [self write:@"" to:@"content"];
    
    XCTAssertTrue([HJFileManager writeFileAtPath:path content:@"中文"]);
    XCTAssertEqualObjects([self read:path], @"中文");
    
    NSData *data = [@"data" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([HJFileManager writeFileAtPath:path content:data]);
    XCTAssertEqualObjects([NSData dataWithContentsOfFile:path], data);
    
    NSArray *array = @[@"a", @1];
    XCTAssertTrue([HJFileManager writeFileAtPath:path content:array]);
    XCTAssertEqualObjects([NSArray arrayWithContentsOfFile:path], array);
    
    NSDictionary *dictionary = @{ @"a": @[@1] };
    XCTAssertTrue([HJFileManager writeFileAtPath:path content:dictionary.mutableCopy]);
    XCTAssertEqualObjects([NSDictionary dictionaryWithContentsOfFile:path], dictionary);
    
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(2, 2)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) { [context fillRect:CGRectMake(0, 0, 2, 2)]; }];
    XCTAssertTrue([HJFileManager writeFileAtPath:path content:image]);
    XCTAssertNotNil([UIImage imageWithContentsOfFile:path]);
    
    NSURL *url = [NSURL URLWithString:@"https://a.com"];
    XCTAssertTrue([HJFileManager writeFileAtPath:path content:url]);
    XCTAssertEqualObjects([NSKeyedUnarchiver unarchivedObjectOfClass:NSURL.class fromData:[NSData dataWithContentsOfFile:path] error:nil], url);
    
}

/// Before: an exception
- (void)testContentThatCannotBeWritten {
    NSString *path = [self write:@"old" to:@"a"];
    NSObject *none = nil;
    for (int i = 0; i < 2; i++) {
        NSObject *content = i ? [NSObject new] : none;
        NSError *error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager writeFileAtPath:path content:content error:&error]));
        XCTAssertEqualObjects(error.domain, NSCocoaErrorDomain);
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager writeFileAtPath:path content:content]));
    }
    NSError *error = nil;
    XCTAssertNoThrow(XCTAssertFalse([HJFileManager createFileAtPath:path content:[NSObject new] error:&error]));
    XCTAssertNotNil(error);
    XCTAssertEqualObjects([self read:path], @"old");
}

/// Before: always YES
- (void)testReportsWriteFailures {
    NSString *path = [self write:@"old" to:@"a"];
    NSError *error = nil;
    NSArray *notAPropertyList = @[[NSObject new]];
    XCTAssertFalse([HJFileManager writeFileAtPath:path content:notAPropertyList error:&error]);
    XCTAssertNotNil(error);
    
    error = nil;
    XCTAssertFalse([HJFileManager createFileAtPath:[self path:@"b"] content:notAPropertyList error:&error]);
    XCTAssertNotNil(error);
    
    // a directory cannot be overwritten with data
    [HJFileManager createDirectoryAtPath:[self path:@"dir/child"]];
    error = nil;
    XCTAssertFalse([HJFileManager writeFileAtPath:[self path:@"dir"] content:@"text" error:&error]);
    XCTAssertNotNil(error);
    
    error = nil;
    XCTAssertFalse([HJFileManager writeFileAtPath:[self path:@"missing"] content:@"text" error:&error]);
    XCTAssertEqual(error.code, NSFileNoSuchFileError);
    
    // a file where a directory is needed
    error = nil;
    XCTAssertFalse([HJFileManager createFileAtPath:[path stringByAppendingPathComponent:@"child"] content:@"text" error:&error]);
    XCTAssertNotNil(error);
}

#pragma mark - Copy and move

- (void)testCopy {
    NSString *from = [self write:@"new" to:@"from"];
    NSString *to = [self path:@"dir/to"];
    XCTAssertTrue([HJFileManager copyItemAtPath:from toPath:to]);
    XCTAssertEqualObjects([self read:to], @"new");
    XCTAssertEqualObjects([self read:from], @"new");
    
    [self write:@"newer" to:@"from"];
    NSError *error = nil;
    XCTAssertFalse([HJFileManager copyItemAtPath:from toPath:to error:&error]);
    XCTAssertEqual(error.code, NSFileWriteFileExistsError);
    XCTAssertEqualObjects([self read:to], @"new");
    
    XCTAssertTrue([HJFileManager copyItemAtPath:from toPath:to overwrite:YES]);
    XCTAssertEqualObjects([self read:to], @"newer");
}

- (void)testMove {
    NSString *from = [self write:@"new" to:@"from"];
    NSString *to = [self path:@"dir/to"];
    XCTAssertTrue([HJFileManager moveItemAtPath:from toPath:to]);
    XCTAssertEqualObjects([self read:to], @"new");
    XCTAssertFalse([HJFileManager isExistsAtPath:from]);
    
    [self write:@"newer" to:@"from"];
    XCTAssertTrue([HJFileManager moveItemAtPath:from toPath:to overwrite:YES]);
    XCTAssertEqualObjects([self read:to], @"newer");
    XCTAssertFalse([HJFileManager isExistsAtPath:from]);
    XCTAssertEqualObjects([HJFileManager listFilesInDirectoryAtPath:[self path:@"dir"] deep:YES], @[@"to"]);
}

/// Before: an exception
- (void)testMissingSource {
    NSString *to = [self write:@"old" to:@"to"];
    for (NSNumber *overwrite in @[@NO, @YES]) {
        NSError *error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager copyItemAtPath:[self path:@"missing"] toPath:to overwrite:overwrite.boolValue error:&error]));
        XCTAssertEqual(error.code, NSFileReadNoSuchFileError);
        error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager moveItemAtPath:[self path:@"missing"] toPath:to overwrite:overwrite.boolValue error:&error]));
        XCTAssertEqual(error.code, NSFileReadNoSuchFileError);
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager copyItemAtPath:[self path:@"missing"] toPath:to overwrite:overwrite.boolValue]));
    }
    XCTAssertEqualObjects([self read:to], @"old");
    XCTAssertFalse([HJFileManager copyItemAtPath:[self path:@"missing"] toPath:[self path:@"new/to"]]);
    XCTAssertFalse([HJFileManager isExistsAtPath:[self path:@"new"]], @"no folder is left behind");
}

- (void)testPathsThatAreNilOrEmpty {
    NSString *file = [self write:@"a" to:@"file"], *none = nil;
    for (NSString *path in @[NSNull.null, @""]) {
        NSString *p = (id)path == NSNull.null ? none : path;
        NSMutableArray<NSError *> *errors = [NSMutableArray array];
        NSError *error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager createDirectoryAtPath:p error:&error]));
        if (error) [errors addObject:error];
        error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager createFileAtPath:p content:@"a" error:&error]));
        if (error) [errors addObject:error];
        error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager writeFileAtPath:p content:@"a" error:&error]));
        if (error) [errors addObject:error];
        error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager removeItemAtPath:p error:&error]));
        if (error) [errors addObject:error];
        error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager copyItemAtPath:file toPath:p error:&error]));
        if (error) [errors addObject:error];
        error = nil;
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager moveItemAtPath:file toPath:p overwrite:YES error:&error]));
        if (error) [errors addObject:error];
        error = nil;
        XCTAssertNoThrow(XCTAssertNil([HJFileManager attributesOfItemAtPath:p error:&error]));
        if (error) [errors addObject:error];
        XCTAssertEqual(errors.count, 7, @"%@", errors);
        XCTAssertNoThrow(XCTAssertNil([HJFileManager listFilesInDirectoryAtPath:p deep:NO]));
        XCTAssertNoThrow(XCTAssertNil([HJFileManager listFilesInDirectoryAtPath:p deep:YES]));
        XCTAssertNoThrow(XCTAssertFalse([HJFileManager isEmptyItemAtPath:p]));
        XCTAssertNoThrow(XCTAssertNil([HJFileManager sizeOfDirectoryAtPath:p]));
    }
    XCTAssertEqualObjects([self read:file], @"a");
}

/// Before: deleted the source and returned YES
- (void)testMoveKeepsTheSourceWhenTheTargetExists {
    NSString *from = [self write:@"new" to:@"from"];
    NSString *to = [self write:@"old" to:@"to"];
    NSError *error = nil;
    XCTAssertFalse([HJFileManager moveItemAtPath:from toPath:to error:&error]);
    XCTAssertEqual(error.code, NSFileWriteFileExistsError);
    XCTAssertEqualObjects([self read:from], @"new");
    XCTAssertEqualObjects([self read:to], @"old");
}

/// Before: the file was deleted first, then there was nothing left to copy or move
- (void)testOverwritingAFileWithItself {
    NSString *path = [self write:@"text" to:@"a"];
    XCTAssertTrue([HJFileManager moveItemAtPath:path toPath:path overwrite:YES]);
    XCTAssertEqualObjects([self read:path], @"text");
    XCTAssertTrue([HJFileManager copyItemAtPath:path toPath:[HJTestRoot stringByAppendingString:@"/./a"] overwrite:YES]);
    XCTAssertEqualObjects([self read:path], @"text");
}

/// Before: the target was already gone when the move failed
- (void)testFailedOverwriteKeepsTheTarget {
    NSString *directory = [self path:@"dir"];
    [HJFileManager createDirectoryAtPath:[directory stringByAppendingPathComponent:@"child"]];
    NSString *to = [self write:@"old" to:@"dir/child/to"];
    NSError *error = nil;
    // a directory cannot be moved into itself
    XCTAssertFalse([HJFileManager moveItemAtPath:directory toPath:to overwrite:YES error:&error]);
    XCTAssertNotNil(error);
    XCTAssertEqualObjects([self read:to], @"old");
    XCTAssertEqualObjects([HJFileManager listFilesInDirectoryAtPath:[directory stringByAppendingPathComponent:@"child"] deep:YES], @[@"to"]);
}

- (void)testRemove {
    NSString *path = [self write:@"a" to:@"a"];
    XCTAssertTrue([HJFileManager removeItemAtPath:path]);
    NSError *error = nil;
    XCTAssertFalse([HJFileManager removeItemAtPath:path error:&error]);
    XCTAssertNotNil(error);
}

#pragma mark - Attributes

- (void)testNames {
    XCTAssertEqualObjects([HJFileManager fileNameAtPath:@"/a/b.tar.gz" suffix:YES], @"b.tar.gz");
    XCTAssertEqualObjects([HJFileManager fileNameAtPath:@"/a/b.tar.gz" suffix:NO], @"b.tar");
    XCTAssertEqualObjects([HJFileManager directoryAtPath:@"/a/b.txt"], @"/a");
    XCTAssertEqualObjects([HJFileManager suffixAtPath:@"/a/b.txt"], @"txt");
}

- (void)testKinds {
    NSString *file = [self write:@"a" to:@"file"];
    NSString *empty = [self write:@"" to:@"empty"];
    NSString *directory = [self path:@"dir"];
    XCTAssertTrue([HJFileManager createDirectoryAtPath:directory]);
    
    XCTAssertTrue([HJFileManager isFileAtPath:file]);
    XCTAssertFalse([HJFileManager isFileAtPath:directory]);
    XCTAssertTrue([HJFileManager isDirectoryAtPath:directory]);
    XCTAssertFalse([HJFileManager isDirectoryAtPath:file]);
    XCTAssertTrue([HJFileManager isFileAndExistsAtPath:file]);
    XCTAssertFalse([HJFileManager isFileAndExistsAtPath:directory]);
    XCTAssertFalse([HJFileManager isFileAndExistsAtPath:[self path:@"missing"]]);
    XCTAssertFalse([HJFileManager isExistsAtPath:[self path:@"missing"]]);
    XCTAssertTrue([HJFileManager isEmptyItemAtPath:empty]);
    XCTAssertTrue([HJFileManager isEmptyItemAtPath:directory]);
    XCTAssertFalse([HJFileManager isEmptyItemAtPath:file]);
    XCTAssertFalse([HJFileManager isEmptyItemAtPath:HJTestRoot]);
    XCTAssertTrue([HJFileManager isReadableItemAtPath:file]);
    XCTAssertTrue([HJFileManager isWritableItemAtPath:file]);
    XCTAssertFalse([HJFileManager isExecutableItemAtPath:file]);
}

- (void)testDatesAndAttributes {
    NSString *file = [self write:@"a" to:@"file"];
    XCTAssertLessThan(fabs([HJFileManager creationDateOfItemAtPath:file].timeIntervalSinceNow), 60);
    XCTAssertLessThan(fabs([HJFileManager modificationDateOfItemAtPath:file].timeIntervalSinceNow), 60);
    XCTAssertEqualObjects([HJFileManager attributeOfItemAtPath:file forKey:NSFileSize], @1);
    NSError *error = nil;
    XCTAssertNil([HJFileManager attributesOfItemAtPath:[self path:@"missing"] error:&error]);
    XCTAssertNotNil(error);
}

- (void)testSizes {
    NSString *file = [self write:@"12345" to:@"dir-less"];
    XCTAssertEqualObjects([HJFileManager sizeOfItemAtPath:file], @5);
    XCTAssertEqualObjects([HJFileManager sizeOfFileAtPath:file], @5);
    XCTAssertNil([HJFileManager sizeOfFileAtPath:HJTestRoot]);
    XCTAssertNil([HJFileManager sizeOfDirectoryAtPath:file]);
    XCTAssertEqualObjects([HJFileManager sizeOfDirectoryAtPath:HJTestRoot], @5);
    XCTAssertGreaterThan([HJFileManager sizeFormattedOfFileAtPath:file].length, 0);
    XCTAssertEqualObjects([HJFileManager sizeFormattedOfFileAtPath:file], [HJFileManager sizeFormattedOfDirectoryAtPath:HJTestRoot]);
    XCTAssertNil([HJFileManager sizeFormattedOfItemAtPath:[self path:@"missing"]]);
}

/// Before: sizes were added as int. The file is sparse, it takes no disk space.
- (void)testDirectoryWithAFileOver2GB {
    NSString *path = [self write:@"" to:@"big"];
    NSFileHandle *file = [NSFileHandle fileHandleForWritingAtPath:path];
    XCTAssertTrue([file truncateAtOffset:5000000000ULL error:nil]);
    [file closeFile];
    XCTAssertEqualObjects([HJFileManager sizeOfDirectoryAtPath:HJTestRoot], @5000000000ULL);
}

- (void)testShortForms {
    NSString *path = [self path:@"a"];
    XCTAssertTrue([HJFileManager createFileAtPath:path content:@"text"]);
    XCTAssertTrue([HJFileManager createFileAtPath:path overwrite:NO]);
    XCTAssertTrue([HJFileManager createFileAtPath:path overwrite:NO error:nil]);
    XCTAssertEqualObjects([self read:path], @"text");
    XCTAssertTrue([HJFileManager createFileAtPath:path error:nil]);
    XCTAssertEqualObjects([self read:path], @"");
    XCTAssertEqualObjects([HJFileManager sizeFormattedOfItemAtPath:path], [HJFileManager sizeFormattedOfFileAtPath:path]);
    XCTAssertNil([HJFileManager sizeFormattedOfFileAtPath:HJTestRoot]);
    XCTAssertNil([HJFileManager sizeFormattedOfDirectoryAtPath:path]);
    XCTAssertNotNil([HJFileManager listFilesInHomeDirectoryByDeep:NO]);
    XCTAssertNoThrow([HJFileManager listFilesInLibraryDirectoryByDeep:NO]);
    XCTAssertNoThrow([HJFileManager listFilesInDocumentDirectoryByDeep:NO]);
}

- (void)testFailsWhenTheParentIsAFile {
    NSString *file = [self write:@"a" to:@"file"];
    NSString *to = [file stringByAppendingPathComponent:@"dir/to"];
    for (NSNumber *overwrite in @[@NO, @YES]) {
        XCTAssertFalse([HJFileManager createFileAtPath:to content:@"b" overwrite:overwrite.boolValue]);
        XCTAssertFalse([HJFileManager copyItemAtPath:file toPath:to overwrite:overwrite.boolValue]);
        XCTAssertFalse([HJFileManager moveItemAtPath:file toPath:to overwrite:overwrite.boolValue]);
    }
    XCTAssertEqualObjects([self read:file], @"a");
}

- (void)testEmptyImageCannotBeWritten {
    NSError *error = nil;
    XCTAssertFalse([HJFileManager createFileAtPath:[self path:@"image"] content:[UIImage new] error:&error]);
    XCTAssertNotNil(error);
}

/// [M19] Unreadable directory must report error (not empty / 0), and sizeOfDirectory must exclude subdir inodes.
- (void)testUnreadableDirectoryReportsErrorAndExcludesSubdirInodes {
    NSString *sub = [self path:@"sub/inner"];
    XCTAssertTrue([HJFileManager createDirectoryAtPath:sub]);
    [self write:@"12345" to:@"sub/inner/data.txt"];
    XCTAssertEqualObjects([HJFileManager sizeOfDirectoryAtPath:[self path:@"sub"]], @5, @"subdir inode sizes must not be added");

    NSString *locked = [self path:@"locked"];
    XCTAssertTrue([HJFileManager createDirectoryAtPath:locked]);
    [self write:@"abc" to:@"locked/secret.txt"];
    XCTAssertEqual(chmod(locked.fileSystemRepresentation, 0000), 0);

    NSError *emptyErr = nil;
    XCTAssertFalse([HJFileManager isEmptyItemAtPath:locked error:&emptyErr]);
    XCTAssertNotNil(emptyErr);

    NSError *sizeErr = nil;
    XCTAssertNil([HJFileManager sizeOfDirectoryAtPath:locked error:&sizeErr]);
    XCTAssertNotNil(sizeErr);

    chmod(locked.fileSystemRepresentation, 0755);
}

@end
