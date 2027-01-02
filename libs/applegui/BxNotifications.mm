#include "BxAppleGUI/BxNotifications.h"
#include "BxAppleGUI/BxAppleGUI.h"
#include "BxCore/BxCore.h"
#include "BxEvents/BxEvents.h"

#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>

// **********************************************************************************************

static NSString* const kNotificationOpenedAction = @"notification-opened";
static NSString* const kNotificationArgumentKey = @"argument";

static NSString*
notificationString(const char* value) {
    NSString* string = value ? [NSString stringWithUTF8String:value] : nil;
    return string ?: @"";
}

struct BxNotificationsAuthorizedRecord {
    BxNotificationsAuthorizedRecord(BxNotificationsAuthorizedCallback aCallback, void* aContext):
        callback(aCallback),
        context(aContext),
        contextRoot(aContext ? brixAddRoot(static_cast<char*>(aContext)) : nullptr),
        isGranted(false)
    {}

    ~BxNotificationsAuthorizedRecord() {
        if (contextRoot) {
            brixRemoveRoot(contextRoot);
        }
    }

    BxNotificationsAuthorizedCallback callback;
    void* context;
    void* contextRoot;
    bool isGranted;
};

static void
notificationsRunAuthorizedCallback(void* closure) {
    BxNotificationsAuthorizedRecord* record = static_cast<BxNotificationsAuthorizedRecord*>(closure);
    if (!brixProcessTerminationRequested()) {
        record->callback(record->context, record->isGranted);
    }
    delete record;
}

// **********************************************************************************************

@interface BxNotificationsDelegate : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation BxNotificationsDelegate

- (void)userNotificationCenter:(UNUserNotificationCenter*)center
       willPresentNotification:(UNNotification*)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    completionHandler(
        UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList |
        UNNotificationPresentationOptionSound);
}

- (void)userNotificationCenter:(UNUserNotificationCenter*)center
    didReceiveNotificationResponse:(UNNotificationResponse*)response
             withCompletionHandler:(void (^)(void))completionHandler {
    NSString* action = response.actionIdentifier;
    if (![action isEqualToString:UNNotificationDismissActionIdentifier]) {
        UNNotificationRequest* request = response.notification.request;
        id argument = request.content.userInfo[kNotificationArgumentKey];
        NSString* text = [argument isKindOfClass:[NSString class]] ? argument : request.identifier;
        bool isOpening = [action isEqualToString:UNNotificationDefaultActionIdentifier];
        brixGuiAppRequestAction((isOpening ? kNotificationOpenedAction : action).UTF8String, text.UTF8String);
    }
    completionHandler();
}

@end

// **********************************************************************************************

static BxNotificationsDelegate* notificationsDelegate = nil;
static NSMutableDictionary<NSString*, UNNotificationCategory*>* notificationsCategories = nil;

extern "C" void
brixNotificationsListen(void) {
    notificationsDelegate = [[BxNotificationsDelegate alloc] init];
    [UNUserNotificationCenter currentNotificationCenter].delegate = notificationsDelegate;
}

extern "C" void
brixNotificationsRequestAuthorization(BxNotificationsAuthorizedCallback callback, void* context) {
    BxNotificationsAuthorizedRecord* record = new BxNotificationsAuthorizedRecord(callback, context);
    [[UNUserNotificationCenter currentNotificationCenter]
        requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                      completionHandler:^(BOOL granted, NSError* error) {
                          dispatch_async(dispatch_get_main_queue(), ^{
                              record->isGranted = granted;
                              if (!brixScheduleMainTaskFromNative(notificationsRunAuthorizedCallback, record)) {
                                  delete record;
                              }
                          });
                      }];
}

extern "C" void
brixNotificationsRegisterCategory(
    const char* identifier,
    const char* const* actions,
    const char* const* titles,
    int32_t count) {
    NSMutableArray<UNNotificationAction*>* buttons = [NSMutableArray array];
    for (int32_t index = 0; index < count; ++index) {
        [buttons addObject:[UNNotificationAction actionWithIdentifier:notificationString(actions[index])
                                                                title:notificationString(titles[index])
                                                              options:UNNotificationActionOptionNone]];
    }
    if (!notificationsCategories) {
        notificationsCategories = [NSMutableDictionary dictionary];
    }
    NSString* name = notificationString(identifier);
    notificationsCategories[name] = [UNNotificationCategory categoryWithIdentifier:name
                                                                           actions:buttons
                                                                 intentIdentifiers:@[]
                                                                           options:UNNotificationCategoryOptionNone];
    [[UNUserNotificationCenter currentNotificationCenter]
        setNotificationCategories:[NSSet setWithArray:notificationsCategories.allValues]];
}

extern "C" void
brixNotificationsSchedule(
    const char* identifier,
    const char* title,
    const char* body,
    const char* category,
    const char* argument,
    double delaySeconds) {
    NSString* name = notificationString(identifier);
    UNMutableNotificationContent* content = [[UNMutableNotificationContent alloc] init];
    content.title = notificationString(title);
    content.body = notificationString(body);
    content.sound = [UNNotificationSound defaultSound];
    content.categoryIdentifier = notificationString(category);
    content.userInfo = @{kNotificationArgumentKey: notificationString(argument)};
    UNUserNotificationCenter* center = [UNUserNotificationCenter currentNotificationCenter];
    UNNotificationTrigger* trigger = nil;
    if (delaySeconds > 0) {
        trigger = [UNTimeIntervalNotificationTrigger triggerWithTimeInterval:delaySeconds repeats:NO];
        [center removeDeliveredNotificationsWithIdentifiers:@[name]];
    }
    [center addNotificationRequest:[UNNotificationRequest requestWithIdentifier:name content:content trigger:trigger]
             withCompletionHandler:nil];
}

extern "C" void
brixNotificationsCancel(const char* identifier) {
    NSArray<NSString*>* names = @[notificationString(identifier)];
    UNUserNotificationCenter* center = [UNUserNotificationCenter currentNotificationCenter];
    [center removePendingNotificationRequestsWithIdentifiers:names];
    [center removeDeliveredNotificationsWithIdentifiers:names];
}
