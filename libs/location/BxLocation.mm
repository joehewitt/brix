#include "include/BxLocation.h"
#include "BxEvents/BxEventPipe.h"

#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#include <dispatch/dispatch.h>
#include <errno.h>
#include <unistd.h>

#include <cmath>
#include <deque>
#include <limits>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

static const int kBxLocationValueCount = 7;
static const double kBxLocationMissing = std::numeric_limits<double>::quiet_NaN();

@class BxLocationDelegate;

struct BxLocationEvent {
    int32_t kind = 0;
    int32_t code = 0;
    bool precise = true;
    std::string message;
    double values[kBxLocationValueCount] = {0, 0, 0, 0, 0, 0, 0};
    int64_t time = 0;
};

struct BxLocationConfig {
    int32_t accuracy = kBxLocationAccuracyBest;
    double distanceFilter = 0;
    double headingFilter = 1;
    bool background = false;
    bool pauses = true;
};

struct BxLocationState {
    std::mutex eventLock;
    std::deque<BxLocationEvent> events;
    int eventWrite = -1;

    CLLocationManager* manager = nil;
    BxLocationDelegate* delegate = nil;
    BxLocationConfig config;
    bool closing = false;
    bool wantsLocation = false;
    bool wantsHeading = false;
    bool updatesLocation = false;
    bool updatesHeading = false;
    int32_t locationStatus = kBxLocationStatusIdle;
    int32_t headingStatus = kBxLocationStatusIdle;
    int32_t authorization = kBxLocationAuthorizationNotDetermined;
    bool precise = true;

    std::vector<int> requests;
    bool prompts = false;
    bool asksAlways = false;

    ~BxLocationState() {
        if (eventWrite >= 0) {
            close(eventWrite);
        }
    }
};

struct BxLocationHandle {
    std::shared_ptr<BxLocationState> state;
    int eventRead = -1;
    BxLocationEvent current;
};

static void authorizationChanged(BxLocationState& state);
static void askAuthorization(BxLocationState& state);
static void finishRequests(BxLocationState& state);
static void updateLocation(BxLocationState& state);
static void failLocation(BxLocationState& state, int32_t code, NSString* message);
static void failHeading(BxLocationState& state, int32_t code, NSString* message);
static void setLocationStatus(BxLocationState& state, int32_t status);
static void setHeadingStatus(BxLocationState& state, int32_t status);
static void postEvent(BxLocationState& state, BxLocationEvent event);
#if TARGET_OS_IPHONE
static void aimHeading(BxLocationState& state);
#endif

static int64_t
nanosOf(NSDate* date) {
    return static_cast<int64_t>(std::llround(date.timeIntervalSince1970 * 1e9));
}

static double
validOf(double value) {
    return value >= 0 ? value : kBxLocationMissing;
}

@interface BxLocationDelegate : NSObject <CLLocationManagerDelegate> {
@public
    std::weak_ptr<BxLocationState> state;
}
@end

@implementation BxLocationDelegate

- (std::shared_ptr<BxLocationState>)owner {
    std::shared_ptr<BxLocationState> owner = state.lock();
    return owner && !owner->closing ? owner : nullptr;
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager*)manager {
    std::shared_ptr<BxLocationState> owner = [self owner];
    if (owner) {
        authorizationChanged(*owner);
    }
}

- (void)locationManager:(CLLocationManager*)manager didUpdateLocations:(NSArray<CLLocation*>*)locations {
    std::shared_ptr<BxLocationState> owner = [self owner];
    if (!owner || !owner->updatesLocation) {
        return;
    }
    for (CLLocation* location in locations) {
        if (location.horizontalAccuracy < 0) {
            continue;
        }
        bool hasAltitude = location.verticalAccuracy > 0;
        BxLocationEvent event;
        event.kind = kBxLocationEventFix;
        event.values[kBxLocationFixLatitude] = location.coordinate.latitude;
        event.values[kBxLocationFixLongitude] = location.coordinate.longitude;
        event.values[kBxLocationFixAltitude] = hasAltitude ? location.altitude : kBxLocationMissing;
        event.values[kBxLocationFixHorizontalAccuracy] = location.horizontalAccuracy;
        event.values[kBxLocationFixVerticalAccuracy] = hasAltitude ? location.verticalAccuracy : kBxLocationMissing;
        event.values[kBxLocationFixSpeed] = validOf(location.speed);
        event.values[kBxLocationFixCourse] = validOf(location.course);
        event.time = nanosOf(location.timestamp);
        setLocationStatus(*owner, kBxLocationStatusRunning);
        postEvent(*owner, event);
    }
}

- (void)locationManager:(CLLocationManager*)manager didFailWithError:(NSError*)error {
    std::shared_ptr<BxLocationState> owner = [self owner];
    if (!owner) {
        return;
    }
    bool known = [error.domain isEqualToString:kCLErrorDomain];
    if (known && (error.code == kCLErrorLocationUnknown || error.code == kCLErrorHeadingFailure || error.code == kCLErrorNetwork)) {
        return;
    }
    if (known && error.code == kCLErrorPromptDeclined) {
        if (owner->prompts) {
            owner->prompts = false;
            finishRequests(*owner);
            if (owner->wantsLocation) {
                failLocation(*owner, kBxLocationErrorAccessDenied, @"Location access was not granted");
            }
        }
        return;
    }
    bool denied = known && error.code == kCLErrorDenied;
    int32_t code = denied ? kBxLocationErrorAccessDenied : kBxLocationErrorRuntime;
    NSString* message = denied ? @"Location access is denied" : error.localizedDescription;
    if (owner->updatesLocation) {
        failLocation(*owner, code, message);
    } else if (owner->updatesHeading) {
        failHeading(*owner, code, message);
    }
}

- (void)locationManagerDidPauseLocationUpdates:(CLLocationManager*)manager {
    std::shared_ptr<BxLocationState> owner = [self owner];
    if (owner && owner->updatesLocation) {
        setLocationStatus(*owner, kBxLocationStatusPaused);
    }
}

- (void)locationManagerDidResumeLocationUpdates:(CLLocationManager*)manager {
    std::shared_ptr<BxLocationState> owner = [self owner];
    if (owner && owner->updatesLocation) {
        setLocationStatus(*owner, kBxLocationStatusRunning);
    }
}

#if TARGET_OS_IPHONE
- (void)locationManager:(CLLocationManager*)manager didUpdateHeading:(CLHeading*)heading {
    std::shared_ptr<BxLocationState> owner = [self owner];
    if (!owner || !owner->updatesHeading) {
        return;
    }
    aimHeading(*owner);
    BxLocationEvent event;
    event.kind = kBxLocationEventHeading;
    event.values[kBxLocationHeadingTrue] = validOf(heading.trueHeading);
    event.values[kBxLocationHeadingMagnetic] = heading.magneticHeading;
    event.values[kBxLocationHeadingAccuracy] = validOf(heading.headingAccuracy);
    event.time = nanosOf(heading.timestamp);
    setHeadingStatus(*owner, kBxLocationStatusRunning);
    postEvent(*owner, event);
}

- (void)appDidBecomeActive:(NSNotification*)notification {
    std::shared_ptr<BxLocationState> owner = [self owner];
    if (owner) {
        askAuthorization(*owner);
    }
}
#endif

@end

static BxLocationHandle*
handleOf(void* pointer) {
    return static_cast<BxLocationHandle*>(pointer);
}

static CFRunLoopRef
locationLoop() {
#if TARGET_OS_IPHONE
    return CFRunLoopGetMain();
#else
    static CFRunLoopRef loop = nullptr;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_semaphore_t ready = dispatch_semaphore_create(0);
        NSThread* thread = [[NSThread alloc] initWithBlock:^{
            loop = CFRunLoopGetCurrent();
            [NSRunLoop.currentRunLoop addPort:[NSMachPort port] forMode:NSRunLoopCommonModes];
            dispatch_semaphore_signal(ready);
            while (true) {
                @autoreleasepool {
                    [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:NSDate.distantFuture];
                }
            }
        }];
        thread.name = @"brix.location";
        [thread start];
        dispatch_semaphore_wait(ready, DISPATCH_TIME_FOREVER);
    });
    return loop;
#endif
}

static void
perform(std::shared_ptr<BxLocationState> owner, void (^work)(const std::shared_ptr<BxLocationState>& owner)) {
    CFRunLoopRef loop = locationLoop();
    CFRunLoopPerformBlock(loop, kCFRunLoopCommonModes, ^{
        @autoreleasepool {
            if (!owner->closing) {
                work(owner);
            }
        }
    });
    CFRunLoopWakeUp(loop);
}

static void
postEvent(BxLocationState& state, BxLocationEvent event) {
    {
        std::lock_guard<std::mutex> guard(state.eventLock);
        bool replaces = event.kind == kBxLocationEventHeading && !state.events.empty() && state.events.back().kind == event.kind;
        if (replaces) {
            state.events.back() = std::move(event);
            return;
        }
        state.events.push_back(std::move(event));
    }
    if (state.eventWrite >= 0) {
        uint8_t signal = 1;
        ssize_t written = write(state.eventWrite, &signal, 1);
        (void)written;
    }
}

static void
postError(BxLocationState& state, int32_t kind, int32_t code, NSString* message) {
    BxLocationEvent event;
    event.kind = kind;
    event.code = code;
    event.message = std::string(message.UTF8String ?: "");
    postEvent(state, event);
}

static void
setStatus(BxLocationState& state, int32_t& current, int32_t status, int32_t kind) {
    if (current == status) {
        return;
    }
    current = status;
    BxLocationEvent event;
    event.kind = kind;
    event.code = status;
    postEvent(state, event);
}

static void
setLocationStatus(BxLocationState& state, int32_t status) {
    setStatus(state, state.locationStatus, status, kBxLocationEventLocationStatus);
}

static void
setHeadingStatus(BxLocationState& state, int32_t status) {
    setStatus(state, state.headingStatus, status, kBxLocationEventHeadingStatus);
}

static int32_t
authorizationOf(CLAuthorizationStatus status) {
    switch (status) {
        case kCLAuthorizationStatusAuthorizedAlways:
            return kBxLocationAuthorizationAlways;
#if TARGET_OS_IPHONE
        case kCLAuthorizationStatusAuthorizedWhenInUse:
            return kBxLocationAuthorizationWhenInUse;
#endif
        case kCLAuthorizationStatusDenied:
            return kBxLocationAuthorizationDenied;
        case kCLAuthorizationStatusRestricted:
            return kBxLocationAuthorizationRestricted;
        default:
            return kBxLocationAuthorizationNotDetermined;
    }
}

static CLLocationAccuracy
accuracyOf(int32_t accuracy) {
    switch (accuracy) {
        case kBxLocationAccuracyReduced:
            return kCLLocationAccuracyReduced;
        case kBxLocationAccuracyHundredMeters:
            return kCLLocationAccuracyHundredMeters;
        case kBxLocationAccuracyNearestTenMeters:
            return kCLLocationAccuracyNearestTenMeters;
        case kBxLocationAccuracyBestForNavigation:
            return kCLLocationAccuracyBestForNavigation;
        default:
            return kCLLocationAccuracyBest;
    }
}

static bool
hasInfo(NSString* key) {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:key] != nil;
}

static NSString*
usageProblem(bool always) {
#if TARGET_OS_IPHONE
    if (!hasInfo(@"NSLocationWhenInUseUsageDescription")) {
        return @"The app has no location usage description";
    }
    if (always && !hasInfo(@"NSLocationAlwaysAndWhenInUseUsageDescription")) {
        return @"The app has no always location usage description";
    }
#else
    (void)always;
    if (!NSBundle.mainBundle.bundleIdentifier) {
        return @"Only an app bundle can ask for location access";
    }
    if (!hasInfo(@"NSLocationUsageDescription") && !hasInfo(@"NSLocationWhenInUseUsageDescription")) {
        return @"The app has no location usage description";
    }
#endif
    return nil;
}

static bool
lacksBackgroundMode() {
#if TARGET_OS_IPHONE
    NSArray* modes = [NSBundle.mainBundle objectForInfoDictionaryKey:@"UIBackgroundModes"];
    return ![modes isKindOfClass:NSArray.class] || ![modes containsObject:@"location"];
#else
    return false;
#endif
}

static void
finishRequest(int end, int32_t authorization) {
    uint8_t value = static_cast<uint8_t>(authorization);
    ssize_t written = write(end, &value, 1);
    (void)written;
    close(end);
}

static void
finishRequests(BxLocationState& state) {
    for (int end : state.requests) {
        finishRequest(end, state.authorization);
    }
    state.requests.clear();
}

static bool
appIsActive() {
#if TARGET_OS_IPHONE
    return UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
#else
    return true;
#endif
}

static void
askAuthorization(BxLocationState& state) {
    if (!appIsActive()) {
        return;
    }
    if (state.authorization == kBxLocationAuthorizationNotDetermined) {
        if (!state.prompts && (state.wantsLocation || !state.requests.empty())) {
            state.prompts = true;
            [state.manager requestWhenInUseAuthorization];
        }
    } else if (state.asksAlways) {
        state.asksAlways = false;
        if (state.authorization == kBxLocationAuthorizationWhenInUse) {
            [state.manager requestAlwaysAuthorization];
        }
    }
}

static void
requestAuthorization(BxLocationState& state, bool always, int end) {
    bool undetermined = state.authorization == kBxLocationAuthorizationNotDetermined;
    bool upgrades = always && state.authorization == kBxLocationAuthorizationWhenInUse;
    NSString* problem = undetermined || upgrades ? usageProblem(always) : nil;
    if (problem) {
        postError(state, kBxLocationEventLocationError, kBxLocationErrorConfiguration, problem);
    } else {
        state.asksAlways = state.asksAlways || always;
    }
    if (undetermined && !problem) {
        state.requests.push_back(end);
    } else {
        finishRequest(end, state.authorization);
    }
    askAuthorization(state);
}

static void
authorizationChanged(BxLocationState& state) {
    int32_t authorization = authorizationOf(state.manager.authorizationStatus);
    bool precise = state.manager.accuracyAuthorization == CLAccuracyAuthorizationFullAccuracy;
    bool changed = state.authorization != authorization;
    if (!changed && state.precise == precise) {
        return;
    }
    state.authorization = authorization;
    state.precise = precise;
    BxLocationEvent event;
    event.kind = kBxLocationEventAuthorization;
    event.code = authorization;
    event.precise = precise;
    postEvent(state, event);
    if (!changed) {
        return;
    }
    if (authorization != kBxLocationAuthorizationNotDetermined) {
        state.prompts = false;
        finishRequests(state);
        askAuthorization(state);
    }
    updateLocation(state);
}

#if TARGET_OS_IPHONE
static CLDeviceOrientation
deviceOrientationOf(UIInterfaceOrientation orientation) {
    switch (orientation) {
        case UIInterfaceOrientationPortraitUpsideDown:
            return CLDeviceOrientationPortraitUpsideDown;
        case UIInterfaceOrientationLandscapeLeft:
            return CLDeviceOrientationLandscapeRight;
        case UIInterfaceOrientationLandscapeRight:
            return CLDeviceOrientationLandscapeLeft;
        default:
            return CLDeviceOrientationPortrait;
    }
}

static UIWindowScene*
activeScene() {
    UIWindowScene* found = nil;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) {
            continue;
        }
        if (scene.activationState == UISceneActivationStateForegroundActive) {
            return static_cast<UIWindowScene*>(scene);
        }
        found = found ?: static_cast<UIWindowScene*>(scene);
    }
    return found;
}

static void
aimHeading(BxLocationState& state) {
    UIWindowScene* scene = activeScene();
    if (!scene) {
        return;
    }
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
    if ([state.manager respondsToSelector:@selector(setHeadingBody:)]) {
        UIWindow* window = scene.keyWindow ?: scene.windows.firstObject;
        if (window && state.manager.headingBody != window) {
            state.manager.headingBody = window;
        }
        return;
    }
#pragma clang diagnostic pop
#endif
    CLDeviceOrientation orientation = deviceOrientationOf(scene.effectiveGeometry.interfaceOrientation);
    if (state.manager.headingOrientation != orientation) {
        state.manager.headingOrientation = orientation;
    }
}
#endif

static void
configureManager(BxLocationState& state) {
    CLLocationManager* manager = state.manager;
    const BxLocationConfig& config = state.config;
    manager.desiredAccuracy = accuracyOf(config.accuracy);
    manager.distanceFilter = config.distanceFilter > 0 ? config.distanceFilter : kCLDistanceFilterNone;
    manager.pausesLocationUpdatesAutomatically = config.pauses;
#if TARGET_OS_IPHONE
    manager.headingFilter = config.headingFilter > 0 ? config.headingFilter : kCLHeadingFilterNone;
    bool background = config.background && !lacksBackgroundMode();
    if (manager.allowsBackgroundLocationUpdates != background) {
        manager.allowsBackgroundLocationUpdates = background;
        if (state.updatesLocation) {
            [manager startUpdatingLocation];
        }
    }
#endif
}

static void
stopLocation(BxLocationState& state) {
    if (state.updatesLocation) {
        state.updatesLocation = false;
        [state.manager stopUpdatingLocation];
    }
}

static void
stopHeading(BxLocationState& state) {
    if (state.updatesHeading) {
        state.updatesHeading = false;
#if TARGET_OS_IPHONE
        [state.manager stopUpdatingHeading];
#endif
    }
}

static void
failLocation(BxLocationState& state, int32_t code, NSString* message) {
    stopLocation(state);
    if (state.locationStatus != kBxLocationStatusFailed) {
        postError(state, kBxLocationEventLocationError, code, message);
        setLocationStatus(state, kBxLocationStatusFailed);
    }
}

static void
failHeading(BxLocationState& state, int32_t code, NSString* message) {
    stopHeading(state);
    if (state.headingStatus != kBxLocationStatusFailed) {
        postError(state, kBxLocationEventHeadingError, code, message);
        setHeadingStatus(state, kBxLocationStatusFailed);
    }
}

static void
updateLocation(BxLocationState& state) {
    if (!state.wantsLocation) {
        stopLocation(state);
        setLocationStatus(state, kBxLocationStatusIdle);
        return;
    }
    if (state.config.background && lacksBackgroundMode()) {
        failLocation(state, kBxLocationErrorConfiguration, @"The app does not declare the location background mode");
        return;
    }
    switch (state.authorization) {
        case kBxLocationAuthorizationNotDetermined: {
            stopLocation(state);
            NSString* problem = usageProblem(false);
            if (problem) {
                failLocation(state, kBxLocationErrorConfiguration, problem);
                return;
            }
            setLocationStatus(state, kBxLocationStatusStarting);
            askAuthorization(state);
            return;
        }
        case kBxLocationAuthorizationDenied:
            failLocation(state, kBxLocationErrorAccessDenied, @"Location access is denied");
            return;
        case kBxLocationAuthorizationRestricted:
            failLocation(state, kBxLocationErrorAccessRestricted, @"Location access is restricted");
            return;
        default:
            break;
    }
    if (!state.updatesLocation || state.locationStatus == kBxLocationStatusPaused) {
        state.updatesLocation = true;
        setLocationStatus(state, kBxLocationStatusStarting);
        [state.manager startUpdatingLocation];
    }
}

static void
updateHeading(BxLocationState& state) {
    if (!state.wantsHeading) {
        stopHeading(state);
        setHeadingStatus(state, kBxLocationStatusIdle);
        return;
    }
    if (!brixLocationSupportsHeading()) {
        failHeading(state, kBxLocationErrorUnsupported, @"This device has no compass");
        return;
    }
    if (!state.updatesHeading) {
        state.updatesHeading = true;
        setHeadingStatus(state, kBxLocationStatusStarting);
#if TARGET_OS_IPHONE
        aimHeading(state);
        [state.manager startUpdatingHeading];
#endif
    }
}

static void
openManager(const std::shared_ptr<BxLocationState>& owner) {
    BxLocationState& state = *owner;
    state.delegate = [BxLocationDelegate new];
    state.delegate->state = owner;
    state.manager = [CLLocationManager new];
    state.manager.delegate = state.delegate;
#if TARGET_OS_IPHONE
    [NSNotificationCenter.defaultCenter addObserver:state.delegate
                                           selector:@selector(appDidBecomeActive:)
                                               name:UIApplicationDidBecomeActiveNotification
                                             object:nil];
#endif
    configureManager(state);
    authorizationChanged(state);
}

static void
closeManager(BxLocationState& state) {
    state.closing = true;
    stopLocation(state);
    stopHeading(state);
    finishRequests(state);
#if TARGET_OS_IPHONE
    [NSNotificationCenter.defaultCenter removeObserver:state.delegate];
#endif
    state.manager.delegate = nil;
    state.manager = nil;
    state.delegate = nil;
}

extern "C" int32_t
brixLocationGetAuthorization(void) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return authorizationOf([CLLocationManager authorizationStatus]);
#pragma clang diagnostic pop
}

extern "C" bool
brixLocationSupportsHeading(void) {
#if TARGET_OS_IPHONE
    return [CLLocationManager headingAvailable];
#else
    return false;
#endif
}

extern "C" void*
brixLocationSessionCreate(void) {
    BxLocationHandle* handle = new BxLocationHandle();
    handle->state = std::make_shared<BxLocationState>();
    int ends[2];
    if (bxOpenEventPipe(ends)) {
        handle->eventRead = ends[0];
        handle->state->eventWrite = ends[1];
    }
    perform(handle->state, ^(const std::shared_ptr<BxLocationState>& owner) {
        openManager(owner);
    });
    return handle;
}

extern "C" void
brixLocationSessionRelease(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    perform(handle->state, ^(const std::shared_ptr<BxLocationState>& owner) {
        closeManager(*owner);
    });
    delete handle;
}

extern "C" void
brixLocationSessionConfigure(
    void* pointer,
    int32_t accuracy,
    double distanceFilter,
    double headingFilter,
    bool allowsBackgroundUpdates,
    bool pausesAutomatically
) {
    BxLocationHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    BxLocationConfig config;
    config.accuracy = accuracy;
    config.distanceFilter = distanceFilter;
    config.headingFilter = headingFilter;
    config.background = allowsBackgroundUpdates;
    config.pauses = pausesAutomatically;
    perform(handle->state, ^(const std::shared_ptr<BxLocationState>& owner) {
        bool changesBackground = owner->config.background != config.background;
        owner->config = config;
        configureManager(*owner);
        if (changesBackground && owner->wantsLocation) {
            updateLocation(*owner);
        }
    });
}

extern "C" void
brixLocationSessionStartLocation(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    perform(handle->state, ^(const std::shared_ptr<BxLocationState>& owner) {
        owner->wantsLocation = true;
        if (owner->locationStatus == kBxLocationStatusFailed) {
            setLocationStatus(*owner, kBxLocationStatusStarting);
        }
        updateLocation(*owner);
    });
}

extern "C" void
brixLocationSessionStopLocation(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    perform(handle->state, ^(const std::shared_ptr<BxLocationState>& owner) {
        owner->wantsLocation = false;
        updateLocation(*owner);
    });
}

extern "C" void
brixLocationSessionStartHeading(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    perform(handle->state, ^(const std::shared_ptr<BxLocationState>& owner) {
        owner->wantsHeading = true;
        if (owner->headingStatus == kBxLocationStatusFailed) {
            setHeadingStatus(*owner, kBxLocationStatusStarting);
        }
        updateHeading(*owner);
    });
}

extern "C" void
brixLocationSessionStopHeading(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    perform(handle->state, ^(const std::shared_ptr<BxLocationState>& owner) {
        owner->wantsHeading = false;
        updateHeading(*owner);
    });
}

extern "C" int32_t
brixLocationSessionRequestAuthorization(void* pointer, bool always) {
    BxLocationHandle* handle = handleOf(pointer);
    int ends[2];
    if (!handle || !bxOpenEventPipe(ends)) {
        return -1;
    }
    int end = ends[1];
    perform(handle->state, ^(const std::shared_ptr<BxLocationState>& owner) {
        requestAuthorization(*owner, always, end);
    });
    return ends[0];
}

extern "C" int32_t
brixLocationFinishAuthorizationRequest(int32_t descriptor) {
    uint8_t value = 0;
    while (true) {
        ssize_t count = read(descriptor, &value, 1);
        if (count == 1) {
            return value;
        }
        if (count < 0 && errno == EINTR) {
            continue;
        }
        return brixLocationGetAuthorization();
    }
}

extern "C" int32_t
brixLocationSessionGetEventDescriptor(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    return handle ? handle->eventRead : -1;
}

extern "C" int32_t
brixLocationSessionDrainEvents(int32_t descriptor) {
    return bxDrainEventCount(descriptor);
}

extern "C" bool
brixLocationSessionNextEvent(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    if (!handle) {
        return false;
    }
    BxLocationState& state = *handle->state;
    std::lock_guard<std::mutex> guard(state.eventLock);
    if (state.events.empty()) {
        return false;
    }
    handle->current = std::move(state.events.front());
    state.events.pop_front();
    return true;
}

extern "C" int32_t
brixLocationSessionGetEventKind(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    return handle ? handle->current.kind : 0;
}

extern "C" int32_t
brixLocationSessionGetEventCode(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    return handle ? handle->current.code : 0;
}

extern "C" bool
brixLocationSessionGetEventIsPrecise(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    return handle && handle->current.precise;
}

extern "C" const char*
brixLocationSessionGetEventMessage(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    return handle ? handle->current.message.c_str() : "";
}

extern "C" double
brixLocationSessionGetEventValue(void* pointer, int32_t index) {
    BxLocationHandle* handle = handleOf(pointer);
    return handle && index >= 0 && index < kBxLocationValueCount ? handle->current.values[index] : kBxLocationMissing;
}

extern "C" int64_t
brixLocationSessionGetEventTime(void* pointer) {
    BxLocationHandle* handle = handleOf(pointer);
    return handle ? handle->current.time : 0;
}
