#include "include/BxCamera.h"
#include "include/BxCameraControl.h"
#include "BxCameraControl.h"
#include "BxCameraInternal.h"

#import <AVFoundation/AVFoundation.h>
#include <TargetConditionals.h>
#include <dispatch/dispatch.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

static const int32_t kBxSyntheticControlLimit = 6;

struct BxControlSpec {
    int32_t kind = kBxControlSlider;
    std::string title;
    std::string symbol;
    std::string format;
    std::vector<std::string> options;
    double minimum = 0;
    double maximum = 1;
    double step = 0;
    double value = 0;
    bool enabled = true;
};

struct BxCameraControl {
    std::mutex lock;
    std::vector<BxControlSpec> declared;
    std::vector<BxControlSpec> specs;
    std::vector<double> values;
    std::vector<bool> installed;
    uint64_t generation = 0;

    std::atomic<int32_t> state{kBxControlsInactive};
    std::atomic<bool> supported{false};
    std::atomic<int32_t> limit{0};
    BxCameraChangePipe changes;

    AVCaptureSession* session = nil;
    AVCaptureDevice* device = nil;
    AVCaptureSession* installedSession = nil;
    AVCaptureDevice* installedDevice = nil;
    uint64_t installedGeneration = 0;
    NSMutableArray* controls = nil;
    id delegate = nil;
};

static void
noteState(const std::weak_ptr<BxCameraState>& weak, int32_t state) {
    std::shared_ptr<BxCameraState> owner = weak.lock();
    if (!owner || bxCameraIsClosing(*owner)) {
        return;
    }
    BxCameraControl& control = bxCameraControlOf(*owner);
    if (control.state.exchange(state, std::memory_order_acq_rel) != state) {
        control.changes.notify(kBxControlChangeState);
    }
}

static double
settle(const BxControlSpec& spec, double value) {
    if (spec.kind == kBxControlPicker) {
        if (spec.options.empty() || !std::isfinite(value)) {
            return 0;
        }
        return std::min(static_cast<double>(spec.options.size() - 1), std::max(0.0, std::round(value)));
    }
    if (spec.kind != kBxControlSlider) {
        return std::isfinite(value) ? value : 0;
    }
    double low = std::min(spec.minimum, spec.maximum);
    double high = std::max(spec.minimum, spec.maximum);
    if (!std::isfinite(value)) {
        return low;
    }
    value = std::min(high, std::max(low, value));
    if (spec.step > 0) {
        value = std::min(high, low + std::round((value - low) / spec.step) * spec.step);
    }
    return value;
}

static bool
isValid(const BxControlSpec& spec) {
    switch (spec.kind) {
        case kBxControlSystemZoom:
        case kBxControlSystemExposureBias:
            return true;
        case kBxControlSlider:
            return spec.maximum > spec.minimum && spec.step >= 0;
        case kBxControlPicker:
            return !spec.options.empty();
        default:
            return false;
    }
}

static void
noteValue(const std::shared_ptr<BxCameraState>& owner, int32_t index, uint64_t generation, double value) {
    BxCameraControl& control = bxCameraControlOf(*owner);
    {
        std::lock_guard<std::mutex> guard(control.lock);
        if (generation != control.generation || index < 0 || static_cast<size_t>(index) >= control.values.size()) {
            return;
        }
        value = settle(control.specs[static_cast<size_t>(index)], value);
        if (control.values[static_cast<size_t>(index)] == value) {
            return;
        }
        control.values[static_cast<size_t>(index)] = value;
    }
    control.changes.notify(kBxControlChangeValues);
}

static void
noteSystem(const std::weak_ptr<BxCameraState>& weak, int32_t kind, int32_t index, uint64_t generation, double value) {
    std::shared_ptr<BxCameraState> owner = weak.lock();
    if (!owner || bxCameraIsClosing(*owner)) {
        return;
    }
    if (kind == kBxControlSystemZoom) {
        bxCameraNoteZoom(*owner, value);
    } else {
        bxCameraNoteBias(*owner, value);
    }
    noteValue(owner, index, generation, value);
}

static void
noteCustom(const std::weak_ptr<BxCameraState>& weak, int32_t index, uint64_t generation, double value) {
    std::shared_ptr<BxCameraState> owner = weak.lock();
    if (owner && !bxCameraIsClosing(*owner)) {
        noteValue(owner, index, generation, value);
    }
}

#if TARGET_OS_IPHONE
@interface BxControlsDelegate : NSObject <AVCaptureSessionControlsDelegate> {
@public
    std::weak_ptr<BxCameraState> state;
}
@end

@implementation BxControlsDelegate

- (void)sessionControlsDidBecomeActive:(AVCaptureSession*)session {
    noteState(state, kBxControlsActive);
}

- (void)sessionControlsWillEnterFullscreenAppearance:(AVCaptureSession*)session {
    noteState(state, kBxControlsFullscreen);
}

- (void)sessionControlsWillExitFullscreenAppearance:(AVCaptureSession*)session {
    noteState(state, kBxControlsActive);
}

- (void)sessionControlsDidBecomeInactive:(AVCaptureSession*)session {
    noteState(state, kBxControlsInactive);
}

@end

static NSString*
textOf(const std::string& text, NSString* fallback) {
    return text.empty() ? fallback : (@(text.c_str()) ?: fallback);
}

static AVCaptureControl*
makeControl(
    const std::weak_ptr<BxCameraState>& weak,
    const BxControlSpec& spec,
    int32_t index,
    uint64_t generation,
    double value,
    AVCaptureDevice* device,
    dispatch_queue_t queue
) {
    if (!isValid(spec)) {
        return nil;
    }
    AVCaptureControl* made = nil;
    @try {
        int32_t kind = spec.kind;
        if (kind == kBxControlSystemZoom) {
            if (device) {
                made = [[AVCaptureSystemZoomSlider alloc] initWithDevice:device
                                                                  action:^(CGFloat factor) {
                                                                      noteSystem(weak, kind, index, generation, factor);
                                                                  }];
            }
        } else if (kind == kBxControlSystemExposureBias) {
            if (device) {
                made = [[AVCaptureSystemExposureBiasSlider alloc] initWithDevice:device
                                                                          action:^(float bias) {
                                                                              noteSystem(weak, kind, index, generation, bias);
                                                                          }];
            }
        } else if (kind == kBxControlSlider) {
            NSString* title = textOf(spec.title, @"");
            NSString* symbol = textOf(spec.symbol, @"slider.horizontal.3");
            AVCaptureSlider* slider = spec.step > 0
                ? [[AVCaptureSlider alloc] initWithLocalizedTitle:title
                                                       symbolName:symbol
                                                         minValue:static_cast<float>(spec.minimum)
                                                         maxValue:static_cast<float>(spec.maximum)
                                                             step:static_cast<float>(spec.step)]
                : [[AVCaptureSlider alloc] initWithLocalizedTitle:title
                                                       symbolName:symbol
                                                         minValue:static_cast<float>(spec.minimum)
                                                         maxValue:static_cast<float>(spec.maximum)];
            if (!spec.format.empty()) {
                slider.localizedValueFormat = @(spec.format.c_str());
            }
            [slider setActionQueue:queue
                            action:^(float next) {
                                noteCustom(weak, index, generation, next);
                            }];
            slider.value = static_cast<float>(value);
            made = slider;
        } else if (kind == kBxControlPicker) {
            NSMutableArray<NSString*>* titles = [NSMutableArray arrayWithCapacity:spec.options.size()];
            for (const std::string& option : spec.options) {
                [titles addObject:textOf(option, @"")];
            }
            AVCaptureIndexPicker* picker = [[AVCaptureIndexPicker alloc] initWithLocalizedTitle:textOf(spec.title, @"")
                                                                                     symbolName:textOf(spec.symbol, @"list.bullet")
                                                                           localizedIndexTitles:titles];
            [picker setActionQueue:queue
                            action:^(NSInteger selected) {
                                noteCustom(weak, index, generation, static_cast<double>(selected));
                            }];
            picker.selectedIndex = static_cast<NSInteger>(value);
            made = picker;
        }
        made.enabled = spec.enabled;
    } @catch (NSException* exception) {
        (void)exception;
        made = nil;
    }
    return made;
}

static void
removeInstalled(BxCameraControl& control) {
    AVCaptureSession* session = control.installedSession;
    for (id made in control.controls) {
        if (session && [made isKindOfClass:AVCaptureControl.class]) {
            [session removeControl:made];
        }
    }
    control.controls = nil;
    control.installedSession = nil;
    control.installedDevice = nil;
    control.installedGeneration = 0;
}
#endif

static void
markInstalled(BxCameraControl& control, uint64_t generation, const std::vector<bool>& installed) {
    std::lock_guard<std::mutex> guard(control.lock);
    if (generation == control.generation) {
        control.installed = installed;
    }
}

static void
install(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraState& state = *owner;
    BxCameraControl& control = bxCameraControlOf(state);
    std::vector<BxControlSpec> specs;
    std::vector<double> values;
    uint64_t generation = 0;
    {
        std::lock_guard<std::mutex> guard(control.lock);
        specs = control.specs;
        values = control.values;
        generation = control.generation;
    }
    std::vector<bool> installed(specs.size(), false);
    if (bxCameraIsSynthetic(state)) {
        for (size_t index = 0; index < specs.size() && index < static_cast<size_t>(kBxSyntheticControlLimit); ++index) {
            installed[index] = isValid(specs[index]);
        }
        markInstalled(control, generation, installed);
        control.changes.notify(kBxControlChangeSupport);
        return;
    }
#if TARGET_OS_IPHONE
    AVCaptureSession* session = control.session;
    AVCaptureDevice* device = control.device;
    if (!session || !session.supportsControls) {
        removeInstalled(control);
        control.supported.store(false, std::memory_order_release);
        control.limit.store(0, std::memory_order_release);
        markInstalled(control, generation, installed);
        control.changes.notify(kBxControlChangeSupport);
        return;
    }
    control.supported.store(true, std::memory_order_release);
    control.limit.store(static_cast<int32_t>(session.maxControlsCount), std::memory_order_release);
    if (!control.delegate) {
        BxControlsDelegate* delegate = [BxControlsDelegate new];
        delegate->state = owner;
        control.delegate = delegate;
        [session setControlsDelegate:delegate queue:bxCameraSessionQueue(state)];
    }
    if (control.installedSession == session && control.installedDevice == device && control.installedGeneration == generation) {
        return;
    }
    removeInstalled(control);
    std::weak_ptr<BxCameraState> weak = owner;
    dispatch_queue_t queue = bxCameraSessionQueue(state);
    NSMutableArray* made = [NSMutableArray arrayWithCapacity:specs.size()];
    for (size_t index = 0; index < specs.size(); ++index) {
        AVCaptureControl* item = makeControl(weak, specs[index], static_cast<int32_t>(index), generation, values[index], device, queue);
        if (item && [session canAddControl:item]) {
            [session addControl:item];
            [made addObject:item];
            installed[index] = true;
        } else {
            [made addObject:NSNull.null];
        }
    }
    control.controls = made;
    control.installedSession = session;
    control.installedDevice = device;
    control.installedGeneration = generation;
    markInstalled(control, generation, installed);
    control.changes.notify(kBxControlChangeSupport);
#else
    markInstalled(control, generation, installed);
    control.changes.notify(kBxControlChangeSupport);
#endif
}

std::shared_ptr<BxCameraControl>
bxCameraControlCreate() {
    return std::make_shared<BxCameraControl>();
}

void
bxCameraControlConfigure(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session, AVCaptureDevice* device) {
    BxCameraControl& control = bxCameraControlOf(*owner);
    control.session = session;
    control.device = device;
    install(owner);
}

void
bxCameraControlTeardown(BxCameraState& state, AVCaptureSession* session) {
    BxCameraControl& control = bxCameraControlOf(state);
#if TARGET_OS_IPHONE
    removeInstalled(control);
    if (control.delegate && session) {
        [session setControlsDelegate:nil queue:nil];
    }
#else
    (void)session;
#endif
    control.delegate = nil;
    control.session = nil;
    control.device = nil;
    control.supported.store(false, std::memory_order_release);
    control.limit.store(0, std::memory_order_release);
    if (control.state.exchange(kBxControlsInactive, std::memory_order_acq_rel) != kBxControlsInactive) {
        control.changes.notify(kBxControlChangeState);
    }
    control.changes.notify(kBxControlChangeSupport);
}

static std::shared_ptr<BxCameraState>
ownerOf(void* session) {
    return session ? bxCameraOwner(session) : std::shared_ptr<BxCameraState>();
}

extern "C" void
brixCameraSessionBeginControls(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (owner) {
        bxCameraControlOf(*owner).declared.clear();
    }
}

extern "C" void
brixCameraSessionAddControl(
    void* session,
    int32_t kind,
    const char* title,
    const char* symbol,
    double minimum,
    double maximum,
    double step,
    double value,
    const char* format,
    bool enabled
) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return;
    }
    BxControlSpec spec;
    spec.kind = kind;
    spec.title = title ? title : "";
    spec.symbol = symbol ? symbol : "";
    spec.format = format ? format : "";
    spec.minimum = minimum;
    spec.maximum = maximum;
    spec.step = step;
    spec.value = value;
    spec.enabled = enabled;
    bxCameraControlOf(*owner).declared.push_back(std::move(spec));
}

extern "C" void
brixCameraSessionAddControlOption(void* session, const char* title) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return;
    }
    BxCameraControl& control = bxCameraControlOf(*owner);
    if (!control.declared.empty()) {
        control.declared.back().options.push_back(title ? title : "");
    }
}

extern "C" void
brixCameraSessionCommitControls(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner || bxCameraIsClosing(*owner)) {
        return;
    }
    BxCameraControl& control = bxCameraControlOf(*owner);
    {
        std::lock_guard<std::mutex> guard(control.lock);
        control.specs = control.declared;
        control.values.clear();
        for (const BxControlSpec& spec : control.specs) {
            control.values.push_back(settle(spec, spec.value));
        }
        control.installed.assign(control.specs.size(), false);
        control.generation += 1;
    }
    control.declared.clear();
    dispatch_async(bxCameraSessionQueue(*owner), ^{
        if (!bxCameraIsClosing(*owner)) {
            install(owner);
        }
    });
}

extern "C" void
brixCameraSessionSetControlValue(void* session, int32_t index, double value) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return;
    }
    BxCameraControl& control = bxCameraControlOf(*owner);
    uint64_t generation = 0;
    int32_t kind = 0;
    {
        std::lock_guard<std::mutex> guard(control.lock);
        if (index < 0 || static_cast<size_t>(index) >= control.values.size()) {
            return;
        }
        const BxControlSpec& spec = control.specs[static_cast<size_t>(index)];
        value = settle(spec, value);
        if (control.values[static_cast<size_t>(index)] == value) {
            return;
        }
        control.values[static_cast<size_t>(index)] = value;
        generation = control.generation;
        kind = spec.kind;
    }
    if (kind != kBxControlSlider && kind != kBxControlPicker) {
        return;
    }
#if TARGET_OS_IPHONE
    dispatch_async(bxCameraSessionQueue(*owner), ^{
        BxCameraControl& current = bxCameraControlOf(*owner);
        if (bxCameraIsClosing(*owner) || current.installedGeneration != generation || static_cast<NSUInteger>(index) >= current.controls.count) {
            return;
        }
        id made = current.controls[static_cast<NSUInteger>(index)];
        @try {
            if ([made isKindOfClass:AVCaptureSlider.class]) {
                static_cast<AVCaptureSlider*>(made).value = static_cast<float>(value);
            } else if ([made isKindOfClass:AVCaptureIndexPicker.class]) {
                static_cast<AVCaptureIndexPicker*>(made).selectedIndex = static_cast<NSInteger>(value);
            }
        } @catch (NSException* exception) {
            (void)exception;
        }
    });
#else
    (void)generation;
#endif
}

extern "C" void
brixCameraSessionSimulateControl(void* session, int32_t index, double value) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner || !bxCameraIsSynthetic(*owner)) {
        return;
    }
    BxCameraControl& control = bxCameraControlOf(*owner);
    uint64_t generation = 0;
    int32_t kind = 0;
    {
        std::lock_guard<std::mutex> guard(control.lock);
        if (index < 0 || static_cast<size_t>(index) >= control.specs.size() || !control.installed[static_cast<size_t>(index)]) {
            return;
        }
        generation = control.generation;
        kind = control.specs[static_cast<size_t>(index)].kind;
    }
    std::weak_ptr<BxCameraState> weak = owner;
    if (kind == kBxControlSystemZoom || kind == kBxControlSystemExposureBias) {
        noteSystem(weak, kind, index, generation, value);
    } else {
        noteCustom(weak, index, generation, value);
    }
}

extern "C" void
brixCameraSessionSimulateControlsState(void* session, int32_t state) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner || !bxCameraIsSynthetic(*owner)) {
        return;
    }
    noteState(owner, std::max(static_cast<int32_t>(kBxControlsInactive), std::min(state, static_cast<int32_t>(kBxControlsFullscreen))));
}

extern "C" int32_t
brixCameraSessionTakeControlDescriptor(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? bxCameraControlOf(*owner).changes.takeDescriptor() : -1;
}

extern "C" uint32_t
brixCameraSessionTakeControlChanges(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? bxCameraControlOf(*owner).changes.takeChanges() : 0;
}

extern "C" int32_t
brixCameraSessionGetControlCount(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return 0;
    }
    BxCameraControl& control = bxCameraControlOf(*owner);
    std::lock_guard<std::mutex> guard(control.lock);
    return static_cast<int32_t>(control.values.size());
}

extern "C" double
brixCameraSessionGetControlValue(void* session, int32_t index) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return 0;
    }
    BxCameraControl& control = bxCameraControlOf(*owner);
    std::lock_guard<std::mutex> guard(control.lock);
    if (index < 0 || static_cast<size_t>(index) >= control.values.size()) {
        return 0;
    }
    return control.values[static_cast<size_t>(index)];
}

extern "C" bool
brixCameraSessionIsControlInstalled(void* session, int32_t index) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return false;
    }
    BxCameraControl& control = bxCameraControlOf(*owner);
    std::lock_guard<std::mutex> guard(control.lock);
    return index >= 0 && static_cast<size_t>(index) < control.installed.size() && control.installed[static_cast<size_t>(index)];
}

extern "C" int32_t
brixCameraSessionGetControlsState(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? bxCameraControlOf(*owner).state.load(std::memory_order_acquire) : kBxControlsInactive;
}

extern "C" bool
brixCameraSessionSupportsControls(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return false;
    }
    return bxCameraIsSynthetic(*owner) || bxCameraControlOf(*owner).supported.load(std::memory_order_acquire);
}

extern "C" int32_t
brixCameraSessionGetMaxControls(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return 0;
    }
    if (bxCameraIsSynthetic(*owner)) {
        return kBxSyntheticControlLimit;
    }
    return bxCameraControlOf(*owner).limit.load(std::memory_order_acquire);
}
