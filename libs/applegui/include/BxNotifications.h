#ifndef BX_NOTIFICATIONS_H
#define BX_NOTIFICATIONS_H

#include <stdbool.h>
#include <stdint.h>

// **********************************************************************************************

typedef void (*BxNotificationsAuthorizedCallback)(void* context, bool isGranted);

extern "C" void brixNotificationsListen(void);
extern "C" void brixNotificationsRequestAuthorization(BxNotificationsAuthorizedCallback callback, void* context);
extern "C" void brixNotificationsRegisterCategory(
    const char* identifier,
    const char* const* actions,
    const char* const* titles,
    int32_t count);
extern "C" void brixNotificationsSchedule(
    const char* identifier,
    const char* title,
    const char* body,
    const char* category,
    const char* argument,
    double delaySeconds);
extern "C" void brixNotificationsCancel(const char* identifier);

#endif
