#include <time.h>

#include <BxCore/BxTime.h>

// *************************************************************************************************

extern "C" time_t
brixGetUTCTime() {
    return time(NULL);
}

extern "C" char*
brixGetTimeZone() {
    tzset();
    return tzname[0];
}

extern "C" int
brixGetTimeZoneOffset() {
    return brixGetTimeZoneOffsetAt(time(NULL));
}

extern "C" int
brixGetTimeZoneOffsetAt(time_t time) {
    struct tm local;
    localtime_r(&time, &local);
    return (int)local.tm_gmtoff;
}

extern "C" int
brixGetTimeZoneHasDST() {
    tzset();
    return daylight;
}

extern "C" struct tm*
brixBreakDownUTCTime(time_t t, struct tm* buf) {
    buf[0] = *gmtime(&t);
    return buf;
}

extern "C" time_t
brixMakeTime(struct tm* tm) {
    return timegm(tm);
}
