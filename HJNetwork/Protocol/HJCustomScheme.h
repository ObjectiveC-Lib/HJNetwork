//
//  HJCustomScheme.h
//  HJNetwork
//
//  Created by navy on 2022/6/8.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

/// Internal, not a public header.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface HJSchemeItem : NSObject
@property (nonatomic, strong) NSString *scheme;
@property (nonatomic, assign) SEL selector;
@end


/// Requests that a HJURLProtocol subclass answers itself, with the method `selector` of the subclass.
/// `urlString` is a scheme ("myapp", "myapp://") or, for http and https, a URL: then it stands for its host.
@interface HJCustomScheme : NSObject

+ (void)registerScheme:(NSString *)urlString selector:(SEL)selector;
+ (void)unregisterScheme:(NSString *)urlString;
+ (BOOL)containsScheme:(NSString *)urlString;
+ (nullable HJSchemeItem *)objectSchemeForKey:(NSString *)urlString;

@end

NS_ASSUME_NONNULL_END
