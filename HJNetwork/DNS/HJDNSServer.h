//
//  HJDNSServer.h
//  HJNetwork
//
//  Created by navy on 2026/12/16.
//  Copyright © 2026 HJNetwork. All rights reserved.
//

/// Internal, not a public header.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The parts of a URL up to the path
@interface HJDNSServer : NSObject
@property (nonatomic, copy) NSString *scheme;
@property (nonatomic, copy, nullable) NSString *userInfo;   // what stands before the @
@property (nonatomic, copy) NSString *host;
@property (nonatomic, copy) NSString *port;                 // ":8080", or empty
@property (nonatomic, copy) NSString *rest;                 // path, query and fragment
/// scheme://host:port, the same for every spelling: lowercase, and without the port if it is the default one of the scheme
@property (nonatomic, copy, readonly) NSString *key;
@property (nonatomic, copy, readonly) NSString *keyWithoutPort;
/// What a Host header contains: the host, and the port unless it is the default one of the scheme
@property (nonatomic, copy, readonly) NSString *hostHeader;
/// Nil when the URL has no scheme or no host
+ (nullable instancetype)serverWithURL:(nullable NSString *)url;
@end

NS_ASSUME_NONNULL_END
