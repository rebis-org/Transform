#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_UI_ACTOR
@interface NotificationDelegateBridge : NSObject <UNUserNotificationCenterDelegate>

@property(nonatomic, copy, nullable) NS_SWIFT_UI_ACTOR void (^willPresentHandler)
    (NS_SWIFT_UI_ACTOR void (^completionHandler)(UNNotificationPresentationOptions options));
@property(nonatomic, copy, nullable) NS_SWIFT_UI_ACTOR void (^didReceiveHandler)
    (UNNotificationResponse *response, NS_SWIFT_UI_ACTOR void (^completionHandler)(void));

@end

NS_ASSUME_NONNULL_END
