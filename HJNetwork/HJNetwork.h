//
//  HJNetwork.h
//  HJNetwork
//
//  Created by navy on 2018/7/5.
//  Copyright © 2018 HJNetwork. All rights reserved.
//

#import <Foundation/Foundation.h>

#ifndef _HJNetwork_
#define _HJNetwork_

FOUNDATION_EXPORT double HJNetworkVersionNumber;
FOUNDATION_EXPORT const unsigned char HJNetworkVersionString[];

#if __has_include(<HJNetwork/HJNetworkCache.h>)
#import <HJNetwork/HJNetworkCache.h>
#elif __has_include("HJNetworkCache.h")
#import "HJNetworkCache.h"
#endif

#if __has_include(<HJNetwork/HJNetworkCommon.h>)
#import <HJNetwork/HJNetworkCommon.h>
#elif __has_include("HJNetworkCommon.h")
#import "HJNetworkCommon.h"
#endif

#if __has_include(<HJNetwork/HJHTTPDefault.h>)
#import <HJNetwork/HJHTTPDefault.h>
#elif __has_include("HJHTTPDefault.h")
#import "HJHTTPDefault.h"
#endif

#if __has_include(<HJNetwork/HJDNSResolve.h>)
#import <HJNetwork/HJDNSResolve.h>
#elif __has_include("HJDNSResolve.h")
#import "HJDNSResolve.h"
#endif

#if __has_include(<HJNetwork/HJDownload.h>)
#import <HJNetwork/HJDownload.h>
#elif __has_include("HJDownload.h")
#import "HJDownload.h"
#endif

#if __has_include(<HJNetwork/HJProtocol.h>)
#import <HJNetwork/HJProtocol.h>
#elif __has_include("HJProtocol.h")
#import "HJProtocol.h"
#endif

#if __has_include(<HJNetwork/HJRequest.h>)
#import <HJNetwork/HJRequest.h>
#elif __has_include("HJRequest.h")
#import "HJRequest.h"
#endif

#if __has_include(<HJNetwork/HJRetryRequest.h>)
#import <HJNetwork/HJRetryRequest.h>
#elif __has_include("HJRetryRequest.h")
#import "HJRetryRequest.h"
#endif

#if __has_include(<HJNetwork/HJUpload.h>)
#import <HJNetwork/HJUpload.h>
#elif __has_include("HJUpload.h")
#import "HJUpload.h"
#endif

#if __has_include(<HJNetwork/WKWebView+CustomScheme.h>)
#import <HJNetwork/WKWebView+CustomScheme.h>
#elif __has_include("WKWebView+CustomScheme.h")
#import "WKWebView+CustomScheme.h"
#endif

#endif /* _HJNetwork_ */
