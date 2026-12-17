//
//  ActionRequestHandler.m
//  HJNetworkDemoAction
//

#import "ActionRequestHandler.h"
#import "DMExtensionWork.h"

@implementation ActionRequestHandler

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
    dispatch_async(dispatch_get_main_queue(), ^{
        [DMExtensionWork runAs:@"操作扩展" cacheRead:^{
            // The retry and the upload go on after this: with `allowBackground` HJTask asks the system for the time, which
            // decides how much it gives. For a long upload or download use a background NSURLSession.
            [context completeRequestReturningItems:@[] completionHandler:nil];
        } completion:^(NSArray<NSString *> *lines) {}];
    });
}

@end
