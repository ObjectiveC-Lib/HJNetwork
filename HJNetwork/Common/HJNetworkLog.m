//
//  HJNetworkLog.m
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import "HJNetworkLog.h"
#import <os/lock.h>

static os_unfair_lock HJLogLock = OS_UNFAIR_LOCK_INIT;
#ifdef DEBUG
static BOOL HJLogEnabled = YES;
#else
static BOOL HJLogEnabled = NO;
#endif
static void (^HJLogHandler)(NSString *message) = nil;

@implementation HJNetworkLog

+ (BOOL)isEnabled {
    os_unfair_lock_lock(&HJLogLock);
    BOOL enabled = HJLogEnabled;
    os_unfair_lock_unlock(&HJLogLock);
    return enabled;
}

+ (void)setEnabled:(BOOL)enabled {
    os_unfair_lock_lock(&HJLogLock);
    HJLogEnabled = enabled;
    os_unfair_lock_unlock(&HJLogLock);
}

+ (void (^)(NSString *))handler {
    os_unfair_lock_lock(&HJLogLock);
    void (^handler)(NSString *) = HJLogHandler;
    os_unfair_lock_unlock(&HJLogLock);
    return handler;
}

+ (void)setHandler:(void (^)(NSString *))handler {
    void (^newHandler)(NSString *) = [handler copy];
    os_unfair_lock_lock(&HJLogLock);
    // Released after the unlock: the dealloc of what it captured may log
    void (^oldHandler)(NSString *) = HJLogHandler;
    HJLogHandler = newHandler;
    os_unfair_lock_unlock(&HJLogLock);
    oldHandler = nil;
}

@end

void HJLog(NSString *consolePrefix, NSString *format, ...) {
    if (!HJNetworkLog.enabled) return;
    
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    message = [NSString stringWithFormat:@"%@ : %@", consolePrefix.length > 0 ? consolePrefix : @"[HJNetwork]", message];
    
    void (^handler)(NSString *) = HJNetworkLog.handler;
    if (handler) {
        handler(message);
    } else {
        NSLog(@"%@", message);
    }
}
