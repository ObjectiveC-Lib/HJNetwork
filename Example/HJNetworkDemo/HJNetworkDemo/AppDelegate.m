//
//  AppDelegate.m
//  HJNetworkDemo
//
//  Created by navy on 2022/5/19.
//

#import "AppDelegate.h"
#import "DMURLProtocol.h"
#import "DMDNSManager.h"
#import <SDWebImage/SDWebImage.h>

@interface AppDelegate ()
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application willFinishLaunchingWithOptions:(nullable NSDictionary<UIApplicationLaunchOptionsKey,id> *)launchOptions {
    [self setupNetworkConfig];
    [self setupSDWebImageConfig];
    
    return YES;
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    return YES;
}

- (void)setupNetworkConfig {
    HJProtocolManager *manager = [HJProtocolManager sharedManager];
    manager.sessionConfiguration = [HJProtocolManager configurationWithProtocol:[DMURLProtocol class]];
    manager.requestHeaderField = @{ @"Cache-Control":@"no-store" };
    manager.useDNS = YES;
    manager.dnsNodeBlock = ^HJDNSNode * _Nullable(NSString * _Nonnull originalURLString) {
        return [[DMDNSManager sharedManager] resolveURL:[NSURL URLWithString:originalURLString]];
    };
    manager.collectingMetricsBlock = ^(NSURLSession * _Nonnull session,
                                       NSURLSessionTask * _Nonnull task,
                                       NSURLSessionTaskMetrics * _Nonnull metrics) {
        [[DMDNSManager sharedManager] reportMetrics:[[HJNetworkMetrics alloc] initWithMetrics:metrics session:session task:task]];
    };
    manager.debugLogEnabled = YES;
    
    //    [HJProtocolManager registerProtocol:[DMURLProtocol class]];
    //    [WKWebView registerHTTPInterceptForScheme:@"https"]; // private API, needs pod 'HJNetwork/WebViewIntercept'
}

- (void)setupSDWebImageConfig {
    SDImageCacheConfig.defaultCacheConfig.maxDiskAge = 60 * 60 * 24 * 180; // 180 day
    SDWebImageDownloaderConfig.defaultDownloaderConfig.sessionConfiguration = [HJProtocolManager sharedManager].sessionConfiguration;
}

@end
