//
//  HJCustomScheme.m
//  HJNetwork
//
//  Created by navy on 2022/6/8.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#import "HJCustomScheme.h"
#import <pthread/pthread.h>

#define Lock() pthread_mutex_lock(&_lock)
#define Unlock() pthread_mutex_unlock(&_lock)

@implementation HJSchemeItem
@end

@interface HJCustomScheme () {
    pthread_mutex_t _lock;
    NSMutableDictionary<NSString *, HJSchemeItem *> *_dict;
}
@end

@implementation HJCustomScheme

- (void)dealloc {
    pthread_mutex_destroy(&_lock);
}

+ (instancetype)sharedScheme {
    static id instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        pthread_mutex_init(&_lock, NULL);
        _dict = [[NSMutableDictionary alloc] init];
    }
    return self;
}

/// The host for http and https, the scheme for everything else; nil if this is not usable
- (nullable NSString *)keyForURLString:(NSString *)urlString {
    if (![urlString isKindOfClass:[NSString class]] || urlString.length == 0) return nil;
    
    NSURL *url = [NSURL URLWithString:urlString];
    NSString *scheme = url.scheme.lowercaseString;
    BOOL isHTTP = [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"];
    return ((isHTTP ? url.host : scheme) ?: urlString).lowercaseString;
}

- (void)registerScheme:(NSString *)urlString selector:(SEL)selector {
    NSString *key = [self keyForURLString:urlString];
    if (!key || !selector) return;
    
    HJSchemeItem *item = [[HJSchemeItem alloc] init];
    item.scheme = key;
    item.selector = selector;
    
    Lock();
    _dict[key] = item;
    Unlock();
}

- (void)unregisterScheme:(NSString *)urlString {
    NSString *key = [self keyForURLString:urlString];
    if (!key) return;
    
    Lock();
    [_dict removeObjectForKey:key];
    Unlock();
}

- (HJSchemeItem *)objectSchemeForKey:(NSString *)urlString {
    NSString *key = [self keyForURLString:urlString];
    if (!key) return nil;
    
    Lock();
    HJSchemeItem *item = _dict[key];
    Unlock();
    return item;
}

+ (void)registerScheme:(NSString *)urlString selector:(SEL)selector {
    [[HJCustomScheme sharedScheme] registerScheme:urlString selector:selector];
}

+ (void)unregisterScheme:(NSString *)urlString {
    [[HJCustomScheme sharedScheme] unregisterScheme:urlString];
}

+ (BOOL)containsScheme:(NSString *)urlString {
    return [[HJCustomScheme sharedScheme] objectSchemeForKey:urlString] != nil;
}

+ (HJSchemeItem *)objectSchemeForKey:(NSString *)urlString {
    return [[HJCustomScheme sharedScheme] objectSchemeForKey:urlString];
}

@end
