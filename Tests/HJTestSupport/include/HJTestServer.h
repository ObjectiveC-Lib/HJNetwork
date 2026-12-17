//
//  HJTestServer.h
//  HJNetwork
//
//  A small HTTP/1.1 server on localhost, so the tests and the examples run without internet access.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface HJTestServerRequest : NSObject
@property (nonatomic, copy) NSString *method;
@property (nonatomic, copy) NSString *path;                         ///< Without the query
@property (nonatomic, copy, nullable) NSString *query;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *headers; ///< Lower case names
@property (nonatomic, copy) NSData *body;
@end

@interface HJTestServerResponse : NSObject
@property (nonatomic, assign) NSInteger statusCode;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, copy) NSData *body;
@property (nonatomic, assign) NSTimeInterval delay;
/// Sends the body in pieces over this time, like a slow connection. Default is 0, all at once.
@property (nonatomic, assign) NSTimeInterval duration;
/// Closes the connection after this many body bytes; Content-Length still announces all of them. Default is all.
@property (nonatomic, assign) NSUInteger truncateAt;

+ (instancetype)status:(NSInteger)statusCode body:(nullable NSData *)body;
+ (instancetype)text:(NSString *)text;
+ (instancetype)JSON:(id)object;
@end

typedef HJTestServerResponse * _Nonnull (^HJTestServerHandler)(HJTestServerRequest *request);

@interface HJTestServer : NSObject

/// http://127.0.0.1:port or https://127.0.0.1:port
@property (nonatomic, copy, readonly) NSString *baseUrl;
@property (nonatomic, assign, readonly) uint16_t port;
/// Everything received so far
@property (nonatomic, copy, readonly) NSArray<HJTestServerRequest *> *requests;

/// SHA-256 fingerprint of the self-signed certificate of the TLS server
@property (class, nonatomic, copy, readonly) NSString *certificateFingerprint;

/// Started when this returns; nil if it could not be started. The handler runs on a private queue.
+ (nullable instancetype)serverWithHandler:(HJTestServerHandler)handler;
+ (nullable instancetype)TLSServerWithHandler:(HJTestServerHandler)handler;
- (void)stop;

@end

NS_ASSUME_NONNULL_END
