//
//  DMDemoServer.h
//  HJNetworkDemo
//
//  The server of the examples. It runs inside the app, so they need no internet access.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Paths, like those of httpbin.org:
/// get, post, put, patch, delete, anything    what was sent: method, args, headers, json, length (of the body)
/// headers, uuid, xml, html, image
/// status/503, delay/3 (seconds), basic-auth/user/password, response-headers?key=value
/// flaky/2?id=any                             503 the first 2 times for this id, then like get
/// file/2000000?seconds=3                     bytes of a file, sent over this time; supports Range
@interface DMDemoServer : NSObject

/// With a / at the end. The server is started by the first call and runs until the app ends.
+ (NSString *)baseUrl;
+ (NSString *)urlWithPath:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
