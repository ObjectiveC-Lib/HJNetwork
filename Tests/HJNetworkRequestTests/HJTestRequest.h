//
//  HJTestRequest.h
//  HJNetwork
//

#import <XCTest/XCTest.h>
#import <HJNetwork/HJNetworkConfig.h>
#import <HJNetwork/HJNetworkAgent.h>
#import <HJNetwork/HJBaseRequest.h>
#import <HJNetwork/HJBatchRequest.h>
#import <HJNetwork/HJChainRequest.h>
#import <HJNetwork/HJRequestEventAccessory.h>
#import "HJTestServer.h"

NS_ASSUME_NONNULL_BEGIN

@interface HJTestRequest : HJBaseRequest
@property (nonatomic, copy) NSString *url;
@property (nonatomic, strong, nullable) id argument;
@property (nonatomic, assign) HJRequestMethod method;
@property (nonatomic, assign) HJRequestSerializerType bodyType;
@property (nonatomic, assign) NSInteger cacheTime;  ///< Default -1

+ (instancetype)requestWithUrl:(NSString *)url;
@end

/// Counts the callbacks, as "willStart", "finished" and so on
@interface HJTestObserver : NSObject <HJRequestDelegate, HJRequestAccessory, HJBatchRequestDelegate, HJChainRequestDelegate>
@property (nonatomic, strong, readonly) NSMutableArray<NSString *> *events;
@property (nonatomic, copy, nullable) void (^onEvent)(NSString *event);
@end

@interface HJRequestTestCase : XCTestCase
/// Answers /ok with {"ok":1}, /slow the same after 0.5 s, /fail with status 500, /text with text that is not JSON
@property (nonatomic, strong, readonly) HJTestServer *server;
- (HJTestRequest *)request:(NSString *)path;
/// Runs the main run loop until the condition is met; NO after the timeout
- (BOOL)waitUntil:(BOOL (^)(void))condition;
/// Lets late or repeated callbacks arrive
- (void)waitFor:(NSTimeInterval)seconds;
@end

NS_ASSUME_NONNULL_END
