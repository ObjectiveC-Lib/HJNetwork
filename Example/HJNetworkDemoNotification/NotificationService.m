//
//  NotificationService.m
//  HJNetworkDemoNotification
//

#import "NotificationService.h"
#import "DMExtensionWork.h"

@implementation NotificationService {
    // On the main thread. nil after the notification was delivered, which is allowed only once
    void (^_contentHandler)(UNNotificationContent *content);
    UNMutableNotificationContent *_content;
}

- (void)didReceiveNotificationRequest:(UNNotificationRequest *)request withContentHandler:(void (^)(UNNotificationContent *))contentHandler {
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_contentHandler = contentHandler;
        self->_content = [request.content mutableCopy];
        [DMExtensionWork runAs:@"通知扩展" cacheRead:nil completion:^(NSArray<NSString *> *lines) {
            self->_content.body = [lines componentsJoinedByString:@"\n"];
            [self deliver];
        }];
    });
}

/// The time is used up. Without this the system shows what was sent.
- (void)serviceExtensionTimeWillExpire {
    dispatch_async(dispatch_get_main_queue(), ^{ [self deliver]; });
}

- (void)deliver {
    if (_contentHandler) _contentHandler(_content);
    _contentHandler = nil;
}

@end
