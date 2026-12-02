#import "Bridge.h"

@implementation NotificationDelegateBridge

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions options))completionHandler {
    if (self.willPresentHandler != nil) {
        self.willPresentHandler(completionHandler);
    } else {
        completionHandler(UNNotificationPresentationOptionList | UNNotificationPresentationOptionBanner);
    }
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler {
    if (self.didReceiveHandler != nil) {
        self.didReceiveHandler(response, completionHandler);
    } else {
        completionHandler();
    }
}

@end
