#ifndef BX_WIDGETS_H
#define BX_WIDGETS_H

#include <stdbool.h>

// **********************************************************************************************

extern "C" char* brixWidgetsCopyAppGroupPath(const char* group);
extern "C" void brixWidgetsReload(void);
extern "C" void brixWidgetsReloadControls(void);

extern "C" bool brixWidgetsAreActivitiesEnabled(void);
extern "C" char* brixWidgetsStartActivity(const char* kind, const char* id, const char* payload, char** problem);
extern "C" void brixWidgetsUpdateActivities(const char* id, const char* kind, const char* payload);
extern "C" void brixWidgetsEndActivities(const char* id, const char* kind, const char* payload, bool lingers);
extern "C" char* brixWidgetsCopyActivityIds(const char* kind);

#endif
