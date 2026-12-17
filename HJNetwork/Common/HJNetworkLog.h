//
//  HJNetworkLog.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 库内日志的总开关，对整个进程生效，可以在任意线程修改。
/// 单个请求或配置的 debugLogEnabled 只决定是否产生调试日志，最终是否输出由这里决定。
@interface HJNetworkLog : NSObject

/// 是否输出日志。Debug 编译默认 YES，Release 默认 NO。
/// 日志里可能有 URL 和请求头，线上打开时注意用户隐私。
@property (class, atomic, assign, getter=isEnabled) BOOL enabled;

/// 日志的输出方式，例如写进 App 自己的日志文件。默认 nil，用 NSLog 输出。
/// 在产生日志的线程上调用，可能同时被多个线程调用；enabled 为 NO 时不调用。
@property (class, atomic, copy, nullable) void (^handler)(NSString *message);

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// 输出一条日志，consolePrefix 为空时用 "[HJNetwork]"。受 HJNetworkLog.enabled 控制。
FOUNDATION_EXPORT void HJLog(NSString * _Nullable consolePrefix, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);

NS_ASSUME_NONNULL_END
