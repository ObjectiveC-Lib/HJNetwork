//
//  HJNetworkAgent.h
//  HJNetwork
//
//  Created by navy on 2018/7/4.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>
#if __has_include(<HJNetwork/HJNetworkConfig.h>)
#import <HJNetwork/HJNetworkConfig.h>
#else
#import "HJNetworkConfig.h"
#endif
#import "HJNetworkConfig+UrlFilter.h"

NS_ASSUME_NONNULL_BEGIN

@class HJCoreRequest;

@protocol HJNetworkAgent <NSObject>
@optional
///  Each class has its own shared agent. A subclass that does not override this method
///  uses the config of `[HJNetworkAgent sharedAgent]`; override it to use another one.
+ (instancetype)sharedAgent;
@end

///  Sends requests with one session and one config. `sharedAgent` is only the default: agents made with `agentWithConfig:`
///  are independent, see the `networkAgent` of a request.
@interface HJNetworkAgent : NSObject <HJNetworkAgent>

@property (nonatomic, strong, readonly) HJNetworkConfig *config;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
+ (instancetype)agentWithConfig:(HJNetworkConfig *_Nullable)config;

- (void)addRequest:(HJCoreRequest *)request;
- (void)cancelRequest:(HJCoreRequest *)request;
- (void)cancelAllRequests;

- (nullable NSString *)buildRequestUrl:(HJCoreRequest *)request;

///  Where the data of downloads that were interrupted is kept. Delete its contents to start them from the beginning.
- (nullable NSString *)incompleteDownloadTempCacheFolder;

///  The session settings of `config` are read when the agent is created, see HJNetworkConfig.h. This applies later changes:
///  it replaces the session by a new one, with the configuration of `config` or another one. Requests that run already
///  are finished by the old one. Can be called on any thread.
- (void)resetURLSessionManager;
- (void)resetURLSessionManagerWithConfiguration:(nullable NSURLSessionConfiguration *)configuration;

@end

NS_ASSUME_NONNULL_END
