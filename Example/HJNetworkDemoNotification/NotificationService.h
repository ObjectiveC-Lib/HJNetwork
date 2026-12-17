//
//  NotificationService.h
//  HJNetworkDemoNotification
//

#import <UserNotifications/UserNotifications.h>

/// Runs for a push with "mutable-content": 1, before it is shown. The system gives it about 30 seconds.
@interface NotificationService : UNNotificationServiceExtension

@end
