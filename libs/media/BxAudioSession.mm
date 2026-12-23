#include "BxAudioSession.h"
#include "include/BxMedia.h"

#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <AVFAudio/AVFAudio.h>
#import <UIKit/UIKit.h>
#endif

#include <algorithm>
#include <mutex>
#include <vector>

static const int32_t kBxAudioSessionNone = -1;
static const int32_t kBxAudioSessionPolicyCount = 4;

static std::mutex bxAudioSessionMutex;
static int32_t bxAudioSessionHolds[kBxAudioSessionPolicyCount] = {0, 0, 0, 0};
static thread_local std::string bxAudioSessionError;

static int32_t
bxAudioSessionWanted() {
    for (int32_t policy = kBxAudioSessionPolicyCount - 1; policy >= 0; --policy) {
        if (bxAudioSessionHolds[policy] > 0) {
            return policy;
        }
    }
    return kBxAudioSessionNone;
}

#if TARGET_OS_IPHONE
static int32_t bxAudioSessionApplied = kBxAudioSessionNone;
static std::vector<AudioComponentInstance> bxAudioSessionUnits;
static bool bxAudioSessionObserving = false;
static bool bxAudioSessionInBackground = false;

static bool
bxAudioSessionActivate(std::string& error) {
    NSError* failure = nil;
    if ([[AVAudioSession sharedInstance] setActive:YES error:&failure]) {
        return true;
    }
    error = std::string("Activating the audio session failed: ") +
        (failure.localizedDescription.UTF8String ?: "unknown error");
    return false;
}

static bool
bxAudioSessionApply(int32_t policy, std::string& error) {
    AVAudioSession* session = [AVAudioSession sharedInstance];
    if (policy == kBxAudioSessionNone) {
        [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
        bxAudioSessionApplied = policy;
        return true;
    }
    NSError* failure = nil;
    bool applied = false;
    if (policy == kBxAudioSessionRecord || policy == kBxAudioSessionMicrophone) {
        bool filming = policy == kBxAudioSessionRecord;
        AVAudioSessionCategoryOptions options =
            AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetoothA2DP;
        applied = [session setCategory:AVAudioSessionCategoryPlayAndRecord
                                  mode:filming ? AVAudioSessionModeVideoRecording : AVAudioSessionModeDefault
                               options:options
                                 error:&failure] &&
            [session setAllowHapticsAndSystemSoundsDuringRecording:filming error:&failure];
    } else if (policy == kBxAudioSessionPlayback) {
        applied = [session setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault options:0 error:&failure];
    } else {
        applied = [session setCategory:AVAudioSessionCategoryAmbient mode:AVAudioSessionModeDefault options:0 error:&failure];
    }
    if (!applied) {
        error = std::string("Configuring the audio session failed: ") +
            (failure.localizedDescription.UTF8String ?: "unknown error");
        return false;
    }
    if (!bxAudioSessionActivate(error)) {
        return false;
    }
    bxAudioSessionApplied = policy;
    return true;
}

static void
bxAudioSessionResume() {
    std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
    if (bxAudioSessionInBackground || bxAudioSessionApplied == kBxAudioSessionNone) {
        return;
    }
    [[AVAudioSession sharedInstance] setActive:YES error:nil];
    for (AudioComponentInstance unit : bxAudioSessionUnits) {
        AudioOutputUnitStart(unit);
    }
}

static void
bxAudioSessionEnterBackground() {
    std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
    bxAudioSessionInBackground = true;
    for (AudioComponentInstance unit : bxAudioSessionUnits) {
        AudioOutputUnitStop(unit);
    }
}

static void
bxAudioSessionEnterForeground() {
    {
        std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
        bxAudioSessionInBackground = false;
    }
    bxAudioSessionResume();
}

static void
bxAudioSessionObserve(NSString* name, id object, void (^handler)(NSNotification*)) {
    [[NSNotificationCenter defaultCenter] addObserverForName:name object:object queue:nil usingBlock:handler];
}

static void
bxAudioSessionWatch() {
    if (bxAudioSessionObserving) {
        return;
    }
    bxAudioSessionObserving = true;
    bxAudioSessionObserve(AVAudioSessionInterruptionNotification, [AVAudioSession sharedInstance], ^(NSNotification* notification) {
        NSNumber* type = notification.userInfo[AVAudioSessionInterruptionTypeKey];
        if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeEnded) {
            bxAudioSessionResume();
        }
    });
    bxAudioSessionObserve(UIApplicationDidEnterBackgroundNotification, nil, ^(NSNotification*) {
        bxAudioSessionEnterBackground();
    });
    bxAudioSessionObserve(UIApplicationWillEnterForegroundNotification, nil, ^(NSNotification*) {
        bxAudioSessionEnterForeground();
    });
}
#endif

bool
bxAudioSessionAcquire(int32_t policy, std::string& error) {
    if (policy < 0 || policy >= kBxAudioSessionPolicyCount) {
        error = "Unknown audio session policy " + std::to_string(policy);
        return false;
    }
    std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
    bxAudioSessionHolds[policy] += 1;
#if TARGET_OS_IPHONE
    @autoreleasepool {
        bxAudioSessionWatch();
        int32_t wanted = bxAudioSessionWanted();
        if (wanted != bxAudioSessionApplied && !bxAudioSessionApply(wanted, error)) {
            bxAudioSessionHolds[policy] -= 1;
            std::string ignored;
            bxAudioSessionApply(bxAudioSessionWanted(), ignored);
            return false;
        }
    }
#endif
    return true;
}

bool
bxAudioSessionReactivate(std::string& error) {
#if TARGET_OS_IPHONE
    std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
    @autoreleasepool {
        return bxAudioSessionApplied == kBxAudioSessionNone || bxAudioSessionActivate(error);
    }
#else
    (void)error;
    return true;
#endif
}

void
bxAudioSessionRelease(int32_t policy) {
    if (policy < 0 || policy >= kBxAudioSessionPolicyCount) {
        return;
    }
    std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
    if (bxAudioSessionHolds[policy] <= 0) {
        return;
    }
    bxAudioSessionHolds[policy] -= 1;
#if TARGET_OS_IPHONE
    @autoreleasepool {
        int32_t wanted = bxAudioSessionWanted();
        if (wanted != bxAudioSessionApplied) {
            std::string ignored;
            bxAudioSessionApply(wanted, ignored);
        }
    }
#endif
}

void
bxAudioSessionAttach(AudioComponentInstance unit) {
#if TARGET_OS_IPHONE
    std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
    bxAudioSessionUnits.push_back(unit);
#else
    (void)unit;
#endif
}

void
bxAudioSessionDetach(AudioComponentInstance unit) {
#if TARGET_OS_IPHONE
    std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
    bxAudioSessionUnits.erase(
        std::remove(bxAudioSessionUnits.begin(), bxAudioSessionUnits.end(), unit),
        bxAudioSessionUnits.end());
#else
    (void)unit;
#endif
}

extern "C" bool
brixAudioSessionAcquire(int32_t policy) {
    std::string error;
    if (!bxAudioSessionAcquire(policy, error)) {
        bxAudioSessionError = error;
        return false;
    }
    bxAudioSessionError.clear();
    return true;
}

extern "C" void
brixAudioSessionRelease(int32_t policy) {
    bxAudioSessionRelease(policy);
}

extern "C" const char*
brixAudioSessionGetError(void) {
    return bxAudioSessionError.c_str();
}

extern "C" int32_t
brixAudioSessionGetPolicy(void) {
    std::lock_guard<std::mutex> lock(bxAudioSessionMutex);
    return bxAudioSessionWanted();
}
