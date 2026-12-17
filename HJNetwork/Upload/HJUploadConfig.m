//
//  HJUploadConfig.m
//  HJNetwork
//
//  Created by navy on 2022/9/5.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJUploadConfig.h"
#import "HJUploadPrivate.h"

@implementation HJUploadConfig

@synthesize fragmentEnable = _fragmentEnable;
@synthesize fragmentSize = _fragmentSize;
@synthesize retryEnable = _retryEnable;
@synthesize retryCount = _retryCount;
@synthesize retryInterval = _retryInterval;
@synthesize shouldRetryBlock = _shouldRetryBlock;
@synthesize allowBackground = _allowBackground;
@synthesize maxConcurrentCount = _maxConcurrentCount;
@synthesize maxConcurrentFragmentCount = _maxConcurrentFragmentCount;
@synthesize formType = _formType;
@synthesize cryptoEnable = _cryptoEnable;
@synthesize bufferSize = _bufferSize;
@synthesize payload = _payload;

- (instancetype)init {
    self = [super init];
    if (self) {
        self.fragmentEnable = NO;
        self.fragmentSize = 2*1024*1024;
        
        self.retryEnable = NO;
        self.retryCount = 3;
        self.retryInterval = 1;
        
        self.allowBackground = NO;
        self.maxConcurrentCount = -1;
        // Their data is in memory, of which an app extension has little: the system ends it if it uses more
        BOOL isExtension = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
        self.maxConcurrentFragmentCount = isExtension ? 2 : 6;
        self.formType = HJUploadFormTypeData;
        
        self.cryptoEnable = NO;
        self.bufferSize = 8*1024;
        
        self.payload = [NSMutableDictionary new];
    }
    return self;
}

+ (instancetype)defaultConfig {
    return [[self alloc] init];
}

#pragma mark - HJUploadConfig

- (unsigned long long)fragmentSize {
    return self.fragmentEnable ? _fragmentSize : 0;
}

- (NSUInteger)retryCount {
    return self.retryEnable ? _retryCount : 0;
}

- (NSUInteger)retryInterval {
    return self.retryEnable ? _retryInterval : 0;
}

- (unsigned long long)cryptoDataSize:(unsigned long long)size {
    return self.cryptoEnable ? size : 0;
}

- (NSData *)cryptoData:(NSData *)data {
    return self.cryptoEnable ? data : nil;
}

@end

#pragma mark - Internal

HJUploadConfig *HJUploadSettingsOfConfig(id<HJUploadConfig> config) {
    HJUploadConfig *settings = [HJUploadConfig new];
#define HJ_READ(property) if ([config respondsToSelector:@selector(property)]) settings.property = config.property
    HJ_READ(fragmentEnable);
    HJ_READ(fragmentSize);
    HJ_READ(retryEnable);
    HJ_READ(retryCount);
    HJ_READ(retryInterval);
    HJ_READ(shouldRetryBlock);
    HJ_READ(allowBackground);
    HJ_READ(maxConcurrentCount);
    HJ_READ(maxConcurrentFragmentCount);
    HJ_READ(formType);
    HJ_READ(cryptoEnable);
    HJ_READ(bufferSize);
#undef HJ_READ
    settings.payload = nil;     // belongs to the app, and is not used here
    return settings;
}

unsigned long long HJUploadCryptoDataSize(id<HJUploadConfig> config, unsigned long long size) {
    return [config respondsToSelector:@selector(cryptoDataSize:)] ? [config cryptoDataSize:size] : 0;
}

NSData *HJUploadCryptoData(id<HJUploadConfig> config, NSData *data) {
    return [config respondsToSelector:@selector(cryptoData:)] ? [config cryptoData:data] : nil;
}
