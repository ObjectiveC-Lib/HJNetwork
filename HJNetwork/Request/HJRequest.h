//
//  HJRequest.h
//  HJNetwork
//
//  Created by navy on 2022/6/20.
//  Copyright © 2022 HJNetwork. All rights reserved.
//

#ifndef HJRequest_h
#define HJRequest_h

#if __has_include(<HJNetwork/HJRequest.h>)
#import <HJNetwork/HJBaseRequest.h>
#import <HJNetwork/HJBatchRequest.h>
#import <HJNetwork/HJChainRequest.h>
#import <HJNetwork/HJNetworkAgent.h>
#import <HJNetwork/HJNetworkConfig+UrlFilter.h>
#import <HJNetwork/HJNetworkAccessory.h>
#elif __has_include("HJRequest.h")
#import "HJBaseRequest.h"
#import "HJBatchRequest.h"
#import "HJChainRequest.h"
#import "HJNetworkAgent.h"
#import "HJNetworkConfig+UrlFilter.h"
#import "HJNetworkAccessory.h"
#endif

#endif /* HJRequest_h */
