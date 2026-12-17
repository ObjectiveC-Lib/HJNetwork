//
//  WKWebViewController.m
//  HJNetworkDemo
//
//  Created by navy on 2022/8/30.
//

#import "WKWebViewController.h"
#import <WebKit/WebKit.h>
#import "DMDemoServer.h"

@implementation WKWebViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WKWebView";
    
    // To send these requests through DMURLProtocol, add pod 'HJNetwork/WebView' and see setupNetworkConfig in AppDelegate.
    WKWebView *webView = [[WKWebView alloc] initWithFrame:self.view.bounds];
    webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:[DMDemoServer urlWithPath:@"html"]]]];
    [self.view addSubview:webView];
}

@end
