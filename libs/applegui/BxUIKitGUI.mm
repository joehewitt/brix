#include "BxAppleGUI/BxAppleGUI.h"
#include "BxAppleGUI/BxFileDialog.h"
#include "BxAppleGUI/BxGuiInputCoalescer.h"
#include "BxAppleGUI/BxMetalRenderer.h"
#include "BxAppleGUI/BxNotifications.h"
#include "BxCore/BxCore.h"
#include "BxEvents/BxEvents.h"
#include "BxGraphics/BxGraphics.h"

#import <CoreFoundation/CoreFoundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <mach/mach_time.h>
#import <objc/runtime.h>

#include <crt_externs.h>
#include <fcntl.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

// **********************************************************************************************

@class BxGuiWindowHost;

@interface BxGuiSceneDelegate : UIResponder <UIWindowSceneDelegate>

@property(nonatomic, strong) UIWindow* window;

@end

struct BxGuiFrameTiming {
    uint64_t outputTimeNanoseconds;
    uint64_t targetTimeNanoseconds;
    uint64_t refreshIntervalNanoseconds;
    double eventTimeSeconds;
};

struct BxGuiInputStreamState {
    BxGuiInputCoalescer coalescer;
    bool canceled = false;
    uint64_t eventsReceived = 0;
    uint64_t eventsCoalesced = 0;
    uint64_t callbacksScheduled = 0;
    uint64_t callbacksServiced = 0;
    uint64_t barriersReceived = 0;
    uint64_t pendingCallbacks = 0;
    uint64_t pendingHighWaterMark = 0;

    bool tryMerge(const BxGuiInputEvent& event) {
        ++eventsReceived;
        if (event.inputKind == BxGuiInputKind::Barrier) {
            ++barriersReceived;
        }
        if (coalescer.tryMerge(event)) {
            ++eventsCoalesced;
            return true;
        }
        return false;
    }

    void append(BxGuiInputEvent& event) {
        coalescer.append(event);
        ++callbacksScheduled;
        ++pendingCallbacks;
        pendingHighWaterMark = std::max(pendingHighWaterMark, pendingCallbacks);
    }

    bool begin(BxGuiInputEvent& event) {
        coalescer.begin(event);
        if (pendingCallbacks) {
            --pendingCallbacks;
        }
        return !canceled;
    }

    void abandon(BxGuiInputEvent& event) {
        coalescer.abandon(event);
        if (pendingCallbacks) {
            --pendingCallbacks;
        }
    }

    void cancel() {
        canceled = true;
        coalescer.seal();
    }
};

static std::atomic<int32_t> guiAppVisibility(BxGuiPresentationHidden);
static bool guiAppLaunched = false;
static UIWindowScene* guiActiveScene = nil;
static __weak BxGuiSceneDelegate* guiActiveSceneDelegate = nil;
static std::vector<BxGuiWindowHost*> guiWindows;
static BxGuiActionCallback guiAppQuitCallback = nullptr;
static void* guiAppQuitContext = nullptr;
static BxGuiActionCallback guiAppBackgroundCallback = nullptr;
static void* guiAppBackgroundContext = nullptr;
static BxGuiActionCallback guiAppForegroundCallback = nullptr;
static void* guiAppForegroundContext = nullptr;
static BxGuiOpenURLCallback guiAppOpenURLCallback = nullptr;
static void* guiAppOpenURLContext = nullptr;
static BxGuiAppActionCallback guiAppActionCallback = nullptr;
static void* guiAppActionContext = nullptr;
static std::vector<std::pair<std::string, std::string>> guiWaitingAppActions;
static bool guiAppInBackground = false;
static BxGuiActionCallback guiAppSystemCallback = nullptr;
static void* guiAppSystemContext = nullptr;
static bool guiSystemObserving = false;
static UIBackgroundTaskIdentifier guiAppBackgroundTask = UIBackgroundTaskInvalid;
static bool guiAppKeepsDisplayAwake = false;

static void guiFrameSchedulerRequest(BxGuiWindowHost* guiWindow);
static void guiFrameSchedulerCancel(BxGuiWindowHost* guiWindow);
static void guiFrameSchedulerResume(void);
static void guiFrameSchedulerStop(void);
static void guiRefreshPrimaryScroller(BxGuiWindowHost* guiWindow);
static void guiNotePrimaryScrollerChanged(BxGuiWindowHost* guiWindow);
static void guiAttachEarlyBoxHosts(BxGuiWindowHost* guiWindow);
static void guiResumePendingFocus(BxGuiWindowHost* guiWindow);
static int32_t guiBrixDepth = 0;
static bool guiWindowSuspended(BxGuiWindowHost* guiWindow);
static void guiAttachContainers(void);
static void guiPresentWaitingSheets(void);
static void guiDetachContainers(void);
static void guiUpdateRootNow(void);

static void
guiReplaceRoot(void** slot, void* context) {
    void* root = context ? brixAddRoot(static_cast<char*>(context)) : nullptr;
    if (*slot) {
        brixRemoveRoot(*slot);
    }
    *slot = root;
}

static NSString*
guiString(const char* text) {
    NSString* value = text ? [NSString stringWithUTF8String:text] : nil;
    return value ?: @"";
}

static uint32_t
guiCodepointCount(NSString* text, NSUInteger utf16Length) {
    NSString* value = text ?: @"";
    NSUInteger length = std::min<NSUInteger>(utf16Length, value.length);
    NSString* prefix = [value substringToIndex:length];
    return static_cast<uint32_t>([prefix lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / 4);
}

static NSUInteger
guiUTF16Index(NSString* text, uint32_t codepoints) {
    NSUInteger length = text.length;
    NSUInteger index = 0;
    for (uint32_t count = 0; count < codepoints && index < length; ++count) {
        unichar unit = [text characterAtIndex:index];
        bool pair = CFStringIsSurrogateHighCharacter(unit) && index + 1 < length &&
            CFStringIsSurrogateLowCharacter([text characterAtIndex:index + 1]);
        index += pair ? 2 : 1;
    }
    return index;
}

static NSRange
guiClampRange(NSRange range, NSUInteger length) {
    NSUInteger start = std::min<NSUInteger>(range.location, length);
    NSUInteger end = std::min<NSUInteger>(range.location + range.length, length);
    return NSMakeRange(start, end - start);
}

// **********************************************************************************************

struct BxGuiCallbackRecord {
    explicit BxGuiCallbackRecord(void* aContext):
        context(aContext),
        contextRoot(aContext ? brixAddRoot(static_cast<char*>(aContext)) : nullptr)
    {}

    virtual ~BxGuiCallbackRecord() {
        if (contextRoot) {
            brixRemoveRoot(contextRoot);
        }
    }

    void* context;
    void* contextRoot;
};

static void
guiFinishCallbackTask(BxGuiCallbackRecord* record) {
    delete record;
}

typedef void (*BxGuiEventCallback)(void* context, uint32_t kind, uint64_t value);

struct BxGuiEventCallbackRecord : BxGuiCallbackRecord {
    BxGuiEventCallbackRecord(BxGuiEventCallback aCallback, void* aContext, uint32_t aKind, uint64_t aValue):
        BxGuiCallbackRecord(aContext),
        callback(aCallback),
        kind(aKind),
        value(aValue)
    {}
    BxGuiEventCallback callback;
    uint32_t kind;
    uint64_t value;
};

static void
guiRunEventCallback(void* closure) {
    BxGuiEventCallbackRecord* record = static_cast<BxGuiEventCallbackRecord*>(closure);
    if (!brixProcessTerminationRequested()) {
        record->callback(record->context, record->kind, record->value);
    }
    guiFinishCallbackTask(record);
}

static void
guiDispatchEvent(BxGuiEventCallback callback, void* context, uint32_t kind, uint64_t value) {
    if (!callback) {
        return;
    }
    BxGuiEventCallbackRecord* record = new BxGuiEventCallbackRecord(callback, context, kind, value);
    if (!brixScheduleMainTaskFromNative(guiRunEventCallback, record)) {
        delete record;
    }
}

struct BxGuiActionCallbackRecord : BxGuiCallbackRecord {
    BxGuiActionCallbackRecord(
        BxGuiActionCallback aCallback,
        void* aContext,
        uint64_t anIdleDeadlineNanoseconds,
        bool anIsDisplayFrame):
        BxGuiCallbackRecord(aContext),
        callback(aCallback),
        idleDeadlineNanoseconds(anIdleDeadlineNanoseconds),
        isDisplayFrame(anIsDisplayFrame) {}
    BxGuiActionCallback callback;
    uint64_t idleDeadlineNanoseconds;
    bool isDisplayFrame;
};

static const uint64_t kGuiOverrunFrameCollectorNanoseconds = 1000000ull;

static void
guiRunActionCallback(void* closure) {
    BxGuiActionCallbackRecord* record = static_cast<BxGuiActionCallbackRecord*>(closure);
    if (!brixProcessTerminationRequested()) {
        record->callback(record->context);
        uint64_t now = brixMonotonicTimeNanoseconds();
        if (record->idleDeadlineNanoseconds > now) {
            brixGCFrameBudget(record->idleDeadlineNanoseconds - now);
        } else if (record->isDisplayFrame) {
            brixGCFrameBudget(kGuiOverrunFrameCollectorNanoseconds);
        }
    }
    guiFinishCallbackTask(record);
}

static void
guiEndBackgroundTask(void) {
    if (guiAppBackgroundTask != UIBackgroundTaskInvalid) {
        [[UIApplication sharedApplication] endBackgroundTask:guiAppBackgroundTask];
        guiAppBackgroundTask = UIBackgroundTaskInvalid;
    }
}

static void
guiRunBackgroundCallback(void* closure) {
    BxGuiActionCallbackRecord* record = static_cast<BxGuiActionCallbackRecord*>(closure);
    if (!brixProcessTerminationRequested()) {
        record->callback(record->context);
    }
    guiEndBackgroundTask();
    guiFinishCallbackTask(record);
}

static void
guiScheduleBackgroundCallback(UIApplication* application) {
    if (!guiAppBackgroundCallback) {
        return;
    }
    guiEndBackgroundTask();
    guiAppBackgroundTask = [application beginBackgroundTaskWithExpirationHandler:^{
        guiEndBackgroundTask();
    }];
    BxGuiActionCallbackRecord* record =
        new BxGuiActionCallbackRecord(guiAppBackgroundCallback, guiAppBackgroundContext, 0, false);
    if (!brixScheduleMainTaskFromNative(guiRunBackgroundCallback, record)) {
        delete record;
        guiEndBackgroundTask();
    }
}

static void
guiApplyKeepsDisplayAwake(void) {
    if (guiAppLaunched) {
        [UIApplication sharedApplication].idleTimerDisabled = guiAppKeepsDisplayAwake;
    }
}

static void
guiScheduleActionCallback(
    BxGuiActionCallback callback,
    void* context,
    uint64_t idleDeadlineNanoseconds = 0,
    bool isDisplayFrame = false) {
    if (!callback) {
        return;
    }
    BxGuiActionCallbackRecord* record =
        new BxGuiActionCallbackRecord(callback, context, idleDeadlineNanoseconds, isDisplayFrame);
    if (!brixScheduleMainTaskFromNative(guiRunActionCallback, record)) {
        delete record;
    }
}

struct BxGuiOpenURLCallbackRecord : BxGuiCallbackRecord {
    BxGuiOpenURLCallbackRecord(BxGuiOpenURLCallback aCallback, void* aContext, NSURL* aURL):
        BxGuiCallbackRecord(aContext),
        callback(aCallback),
        url([[aURL absoluteString] UTF8String] ?: "") {}
    BxGuiOpenURLCallback callback;
    std::string url;
};

static void
guiRunOpenURLCallback(void* closure) {
    BxGuiOpenURLCallbackRecord* record = static_cast<BxGuiOpenURLCallbackRecord*>(closure);
    if (!brixProcessTerminationRequested()) {
        record->callback(record->context, record->url.c_str());
    }
    guiFinishCallbackTask(record);
}

static void
guiScheduleOpenURLs(NSSet<UIOpenURLContext*>* contexts) {
    if (!guiAppOpenURLCallback) {
        return;
    }
    for (UIOpenURLContext* opened in contexts) {
        BxGuiOpenURLCallbackRecord* record =
            new BxGuiOpenURLCallbackRecord(guiAppOpenURLCallback, guiAppOpenURLContext, opened.URL);
        if (!brixScheduleMainTaskFromNative(guiRunOpenURLCallback, record)) {
            delete record;
        }
    }
}

struct BxGuiAppActionCallbackRecord : BxGuiCallbackRecord {
    BxGuiAppActionCallbackRecord(
        BxGuiAppActionCallback aCallback,
        void* aContext,
        std::string aName,
        std::string anArgument):
        BxGuiCallbackRecord(aContext),
        callback(aCallback),
        name(std::move(aName)),
        argument(std::move(anArgument)) {}
    BxGuiAppActionCallback callback;
    std::string name;
    std::string argument;
};

static void
guiRunAppActionCallback(void* closure) {
    BxGuiAppActionCallbackRecord* record = static_cast<BxGuiAppActionCallbackRecord*>(closure);
    if (!brixProcessTerminationRequested()) {
        record->callback(record->context, record->name.c_str(), record->argument.c_str());
    }
    guiFinishCallbackTask(record);
}

static void
guiScheduleAppAction(std::string name, std::string argument) {
    if (!guiAppActionCallback) {
        guiWaitingAppActions.emplace_back(std::move(name), std::move(argument));
        return;
    }
    BxGuiAppActionCallbackRecord* record = new BxGuiAppActionCallbackRecord(
        guiAppActionCallback, guiAppActionContext, std::move(name), std::move(argument));
    if (!brixScheduleMainTaskFromNative(guiRunAppActionCallback, record)) {
        delete record;
    }
}

static const int64_t kGuiAppActionBackgroundNanoseconds = 20 * static_cast<int64_t>(NSEC_PER_SEC);

static void
guiHoldBackgroundTimeForAppAction(void) {
    UIApplication* application = [UIApplication sharedApplication];
    __block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
    dispatch_block_t finish = ^{
        if (task != UIBackgroundTaskInvalid) {
            [application endBackgroundTask:task];
            task = UIBackgroundTaskInvalid;
        }
    };
    task = [application beginBackgroundTaskWithExpirationHandler:finish];
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, kGuiAppActionBackgroundNanoseconds), dispatch_get_main_queue(), finish);
}

struct BxGuiPointerCallbackRecord : BxGuiCallbackRecord {
    BxGuiPointerCallbackRecord(
        BxGuiPointerCallback aCallback,
        void* aContext,
        std::shared_ptr<BxGuiInputStreamState> aStream,
        BxGuiInputEvent&& anEvent):
        BxGuiCallbackRecord(aContext),
        callback(aCallback),
        stream(std::move(aStream)),
        event(std::move(anEvent)),
        pending(true)
    {
        stream->append(event);
    }

    ~BxGuiPointerCallbackRecord() override {
        if (pending) {
            stream->abandon(event);
        }
    }

    BxGuiPointerCallback callback;
    std::shared_ptr<BxGuiInputStreamState> stream;
    BxGuiInputEvent event;
    bool pending;
};

static void
guiRunPointerCallback(void* closure) {
    BxGuiPointerCallbackRecord* record = static_cast<BxGuiPointerCallbackRecord*>(closure);
    record->pending = false;
    bool active = record->stream->begin(record->event);
    if (active && !brixProcessTerminationRequested()) {
        ++record->stream->callbacksServiced;
        record->callback(
            record->context,
            record->event.eventKind,
            record->event.pointerId,
            record->event.deviceKind,
            record->event.button,
            record->event.buttons,
            record->event.modifiers,
            record->event.x,
            record->event.y,
            record->event.deltaX,
            record->event.deltaY,
            record->event.orderingTime,
            record->event.clickCount,
            record->event.isPrecise,
            record->event.phase,
            record->event.momentumPhase,
            0
        );
    }
    guiFinishCallbackTask(record);
}

static void
guiSchedulePointerCallback(
    const std::shared_ptr<BxGuiInputStreamState>& stream,
    uintptr_t source,
    BxGuiPointerCallback callback,
    void* context,
    uint32_t eventKind,
    uint64_t pointerId,
    uint32_t deviceKind,
    uint64_t buttons,
    double x,
    double y,
    double deltaX,
    double deltaY,
    double orderingTime,
    uint32_t clickCount,
    bool isPrecise = false,
    uint64_t phase = 0,
    uint64_t momentumPhase = 0) {
    if (!stream || stream->canceled || !callback) {
        return;
    }
    BxGuiInputKind inputKind = eventKind == 0
        ? BxGuiInputKind::PointerMove
        : eventKind == 3
            ? BxGuiInputKind::PointerDrag
            : eventKind == 4
                ? BxGuiInputKind::Scroll
                : eventKind == 7
                    ? BxGuiInputKind::Magnify
                    : BxGuiInputKind::Barrier;
    BxGuiInputEvent event(inputKind, source);
    event.eventKind = eventKind;
    event.pointerId = pointerId;
    event.deviceKind = deviceKind;
    event.buttons = buttons;
    event.x = x;
    event.y = y;
    event.deltaX = deltaX;
    event.deltaY = deltaY;
    event.orderingTime = orderingTime;
    event.clickCount = clickCount;
    event.isPrecise = isPrecise;
    event.phase = phase;
    event.momentumPhase = momentumPhase;
    if (stream->tryMerge(event)) {
        return;
    }
    BxGuiPointerCallbackRecord* record =
        new BxGuiPointerCallbackRecord(callback, context, stream, std::move(event));
    if (!brixScheduleMainTaskFromNative(guiRunPointerCallback, record)) {
        delete record;
    }
}

struct BxGuiTouchRecord {
    uint32_t phase;
    uint64_t touchId;
    double x;
    double y;
    double orderingTime;
    uint32_t tapCount;
    double radius;
};

struct BxGuiTouchCallbackRecord : BxGuiCallbackRecord {
    BxGuiTouchCallbackRecord(
        BxGuiTouchCallback aCallback,
        void* aContext,
        std::shared_ptr<BxGuiInputStreamState> aStream,
        std::vector<BxGuiTouchRecord>&& aTouches):
        BxGuiCallbackRecord(aContext),
        callback(aCallback),
        stream(std::move(aStream)),
        touches(std::move(aTouches))
    {}

    BxGuiTouchCallback callback;
    std::shared_ptr<BxGuiInputStreamState> stream;
    std::vector<BxGuiTouchRecord> touches;
};

static void
guiRunTouchCallback(void* closure) {
    BxGuiTouchCallbackRecord* record = static_cast<BxGuiTouchCallbackRecord*>(closure);
    for (const BxGuiTouchRecord& touch : record->touches) {
        if (record->stream->canceled || brixProcessTerminationRequested()) {
            break;
        }
        record->callback(
            record->context,
            touch.phase,
            touch.touchId,
            touch.x,
            touch.y,
            touch.orderingTime,
            touch.tapCount,
            touch.radius
        );
    }
    guiFinishCallbackTask(record);
}

static void
guiScheduleTouchCallback(
    const std::shared_ptr<BxGuiInputStreamState>& stream,
    BxGuiTouchCallback callback,
    void* context,
    std::vector<BxGuiTouchRecord>&& touches) {
    if (!stream || stream->canceled || !callback || touches.empty()) {
        return;
    }
    BxGuiTouchCallbackRecord* record =
        new BxGuiTouchCallbackRecord(callback, context, stream, std::move(touches));
    if (!brixScheduleMainTaskFromNative(guiRunTouchCallback, record)) {
        delete record;
    }
}

struct BxGuiSizeCallbackRecord : BxGuiCallbackRecord {
    BxGuiSizeCallbackRecord(BxGuiWindowHost* aGuiWindow, BxGuiSizeCallback aCallback, void* aContext);
    ~BxGuiSizeCallbackRecord() override;
    BxGuiWindowHost* guiWindow;
    BxGuiSizeCallback callback;
};

struct BxGuiWindowEventCallbackRecord : BxGuiCallbackRecord {
    BxGuiWindowEventCallbackRecord(
        BxGuiWindowHost* aGuiWindow,
        BxGuiWindowEventCallback aCallback,
        void* aContext,
        uint32_t anEventKind);
    ~BxGuiWindowEventCallbackRecord() override;
    BxGuiWindowHost* guiWindow;
    BxGuiWindowEventCallback callback;
    uint32_t eventKind;
};

struct BxGuiRenderFrameCallbackRecord : BxGuiActionCallbackRecord {
    BxGuiRenderFrameCallbackRecord(
        BxGuiWindowHost* aGuiWindow,
        BxGuiActionCallback aCallback,
        void* aContext,
        uint64_t anIdleDeadlineNanoseconds);
    ~BxGuiRenderFrameCallbackRecord() override;
    BxGuiWindowHost* guiWindow;
};

// **********************************************************************************************

@interface BxGuiTouchForwardingView : UIView

- (BxGuiWindowHost*)guiWindow;

@end

@interface BxGuiRootView : BxGuiTouchForwardingView

@property(nonatomic, weak) BxGuiWindowHost* guiWindow;

@end

@interface BxGuiScreenViewController : UIViewController

@property(nonatomic, weak) BxGuiWindowHost* screen;

@end

@class BxGuiBoxHost;

@interface BxGuiWindowHost : NSObject {
@public
    std::shared_ptr<BxGuiInputStreamState> inputStreamState;
    CAMetalLayer* metalLayer;
    BxGuiScreenViewController* controller;
    BxGuiRootView* rootView;
    UIView* keyboardTracker;
    CFTimeInterval keyboardAnimatingUntil;
    NSHashTable<BxGuiBoxHost*>* boxHosts;
    NSHashTable* textInputs;
    bool primaryScrollerDirty;
    UIInterfaceOrientationMask orientations;
    UIStatusBarStyle statusBarStyle;
    bool statusBarHidden;
    bool homeIndicatorAutoHidden;
    UIRectEdge deferredScreenEdges;
    UIEdgeInsets safeInsets;
    BxGuiActionCallback wakeCallback;
    void* wakeContext;
    void* wakeContextRoot;
    double contentWidth;
    double contentHeight;
    double scale;
    bool shown;
    bool closed;
    bool frameUpdateOpen;
    bool presentationPending;
    bool presentationHeldFrame;
    bool renderScheduled;
    uint64_t renderNotBeforeNanoseconds;
    bool contentSizePending;
    BxGuiActionCallback renderCallback;
    void* renderContext;
    void* renderContextRoot;
    BxGuiSizeCallback contentSizeCallback;
    void* contentSizeContext;
    void* contentSizeContextRoot;
    BxGuiActionCallback backingScaleCallback;
    void* backingScaleContext;
    void* backingScaleContextRoot;
    BxGuiPointerCallback pointerCallback;
    void* pointerContext;
    void* pointerContextRoot;
    BxGuiTouchCallback touchCallback;
    void* touchContext;
    void* touchContextRoot;
    BxGuiWindowEventCallback eventCallback;
    void* eventContext;
    void* eventContextRoot;
    std::unordered_map<void*, uint64_t> touchIds;
    uint64_t nextTouchId;
    UITouch* primaryTouch;
    CGPoint primaryTouchPoint;
    uint64_t primaryTouchId;
    uint64_t lastFrameTargetTimeNanoseconds;
    uint64_t lastFrameRefreshIntervalNanoseconds;
    double lastFrameEventTimeSeconds;
}

- (void)attachToScene:(UIWindowScene*)windowScene;
- (BxGuiRootView*)makeRootView;
- (void)viewDidLayout;
- (void)safeAreaDidChange;
- (void)wakeFrame;
- (void)beginFrameUpdate;
- (void)couplePresentation;
- (void)finishFrameUpdate;
- (bool)isKeyboardAnimating;
- (double)keyboardInset;
- (void)requestRenderFrameWithCallback:(BxGuiActionCallback)callback
                               context:(void*)context
                             notBefore:(uint64_t)notBeforeNanoseconds;
- (void)enqueueScheduledFrameWithIdleDeadline:(uint64_t)idleDeadlineNanoseconds;
- (void)dispatchWindowEventKind:(uint32_t)kind;
- (void)touchesBegan:(NSSet<UITouch*>*)touches;
- (void)touchesMoved:(NSSet<UITouch*>*)touches;
- (void)touchesEnded:(NSSet<UITouch*>*)touches;
- (void)touchesCancelled:(NSSet<UITouch*>*)touches;

@end

@class BxGuiTextInputHost;

@interface BxGuiTextPeerView : UIView

@property(nonatomic, weak) BxGuiTextInputHost* input;

@end

@interface BxGuiTextField : UITextField

@property(nonatomic, weak) BxGuiTextInputHost* input;

@end

@interface BxGuiTextView : UITextView

@property(nonatomic, weak) BxGuiTextInputHost* input;
@property(nonatomic, strong) UILabel* placeholderLabel;

- (void)refreshPlaceholder;

@end

@interface BxGuiTextInputHost : NSObject <UITextFieldDelegate, UITextViewDelegate> {
@public
    __weak BxGuiWindowHost* guiWindow;
    __weak BxGuiBoxHost* boxHost;
    BxGuiTextPeerView* peerView;
    UIView<UITextInput>* control;
    BxGuiTextInputEventCallback callback;
    void* context;
    void* contextRoot;
    NSString* placeholder;
    UIFont* font;
    UIColor* textColor;
    NSTextAlignment alignment;
    bool editable;
    bool secure;
    bool wraps;
    bool acceptsNewlines;
    bool selectsAllOnFocus;
    bool usesNativeUndo;
    bool releasing;
    bool swapping;
    bool pastesThrough;
    bool applyingSelection;
    uint32_t maxLength;
    double lineHeight;
    double lineSpacing;
    double textTopInset;
    double textBottomInset;
    bool hasPendingSelection;
    NSRange pendingSelection;
    bool hasLastSelection;
    NSRange lastSelection;
    bool hasPendingScroll;
    double pendingScrollY;
    bool hasLastScrollY;
    double lastScrollY;
    bool hasPlacement;
    CGRect placement;
    CGAffineTransform placementTransform;
    bool hasHitRect;
    CGRect hitRect;
}

- (NSString*)text;
- (bool)isEditing;
- (NSRange)selectedRange;
- (void)selectRange:(NSRange)range;
- (void)sendEventKind:(uint32_t)eventKind;
- (void)applyPlacement;

@end

BxGuiSizeCallbackRecord::BxGuiSizeCallbackRecord(
    BxGuiWindowHost* aGuiWindow, BxGuiSizeCallback aCallback, void* aContext):
    BxGuiCallbackRecord(aContext),
    guiWindow(aGuiWindow),
    callback(aCallback)
{}

BxGuiSizeCallbackRecord::~BxGuiSizeCallbackRecord() {
}

BxGuiWindowEventCallbackRecord::BxGuiWindowEventCallbackRecord(
    BxGuiWindowHost* aGuiWindow,
    BxGuiWindowEventCallback aCallback,
    void* aContext,
    uint32_t anEventKind):
    BxGuiCallbackRecord(aContext),
    guiWindow(aGuiWindow),
    callback(aCallback),
    eventKind(anEventKind)
{}

BxGuiWindowEventCallbackRecord::~BxGuiWindowEventCallbackRecord() {
}

BxGuiRenderFrameCallbackRecord::BxGuiRenderFrameCallbackRecord(
    BxGuiWindowHost* aGuiWindow,
    BxGuiActionCallback aCallback,
    void* aContext,
    uint64_t anIdleDeadlineNanoseconds):
    BxGuiActionCallbackRecord(aCallback, aContext, anIdleDeadlineNanoseconds, true),
    guiWindow(aGuiWindow)
{}

BxGuiRenderFrameCallbackRecord::~BxGuiRenderFrameCallbackRecord() {
}

static void
guiRunRenderFrameCallback(void* closure) {
    BxGuiRenderFrameCallbackRecord* record = static_cast<BxGuiRenderFrameCallbackRecord*>(closure);
    BxGuiWindowHost* guiWindow = record->guiWindow;
    if (guiAppVisibility.load() == BxGuiPresentationHidden || guiWindowSuspended(guiWindow)) {
        if (!guiWindow->closed && !guiWindow->renderScheduled) {
            [guiWindow requestRenderFrameWithCallback:record->callback context:record->context notBefore:0];
        }
        guiFinishCallbackTask(record);
        return;
    }
    guiRunActionCallback(closure);
}

static void
guiRunWindowEventCallback(void* closure) {
    BxGuiWindowEventCallbackRecord* record = static_cast<BxGuiWindowEventCallbackRecord*>(closure);
    if (!brixProcessTerminationRequested() && !record->guiWindow->closed) {
        record->callback(record->context, record->eventKind, 0, 0, 0, false, "");
    }
    guiFinishCallbackTask(record);
}

static void
guiRunSizeCallback(void* closure) {
    BxGuiSizeCallbackRecord* record = static_cast<BxGuiSizeCallbackRecord*>(closure);
    BxGuiWindowHost* guiWindow = record->guiWindow;
    guiWindow->contentSizePending = false;
    if (!brixProcessTerminationRequested() && !guiWindow->closed) {
        record->callback(record->context, guiWindow->contentWidth, guiWindow->contentHeight);
    }
    guiFinishCallbackTask(record);
}

static void
guiScheduleSizeCallback(BxGuiWindowHost* guiWindow) {
    if (!guiWindow->contentSizeCallback || guiWindow->closed || guiWindow->contentSizePending) {
        return;
    }
    guiWindow->contentSizePending = true;
    BxGuiSizeCallbackRecord* record = new BxGuiSizeCallbackRecord(
        guiWindow, guiWindow->contentSizeCallback, guiWindow->contentSizeContext);
    if (!brixScheduleMainTaskFromNative(guiRunSizeCallback, record)) {
        guiWindow->contentSizePending = false;
        delete record;
    }
}

static UIWindow* guiAppWindow = nil;

static void guiPresentScreen(BxGuiWindowHost* screen);
static void guiDismissScreen(BxGuiWindowHost* screen);

struct BxGuiCover {
    CGRect rect;
    CGFloat radius;
};

static bool
guiCoverContains(const BxGuiCover& cover, CGPoint point) {
    if (!CGRectContainsPoint(cover.rect, point)) {
        return false;
    }
    CGFloat radius = std::min(cover.radius, std::min(cover.rect.size.width, cover.rect.size.height) / 2);
    if (radius <= 0) {
        return true;
    }
    CGFloat left = CGRectGetMinX(cover.rect) + radius;
    CGFloat right = CGRectGetMaxX(cover.rect) - radius;
    CGFloat top = CGRectGetMinY(cover.rect) + radius;
    CGFloat bottom = CGRectGetMaxY(cover.rect) - radius;
    CGFloat dx = point.x < left ? left - point.x : point.x > right ? point.x - right : 0;
    CGFloat dy = point.y < top ? top - point.y : point.y > bottom ? point.y - bottom : 0;
    return dx * dx + dy * dy <= radius * radius;
}

@interface BxGuiPeerCovers : NSObject {
@public
    std::vector<BxGuiCover> pending;
    std::vector<BxGuiCover> local;
    CGRect bounds;
}
@end

@implementation BxGuiPeerCovers
@end

static char guiPeerCoversKey;

static BxGuiPeerCovers*
guiViewCovers(UIView* view) {
    return view ? objc_getAssociatedObject(view, &guiPeerCoversKey) : nil;
}

static bool
guiViewCoversPoint(UIView* view, CGPoint point) {
    BxGuiPeerCovers* covers = guiViewCovers(view);
    if (!covers) {
        return false;
    }
    for (const BxGuiCover& cover : covers->local) {
        if (guiCoverContains(cover, point)) {
            return true;
        }
    }
    return false;
}

static void guiCommitViewCovers(UIView* view, BxGuiPeerCovers* covers);

static UIView*
guiUncoveredHit(UIView* hit, UIView* container, CGPoint point) {
    for (UIView* cursor = hit; cursor && cursor != container; cursor = cursor.superview) {
        if (guiViewCoversPoint(cursor, [cursor convertPoint:point fromView:container])) {
            return nil;
        }
    }
    return hit;
}

enum : uint32_t {
    kGuiTouchActionAuto = 0,
    kGuiTouchActionNone = 1,
    kGuiTouchActionPanX = 2,
    kGuiTouchActionPanY = 3,
};

enum : uint32_t {
    kGuiTouchAllowsPanX = 1,
    kGuiTouchAllowsPanY = 2,
    kGuiTouchAllowsZoom = 4,
    kGuiTouchAllowsAll = 7,
};

struct BxGuiTouchClaim {
    __weak BxGuiBoxHost* host;
    bool atRoot;
    CGRect rect;
    uint32_t allows;
};

@interface BxGuiPanRecognizer : UIPanGestureRecognizer

@property(nonatomic) NSTimeInterval eventTime;

@end

@interface BxGuiPinchRecognizer : UIPinchGestureRecognizer

@property(nonatomic) NSTimeInterval eventTime;

@end

@class BxGuiBarItemEntry;

@interface BxGuiWindowHost () <UISheetPresentationControllerDelegate, UIGestureRecognizerDelegate> {
@public
    std::vector<BxGuiTouchClaim> touchClaims;
    std::vector<BxGuiTouchClaim> pendingTouchClaims;
    BxGuiPanRecognizer* rootPan;
    BxGuiPinchRecognizer* rootPinch;
    BxGuiPanRecognizer* coverPan;
    BxGuiPinchRecognizer* coverPinch;
    uint64_t panPointerId;
    CFTimeInterval momentumUntil;
    uint64_t momentumPointerId;
    bool appeared;
    bool warming;
    bool presentationTrimmed;
    bool couplesPresentation;
    bool navigationBarHidden;
    bool hidesTabBar;
    bool sheetPresented;
    bool isSheet;
    bool showsSheetBackground;
    dispatch_block_t waitingSheet;
    CGFloat sheetMaximumHeight;
    CGFloat sheetHiddenHeight;
    NSString* screenTitle;
    NSString* tabSymbol;
    NSArray<BxGuiBarItemEntry*>* leadingBarItems;
    NSArray<BxGuiBarItemEntry*>* trailingBarItems;
    NSMutableArray<BxGuiBarItemEntry*>* pendingLeadingBarItems;
    NSMutableArray<BxGuiBarItemEntry*>* pendingTrailingBarItems;
    NSArray<UIBarButtonItem*>* installedLeadingBarItems;
    NSArray<UIBarButtonItem*>* installedTrailingBarItems;
    NSArray<BxGuiBarItemEntry*>* installedLeadingEntries;
    NSArray<BxGuiBarItemEntry*>* installedTrailingEntries;
    BxGuiControllerCallback screenCallback;
    void* screenContext;
    void* screenContextRoot;
}
@end

@interface BxGuiWindowHost (BxGuiScreenNavigation)

- (CGRect)canvasBounds;
- (void)applyScreenItems;
- (void)applyBarItems;
- (void)abandonSheet;
- (void)renderFrameWithTiming:(BxGuiFrameTiming)timing deadline:(uint64_t)deadlineNanoseconds;
- (bool)runScheduledFrameUntil:(uint64_t)deadlineNanoseconds
                  idleDeadline:(uint64_t)idleDeadlineNanoseconds
                        drains:(bool)drains;
- (void)renderCoupledFrameWithBudget:(uint64_t)budgetNanoseconds;
- (void)renderTransitionFrame;
- (void)trimPresentation;
- (void)warmPresentation;
- (void)screenWillAppear;
- (void)renderAppearingFrame;
- (void)screenDidAppear;
- (void)screenDidDisappear;
- (void)dispatchScreenEvent:(uint32_t)kind value:(uint64_t)value;
- (void)presentSheetWithDetents:(uint32_t)detents
                       undimmed:(uint32_t)undimmed
                        grabber:(bool)grabber
                    dismissible:(bool)dismissible;
- (void)presentWaitingSheet;
- (void)applySheetBackground;
- (void)dismissSheet;
- (void)finishSheetWithReason:(uint32_t)reason;

@end

@class BxGuiPopupHost;
@class BxGuiPopupLayerView;
@class BxGuiMenu;
@class BxGuiMenuAnchorButton;
@class BxGuiContextMenuDelegate;

@interface BxGuiWindowHost () {
@public
    BxGuiPopupLayerView* popupLayer;
    UIView* coverLayer;
    NSMutableArray<BxGuiPopupHost*>* popupHosts;
    BxGuiMenuAnchorButton* menuAnchor;
    UIContextMenuInteraction* contextMenuInteraction;
    BxGuiContextMenuDelegate* contextMenuDelegate;
    BxGuiMenu* contextMenu;
    __weak BxGuiTextInputHost* pendingFocusInput;
    BxGuiContextMenuCallback contextMenuCallback;
    void* contextMenuContext;
    void* contextMenuContextRoot;
    bool hasContextMenuSource;
    CGRect contextMenuSource;
    NSArray* accessibilityElements;
    NSMutableArray* pendingAccessibilityElements;
    bool accessibilityStale;
    bool accessibilityQuerying;
    bool accessibilityNoticeQueued;
    BxGuiActionCallback accessibilityCallback;
    void* accessibilityContext;
    void* accessibilityContextRoot;
}
@end

@interface BxGuiWindowHost (BxGuiAccessibility)

- (NSArray*)rootAccessibilityElements;
- (void)noteAccessibilityChanged;
- (BOOL)scrollForAccessibility:(UIAccessibilityScrollDirection)direction;

@end

@interface BxGuiWindowHost (BxGuiGestures)

- (void)installRootGestures:(UIView*)view;
- (void)installCoverGestures:(UIView*)view;

@end

static bool guiIsCovered(BxGuiWindowHost* guiWindow);
static bool guiCoverHidesBars(BxGuiWindowHost* guiWindow);
static void guiAlignCoverLayer(BxGuiWindowHost* guiWindow);
static void guiReleaseCoverLayer(BxGuiWindowHost* guiWindow);

@implementation BxGuiTouchForwardingView

- (BxGuiWindowHost*)guiWindow {
    return nil;
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [[self guiWindow] touchesBegan:touches];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [[self guiWindow] touchesMoved:touches];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [[self guiWindow] touchesEnded:touches];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    [[self guiWindow] touchesCancelled:touches];
}

@end

@implementation BxGuiRootView

- (void)layoutSubviews {
    [super layoutSubviews];
    [self.guiWindow viewDidLayout];
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* hit = [super hitTest:point withEvent:event];
    if (!hit || hit == self) {
        return hit;
    }
    UIView* uncovered = guiUncoveredHit(hit, self, point);
    return uncovered ? uncovered : self;
}

- (BOOL)isAccessibilityElement {
    return NO;
}

- (NSArray*)accessibilityElements {
    BxGuiWindowHost* guiWindow = self.guiWindow;
    return guiWindow ? [guiWindow rootAccessibilityElements] : @[];
}

- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)direction {
    return [self.guiWindow scrollForAccessibility:direction];
}

@end

@implementation BxGuiScreenViewController

- (void)loadView {
    BxGuiWindowHost* screen = self.screen;
    self.view = screen ? [screen makeRootView] : [[UIView alloc] initWithFrame:CGRectZero];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [self registerForTraitChanges:@[ UITraitUserInterfaceStyle.class ]
                      withHandler:^(__kindof id<UITraitEnvironment>, UITraitCollection*) {
        guiScheduleActionCallback(guiAppSystemCallback, guiAppSystemContext);
    }];
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self.screen safeAreaDidChange];
}

- (BOOL)prefersStatusBarHidden {
    BxGuiWindowHost* screen = self.screen;
    if (!screen) {
        return YES;
    }
    return guiIsCovered(screen) ? guiCoverHidesBars(screen) : screen->statusBarHidden;
}

- (BOOL)prefersHomeIndicatorAutoHidden {
    BxGuiWindowHost* screen = self.screen;
    if (!screen) {
        return NO;
    }
    return guiIsCovered(screen) ? guiCoverHidesBars(screen) : screen->homeIndicatorAutoHidden;
}

- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures {
    BxGuiWindowHost* screen = self.screen;
    return screen ? screen->deferredScreenEdges : UIRectEdgeNone;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    BxGuiWindowHost* screen = self.screen;
    return screen ? screen->orientations : UIInterfaceOrientationMaskAll;
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    BxGuiWindowHost* screen = self.screen;
    if (!screen) {
        return UIStatusBarStyleDefault;
    }
    return guiIsCovered(screen) ? UIStatusBarStyleLightContent : screen->statusBarStyle;
}

- (void)viewWillTransitionToSize:(CGSize)size
       withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
    [super viewWillTransitionToSize:size withTransitionCoordinator:coordinator];
    __weak BxGuiWindowHost* weakScreen = self.screen;
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext>) {
        [weakScreen renderTransitionFrame];
    } completion:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.screen screenWillAppear];
}

- (void)viewIsAppearing:(BOOL)animated {
    [super viewIsAppearing:animated];
    [self.screen renderAppearingFrame];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self.screen screenDidAppear];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self.screen screenDidDisappear];
}

@end

static UIScreen*
guiCurrentScreen(BxGuiWindowHost* guiWindow) {
    if (guiAppWindow && guiAppWindow.windowScene && guiAppWindow.windowScene.screen) {
        return guiAppWindow.windowScene.screen;
    }
    if (guiActiveScene && guiActiveScene.screen) {
        return guiActiveScene.screen;
    }
    return [UIScreen mainScreen];
}

static UIInterfaceOrientationMask
guiInfoOrientations(void) {
    NSArray* names = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"UISupportedInterfaceOrientations"];
    UIInterfaceOrientationMask mask = 0;
    if ([names isKindOfClass:[NSArray class]]) {
        for (id name in names) {
            if ([name isEqual:@"UIInterfaceOrientationPortrait"]) {
                mask |= UIInterfaceOrientationMaskPortrait;
            } else if ([name isEqual:@"UIInterfaceOrientationPortraitUpsideDown"]) {
                mask |= UIInterfaceOrientationMaskPortraitUpsideDown;
            } else if ([name isEqual:@"UIInterfaceOrientationLandscapeLeft"]) {
                mask |= UIInterfaceOrientationMaskLandscapeLeft;
            } else if ([name isEqual:@"UIInterfaceOrientationLandscapeRight"]) {
                mask |= UIInterfaceOrientationMaskLandscapeRight;
            }
        }
    }
    return mask ? mask : UIInterfaceOrientationMaskAll;
}

static bool
guiInfoStatusBarHidden(void) {
    id hidden = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"UIStatusBarHidden"];
    return [hidden respondsToSelector:@selector(boolValue)] && [hidden boolValue];
}

static CGSize
guiInitialScreenSize(UIInterfaceOrientationMask orientations) {
    if (guiActiveScene) {
        return guiActiveScene.coordinateSpace.bounds.size;
    }
    CGSize size = [UIScreen mainScreen].bounds.size;
    CGFloat shorter = std::min(size.width, size.height);
    CGFloat longer = std::max(size.width, size.height);
    bool portrait = (orientations & (UIInterfaceOrientationMaskPortrait | UIInterfaceOrientationMaskPortraitUpsideDown)) != 0;
    bool landscape = (orientations & UIInterfaceOrientationMaskLandscape) != 0;
    if (landscape && !portrait) {
        return CGSizeMake(longer, shorter);
    }
    if (portrait && !landscape) {
        return CGSizeMake(shorter, longer);
    }
    return size;
}

static void
guiEnsureAppWindow(UIWindowScene* windowScene) {
    if (guiAppWindow || !windowScene) {
        return;
    }
    guiAppWindow = [[UIWindow alloc] initWithWindowScene:windowScene];
    guiAppWindow.backgroundColor = [UIColor blackColor];
    BxGuiSceneDelegate* sceneDelegate = guiActiveSceneDelegate;
    if (sceneDelegate) {
        sceneDelegate.window = guiAppWindow;
    }
}

static void
guiPerformUIKit(dispatch_block_t block) {
    if (guiBrixDepth > 0) {
        dispatch_async(dispatch_get_main_queue(), block);
        return;
    }
    block();
}

static NSMutableArray* guiShownRoots = nil;
static bool guiRootUpdateQueued = false;
static UIViewController* guiRootController(id host);

static void
guiUpdateRootNow(void) {
    guiRootUpdateQueued = false;
    if (!guiAppWindow) {
        return;
    }
    UIViewController* target = nil;
    for (id host in guiShownRoots.reverseObjectEnumerator) {
        target = guiRootController(host);
        if (target) {
            break;
        }
    }
    if (!target) {
        guiAppWindow.hidden = YES;
        return;
    }
    if (guiAppWindow.rootViewController != target) {
        guiAppWindow.rootViewController = target;
    }
    if (guiAppWindow.hidden || !guiAppWindow.keyWindow) {
        [guiAppWindow makeKeyAndVisible];
    }
}

static void
guiScheduleRootUpdate(void) {
    if (guiRootUpdateQueued) {
        return;
    }
    guiRootUpdateQueued = true;
    guiPerformUIKit(^{
        guiUpdateRootNow();
    });
}

static void
guiShowRoot(id host) {
    if (!guiShownRoots) {
        guiShownRoots = [NSMutableArray array];
    }
    [guiShownRoots removeObjectIdenticalTo:host];
    [guiShownRoots addObject:host];
    guiScheduleRootUpdate();
}

static void
guiHideRoot(id host) {
    if (![guiShownRoots containsObject:host]) {
        return;
    }
    [guiShownRoots removeObjectIdenticalTo:host];
    guiScheduleRootUpdate();
}

static void
guiPresentScreen(BxGuiWindowHost* screen) {
    guiShowRoot(screen);
}

static void
guiDismissScreen(BxGuiWindowHost* screen) {
    guiHideRoot(screen);
}

@interface BxGuiKeyboardTrackerView : UIView

@property(nonatomic, weak) BxGuiWindowHost* guiWindow;

@end

@implementation BxGuiKeyboardTrackerView

- (void)layoutSubviews {
    [super layoutSubviews];
    [self.guiWindow wakeFrame];
}

@end

@implementation BxGuiWindowHost

- (BxGuiRootView*)makeRootView {
    BxGuiRootView* view = [[BxGuiRootView alloc] initWithFrame:guiAppWindow ? guiAppWindow.bounds : CGRectZero];
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    view.guiWindow = self;
    view.multipleTouchEnabled = YES;
    view.backgroundColor = [UIColor blackColor];
    [view.layer insertSublayer:metalLayer atIndex:0];
    BxGuiKeyboardTrackerView* tracker = [[BxGuiKeyboardTrackerView alloc] initWithFrame:CGRectZero];
    tracker.guiWindow = self;
    tracker.userInteractionEnabled = NO;
    tracker.opaque = NO;
    tracker.backgroundColor = nil;
    tracker.isAccessibilityElement = NO;
    tracker.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:tracker];
    [self installRootGestures:view];
    UIKeyboardLayoutGuide* guide = view.keyboardLayoutGuide;
    guide.usesBottomSafeArea = NO;
    [NSLayoutConstraint activateConstraints:@[
        [tracker.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
        [tracker.trailingAnchor constraintEqualToAnchor:view.trailingAnchor],
        [tracker.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [tracker.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
    ]];
    keyboardTracker = tracker;
    rootView = view;
    return view;
}

- (void)keyboardWillChangeFrame:(NSNotification*)notification {
    NSNumber* duration = notification.userInfo[UIKeyboardAnimationDurationUserInfoKey];
    CFTimeInterval until = CACurrentMediaTime() + std::max(0.0, duration.doubleValue) + 0.1;
    keyboardAnimatingUntil = std::max(keyboardAnimatingUntil, until);
    [self wakeFrame];
}

- (void)keyboardDidChangeFrame:(NSNotification*)notification {
    [self wakeFrame];
}

- (bool)isKeyboardAnimating {
    if (closed) {
        return false;
    }
    if (CACurrentMediaTime() < keyboardAnimatingUntil) {
        return true;
    }
    CALayer* layer = keyboardTracker.layer;
    CALayer* presented = layer.presentationLayer;
    return layer && (layer.animationKeys.count > 0 || (presented && !CGRectEqualToRect(presented.frame, layer.frame)));
}

- (double)keyboardInset {
    if (closed || !rootView || !rootView.window || !keyboardTracker) {
        return 0;
    }
    CALayer* layer = keyboardTracker.layer;
    if (layer.bounds.size.width <= 0) {
        return 0;
    }
    CALayer* presented = layer.animationKeys.count > 0 ? layer.presentationLayer : nil;
    CALayer* current = presented ?: layer;
    double height = rootView.bounds.size.height;
    double top = CGRectGetMinY(current.frame);
    return std::max(0.0, std::min(height, height - top));
}

- (void)attachToScene:(UIWindowScene*)windowScene {
    if (controller || closed || !windowScene) {
        return;
    }
    guiEnsureAppWindow(windowScene);
    BxGuiScreenViewController* screenController = [[BxGuiScreenViewController alloc] init];
    screenController.screen = self;
    screenController.extendedLayoutIncludesOpaqueBars = YES;
    controller = screenController;
    [screenController loadViewIfNeeded];
    guiAttachEarlyBoxHosts(self);
    [self applyScreenItems];
    if (shown) {
        guiPresentScreen(self);
    }
    [self viewDidLayout];
}

- (void)detachFromScreen {
    if (!controller) {
        return;
    }
    guiDismissScreen(self);
    [self abandonSheet];
    controller.navigationItem.leftBarButtonItems = nil;
    controller.navigationItem.rightBarButtonItems = nil;
    installedLeadingBarItems = nil;
    installedTrailingBarItems = nil;
    installedLeadingEntries = nil;
    installedTrailingEntries = nil;
    guiReleaseCoverLayer(self);
    rootView.guiWindow = nil;
    keyboardTracker = nil;
    rootPan = nil;
    rootPinch = nil;
    touchClaims.clear();
    pendingTouchClaims.clear();
    [metalLayer removeFromSuperlayer];
    controller.screen = nil;
    controller = nil;
    rootView = nil;
}

- (void)dispatchWindowEventKind:(uint32_t)kind {
    if (!eventCallback || closed) {
        return;
    }
    BxGuiWindowEventCallbackRecord* record =
        new BxGuiWindowEventCallbackRecord(self, eventCallback, eventContext, kind);
    if (!brixScheduleMainTaskFromNative(guiRunWindowEventCallback, record)) {
        delete record;
    }
}

- (void)viewDidLayout {
    if (closed || !rootView) {
        return;
    }
    CGRect bounds = [self canvasBounds];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    metalLayer.frame = bounds;
    [CATransaction commit];

    CGFloat screenScale = guiCurrentScreen(self).scale;
    if (screenScale > 0 && screenScale != scale) {
        scale = screenScale;
        guiScheduleActionCallback(backingScaleCallback, backingScaleContext);
    }
    bool resized = bounds.size.width > 0 && bounds.size.height > 0 &&
        (bounds.size.width != contentWidth || bounds.size.height != contentHeight);
    if (resized) {
        contentWidth = bounds.size.width;
        contentHeight = bounds.size.height;
    }
    guiAlignCoverLayer(self);
    [self safeAreaDidChange];
    if (resized) {
        guiScheduleSizeCallback(self);
    }
}

- (void)safeAreaDidChange {
    if (closed || !rootView) {
        return;
    }
    UIEdgeInsets insets = rootView.safeAreaInsets;
    if (hidesTabBar && !sheetPresented && rootView.window) {
        UINavigationController* nav = controller.navigationController;
        if (nav && nav.tabBarController && nav.toolbarHidden && nav.viewControllers.firstObject != controller) {
            UIEdgeInsets windowInsets = rootView.window.safeAreaInsets;
            if (insets.bottom > windowInsets.bottom) {
                insets.bottom = windowInsets.bottom;
            }
        }
    }
    insets.bottom += sheetHiddenHeight;
    if (UIEdgeInsetsEqualToEdgeInsets(insets, safeInsets)) {
        return;
    }
    safeInsets = insets;
    [self dispatchWindowEventKind:18];
}

- (void)wakeFrame {
    if (closed || !wakeCallback) {
        return;
    }
    if (renderScheduled) {
        if (renderNotBeforeNanoseconds) {
            renderNotBeforeNanoseconds = 0;
            guiFrameSchedulerRequest(self);
        }
        return;
    }
    [self requestRenderFrameWithCallback:wakeCallback context:wakeContext notBefore:0];
}

- (void)beginFrameUpdate {
    if (closed || frameUpdateOpen) {
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    frameUpdateOpen = true;
    metalLayer.presentsWithTransaction = couplesPresentation || !(shown || appeared);
}

- (void)couplePresentation {
    if (frameUpdateOpen && !metalLayer.presentsWithTransaction) {
        metalLayer.presentsWithTransaction = YES;
    }
}

- (void)finishFrameUpdate {
    if (!frameUpdateOpen) {
        return;
    }
    frameUpdateOpen = false;
    [CATransaction commit];
}

- (void)requestRenderFrameWithCallback:(BxGuiActionCallback)callback
                               context:(void*)context
                             notBefore:(uint64_t)notBeforeNanoseconds {
    if (closed) {
        return;
    }
    renderCallback = callback;
    renderContext = context;
    guiReplaceRoot(&renderContextRoot, context);
    if (wakeCallback != callback || wakeContext != context) {
        wakeCallback = callback;
        wakeContext = context;
        guiReplaceRoot(&wakeContextRoot, context);
    }
    renderScheduled = true;
    renderNotBeforeNanoseconds = notBeforeNanoseconds;
    guiFrameSchedulerRequest(self);
}

- (void)cancelRenderFrame {
    renderScheduled = false;
    renderCallback = nullptr;
    renderContext = nullptr;
    guiReplaceRoot(&renderContextRoot, nullptr);
    guiFrameSchedulerCancel(self);
}

- (void)enqueueScheduledFrameWithIdleDeadline:(uint64_t)idleDeadlineNanoseconds {
    BxGuiActionCallback callback = renderScheduled && !closed ? renderCallback : nullptr;
    void* context = renderContext;
    void* root = renderContextRoot;
    renderScheduled = false;
    renderCallback = nullptr;
    renderContext = nullptr;
    renderContextRoot = nullptr;

    if (callback) {
        BxGuiRenderFrameCallbackRecord* record =
            new BxGuiRenderFrameCallbackRecord(self, callback, context, idleDeadlineNanoseconds);
        if (!brixScheduleMainTaskFromNative(guiRunRenderFrameCallback, record)) {
            delete record;
        }
    }
    if (root) {
        brixRemoveRoot(root);
    }
}

- (void)dispatchPointerKind:(uint32_t)kind
                      touch:(UITouch*)touch
                      point:(CGPoint)point
                     deltaX:(double)deltaX
                     deltaY:(double)deltaY
                    buttons:(uint64_t)buttons {
    if (!pointerCallback || closed) {
        return;
    }
    uint32_t deviceKind = touch.type == UITouchTypePencil
        ? 1
        : touch.type == UITouchTypeDirect
            ? 4
            : 0;
    guiSchedulePointerCallback(
        inputStreamState,
        reinterpret_cast<uintptr_t>(self),
        pointerCallback,
        pointerContext,
        kind,
        primaryTouchId,
        deviceKind,
        buttons,
        point.x,
        point.y,
        deltaX,
        deltaY,
        touch.timestamp,
        kind == 1 || kind == 2 ? static_cast<uint32_t>(touch.tapCount) : 0
    );
}

- (void)dispatchTouches:(NSSet<UITouch*>*)touches phase:(uint32_t)phase {
    std::vector<BxGuiTouchRecord> records;
    records.reserve(touches.count);
    for (UITouch* touch in touches) {
        auto found = touchIds.find((__bridge void*)touch);
        uint64_t touchId = found == touchIds.end() ? 0 : found->second;
        if (!touchId) {
            touchId = ++nextTouchId;
            touchIds[(__bridge void*)touch] = touchId;
        }
        if (phase >= 2) {
            touchIds.erase((__bridge void*)touch);
        }
        CGPoint point = [touch locationInView:rootView];
        records.push_back({
            phase,
            touchId,
            point.x,
            point.y,
            touch.timestamp,
            static_cast<uint32_t>(touch.tapCount),
            touch.majorRadius
        });
    }
    if (closed) {
        return;
    }
    guiScheduleTouchCallback(inputStreamState, touchCallback, touchContext, std::move(records));
}

- (void)dragPrimaryTouch {
    CGPoint point = [primaryTouch locationInView:rootView];
    double deltaX = point.x - primaryTouchPoint.x;
    double deltaY = point.y - primaryTouchPoint.y;
    if (deltaX == 0 && deltaY == 0) {
        return;
    }
    primaryTouchPoint = point;
    [self dispatchPointerKind:3 touch:primaryTouch point:point deltaX:deltaX deltaY:deltaY buttons:1];
}

- (void)cancelPrimaryTouch {
    UITouch* touch = primaryTouch;
    [self dispatchPointerKind:8 touch:touch point:primaryTouchPoint deltaX:0 deltaY:0 buttons:0];
    [self dispatchPointerKind:5 touch:touch point:primaryTouchPoint deltaX:0 deltaY:0 buttons:0];
    primaryTouch = nil;
}

- (void)touchesBegan:(NSSet<UITouch*>*)touches {
    bool startsAlone = touchIds.empty() && touches.count == 1;
    if (primaryTouch) {
        [self cancelPrimaryTouch];
    }
    [self dispatchTouches:touches phase:0];
    if (!startsAlone) {
        return;
    }
    UITouch* touch = [touches anyObject];
    CGPoint point = [touch locationInView:rootView];
    primaryTouch = touch;
    primaryTouchPoint = point;
    primaryTouchId = touchIds[(__bridge void*)touch];
    [self dispatchPointerKind:0 touch:touch point:point deltaX:0 deltaY:0 buttons:0];
    [self dispatchPointerKind:1 touch:touch point:point deltaX:0 deltaY:0 buttons:1];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches {
    [self dispatchTouches:touches phase:1];
    if (primaryTouch && [touches containsObject:primaryTouch]) {
        [self dragPrimaryTouch];
    }
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches {
    bool endsPrimary = primaryTouch && [touches containsObject:primaryTouch];
    if (endsPrimary) {
        [self dragPrimaryTouch];
    }
    [self dispatchTouches:touches phase:2];
    if (!endsPrimary) {
        return;
    }
    UITouch* touch = primaryTouch;
    [self dispatchPointerKind:2 touch:touch point:primaryTouchPoint deltaX:0 deltaY:0 buttons:0];
    [self dispatchPointerKind:5 touch:touch point:primaryTouchPoint deltaX:0 deltaY:0 buttons:0];
    primaryTouch = nil;
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches {
    bool cancelsPrimary = primaryTouch && [touches containsObject:primaryTouch];
    [self dispatchTouches:touches phase:3];
    if (cancelsPrimary) {
        [self cancelPrimaryTouch];
    }
}

- (void)dealloc {
    [self detachFromScreen];
}

@end

// **********************************************************************************************

@interface BxGuiAppHost : NSObject
@end

@implementation BxGuiAppHost
@end

@implementation BxGuiSceneDelegate

- (void)scene:(UIScene*)scene
    willConnectToSession:(UISceneSession*)session
                 options:(UISceneConnectionOptions*)connectionOptions {
    if (![scene isKindOfClass:[UIWindowScene class]]) {
        return;
    }
    UIWindowScene* windowScene = (UIWindowScene*)scene;
    guiActiveScene = windowScene;
    guiActiveSceneDelegate = self;
    guiAppInBackground = scene.activationState == UISceneActivationStateBackground;
    guiAppVisibility.store(BxGuiPresentationUnoccluded);
    guiApplyKeepsDisplayAwake();
    guiEnsureAppWindow(windowScene);
    std::vector<BxGuiWindowHost*> windows = guiWindows;
    for (BxGuiWindowHost* guiWindow : windows) {
        [guiWindow attachToScene:windowScene];
    }
    guiAttachContainers();
    guiUpdateRootNow();
    guiFrameSchedulerResume();
    guiScheduleOpenURLs(connectionOptions.URLContexts);
    dispatch_async(dispatch_get_main_queue(), ^{
        guiPresentWaitingSheets();
    });
}

- (void)scene:(UIScene*)scene openURLContexts:(NSSet<UIOpenURLContext*>*)contexts {
    guiScheduleOpenURLs(contexts);
}

- (void)sceneDidDisconnect:(UIScene*)scene {
    if (scene != guiActiveScene) {
        return;
    }
    std::vector<BxGuiWindowHost*> windows = guiWindows;
    for (BxGuiWindowHost* guiWindow : windows) {
        [guiWindow detachFromScreen];
    }
    guiDetachContainers();
    guiActiveScene = nil;
    guiFrameSchedulerStop();
    if (guiActiveSceneDelegate == self) {
        guiActiveSceneDelegate = nil;
    }
    guiAppWindow.hidden = YES;
    guiAppWindow = nil;
    self.window = nil;
}

- (void)sceneDidBecomeActive:(UIScene*)scene {
    guiAppVisibility.store(BxGuiPresentationUnoccluded);
    guiApplyKeepsDisplayAwake();
    std::vector<BxGuiWindowHost*> windows = guiWindows;
    for (BxGuiWindowHost* guiWindow : windows) {
        if (guiWindow->shown || guiWindow->appeared) {
            [guiWindow dispatchWindowEventKind:9];
        }
    }
    guiFrameSchedulerResume();
}

- (void)sceneWillResignActive:(UIScene*)scene {
    guiAppVisibility.store(BxGuiPresentationOccluded);
}

- (void)sceneWillEnterForeground:(UIScene*)scene {
    guiAppVisibility.store(BxGuiPresentationOccluded);
    guiFrameSchedulerResume();
    if (guiAppInBackground) {
        guiAppInBackground = false;
        if (guiAppForegroundCallback) {
            guiScheduleActionCallback(guiAppForegroundCallback, guiAppForegroundContext);
        }
    }
}

- (void)sceneDidEnterBackground:(UIScene*)scene {
    guiAppVisibility.store(BxGuiPresentationHidden);
    guiAppInBackground = true;
    guiScheduleBackgroundCallback([UIApplication sharedApplication]);
}

@end

@interface BxGuiAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation BxGuiAppDelegate

- (BOOL)application:(UIApplication*)application didFinishLaunchingWithOptions:(NSDictionary*)options {
    guiAppLaunched = true;
    guiApplyKeepsDisplayAwake();
    brixNotificationsListen();
    return YES;
}

- (UISceneConfiguration*)application:(UIApplication*)application
    configurationForConnectingSceneSession:(UISceneSession*)connectingSceneSession
                                   options:(UISceneConnectionOptions*)options {
    UISceneConfiguration* configuration =
        [[UISceneConfiguration alloc] initWithName:@"Default Configuration"
                                       sessionRole:connectingSceneSession.role];
    configuration.delegateClass = [BxGuiSceneDelegate class];
    return configuration;
}

- (void)applicationWillTerminate:(UIApplication*)application {
    if (guiAppQuitCallback) {
        guiScheduleActionCallback(guiAppQuitCallback, guiAppQuitContext);
    }
}

@end

// **********************************************************************************************

static const size_t kGuiMainQueueTaskBudget = 64;
static const uint64_t kGuiMainQueueNanosecondBudget = 2000000ull;
static const uint64_t kGuiIdleCollectNanoseconds = 1000000ull;
static const uint64_t kGuiIdleCollectQuietNanoseconds = 100000000ull;
static const uint64_t kGuiIdleCollectIntervalNanoseconds = 20000000ull;
static const uint64_t kGuiIdleReleaseQuietNanoseconds = 5000000000ull;
static std::mutex guiMainQueueSourceMutex;
static CFRunLoopSourceRef guiMainQueueSource = nullptr;
static CFRunLoopRef guiMainQueueRunLoop = nullptr;
static std::atomic_bool guiMainQueueStopRequested(false);

static void
guiMainQueueWake(void*) {
    CFRunLoopSourceRef source = nullptr;
    CFRunLoopRef runLoop = nullptr;
    {
        std::lock_guard<std::mutex> lock(guiMainQueueSourceMutex);
        if (guiMainQueueSource) {
            source = (CFRunLoopSourceRef)CFRetain(guiMainQueueSource);
        }
        if (guiMainQueueRunLoop) {
            runLoop = (CFRunLoopRef)CFRetain(guiMainQueueRunLoop);
        }
    }
    if (source && runLoop) {
        CFRunLoopSourceSignal(source);
        CFRunLoopWakeUp(runLoop);
    }
    if (source) {
        CFRelease(source);
    }
    if (runLoop) {
        CFRelease(runLoop);
    }
}

static void
guiMainQueueRequestStop(void) {
    guiMainQueueStopRequested.store(true, std::memory_order_release);
    guiMainQueueWake(nullptr);
}

static uint64_t guiMainActivityCount = 0;
static uint64_t guiMainActivityNanoseconds = 0;
static uint64_t guiIdleCollectArmedCount = 0;
static bool guiIdleCollectScheduled = false;
static bool guiIdleReleaseScheduled = false;

static void
guiMainNoteActivity(void) {
    ++guiMainActivityCount;
    guiMainActivityNanoseconds = brixMonotonicTimeNanoseconds();
}

static void
guiMainQueueScheduleIdleRelease(uint64_t delayNanoseconds) {
    if (guiIdleReleaseScheduled) {
        return;
    }
    guiIdleReleaseScheduled = true;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(delayNanoseconds)),
        dispatch_get_main_queue(),
        ^{
            guiIdleReleaseScheduled = false;
            if (guiMainQueueStopRequested.load(std::memory_order_acquire) ||
                    brixProcessTerminationRequested()) {
                return;
            }
            uint64_t quiet = brixMonotonicTimeNanoseconds() - guiMainActivityNanoseconds;
            if (quiet < kGuiIdleReleaseQuietNanoseconds) {
                guiMainQueueScheduleIdleRelease(kGuiIdleReleaseQuietNanoseconds - quiet);
                return;
            }
            brixGuiMetalReleaseIdle();
        });
}

static void
guiMainQueueScheduleIdleCollect(uint64_t delayNanoseconds) {
    if (guiIdleCollectScheduled) {
        return;
    }
    guiIdleCollectScheduled = true;
    guiIdleCollectArmedCount = guiMainActivityCount;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(delayNanoseconds)),
        dispatch_get_main_queue(),
        ^{
            guiIdleCollectScheduled = false;
            if (guiMainQueueStopRequested.load(std::memory_order_acquire) ||
                    brixProcessTerminationRequested()) {
                return;
            }
            if (guiMainActivityCount != guiIdleCollectArmedCount) {
                guiMainQueueScheduleIdleCollect(kGuiIdleCollectQuietNanoseconds);
                return;
            }
            if (brixGCRuntimeIdleCollect(kGuiIdleCollectNanoseconds)) {
                guiMainQueueScheduleIdleCollect(kGuiIdleCollectIntervalNanoseconds);
            }
            guiMainQueueScheduleIdleRelease(kGuiIdleReleaseQuietNanoseconds);
        });
}

static std::atomic<bool> guiMainQueueHeadless{false};

static void
guiMainQueueSourcePerform(void*) {
    guiMainNoteActivity();
    uint64_t now = brixMonotonicTimeNanoseconds();
    ++guiBrixDepth;
    uint32_t result = brixDrainMainTaskQueue(kGuiMainQueueTaskBudget, now + kGuiMainQueueNanosecondBudget);
    --guiBrixDepth;
    if (guiMainQueueStopRequested.load(std::memory_order_acquire) ||
        brixProcessTerminationRequested()) {
        if (guiMainQueueHeadless.load(std::memory_order_acquire)) {
            CFRunLoopStop(CFRunLoopGetMain());
            return;
        }
        std::exit(brixGetProcessExitCode());
    }
    if (result == 0) {
        guiMainQueueScheduleIdleCollect(kGuiIdleCollectQuietNanoseconds);
    }
    if (result == 1) {
        guiMainQueueWake(nullptr);
    }
}

static void
guiMainQueueRunHost(void*) {
    guiMainQueueStopRequested.store(false, std::memory_order_release);
    CFRunLoopSourceContext context = {};
    context.perform = guiMainQueueSourcePerform;
    CFRunLoopSourceRef source = CFRunLoopSourceCreate(nullptr, 0, &context);
    CFRunLoopRef runLoop = CFRunLoopGetMain();
    {
        std::lock_guard<std::mutex> lock(guiMainQueueSourceMutex);
        guiMainQueueSource = source;
        guiMainQueueRunLoop = (CFRunLoopRef)CFRetain(runLoop);
    }
    CFRunLoopAddSource(runLoop, source, kCFRunLoopCommonModes);
    guiMainQueueWake(nullptr);
    @autoreleasepool {
        UIApplicationMain(
            *_NSGetArgc(), *_NSGetArgv(), nil, NSStringFromClass([BxGuiAppDelegate class]));
    }
}

// **********************************************************************************************

static UIUpdateLink* guiUpdateLink = nil;
static __weak UIWindowScene* guiUpdateLinkScene = nil;
static NSTimeInterval guiLastUpdateModelTime = 0;
static std::vector<BxGuiWindowHost*> guiFramePendingWindows;
static mach_timebase_info_data_t guiMachTimebase = {0, 0};
static const uint64_t kGuiLongestFrameNanoseconds = 42000000ull;
static const uint64_t kGuiContinuousLingerNanoseconds = 100000000ull;
static uint64_t guiContinuousUntilNanoseconds = 0;

static uint64_t
guiMachTimeToNanoseconds(uint64_t machTime) {
    if (!guiMachTimebase.denom) {
        mach_timebase_info(&guiMachTimebase);
    }
    return static_cast<uint64_t>(
        (static_cast<__uint128_t>(machTime) * guiMachTimebase.numer) / guiMachTimebase.denom);
}

static uint64_t
guiMediaTimeToContinuousNanoseconds(CFTimeInterval seconds) {
    uint64_t absolute = mach_absolute_time();
    uint64_t continuous = mach_continuous_time();
    return static_cast<uint64_t>(seconds * 1e9) + guiMachTimeToNanoseconds(continuous - absolute);
}

static uint64_t
guiNominalFrameNanoseconds(void) {
    NSInteger maximum = guiCurrentScreen(nil).maximumFramesPerSecond;
    return 1000000000ull / static_cast<uint64_t>(maximum > 0 ? maximum : 60);
}

static BxGuiFrameTiming
guiUpdateFrameTiming(UIUpdateInfo* info) {
    NSTimeInterval model = info.modelTime;
    uint64_t nominal = guiNominalFrameNanoseconds();
    uint64_t interval = nominal;
    if (guiLastUpdateModelTime > 0 && model > guiLastUpdateModelTime) {
        uint64_t measured = static_cast<uint64_t>((model - guiLastUpdateModelTime) * 1e9);
        if (measured >= nominal / 2 && measured <= kGuiLongestFrameNanoseconds) {
            interval = measured;
        }
    }
    guiLastUpdateModelTime = model;
    BxGuiFrameTiming timing = {};
    timing.outputTimeNanoseconds = guiMediaTimeToContinuousNanoseconds(model);
    timing.targetTimeNanoseconds = timing.outputTimeNanoseconds + interval;
    timing.refreshIntervalNanoseconds = interval;
    timing.eventTimeSeconds = model;
    return timing;
}

static void
guiFrameSchedulerSync(void) {
    UIUpdateLink* link = guiUpdateLink;
    if (!link) {
        return;
    }
    bool hidden = guiAppVisibility.load() == BxGuiPresentationHidden;
    uint64_t now = brixMonotonicTimeNanoseconds();
    if (!guiFramePendingWindows.empty() && !hidden) {
        guiContinuousUntilNanoseconds = now + kGuiContinuousLingerNanoseconds;
    }
    bool continuous = !hidden && now < guiContinuousUntilNanoseconds;
    if (link.requiresContinuousUpdates == continuous) {
        return;
    }
    link.requiresContinuousUpdates = continuous;
    if (continuous) {
        float maximum = static_cast<float>(guiCurrentScreen(nil).maximumFramesPerSecond);
        link.preferredFrameRateRange = CAFrameRateRangeMake(maximum, maximum, maximum);
    } else {
        link.preferredFrameRateRange = CAFrameRateRangeDefault;
    }
}

static void
guiUpdateLinkFired(UIUpdateInfo* info) {
    if (guiBrixDepth > 0 || guiAppVisibility.load() == BxGuiPresentationHidden) {
        guiFrameSchedulerSync();
        return;
    }
    BxGuiFrameTiming timing = guiUpdateFrameTiming(info);
    uint64_t deadline = guiMediaTimeToContinuousNanoseconds(info.completionDeadlineTime);
    ++guiBrixDepth;
    uint32_t drained = brixDrainMainTaskQueue(kGuiMainQueueTaskBudget, deadline);
    --guiBrixDepth;
    if (drained == 1) {
        guiMainQueueWake(nullptr);
    }
    if (guiFramePendingWindows.empty()) {
        guiFrameSchedulerSync();
        return;
    }
    guiMainNoteActivity();
    std::vector<BxGuiWindowHost*> windows;
    auto fired = std::stable_partition(
        guiFramePendingWindows.begin(), guiFramePendingWindows.end(), [&timing](BxGuiWindowHost* guiWindow) {
            return guiWindow->renderNotBeforeNanoseconds > timing.targetTimeNanoseconds;
        });
    windows.assign(fired, guiFramePendingWindows.end());
    guiFramePendingWindows.erase(fired, guiFramePendingWindows.end());
    for (BxGuiWindowHost* guiWindow : windows) {
        [guiWindow renderFrameWithTiming:timing deadline:deadline];
    }
    guiFrameSchedulerSync();
}

static UIUpdateLink*
guiEnsureUpdateLink(void) {
    UIWindowScene* scene = guiActiveScene;
    if (guiUpdateLink && guiUpdateLinkScene == scene) {
        return guiUpdateLink;
    }
    if (guiUpdateLink) {
        guiUpdateLink.enabled = NO;
        guiUpdateLink = nil;
    }
    if (!scene) {
        return nil;
    }
    UIUpdateLink* link = [UIUpdateLink updateLinkForWindowScene:scene];
    void (^handler)(UIUpdateLink*, UIUpdateInfo*) = ^(UIUpdateLink*, UIUpdateInfo* info) {
        guiUpdateLinkFired(info);
    };
    [link addActionToPhase:UIUpdateActionPhase.beforeCATransactionCommit handler:handler];
    [link addActionToPhase:UIUpdateActionPhase.beforeLowLatencyCATransactionCommit handler:handler];
    link.wantsLowLatencyEventDispatch = YES;
    link.requiresContinuousUpdates = NO;
    link.enabled = YES;
    guiUpdateLink = link;
    guiUpdateLinkScene = scene;
    guiLastUpdateModelTime = 0;
    return link;
}

static void
guiFrameSchedulerStop(void) {
    if (guiUpdateLink) {
        guiUpdateLink.enabled = NO;
        guiUpdateLink = nil;
    }
    guiUpdateLinkScene = nil;
}

static void
guiFrameSchedulerRequest(BxGuiWindowHost* guiWindow) {
    if (guiWindowSuspended(guiWindow)) {
        return;
    }
    if (std::find(guiFramePendingWindows.begin(), guiFramePendingWindows.end(), guiWindow) ==
        guiFramePendingWindows.end()) {
        guiFramePendingWindows.push_back(guiWindow);
    }
    guiEnsureUpdateLink();
    guiFrameSchedulerSync();
}

static void
guiFrameSchedulerResume(void) {
    guiEnsureUpdateLink();
    guiFrameSchedulerSync();
}

static void
guiFrameSchedulerCancel(BxGuiWindowHost* guiWindow) {
    auto found = std::find(guiFramePendingWindows.begin(), guiFramePendingWindows.end(), guiWindow);
    if (found != guiFramePendingWindows.end()) {
        guiFramePendingWindows.erase(found);
    }
    guiFrameSchedulerSync();
}

// **********************************************************************************************

enum : uint32_t {
    kGuiWindowEventUnoccluded = 9,
};

enum : uint32_t {
    kGuiScreenEventAppeared = 0,
    kGuiScreenEventDisappeared = 1,
    kGuiScreenEventPopped = 2,
    kGuiScreenEventSheetDismissed = 3,
    kGuiScreenEventBarItem = 4,
};

enum : uint32_t {
    kGuiContainerEventSettled = 0,
    kGuiContainerEventSelected = 1,
};

enum : uint32_t {
    kGuiSheetDetentMedium = 1,
    kGuiSheetDetentLarge = 2,
};

static const uint64_t kGuiAppearingFrameNanoseconds = 16000000ull;
static const uint64_t kGuiTransitionFrameNanoseconds = 50000000ull;

static bool
guiWindowSuspended(BxGuiWindowHost* guiWindow) {
    return !guiWindow->appeared && !guiWindow->warming;
}

static bool
guiScreenKeepsWarm(BxGuiWindowHost* screen) {
    UIViewController* screenController = screen->controller;
    UINavigationController* navigation = screenController.navigationController;
    NSArray<UIViewController*>* stack = navigation.viewControllers;
    if (!navigation || stack.count < 2 || stack[stack.count - 2] != screenController) {
        return false;
    }
    UIViewController* top = stack.lastObject;
    if (![top isKindOfClass:[BxGuiScreenViewController class]]) {
        return navigation.viewIfLoaded.window != nil;
    }
    BxGuiWindowHost* topScreen = static_cast<BxGuiScreenViewController*>(top).screen;
    return topScreen && topScreen->appeared;
}

static void
guiSettleScreenPresentations(void) {
    std::vector<BxGuiWindowHost*> windows = guiWindows;
    for (BxGuiWindowHost* screen : windows) {
        if (screen->closed || !screen->controller || screen->appeared) {
            continue;
        }
        if (guiScreenKeepsWarm(screen)) {
            [screen warmPresentation];
        } else {
            [screen trimPresentation];
        }
    }
}

static void
guiApplyTabItem(UIViewController* controller, NSString* title, NSString* symbol) {
    if (!controller) {
        return;
    }
    UITabBarItem* item = controller.tabBarItem;
    if (title) {
        item.title = title;
    }
    item.image = symbol.length ? [UIImage systemImageNamed:symbol] : nil;
}

static UIViewController*
guiTopPresenter(void) {
    UIViewController* presenter = guiAppWindow.rootViewController;
    while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed) {
        presenter = presenter.presentedViewController;
    }
    return presenter;
}

static NSMutableArray<BxGuiWindowHost*>* guiWaitingSheets = nil;

static void
guiPresentWaitingSheets(void) {
    NSArray<BxGuiWindowHost*>* sheets = guiWaitingSheets;
    guiWaitingSheets = nil;
    for (BxGuiWindowHost* sheet in sheets) {
        [sheet presentWaitingSheet];
    }
}

static void
guiDismissSheetController(UIViewController* sheetController) {
    UIViewController* presenter = sheetController.presentingViewController;
    if (!presenter || sheetController.isBeingDismissed) {
        return;
    }
    NSMutableArray<BxGuiWindowHost*>* sheets = [NSMutableArray array];
    for (UIViewController* shown = sheetController; shown; shown = shown.presentedViewController) {
        if ([shown isKindOfClass:[BxGuiScreenViewController class]]) {
            BxGuiWindowHost* sheet = static_cast<BxGuiScreenViewController*>(shown).screen;
            if (sheet) {
                [sheets addObject:sheet];
            }
        }
    }
    [presenter dismissViewControllerAnimated:YES completion:^{
        for (BxGuiWindowHost* sheet in sheets.reverseObjectEnumerator) {
            [sheet finishSheetWithReason:0];
        }
    }];
}

@implementation BxGuiWindowHost (BxGuiScreenNavigation)

- (CGRect)canvasBounds {
    CGRect bounds = rootView.bounds;
    CGFloat height = bounds.size.height;
    if (sheetPresented) {
        sheetMaximumHeight = std::max(sheetMaximumHeight, height);
        height = sheetMaximumHeight;
    }
    sheetHiddenHeight = std::max<CGFloat>(0, height - bounds.size.height);
    return CGRectMake(bounds.origin.x, bounds.origin.y, bounds.size.width, height);
}

- (void)applyScreenItems {
    UIViewController* screenController = controller;
    if (!screenController) {
        return;
    }
    if (screenTitle && ![screenController.title isEqualToString:screenTitle]) {
        screenController.title = screenTitle;
    }
    if (screenController.hidesBottomBarWhenPushed != hidesTabBar) {
        screenController.hidesBottomBarWhenPushed = hidesTabBar;
    }
    guiApplyTabItem(screenController, screenTitle, tabSymbol);
    [self applyBarItems];
}

- (void)dispatchScreenEvent:(uint32_t)kind value:(uint64_t)value {
    if (closed) {
        return;
    }
    guiDispatchEvent(screenCallback, screenContext, kind, value);
}

- (void)trimPresentation {
    if (presentationTrimmed || closed || guiBrixDepth > 0) {
        return;
    }
    warming = false;
    presentationTrimmed = brixGuiMetalTrimPresentation((__bridge void*)self);
}

- (void)restorePresentation {
    if (!presentationTrimmed) {
        return;
    }
    presentationTrimmed = false;
    brixGuiMetalRestorePresentation((__bridge void*)self);
    [self dispatchWindowEventKind:kGuiWindowEventUnoccluded];
}

- (void)warmPresentation {
    if (!presentationTrimmed || closed) {
        return;
    }
    warming = true;
    [self restorePresentation];
}

- (void)screenWillAppear {
    if (closed) {
        return;
    }
    appeared = true;
    warming = false;
    coverLayer.hidden = NO;
    guiAlignCoverLayer(self);
    [self restorePresentation];
    [self safeAreaDidChange];
    if (renderScheduled) {
        guiFrameSchedulerRequest(self);
    }
}

- (bool)runScheduledFrameUntil:(uint64_t)deadlineNanoseconds
                  idleDeadline:(uint64_t)idleDeadlineNanoseconds
                        drains:(bool)drains {
    if (closed || guiBrixDepth > 0) {
        return false;
    }
    ++guiBrixDepth;
    uint32_t drained = drains ? brixDrainMainTaskQueue(kGuiMainQueueTaskBudget, deadlineNanoseconds) : 0;
    bool ran = false;
    if (renderScheduled && renderCallback && !presentationPending && !closed) {
        BxGuiActionCallback callback = renderCallback;
        void* context = renderContext;
        void* root = renderContextRoot;
        renderScheduled = false;
        renderCallback = nullptr;
        renderContext = nullptr;
        renderContextRoot = nullptr;
        guiFrameSchedulerCancel(self);
        uint64_t now = brixMonotonicTimeNanoseconds();
        uint64_t runDeadline = std::max(deadlineNanoseconds, now + guiNominalFrameNanoseconds());
        BxGuiRenderFrameCallbackRecord* record =
            new BxGuiRenderFrameCallbackRecord(self, callback, context, idleDeadlineNanoseconds);
        if (brixRunMainTaskFromNativeUntilDeadline(guiRunRenderFrameCallback, record, runDeadline) ==
                BxMainTaskDeadlineFailed &&
            !brixScheduleMainTaskFromNative(guiRunRenderFrameCallback, record)) {
            delete record;
        }
        if (root) {
            brixRemoveRoot(root);
        }
        ran = true;
    }
    --guiBrixDepth;
    if (drained == 1) {
        guiMainQueueWake(nullptr);
    }
    return ran;
}

- (void)renderFrameWithTiming:(BxGuiFrameTiming)timing deadline:(uint64_t)deadlineNanoseconds {
    lastFrameTargetTimeNanoseconds = timing.targetTimeNanoseconds;
    lastFrameRefreshIntervalNanoseconds = timing.refreshIntervalNanoseconds;
    lastFrameEventTimeSeconds = timing.eventTimeSeconds;
    if (presentationPending && renderScheduled && !closed) {
        presentationHeldFrame = true;
        return;
    }
    if ([self runScheduledFrameUntil:deadlineNanoseconds idleDeadline:deadlineNanoseconds drains:false]) {
        warming = false;
    } else {
        [self enqueueScheduledFrameWithIdleDeadline:timing.outputTimeNanoseconds + timing.refreshIntervalNanoseconds];
    }
    if ([self isKeyboardAnimating]) {
        [self wakeFrame];
    }
}

- (void)renderCoupledFrameWithBudget:(uint64_t)budgetNanoseconds {
    if (closed || !appeared || guiBrixDepth > 0 || guiAppVisibility.load() == BxGuiPresentationHidden) {
        return;
    }
    [rootView layoutIfNeeded];
    uint64_t now = brixMonotonicTimeNanoseconds();
    if (now > lastFrameTargetTimeNanoseconds) {
        lastFrameTargetTimeNanoseconds = now;
    }
    couplesPresentation = true;
    [self runScheduledFrameUntil:now + budgetNanoseconds idleDeadline:0 drains:true];
    couplesPresentation = false;
}

- (void)renderTransitionFrame {
    [UIView performWithoutAnimation:^{
        [self renderCoupledFrameWithBudget:kGuiTransitionFrameNanoseconds];
    }];
}

- (void)renderAppearingFrame {
    [self safeAreaDidChange];
    [self renderCoupledFrameWithBudget:lastFrameRefreshIntervalNanoseconds ? lastFrameRefreshIntervalNanoseconds
                                                                           : kGuiAppearingFrameNanoseconds];
    guiNotePrimaryScrollerChanged(self);
    guiRefreshPrimaryScroller(self);
}

- (void)screenDidAppear {
    [self safeAreaDidChange];
    [self dispatchScreenEvent:kGuiScreenEventAppeared value:0];
    guiResumePendingFocus(self);
}

- (void)screenDidDisappear {
    appeared = false;
    coverLayer.hidden = YES;
    guiFrameSchedulerCancel(self);
    [self dispatchScreenEvent:kGuiScreenEventDisappeared value:0];
    guiSettleScreenPresentations();
}

- (void)presentSheetWithDetents:(uint32_t)detents
                       undimmed:(uint32_t)undimmed
                        grabber:(bool)grabber
                    dismissible:(bool)dismissible {
    if (closed || sheetPresented || waitingSheet) {
        return;
    }
    if (!guiAppWindow) {
        __weak BxGuiWindowHost* weakSelf = self;
        waitingSheet = ^{
            [weakSelf presentSheetWithDetents:detents undimmed:undimmed grabber:grabber dismissible:dismissible];
        };
        guiWaitingSheets = guiWaitingSheets ?: [NSMutableArray array];
        [guiWaitingSheets addObject:self];
        return;
    }
    BxGuiScreenViewController* sheetController = controller;
    UIViewController* presenter = guiTopPresenter();
    if (!sheetController || !presenter || presenter == sheetController || sheetController.parentViewController ||
        sheetController.presentingViewController) {
        [self dispatchScreenEvent:kGuiScreenEventSheetDismissed value:0];
        return;
    }
    bool medium = (detents & kGuiSheetDetentMedium) != 0;
    bool large = (detents & kGuiSheetDetentLarge) != 0 || !medium;
    NSMutableArray<UISheetPresentationControllerDetent*>* list = [NSMutableArray array];
    if (medium && large) {
        __weak BxGuiWindowHost* weakSelf = self;
        [list addObject:[UISheetPresentationControllerDetent
            customDetentWithIdentifier:@"brix.medium"
                              resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            BxGuiWindowHost* host = weakSelf;
            if (host) {
                host->sheetMaximumHeight = context.maximumDetentValue;
            }
            return std::floor(context.maximumDetentValue * 0.5);
        }]];
    } else if (medium) {
        [list addObject:[UISheetPresentationControllerDetent mediumDetent]];
    }
    if (large) {
        [list addObject:[UISheetPresentationControllerDetent largeDetent]];
    }
    sheetController.modalPresentationStyle = UIModalPresentationPageSheet;
    sheetController.modalInPresentation = !dismissible;
    UISheetPresentationController* sheet = sheetController.sheetPresentationController;
    sheet.detents = list;
    if (undimmed & kGuiSheetDetentLarge) {
        sheet.largestUndimmedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
    } else if (undimmed & kGuiSheetDetentMedium) {
        sheet.largestUndimmedDetentIdentifier =
            large ? @"brix.medium" : UISheetPresentationControllerDetentIdentifierMedium;
    } else {
        sheet.largestUndimmedDetentIdentifier = nil;
    }
    sheet.prefersGrabberVisible = grabber;
    sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
    sheet.delegate = self;
    isSheet = true;
    [self applySheetBackground];
    sheetPresented = true;
    sheetMaximumHeight = 0;
    [presenter presentViewController:sheetController animated:YES completion:nil];
}

- (void)applySheetBackground {
    if (!isSheet || !rootView) {
        return;
    }
    if (!showsSheetBackground) {
        rootView.backgroundColor = [UIColor blackColor];
        return;
    }
    UISheetPresentationController* sheet = controller.sheetPresentationController;
    NSString* detent = sheet.selectedDetentIdentifier ?: sheet.detents.firstObject.identifier;
    NSOperatingSystemVersion glassVersion = {26, 0, 0};
    bool showsGlass = ![detent isEqualToString:UISheetPresentationControllerDetentIdentifierLarge] &&
        [[NSProcessInfo processInfo] isOperatingSystemAtLeastVersion:glassVersion];
    rootView.backgroundColor = showsGlass ? [UIColor clearColor] : [UIColor systemGroupedBackgroundColor];
}

- (void)sheetPresentationControllerDidChangeSelectedDetentIdentifier:(UISheetPresentationController*)sheet {
    [UIView animateWithDuration:0.2
                     animations:^{
        [self applySheetBackground];
    }];
}

- (void)presentWaitingSheet {
    dispatch_block_t present = waitingSheet;
    waitingSheet = nil;
    if (present) {
        present();
    }
}

- (void)dismissSheet {
    if (waitingSheet) {
        waitingSheet = nil;
        [guiWaitingSheets removeObjectIdenticalTo:self];
        [self dispatchScreenEvent:kGuiScreenEventSheetDismissed value:0];
    } else if (sheetPresented) {
        guiDismissSheetController(controller);
    }
}

- (void)finishSheetWithReason:(uint32_t)reason {
    if (!sheetPresented) {
        return;
    }
    sheetPresented = false;
    sheetMaximumHeight = 0;
    sheetHiddenHeight = 0;
    [self dispatchScreenEvent:kGuiScreenEventSheetDismissed value:reason];
}

- (void)presentationControllerDidDismiss:(UIPresentationController*)presentationController {
    [self finishSheetWithReason:1];
}

- (void)abandonSheet {
    if (!sheetPresented) {
        return;
    }
    sheetPresented = false;
    UIViewController* sheetController = controller;
    guiPerformUIKit(^{
        guiDismissSheetController(sheetController);
    });
}

@end

static UIViewController* guiHostController(id host);
static NSHashTable* guiContainers = nil;

@interface BxGuiContainerHost : NSObject {
@public
    UIViewController* controller;
    NSArray* children;
    NSMutableArray* pendingChildren;
    uint64_t childrenSerial;
    bool applyQueued;
    bool closed;
    NSString* tabTitle;
    NSString* tabSymbol;
    BxGuiControllerCallback callback;
    void* context;
    void* contextRoot;
}

- (UIViewController*)makeController;
- (UIViewController*)attachedController;
- (void)detachController;
- (void)scheduleApply;
- (void)applyChildren;
- (void)settle;
- (NSArray<UIViewController*>*)desiredControllers;

@end

@implementation BxGuiContainerHost

- (UIViewController*)makeController {
    return nil;
}

- (UIViewController*)attachedController {
    if (!controller && !closed && guiActiveScene) {
        guiEnsureAppWindow(guiActiveScene);
        controller = [self makeController];
        guiApplyTabItem(controller, tabTitle, tabSymbol);
        [self scheduleApply];
    }
    return controller;
}

- (void)detachController {
    controller = nil;
}

- (void)scheduleApply {
    if (applyQueued || closed) {
        return;
    }
    applyQueued = true;
    __weak BxGuiContainerHost* weakSelf = self;
    guiPerformUIKit(^{
        BxGuiContainerHost* host = weakSelf;
        if (host) {
            host->applyQueued = false;
            [host applyChildren];
        }
    });
}

- (void)applyChildren {
    [self settle];
}

- (void)settle {
    if (!closed) {
        guiDispatchEvent(callback, context, kGuiContainerEventSettled, childrenSerial);
    }
    guiSettleScreenPresentations();
}

- (NSArray<UIViewController*>*)desiredControllers {
    NSMutableArray<UIViewController*>* list = [NSMutableArray array];
    for (id host in children) {
        UIViewController* child = guiHostController(host);
        if (child && ![list containsObject:child]) {
            [list addObject:child];
        }
    }
    return list;
}

@end

@interface BxGuiNavigationController : UINavigationController
@end

@implementation BxGuiNavigationController

- (UIViewController*)childViewControllerForStatusBarHidden {
    return self.topViewController;
}

- (UIViewController*)childViewControllerForStatusBarStyle {
    return self.topViewController;
}

- (UIViewController*)childViewControllerForHomeIndicatorAutoHidden {
    return self.topViewController;
}

- (UIViewController*)childViewControllerForScreenEdgesDeferringSystemGestures {
    return self.topViewController;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController* top = self.topViewController;
    return top ? top.supportedInterfaceOrientations : [super supportedInterfaceOrientations];
}

@end

@interface BxGuiPopGestureDelegate : NSObject <UIGestureRecognizerDelegate> {
@public
    __weak UINavigationController* navigation;
}
@end

@implementation BxGuiPopGestureDelegate

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)recognizer {
    UINavigationController* stack = navigation;
    return stack && stack.viewControllers.count > 1 && !stack.transitionCoordinator;
}

@end

@interface BxGuiStackHost : BxGuiContainerHost <UINavigationControllerDelegate> {
@public
    NSArray<UIViewController*>* settledControllers;
    BxGuiPopGestureDelegate* popDelegate;
    __weak id<UIGestureRecognizerDelegate> systemPopDelegate;
    __weak id<UIViewControllerTransitionCoordinator> observedTransition;
    bool appliesAfterTransition;
    bool retriesApply;
}

- (UINavigationController*)navigation;
- (void)applyBarForController:(UIViewController*)viewController animated:(BOOL)animated;
- (void)deferApplyUntil:(id<UIViewControllerTransitionCoordinator>)coordinator;
- (void)retryApply;
- (void)finishTransition;

@end

@implementation BxGuiStackHost

- (UIViewController*)makeController {
    BxGuiNavigationController* navigation = [[BxGuiNavigationController alloc] init];
    navigation.delegate = self;
    [navigation loadViewIfNeeded];
    UIGestureRecognizer* pop = navigation.interactivePopGestureRecognizer;
    systemPopDelegate = pop.delegate;
    popDelegate = [[BxGuiPopGestureDelegate alloc] init];
    popDelegate->navigation = navigation;
    return navigation;
}

- (UINavigationController*)navigation {
    return static_cast<UINavigationController*>(controller);
}

- (void)detachController {
    UINavigationController* navigation = [self navigation];
    navigation.delegate = nil;
    [navigation setViewControllers:@[] animated:NO];
    settledControllers = nil;
    popDelegate = nil;
    systemPopDelegate = nil;
    observedTransition = nil;
    appliesAfterTransition = false;
    [super detachController];
}

- (void)applyChildren {
    UINavigationController* navigation = [self navigation];
    if (!navigation || closed) {
        [self settle];
        return;
    }
    id<UIViewControllerTransitionCoordinator> coordinator = navigation.transitionCoordinator;
    if (coordinator) {
        [self deferApplyUntil:coordinator];
        return;
    }
    NSArray<UIViewController*>* desired = [self desiredControllers];
    for (UIViewController* viewController in desired) {
        if ([viewController isKindOfClass:[BxGuiScreenViewController class]]) {
            BxGuiWindowHost* screen = static_cast<BxGuiScreenViewController*>(viewController).screen;
            if (screen && viewController.hidesBottomBarWhenPushed != screen->hidesTabBar) {
                viewController.hidesBottomBarWhenPushed = screen->hidesTabBar;
            }
        }
    }
    NSArray<UIViewController*>* current = navigation.viewControllers;
    if ([current isEqualToArray:desired]) {
        settledControllers = desired;
        [self applyBarForController:navigation.topViewController animated:NO];
        [self settle];
        return;
    }
    BOOL animated = navigation.viewIfLoaded.window != nil && current.count > 0 && desired.count > 0;
    BOOL isSinglePush = animated && desired.count == current.count + 1;
    if (isSinglePush) {
        for (NSUInteger i = 0; i < current.count; ++i) {
            if (current[i] != desired[i]) {
                isSinglePush = NO;
                break;
            }
        }
    }
    BOOL isPopToPrefix = !isSinglePush && animated && desired.count > 0 && desired.count < current.count;
    if (isPopToPrefix) {
        for (NSUInteger i = 0; i < desired.count; ++i) {
            if (current[i] != desired[i]) {
                isPopToPrefix = NO;
                break;
            }
        }
    }
    if (isSinglePush) {
        [navigation pushViewController:desired.lastObject animated:YES];
    } else if (isPopToPrefix) {
        [navigation popToViewController:desired.lastObject animated:YES];
    } else {
        [navigation setViewControllers:desired animated:animated];
    }
    if (!navigation.transitionCoordinator) {
        settledControllers = navigation.viewControllers;
        [self applyBarForController:navigation.topViewController animated:NO];
        [self settle];
    }
}

- (void)deferApplyUntil:(id<UIViewControllerTransitionCoordinator>)coordinator {
    appliesAfterTransition = true;
    if (observedTransition == coordinator) {
        return;
    }
    observedTransition = coordinator;
    __weak BxGuiStackHost* weakSelf = self;
    BOOL queued = [coordinator animateAlongsideTransition:nil
                                               completion:^(id<UIViewControllerTransitionCoordinatorContext> transition) {
        BxGuiStackHost* host = weakSelf;
        if (host) {
            host->observedTransition = nil;
            [host retryApply];
        }
    }];
    if (!queued) {
        observedTransition = nil;
        [self retryApply];
    }
}

- (void)retryApply {
    if (!appliesAfterTransition || retriesApply) {
        return;
    }
    retriesApply = true;
    __weak BxGuiStackHost* weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        BxGuiStackHost* host = weakSelf;
        if (!host) {
            return;
        }
        host->retriesApply = false;
        host->appliesAfterTransition = false;
        [host applyChildren];
    });
}

- (void)applyBarForController:(UIViewController*)viewController animated:(BOOL)animated {
    UINavigationController* navigation = [self navigation];
    if (!navigation || !viewController) {
        return;
    }
    bool hidden = false;
    if ([viewController isKindOfClass:[BxGuiScreenViewController class]]) {
        BxGuiWindowHost* screen = static_cast<BxGuiScreenViewController*>(viewController).screen;
        hidden = screen && screen->navigationBarHidden;
    }
    if (navigation.navigationBarHidden != hidden) {
        [navigation setNavigationBarHidden:hidden animated:animated];
    }
    UIGestureRecognizer* pop = navigation.interactivePopGestureRecognizer;
    id<UIGestureRecognizerDelegate> wanted = hidden ? popDelegate : systemPopDelegate;
    if (wanted && pop.delegate != wanted) {
        pop.delegate = wanted;
    }
}

- (void)navigationController:(UINavigationController*)navigation
      willShowViewController:(UIViewController*)viewController
                    animated:(BOOL)animated {
    [self applyBarForController:viewController animated:animated];
    id<UIViewControllerTransitionCoordinator> coordinator = navigation.transitionCoordinator;
    if (!coordinator) {
        return;
    }
    __weak BxGuiStackHost* weakSelf = self;
    [coordinator animateAlongsideTransition:nil
                                 completion:^(id<UIViewControllerTransitionCoordinatorContext> transition) {
        BxGuiStackHost* host = weakSelf;
        if (host && transition.isCancelled) {
            [host applyBarForController:[host navigation].topViewController animated:NO];
            [host finishTransition];
        }
    }];
}

- (void)navigationController:(UINavigationController*)navigation
       didShowViewController:(UIViewController*)viewController
                    animated:(BOOL)animated {
    [self finishTransition];
}

- (void)finishTransition {
    UINavigationController* navigation = [self navigation];
    if (!navigation || closed) {
        return;
    }
    NSArray<UIViewController*>* shown = navigation.viewControllers;
    NSMutableArray* kept = [children mutableCopy];
    for (UIViewController* viewController in settledControllers) {
        if ([shown containsObject:viewController] || ![viewController isKindOfClass:[BxGuiScreenViewController class]]) {
            continue;
        }
        BxGuiWindowHost* screen = static_cast<BxGuiScreenViewController*>(viewController).screen;
        if (screen && [kept indexOfObjectIdenticalTo:screen] != NSNotFound) {
            [kept removeObjectIdenticalTo:screen];
            [screen dispatchScreenEvent:kGuiScreenEventPopped value:0];
        }
    }
    children = kept;
    settledControllers = shown;
    if (appliesAfterTransition) {
        [self retryApply];
        return;
    }
    [self settle];
}

@end

@interface BxGuiTabBarController : UITabBarController
@end

@implementation BxGuiTabBarController

- (UIViewController*)childViewControllerForStatusBarHidden {
    return self.selectedViewController;
}

- (UIViewController*)childViewControllerForStatusBarStyle {
    return self.selectedViewController;
}

- (UIViewController*)childViewControllerForHomeIndicatorAutoHidden {
    return self.selectedViewController;
}

- (UIViewController*)childViewControllerForScreenEdgesDeferringSystemGestures {
    return self.selectedViewController;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController* selected = self.selectedViewController;
    return selected ? selected.supportedInterfaceOrientations : [super supportedInterfaceOrientations];
}

@end

@interface BxGuiTabsHost : BxGuiContainerHost <UITabBarControllerDelegate> {
@public
    NSUInteger selected;
}
@end

@implementation BxGuiTabsHost

- (UIViewController*)makeController {
    BxGuiTabBarController* tabs = [[BxGuiTabBarController alloc] init];
    tabs.delegate = self;
    return tabs;
}

- (void)detachController {
    UITabBarController* tabs = static_cast<UITabBarController*>(controller);
    tabs.delegate = nil;
    [tabs setViewControllers:nil animated:NO];
    [super detachController];
}

- (void)applyChildren {
    UITabBarController* tabs = static_cast<UITabBarController*>(controller);
    if (!tabs || closed) {
        [self settle];
        return;
    }
    NSArray<UIViewController*>* desired = [self desiredControllers];
    if (![tabs.viewControllers isEqualToArray:desired]) {
        [tabs setViewControllers:desired animated:NO];
    }
    if (selected < desired.count && tabs.selectedIndex != selected) {
        tabs.selectedIndex = selected;
    }
    [self settle];
}

- (void)tabBarController:(UITabBarController*)tabs didSelectViewController:(UIViewController*)viewController {
    NSUInteger index = [tabs.viewControllers indexOfObjectIdenticalTo:viewController];
    if (index == NSNotFound || index == selected) {
        return;
    }
    selected = index;
    if (!closed) {
        guiDispatchEvent(callback, context, kGuiContainerEventSelected, index);
    }
}

@end

static UIViewController*
guiHostController(id host) {
    if ([host isKindOfClass:[BxGuiWindowHost class]]) {
        BxGuiWindowHost* screen = host;
        return screen->closed ? nil : screen->controller;
    }
    if ([host isKindOfClass:[BxGuiContainerHost class]]) {
        return [static_cast<BxGuiContainerHost*>(host) attachedController];
    }
    return nil;
}

static UIViewController*
guiRootController(id host) {
    return guiHostController(host);
}

static void
guiAttachContainers(void) {
    for (BxGuiContainerHost* host in guiContainers.allObjects) {
        [host attachedController];
    }
}

static void
guiDetachContainers(void) {
    for (BxGuiContainerHost* host in guiContainers.allObjects) {
        [host detachController];
    }
}

static BxGuiWindowHost*
getScreenHost(void* ptr) {
    return (__bridge BxGuiWindowHost*)ptr;
}

static BxGuiContainerHost*
getContainerHost(void* ptr) {
    return (__bridge BxGuiContainerHost*)ptr;
}

static NSString*
guiOptionalString(const char* text) {
    return text && *text ? [NSString stringWithUTF8String:text] : nil;
}

extern "C" void*
brixGuiScreenCreate(void) {
    void* ptr = brixGuiWindowCreate("", 0, 0);
    if (ptr) {
        CFRelease(ptr);
    }
    return ptr;
}

extern "C" void
brixGuiScreenSetCallback(void* ptr, BxGuiControllerCallback callback, void* context) {
    BxGuiWindowHost* screen = getScreenHost(ptr);
    if (!screen) {
        return;
    }
    screen->screenCallback = callback;
    screen->screenContext = context;
    guiReplaceRoot(&screen->screenContextRoot, context);
}

extern "C" void
brixGuiScreenSetNavigationBarHidden(void* ptr, bool hidden) {
    BxGuiWindowHost* screen = getScreenHost(ptr);
    if (!screen || screen->navigationBarHidden == hidden) {
        return;
    }
    screen->navigationBarHidden = hidden;
    guiPerformUIKit(^{
        UINavigationController* navigation = screen->controller.navigationController;
        id delegate = navigation.delegate;
        if ([delegate isKindOfClass:[BxGuiStackHost class]] && navigation.topViewController == screen->controller &&
            !navigation.transitionCoordinator) {
            [static_cast<BxGuiStackHost*>(delegate) applyBarForController:screen->controller animated:YES];
        }
    });
}

extern "C" void
brixGuiScreenSetHidesTabBar(void* ptr, bool hides) {
    BxGuiWindowHost* screen = getScreenHost(ptr);
    if (!screen || screen->hidesTabBar == hides) {
        return;
    }
    screen->hidesTabBar = hides;
    guiPerformUIKit(^{
        if (screen->controller) {
            screen->controller.hidesBottomBarWhenPushed = hides;
            [screen safeAreaDidChange];
        }
    });
}

extern "C" void
brixGuiScreenPresentSheet(void* ptr, uint32_t detents, uint32_t undimmed, bool grabber, bool dismissible) {
    BxGuiWindowHost* screen = getScreenHost(ptr);
    if (!screen) {
        return;
    }
    guiPerformUIKit(^{
        [screen presentSheetWithDetents:detents undimmed:undimmed grabber:grabber dismissible:dismissible];
    });
}

extern "C" void
brixGuiScreenDismissSheet(void* ptr) {
    BxGuiWindowHost* screen = getScreenHost(ptr);
    if (!screen) {
        return;
    }
    guiPerformUIKit(^{
        [screen dismissSheet];
    });
}

extern "C" void
brixGuiControllerSetTabItem(void* ptr, const char* title, const char* symbol) {
    if (!ptr) {
        return;
    }
    id object = (__bridge id)ptr;
    if ([object isKindOfClass:[BxGuiContainerHost class]]) {
        BxGuiContainerHost* host = object;
        host->tabTitle = guiOptionalString(title);
        host->tabSymbol = guiOptionalString(symbol);
        guiApplyTabItem(host->controller, host->tabTitle, host->tabSymbol);
    } else if ([object isKindOfClass:[BxGuiWindowHost class]]) {
        BxGuiWindowHost* screen = object;
        NSString* named = guiOptionalString(title);
        if (named) {
            screen->screenTitle = named;
        }
        screen->tabSymbol = guiOptionalString(symbol);
        [screen applyScreenItems];
    }
}

extern "C" void*
brixGuiContainerCreate(uint32_t kind) {
    BxGuiContainerHost* host = kind == 1
        ? static_cast<BxGuiContainerHost*>([[BxGuiTabsHost alloc] init])
        : static_cast<BxGuiContainerHost*>([[BxGuiStackHost alloc] init]);
    if (!guiContainers) {
        guiContainers = [NSHashTable weakObjectsHashTable];
    }
    [guiContainers addObject:host];
    [host attachedController];
    return (__bridge_retained void*)host;
}

extern "C" void
brixGuiContainerRelease(void* ptr) {
    BxGuiContainerHost* host = getContainerHost(ptr);
    if (!host) {
        return;
    }
    host->closed = true;
    host->callback = nullptr;
    host->context = nullptr;
    guiReplaceRoot(&host->contextRoot, nullptr);
    guiHideRoot(host);
    [guiContainers removeObject:host];
    CFBridgingRelease(ptr);
}

extern "C" void
brixGuiContainerSetCallback(void* ptr, BxGuiControllerCallback callback, void* context) {
    BxGuiContainerHost* host = getContainerHost(ptr);
    if (!host) {
        return;
    }
    host->callback = callback;
    host->context = context;
    guiReplaceRoot(&host->contextRoot, context);
}

extern "C" void
brixGuiContainerBeginChildren(void* ptr) {
    BxGuiContainerHost* host = getContainerHost(ptr);
    if (host) {
        host->pendingChildren = [NSMutableArray array];
    }
}

extern "C" void
brixGuiContainerAddChild(void* ptr, void* child) {
    BxGuiContainerHost* host = getContainerHost(ptr);
    if (host && child) {
        if (!host->pendingChildren) {
            host->pendingChildren = [NSMutableArray array];
        }
        [host->pendingChildren addObject:(__bridge id)child];
    }
}

extern "C" void
brixGuiContainerCommitChildren(void* ptr, uint64_t serial) {
    BxGuiContainerHost* host = getContainerHost(ptr);
    if (!host) {
        return;
    }
    host->children = host->pendingChildren ? [host->pendingChildren copy] : @[];
    host->pendingChildren = nil;
    host->childrenSerial = serial;
    [host scheduleApply];
}

extern "C" void
brixGuiContainerSetSelected(void* ptr, uint32_t index) {
    BxGuiContainerHost* host = getContainerHost(ptr);
    if (![host isKindOfClass:[BxGuiTabsHost class]]) {
        return;
    }
    BxGuiTabsHost* tabs = static_cast<BxGuiTabsHost*>(host);
    if (tabs->selected == index) {
        return;
    }
    tabs->selected = index;
    [tabs scheduleApply];
}

extern "C" void
brixGuiContainerShow(void* ptr) {
    BxGuiContainerHost* host = getContainerHost(ptr);
    if (host && !host->closed) {
        guiShowRoot(host);
    }
}

static BxGuiWindowHost*
getWindow(void* ptr) {
    return (__bridge BxGuiWindowHost*)ptr;
}

extern "C" void*
brixGuiAppCreate(void) {
    return (__bridge_retained void*)[[BxGuiAppHost alloc] init];
}

extern "C" void
brixGuiAppRelease(void* ptr) {
    guiAppQuitCallback = nullptr;
    guiAppQuitContext = nullptr;
    guiAppBackgroundCallback = nullptr;
    guiAppBackgroundContext = nullptr;
    guiAppForegroundCallback = nullptr;
    guiAppForegroundContext = nullptr;
    guiAppOpenURLCallback = nullptr;
    guiAppOpenURLContext = nullptr;
    guiAppActionCallback = nullptr;
    guiAppActionContext = nullptr;
    guiAppInBackground = false;
    guiAppSystemCallback = nullptr;
    guiAppSystemContext = nullptr;
    CFBridgingRelease(ptr);
}

extern "C" void
brixGuiAppRun(void* ptr) {
    if (!brixRunMainTaskQueueHost(guiMainQueueRunHost, guiMainQueueWake, ptr) &&
        !brixProcessTerminationRequested()) {
        std::fprintf(stderr, "App.run must own the active main Brix task queue\n");
        std::abort();
    }
}

extern "C" void
brixGuiAppStop(void* ptr) {
    guiMainQueueRequestStop();
}

static void
guiHeadlessRunHost(void*) {
    guiMainQueueStopRequested.store(false, std::memory_order_release);
    guiMainQueueHeadless.store(true, std::memory_order_release);
    CFRunLoopSourceContext context = {};
    context.perform = guiMainQueueSourcePerform;
    CFRunLoopSourceRef source = CFRunLoopSourceCreate(nullptr, 0, &context);
    CFRunLoopRef runLoop = CFRunLoopGetMain();
    {
        std::lock_guard<std::mutex> lock(guiMainQueueSourceMutex);
        guiMainQueueSource = source;
        guiMainQueueRunLoop = (CFRunLoopRef)CFRetain(runLoop);
    }
    CFRunLoopAddSource(runLoop, source, kCFRunLoopCommonModes);
    guiMainQueueWake(nullptr);
    CFRunLoopRun();
    guiMainQueueHeadless.store(false, std::memory_order_release);
    {
        std::lock_guard<std::mutex> lock(guiMainQueueSourceMutex);
        guiMainQueueSource = nullptr;
        guiMainQueueRunLoop = nullptr;
    }
    if (source) {
        CFRunLoopSourceInvalidate(source);
        CFRelease(source);
    }
    if (runLoop) {
        CFRelease(runLoop);
    }
}

extern "C" void
brixGuiRunLoopRun(void) {
    brixRunMainTaskQueueHost(guiHeadlessRunHost, guiMainQueueWake, nullptr);
}

extern "C" void
brixGuiRunLoopStop(void) {
    guiMainQueueRequestStop();
}

extern "C" void
brixGuiAppScheduleStop(void* ptr, uint64_t delayNanoseconds) {
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(std::min<uint64_t>(delayNanoseconds, INT64_MAX))),
        dispatch_get_main_queue(),
        ^{
            guiMainQueueRequestStop();
        });
}

extern "C" void
brixGuiAppSetTitle(void* ptr, const char* title) {}

extern "C" void
brixGuiAppSetQuitCallback(void* ptr, BxGuiActionCallback callback, void* context) {
    guiAppQuitCallback = callback;
    guiAppQuitContext = context;
}

extern "C" void
brixGuiAppSetBackgroundCallback(void* ptr, BxGuiActionCallback callback, void* context) {
    guiAppBackgroundCallback = callback;
    guiAppBackgroundContext = context;
}

extern "C" void
brixGuiAppSetForegroundCallback(void* ptr, BxGuiActionCallback callback, void* context) {
    guiAppForegroundCallback = callback;
    guiAppForegroundContext = context;
}

extern "C" void
brixGuiAppSetOpenCallback(void* ptr, BxGuiOpenCallback callback, void* context) {}

extern "C" void
brixGuiAppSetOpenURLCallback(void* ptr, BxGuiOpenURLCallback callback, void* context) {
    guiAppOpenURLCallback = callback;
    guiAppOpenURLContext = context;
}

extern "C" void
brixGuiAppSetActionCallback(void* ptr, BxGuiAppActionCallback callback, void* context) {
    guiAppActionCallback = callback;
    guiAppActionContext = context;
    std::vector<std::pair<std::string, std::string>> waiting = std::move(guiWaitingAppActions);
    guiWaitingAppActions.clear();
    for (std::pair<std::string, std::string>& action : waiting) {
        guiScheduleAppAction(std::move(action.first), std::move(action.second));
    }
}

extern "C" void
brixGuiAppRequestAction(const char* name, const char* argument) {
    std::string actionName = name ?: "";
    std::string actionArgument = argument ?: "";
    dispatch_block_t request = ^{
        guiHoldBackgroundTimeForAppAction();
        guiScheduleAppAction(actionName, actionArgument);
    };
    if ([NSThread isMainThread]) {
        request();
    } else {
        dispatch_async(dispatch_get_main_queue(), request);
    }
}

extern "C" void
brixGuiAppSetKeepsDisplayAwake(void* ptr, bool keeps) {
    guiAppKeepsDisplayAwake = keeps;
    guiApplyKeepsDisplayAwake();
}

extern "C" uint32_t
brixGuiSystemAppearance(void) {
    UITraitCollection* traits = UITraitCollection.currentTraitCollection;
    for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) {
            traits = static_cast<UIWindowScene*>(scene).traitCollection;
            break;
        }
    }
    return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? 2 : 1;
}

extern "C" void
brixGuiAppSetSystemCallback(void* ptr, BxGuiActionCallback callback, void* context) {
    guiAppSystemCallback = callback;
    guiAppSystemContext = context;
    if (guiSystemObserving) {
        return;
    }
    guiSystemObserving = true;
    for (NSNotificationName name in @[
        UIAccessibilityReduceMotionStatusDidChangeNotification,
        UIAccessibilityDarkerSystemColorsStatusDidChangeNotification,
        UIAccessibilityReduceTransparencyStatusDidChangeNotification,
    ]) {
        [[NSNotificationCenter defaultCenter] addObserverForName:name
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification*) {
            guiScheduleActionCallback(guiAppSystemCallback, guiAppSystemContext);
        }];
    }
}

static uint32_t
guiPackedColor(UIColor* color) {
    CGFloat red = 0;
    CGFloat green = 0;
    CGFloat blue = 0;
    CGFloat alpha = 0;
    if (![color getRed:&red green:&green blue:&blue alpha:&alpha]) {
        return 0;
    }
    uint32_t packed = 0;
    for (CGFloat component : {alpha, blue, green, red}) {
        packed = (packed << 8) | static_cast<uint32_t>(lround(std::min(std::max(component, 0.0), 1.0) * 255.0));
    }
    return packed;
}

extern "C" uint32_t
brixGuiSystemColor(uint32_t color, uint32_t appearance) {
    UITraitCollection* traits = [UITraitCollection
        traitCollectionWithUserInterfaceStyle:appearance == 2 ? UIUserInterfaceStyleDark : UIUserInterfaceStyleLight];
    UIColor* named = nil;
    switch (color) {
        case 1: named = [UIColor tintColor]; break;
        case 2: named = [UIColor systemBlueColor]; break;
        case 3: named = [UIColor systemGray4Color]; break;
        default: break;
    }
    return named ? guiPackedColor([named resolvedColorWithTraitCollection:traits]) : 0;
}

extern "C" uint32_t
brixGuiSystemOptions(void) {
    uint32_t options = 0;
    if (UIAccessibilityIsReduceMotionEnabled()) {
        options |= 1;
    }
    if (UIAccessibilityDarkerSystemColorsEnabled()) {
        options |= 2;
    }
    if (UIAccessibilityIsReduceTransparencyEnabled()) {
        options |= 4;
    }
    return options;
}

extern "C" void* brixGuiMenuBarCreate(void) { return nullptr; }
extern "C" void brixGuiMenuBarInstall(void* menuBar) {}
extern "C" void brixGuiMenuBarUninstall(void* menuBar) {}

enum : uint32_t {
    kGuiMenuEventChoose = 1,
    kGuiMenuEventClosed = 2,
};

static const uint32_t kGuiMenuRoleDelete = 12;
static const int kGuiMenuDepthLimit = 16;
static const uint64_t kGuiContextMenuBudget = 100000000ull;
static const int64_t kGuiMenuPresentCheckNanoseconds = 500000000ll;

@interface BxGuiMenuEntry : NSObject {
@public
    NSString* title;
    BxGuiMenu* submenu;
    uint32_t role;
    bool enabled;
    bool checked;
    bool separator;
}
@end

@implementation BxGuiMenuEntry
@end

@interface BxGuiMenuSnapshotEntry : NSObject {
@public
    NSString* title;
    uint32_t role;
    bool enabled;
    bool checked;
    bool separator;
    NSArray<BxGuiMenuSnapshotEntry*>* submenu;
}
@end

@implementation BxGuiMenuSnapshotEntry

- (BOOL)isEqual:(id)object {
    if (self == object) {
        return YES;
    }
    if (![object isKindOfClass:[BxGuiMenuSnapshotEntry class]]) {
        return NO;
    }
    BxGuiMenuSnapshotEntry* other = static_cast<BxGuiMenuSnapshotEntry*>(object);
    if (role != other->role || enabled != other->enabled || checked != other->checked || separator != other->separator) {
        return NO;
    }
    if (title != other->title && ![title isEqualToString:other->title]) {
        return NO;
    }
    if (submenu != other->submenu && ![submenu isEqualToArray:other->submenu]) {
        return NO;
    }
    return YES;
}

@end

@interface BxGuiMenu : NSObject {
@public
    NSString* title;
    NSMutableArray<BxGuiMenuEntry*>* entries;
    BxGuiMenuCallback callback;
    void* context;
    void* contextRoot;
}

- (void)clearCallback;
- (void)sendEventKind:(uint32_t)eventKind index:(uint64_t)index;
- (NSArray<UIMenuElement*>*)elementsAtDepth:(int)depth;
- (UIMenu*)buildMenu;
- (NSArray<BxGuiMenuSnapshotEntry*>*)snapshotEntriesAtDepth:(int)depth;

@end

@implementation BxGuiMenu

- (void)clearCallback {
    void* root = contextRoot;
    callback = nullptr;
    context = nullptr;
    contextRoot = nullptr;
    if (root) {
        brixRemoveRoot(root);
    }
}

- (void)sendEventKind:(uint32_t)eventKind index:(uint64_t)index {
    guiDispatchEvent(callback, context, eventKind, index);
}

- (UIMenuElement*)elementForEntry:(BxGuiMenuEntry*)entry index:(uint64_t)index depth:(int)depth {
    BxGuiMenu* submenu = entry->submenu;
    if (submenu && entry->enabled && depth < kGuiMenuDepthLimit) {
        return [UIMenu menuWithTitle:entry->title
                               image:nil
                          identifier:nil
                             options:0
                            children:[submenu elementsAtDepth:depth + 1]];
    }
    __weak BxGuiMenu* weakMenu = self;
    UIAction* action = [UIAction actionWithTitle:entry->title
                                           image:nil
                                      identifier:nil
                                         handler:^(__kindof UIAction*) {
        [weakMenu sendEventKind:kGuiMenuEventChoose index:index];
    }];
    UIMenuElementAttributes attributes = 0;
    if (!entry->enabled) {
        attributes |= UIMenuElementAttributesDisabled;
    }
    if (entry->role == kGuiMenuRoleDelete) {
        attributes |= UIMenuElementAttributesDestructive;
    }
    action.attributes = attributes;
    action.state = entry->checked ? UIMenuElementStateOn : UIMenuElementStateOff;
    return action;
}

- (NSArray<UIMenuElement*>*)elementsAtDepth:(int)depth {
    NSMutableArray<NSArray<UIMenuElement*>*>* sections = [NSMutableArray array];
    NSMutableArray<UIMenuElement*>* section = [NSMutableArray array];
    uint64_t index = 0;
    for (BxGuiMenuEntry* entry in entries) {
        if (entry->separator) {
            if (section.count) {
                [sections addObject:section];
                section = [NSMutableArray array];
            }
        } else {
            [section addObject:[self elementForEntry:entry index:index depth:depth]];
        }
        ++index;
    }
    if (section.count) {
        [sections addObject:section];
    }
    if (sections.count <= 1) {
        return sections.firstObject ?: @[];
    }
    NSMutableArray<UIMenuElement*>* children = [NSMutableArray arrayWithCapacity:sections.count];
    for (NSArray<UIMenuElement*>* group in sections) {
        [children addObject:[UIMenu menuWithTitle:@""
                                            image:nil
                                       identifier:nil
                                          options:UIMenuOptionsDisplayInline
                                         children:group]];
    }
    return children;
}

- (UIMenu*)buildMenu {
    return [UIMenu menuWithTitle:title ?: @"" children:[self elementsAtDepth:0]];
}

- (NSArray<BxGuiMenuSnapshotEntry*>*)snapshotEntriesAtDepth:(int)depth {
    NSMutableArray<BxGuiMenuSnapshotEntry*>* list = [NSMutableArray arrayWithCapacity:entries.count];
    for (BxGuiMenuEntry* entry in entries) {
        BxGuiMenuSnapshotEntry* snap = [[BxGuiMenuSnapshotEntry alloc] init];
        snap->title = entry->title ? [entry->title copy] : @"";
        snap->role = entry->role;
        snap->enabled = entry->enabled;
        snap->checked = entry->checked;
        snap->separator = entry->separator;
        if (entry->submenu && depth < kGuiMenuDepthLimit) {
            snap->submenu = [entry->submenu snapshotEntriesAtDepth:depth + 1];
        }
        [list addObject:snap];
    }
    return list;
}

- (void)dealloc {
    [self clearCallback];
}

@end

@interface BxGuiBarItemEntry : NSObject {
@public
    uint64_t identifier;
    NSString* title;
    NSString* systemImage;
    bool enabled;
    bool prominent;
    bool hasAction;
    BxGuiMenu* menu;
    NSArray<BxGuiMenuSnapshotEntry*>* menuSnapshot;
}

- (BOOL)isEqualToEntry:(BxGuiBarItemEntry*)other;
- (BOOL)matchesStructure:(BxGuiBarItemEntry*)other;

@end

@implementation BxGuiBarItemEntry

- (BOOL)isEqualToEntry:(BxGuiBarItemEntry*)other {
    if (self == other) {
        return YES;
    }
    if (!other) {
        return NO;
    }
    if (identifier != other->identifier || enabled != other->enabled || prominent != other->prominent ||
        hasAction != other->hasAction || menu != other->menu) {
        return NO;
    }
    if (title != other->title && ![title isEqualToString:other->title]) {
        return NO;
    }
    if (systemImage != other->systemImage && ![systemImage isEqualToString:other->systemImage]) {
        return NO;
    }
    if (menuSnapshot != other->menuSnapshot && ![menuSnapshot isEqualToArray:other->menuSnapshot]) {
        return NO;
    }
    return YES;
}

- (BOOL)matchesStructure:(BxGuiBarItemEntry*)other {
    if (!other) {
        return NO;
    }
    if (identifier != other->identifier || hasAction != other->hasAction || (menu != nil) != (other->menu != nil)) {
        return NO;
    }
    if (title != other->title && ![title isEqualToString:other->title]) {
        return NO;
    }
    if (systemImage != other->systemImage && ![systemImage isEqualToString:other->systemImage]) {
        return NO;
    }
    return YES;
}

@end

static BOOL
guiBarItemArraysEqual(NSArray<BxGuiBarItemEntry*>* left, NSArray<BxGuiBarItemEntry*>* right) {
    if (left.count != right.count) {
        return NO;
    }
    for (NSUInteger i = 0; i < left.count; ++i) {
        if (![left[i] isEqualToEntry:right[i]]) {
            return NO;
        }
    }
    return YES;
}

static BOOL
guiBarItemArraysMatchStructure(NSArray<BxGuiBarItemEntry*>* left, NSArray<BxGuiBarItemEntry*>* right) {
    if (left.count != right.count) {
        return NO;
    }
    for (NSUInteger i = 0; i < left.count; ++i) {
        if (![left[i] matchesStructure:right[i]]) {
            return NO;
        }
    }
    return YES;
}

static UIBarButtonItemStyle
guiBarButtonItemStyle(bool prominent) {
    return prominent ? static_cast<UIBarButtonItemStyle>(2) : UIBarButtonItemStylePlain;
}

@implementation BxGuiWindowHost (BxGuiBarItems)

- (UIBarButtonItem*)buildBarButtonItemForEntry:(BxGuiBarItemEntry*)entry {
    UIImage* image = entry->systemImage.length ? [UIImage systemImageNamed:entry->systemImage] : nil;
    NSString* title = entry->title.length ? entry->title : nil;
    UIMenu* builtMenu = entry->menu ? [entry->menu buildMenu] : nil;
    UIBarButtonItem* item = nil;
    if (entry->hasAction) {
        __weak BxGuiWindowHost* weakSelf = self;
        uint64_t itemId = entry->identifier;
        UIAction* primaryAction = [UIAction actionWithTitle:(title ?: @"")
                                                      image:image
                                                 identifier:nil
                                                    handler:^(__kindof UIAction*) {
            [weakSelf dispatchScreenEvent:kGuiScreenEventBarItem value:itemId];
        }];
        if (builtMenu) {
            item = [[UIBarButtonItem alloc] initWithPrimaryAction:primaryAction menu:builtMenu];
        } else {
            item = [[UIBarButtonItem alloc] initWithPrimaryAction:primaryAction];
        }
    } else if (image) {
        item = [[UIBarButtonItem alloc] initWithTitle:title image:image target:nil action:nil menu:builtMenu];
    } else {
        item = [[UIBarButtonItem alloc] initWithTitle:(title ?: @"") menu:builtMenu];
    }
    item.enabled = entry->enabled;
    item.style = guiBarButtonItemStyle(entry->prominent);
    return item;
}

- (void)applyBarSideEntries:(NSArray<BxGuiBarItemEntry*>*)desired
                   trailing:(BOOL)trailing
             installedItems:(NSArray<UIBarButtonItem*>* __strong*)installedItems
           installedEntries:(NSArray<BxGuiBarItemEntry*>* __strong*)installedEntries {
    UINavigationItem* navItem = controller.navigationItem;
    if (!navItem) {
        return;
    }
    if (!desired.count) {
        if ((*installedItems).count || (trailing ? navItem.rightBarButtonItems.count : navItem.leftBarButtonItems.count)) {
            if (trailing) {
                navItem.rightBarButtonItems = nil;
            } else {
                navItem.leftBarButtonItems = nil;
            }
        }
        *installedItems = nil;
        *installedEntries = nil;
        return;
    }
    if (*installedItems && *installedEntries && guiBarItemArraysMatchStructure(*installedEntries, desired)) {
        NSUInteger count = desired.count;
        for (NSUInteger i = 0; i < count; ++i) {
            BxGuiBarItemEntry* next = desired[i];
            BxGuiBarItemEntry* prev = (*installedEntries)[i];
            if ([prev isEqualToEntry:next]) {
                continue;
            }
            NSUInteger itemIndex = trailing ? (count - 1 - i) : i;
            UIBarButtonItem* item = (*installedItems)[itemIndex];
            item.enabled = next->enabled;
            item.style = guiBarButtonItemStyle(next->prominent);
            if (next->menu && next->menuSnapshot != prev->menuSnapshot &&
                ![next->menuSnapshot isEqualToArray:prev->menuSnapshot]) {
                item.menu = [next->menu buildMenu];
            }
        }
        *installedEntries = desired;
        return;
    }
    NSMutableArray<UIBarButtonItem*>* built = [NSMutableArray arrayWithCapacity:desired.count];
    if (trailing) {
        for (NSInteger i = static_cast<NSInteger>(desired.count) - 1; i >= 0; --i) {
            [built addObject:[self buildBarButtonItemForEntry:desired[static_cast<NSUInteger>(i)]]];
        }
        navItem.rightBarButtonItems = built;
    } else {
        for (NSUInteger i = 0; i < desired.count; ++i) {
            [built addObject:[self buildBarButtonItemForEntry:desired[i]]];
        }
        navItem.leftBarButtonItems = built;
    }
    *installedItems = built;
    *installedEntries = desired;
}

- (void)applyBarItems {
    if (closed || !controller) {
        return;
    }
    [self applyBarSideEntries:leadingBarItems
                     trailing:NO
               installedItems:&installedLeadingBarItems
             installedEntries:&installedLeadingEntries];
    [self applyBarSideEntries:trailingBarItems
                     trailing:YES
               installedItems:&installedTrailingBarItems
             installedEntries:&installedTrailingEntries];
}

@end

static BxGuiMenu*
getMenu(void* ptr) {
    id object = (__bridge id)ptr;
    return [object isKindOfClass:[BxGuiMenu class]] ? static_cast<BxGuiMenu*>(object) : nil;
}

extern "C" void
brixGuiScreenBeginBarItems(void* ptr) {
    BxGuiWindowHost* screen = getScreenHost(ptr);
    if (!screen || screen->closed) {
        return;
    }
    screen->pendingLeadingBarItems = [NSMutableArray array];
    screen->pendingTrailingBarItems = [NSMutableArray array];
}

extern "C" void
brixGuiScreenAddBarItem(
    void* ptr,
    uint32_t placement,
    uint64_t identifier,
    const char* title,
    const char* systemImage,
    bool enabled,
    bool prominent,
    bool hasAction,
    void* menuPtr
) {
    BxGuiWindowHost* screen = getScreenHost(ptr);
    if (!screen || screen->closed) {
        return;
    }
    BxGuiBarItemEntry* entry = [[BxGuiBarItemEntry alloc] init];
    entry->identifier = identifier;
    entry->title = guiOptionalString(title);
    entry->systemImage = guiOptionalString(systemImage);
    entry->enabled = enabled;
    entry->prominent = prominent;
    entry->hasAction = hasAction;
    if (menuPtr) {
        BxGuiMenu* menu = getMenu(menuPtr);
        if (menu) {
            entry->menu = menu;
            entry->menuSnapshot = [menu snapshotEntriesAtDepth:0];
        }
    }
    if (placement == 0) {
        if (!screen->pendingLeadingBarItems) {
            screen->pendingLeadingBarItems = [NSMutableArray array];
        }
        [screen->pendingLeadingBarItems addObject:entry];
    } else {
        if (!screen->pendingTrailingBarItems) {
            screen->pendingTrailingBarItems = [NSMutableArray array];
        }
        [screen->pendingTrailingBarItems addObject:entry];
    }
}

extern "C" void
brixGuiScreenCommitBarItems(void* ptr) {
    BxGuiWindowHost* screen = getScreenHost(ptr);
    if (!screen || screen->closed) {
        return;
    }
    NSArray<BxGuiBarItemEntry*>* nextLeading = screen->pendingLeadingBarItems ? [screen->pendingLeadingBarItems copy] : @[];
    NSArray<BxGuiBarItemEntry*>* nextTrailing = screen->pendingTrailingBarItems ? [screen->pendingTrailingBarItems copy] : @[];
    screen->pendingLeadingBarItems = nil;
    screen->pendingTrailingBarItems = nil;
    if (guiBarItemArraysEqual(screen->leadingBarItems, nextLeading) &&
        guiBarItemArraysEqual(screen->trailingBarItems, nextTrailing)) {
        return;
    }
    screen->leadingBarItems = nextLeading;
    screen->trailingBarItems = nextTrailing;
    guiPerformUIKit(^{
        if (!screen->closed) {
            [screen applyBarItems];
        }
    });
}

extern "C" void*
brixGuiMenuCreate(const char* title, BxGuiMenuCallback callback, void* context) {
    BxGuiMenu* menu = [[BxGuiMenu alloc] init];
    menu->title = guiString(title);
    menu->entries = [NSMutableArray array];
    menu->callback = callback;
    menu->context = context;
    menu->contextRoot = context ? brixAddRoot(static_cast<char*>(context)) : nullptr;
    return (__bridge_retained void*)menu;
}

extern "C" void
brixGuiMenuRelease(void* ptr) {
    BxGuiMenu* menu = getMenu(ptr);
    if (!menu) {
        return;
    }
    [menu clearCallback];
    CFBridgingRelease(ptr);
}

extern "C" void
brixGuiMenuRemoveAllItems(void* ptr) {
    BxGuiMenu* menu = getMenu(ptr);
    if (menu) {
        [menu->entries removeAllObjects];
    }
}

extern "C" void
brixGuiMenuAddItem(
    void* ptr,
    const char* title,
    const char* keyCharacters,
    uint32_t keyKind,
    uint64_t modifiers,
    bool enabled,
    bool checked,
    uint32_t role,
    void* submenuPtr
) {
    BxGuiMenu* menu = getMenu(ptr);
    if (!menu) {
        return;
    }
    BxGuiMenuEntry* entry = [[BxGuiMenuEntry alloc] init];
    entry->title = guiString(title);
    entry->submenu = submenuPtr && submenuPtr != ptr ? getMenu(submenuPtr) : nil;
    entry->role = role;
    entry->enabled = enabled;
    entry->checked = checked;
    if (entry->submenu) {
        entry->submenu->title = entry->title;
    }
    [menu->entries addObject:entry];
}

extern "C" void
brixGuiMenuAddSeparator(void* ptr) {
    BxGuiMenu* menu = getMenu(ptr);
    if (!menu) {
        return;
    }
    BxGuiMenuEntry* entry = [[BxGuiMenuEntry alloc] init];
    entry->title = @"";
    entry->separator = true;
    [menu->entries addObject:entry];
}

static SEL
guiMenuRoleAction(uint32_t role) {
    switch (role) {
        case 3: return @selector(cut:);
        case 4: return @selector(copy:);
        case 5: return @selector(paste:);
        case 6: return @selector(selectAll:);
        case 12: return @selector(delete:);
        case 13: return @selector(pasteAndMatchStyle:);
        default: return nullptr;
    }
}

extern "C" void
brixGuiMenuPerformRole(uint32_t role) {
    SEL action = guiMenuRoleAction(role);
    if (!action) {
        return;
    }
    guiPerformUIKit(^{
        [[UIApplication sharedApplication] sendAction:action to:nil from:nil forEvent:nil];
    });
}

@interface BxGuiMenuAnchorButton : UIButton {
@public
    BxGuiMenu* owner;
    bool displayed;
    uint64_t generation;
}
@end

static void
guiFinishAnchoredMenu(BxGuiMenuAnchorButton* button) {
    BxGuiMenu* owner = button->owner;
    button->owner = nil;
    button->displayed = false;
    button.menu = nil;
    [button removeFromSuperview];
    [owner sendEventKind:kGuiMenuEventClosed index:0];
}

@implementation BxGuiMenuAnchorButton

- (void)contextMenuInteraction:(UIContextMenuInteraction*)interaction
    willDisplayMenuForConfiguration:(UIContextMenuConfiguration*)configuration
                           animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willDisplayMenuForConfiguration:configuration animator:animator];
    displayed = true;
}

- (void)contextMenuInteraction:(UIContextMenuInteraction*)interaction
       willEndForConfiguration:(UIContextMenuConfiguration*)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willEndForConfiguration:configuration animator:animator];
    uint64_t ending = generation;
    __weak BxGuiMenuAnchorButton* weakSelf = self;
    void (^finish)(void) = ^{
        BxGuiMenuAnchorButton* button = weakSelf;
        if (button && button->generation == ending) {
            guiFinishAnchoredMenu(button);
        }
    };
    if (animator) {
        [animator addCompletion:finish];
    } else {
        finish();
    }
}

@end

static void
guiPresentAnchoredMenu(BxGuiWindowHost* guiWindow, BxGuiMenu* menu, UIMenu* built, CGRect anchor) {
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    if (!root || !root.window || guiWindow->closed) {
        [menu sendEventKind:kGuiMenuEventClosed index:0];
        return;
    }
    BxGuiMenuAnchorButton* button = guiWindow->menuAnchor;
    if (!button) {
        button = [BxGuiMenuAnchorButton buttonWithType:UIButtonTypeCustom];
        button.backgroundColor = nil;
        button.opaque = NO;
        button.isAccessibilityElement = NO;
        button.showsMenuAsPrimaryAction = YES;
        guiWindow->menuAnchor = button;
    }
    if (button->owner) {
        [button.contextMenuInteraction dismissMenu];
        guiFinishAnchoredMenu(button);
    }
    uint64_t presenting = ++button->generation;
    button->owner = menu;
    button->displayed = false;
    button.menu = built;
    button.frame = anchor;
    if (button.superview != root) {
        [root addSubview:button];
    }
    [button performPrimaryAction];
    __weak BxGuiMenuAnchorButton* weakButton = button;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kGuiMenuPresentCheckNanoseconds), dispatch_get_main_queue(), ^{
        BxGuiMenuAnchorButton* current = weakButton;
        if (current && current->generation == presenting && current->owner && !current->displayed) {
            guiFinishAnchoredMenu(current);
        }
    });
}

extern "C" bool
brixGuiMenuPresent(void* ptr, void* windowPtr, double x, double y, double width, double height) {
    BxGuiMenu* menu = getMenu(ptr);
    BxGuiWindowHost* guiWindow = getWindow(windowPtr);
    if (!menu || !guiWindow || guiWindow->closed || !guiWindow->rootView || !guiWindow->rootView.window) {
        return false;
    }
    UIMenu* built = [menu buildMenu];
    if (!built.children.count) {
        return false;
    }
    CGRect anchor = CGRectMake(x, y, std::max(1.0, width), std::max(1.0, height));
    guiPerformUIKit(^{
        guiPresentAnchoredMenu(guiWindow, menu, built, anchor);
    });
    return true;
}

struct BxGuiContextMenuResult {
    void* menu = nullptr;
};

struct BxGuiContextMenuRecord : BxGuiCallbackRecord {
    BxGuiContextMenuRecord(
        BxGuiContextMenuCallback aCallback,
        void* aContext,
        double anX,
        double aY,
        std::shared_ptr<BxGuiContextMenuResult> aResult):
        BxGuiCallbackRecord(aContext),
        callback(aCallback),
        x(anX),
        y(aY),
        result(std::move(aResult))
    {}
    BxGuiContextMenuCallback callback;
    double x;
    double y;
    std::shared_ptr<BxGuiContextMenuResult> result;
};

static void
guiRunContextMenuCallback(void* closure) {
    BxGuiContextMenuRecord* record = static_cast<BxGuiContextMenuRecord*>(closure);
    if (!brixProcessTerminationRequested()) {
        record->result->menu = record->callback(record->context, record->x, record->y);
    }
    guiFinishCallbackTask(record);
}

static UITargetedPreview*
guiContextMenuPreview(BxGuiWindowHost* guiWindow, CGPoint location) {
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    if (!root || !root.window) {
        return nil;
    }
    CGRect source = guiWindow->hasContextMenuSource
        ? CGRectIntersection(guiWindow->contextMenuSource, root.bounds)
        : CGRectNull;
    UIPreviewParameters* parameters = [[UIPreviewParameters alloc] init];
    parameters.backgroundColor = [UIColor clearColor];
    if (!CGRectIsNull(source) && source.size.width >= 1 && source.size.height >= 1) {
        UIView* snapshot = [root resizableSnapshotViewFromRect:source afterScreenUpdates:NO withCapInsets:UIEdgeInsetsZero];
        if (snapshot) {
            snapshot.frame = CGRectMake(0, 0, source.size.width, source.size.height);
            UIPreviewTarget* target = [[UIPreviewTarget alloc]
                initWithContainer:root
                           center:CGPointMake(CGRectGetMidX(source), CGRectGetMidY(source))];
            return [[UITargetedPreview alloc] initWithView:snapshot parameters:parameters target:target];
        }
    }
    UIView* marker = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
    marker.backgroundColor = [UIColor clearColor];
    UIPreviewTarget* target = [[UIPreviewTarget alloc] initWithContainer:root center:location];
    return [[UITargetedPreview alloc] initWithView:marker parameters:parameters target:target];
}

@interface BxGuiContextMenuDelegate : NSObject <UIContextMenuInteractionDelegate> {
@public
    __weak BxGuiWindowHost* guiWindow;
    CGPoint location;
}
@end

@implementation BxGuiContextMenuDelegate

- (UIContextMenuConfiguration*)contextMenuInteraction:(UIContextMenuInteraction*)interaction
                       configurationForMenuAtLocation:(CGPoint)point {
    BxGuiWindowHost* host = guiWindow;
    if (!host || host->closed || !host->contextMenuCallback || guiBrixDepth > 0 ||
        guiAppVisibility.load() == BxGuiPresentationHidden) {
        return nil;
    }
    location = point;
    host->hasContextMenuSource = false;
    auto result = std::make_shared<BxGuiContextMenuResult>();
    BxGuiContextMenuRecord* record = new BxGuiContextMenuRecord(
        host->contextMenuCallback, host->contextMenuContext, point.x, point.y, result);
    ++guiBrixDepth;
    uint32_t status = brixRunMainTaskFromNativeUntilDeadline(
        guiRunContextMenuCallback, record, brixMonotonicTimeNanoseconds() + kGuiContextMenuBudget);
    --guiBrixDepth;
    if (status == BxMainTaskDeadlineFailed) {
        delete record;
        return nil;
    }
    BxGuiMenu* menu = status == BxMainTaskDeadlineCompleted ? getMenu(result->menu) : nil;
    UIMenu* built = menu ? [menu buildMenu] : nil;
    if (!built.children.count) {
        return nil;
    }
    [host->contextMenu sendEventKind:kGuiMenuEventClosed index:0];
    host->contextMenu = menu;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu*(NSArray<UIMenuElement*>*) {
        return built;
    }];
}

- (UITargetedPreview*)contextMenuInteraction:(UIContextMenuInteraction*)interaction
                               configuration:(UIContextMenuConfiguration*)configuration
       highlightPreviewForItemWithIdentifier:(id<NSCopying>)identifier {
    return guiContextMenuPreview(guiWindow, location);
}

- (UITargetedPreview*)contextMenuInteraction:(UIContextMenuInteraction*)interaction
                               configuration:(UIContextMenuConfiguration*)configuration
         dismissalPreviewForItemWithIdentifier:(id<NSCopying>)identifier {
    return guiContextMenuPreview(guiWindow, location);
}

- (void)contextMenuInteraction:(UIContextMenuInteraction*)interaction
       willEndForConfiguration:(UIContextMenuConfiguration*)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    BxGuiWindowHost* host = guiWindow;
    if (!host) {
        return;
    }
    BxGuiMenu* menu = host->contextMenu;
    host->contextMenu = nil;
    host->hasContextMenuSource = false;
    [menu sendEventKind:kGuiMenuEventClosed index:0];
}

@end

static void
guiInstallContextMenuInteraction(BxGuiWindowHost* guiWindow) {
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    if (!root || guiWindow->closed || !guiWindow->contextMenuCallback) {
        return;
    }
    UIContextMenuInteraction* interaction = guiWindow->contextMenuInteraction;
    if (interaction && interaction.view == root) {
        return;
    }
    if (interaction.view) {
        [interaction.view removeInteraction:interaction];
    }
    if (!guiWindow->contextMenuDelegate) {
        guiWindow->contextMenuDelegate = [[BxGuiContextMenuDelegate alloc] init];
        guiWindow->contextMenuDelegate->guiWindow = guiWindow;
    }
    interaction = [[UIContextMenuInteraction alloc] initWithDelegate:guiWindow->contextMenuDelegate];
    guiWindow->contextMenuInteraction = interaction;
    [root addInteraction:interaction];
}

extern "C" void
brixGuiWindowSetContextMenuCallback(void* ptr, BxGuiContextMenuCallback callback, void* context) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->contextMenuCallback = callback;
    guiWindow->contextMenuContext = context;
    guiReplaceRoot(&guiWindow->contextMenuContextRoot, callback ? context : nullptr);
    if (callback) {
        guiInstallContextMenuInteraction(guiWindow);
    } else if (guiWindow->contextMenuInteraction.view) {
        [guiWindow->contextMenuInteraction.view removeInteraction:guiWindow->contextMenuInteraction];
        guiWindow->contextMenuInteraction = nil;
    }
}

extern "C" void
brixGuiWindowSetContextMenuSource(void* ptr, double x, double y, double width, double height) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->hasContextMenuSource = width > 0 && height > 0;
    guiWindow->contextMenuSource = CGRectMake(x, y, width, height);
}

extern "C" void* brixGuiStatusItemCreate(void) { return nullptr; }
extern "C" void brixGuiStatusItemRelease(void* item) {}
extern "C" void brixGuiStatusItemSetTitle(void* item, const char* title) {}
extern "C" void brixGuiStatusItemSetAutosaveName(void* item, const char* name) {}
extern "C" void brixGuiStatusItemSetImage(void* item, void* canvas, double width, double height, bool isTemplate) {}
extern "C" void brixGuiStatusItemSetMenu(void* item, void* menu) {}
extern "C" void brixGuiStatusItemSetContextMenu(void* item, void* menu) {}
extern "C" void brixGuiStatusItemSetCallback(void* item, BxGuiStatusItemCallback callback, void* context) {}
extern "C" void brixGuiStatusItemSetPanel(void* item, void* window) {}
extern "C" void* brixGuiStatusItemCreatePopover(void* item, double width, double height) { return nullptr; }
extern "C" void brixGuiStatusItemShowPopover(void* item) {}
extern "C" void brixGuiStatusItemClosePopover(void* item) {}
extern "C" double brixGuiStatusItemGetBound(void* item, uint32_t component) { return 0; }
extern "C" double brixGuiStatusItemGetScreenBound(void* item, uint32_t component) { return 0; }

extern "C" void*
brixGuiWindowCreate(const char* title, double width, double height) {
    UIScreen* screen = guiCurrentScreen(nullptr);
    BxGuiWindowHost* guiWindow = [[BxGuiWindowHost alloc] init];
    guiWindow->inputStreamState = std::make_shared<BxGuiInputStreamState>();
    guiWindow->boxHosts = [NSHashTable weakObjectsHashTable];
    guiWindow->textInputs = [NSHashTable weakObjectsHashTable];
    guiWindow->orientations = guiInfoOrientations();
    guiWindow->statusBarHidden = guiInfoStatusBarHidden();
    guiWindow->homeIndicatorAutoHidden = guiWindow->statusBarHidden;
    guiWindow->deferredScreenEdges = guiWindow->statusBarHidden ? UIRectEdgeAll : UIRectEdgeNone;
    CGSize screenSize = guiInitialScreenSize(guiWindow->orientations);
    guiWindow->contentWidth = screenSize.width;
    guiWindow->contentHeight = screenSize.height;
    guiWindow->scale = screen.scale;
    CAMetalLayer* layer = [[CAMetalLayer alloc] init];
    layer.frame = CGRectMake(0, 0, guiWindow->contentWidth, guiWindow->contentHeight);
    layer.contentsScale = guiWindow->scale;
    layer.opaque = YES;
    layer.hidden = YES;
    guiWindow->metalLayer = layer;
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    [center addObserver:guiWindow
               selector:@selector(keyboardWillChangeFrame:)
                   name:UIKeyboardWillChangeFrameNotification
                 object:nil];
    [center addObserver:guiWindow
               selector:@selector(keyboardDidChangeFrame:)
                   name:UIKeyboardDidChangeFrameNotification
                 object:nil];
    guiWindows.push_back(guiWindow);
    if (guiActiveScene) {
        [guiWindow attachToScene:guiActiveScene];
    }
    return (__bridge_retained void*)guiWindow;
}

extern "C" void
brixGuiWindowRetain(void* ptr) {
    if (ptr) {
        CFRetain(ptr);
    }
}

extern "C" void
brixGuiWindowRelease(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->closed = true;
    guiWindow->inputStreamState->cancel();
    [guiWindow cancelRenderFrame];
    [guiWindow finishFrameUpdate];
    guiReplaceRoot(&guiWindow->contentSizeContextRoot, nullptr);
    guiReplaceRoot(&guiWindow->backingScaleContextRoot, nullptr);
    guiReplaceRoot(&guiWindow->pointerContextRoot, nullptr);
    guiReplaceRoot(&guiWindow->touchContextRoot, nullptr);
    guiReplaceRoot(&guiWindow->eventContextRoot, nullptr);
    guiReplaceRoot(&guiWindow->wakeContextRoot, nullptr);
    guiReplaceRoot(&guiWindow->screenContextRoot, nullptr);
    guiReplaceRoot(&guiWindow->accessibilityContextRoot, nullptr);
    brixGuiWindowSetContextMenuCallback(ptr, nullptr, nullptr);
    guiWindow->accessibilityCallback = nullptr;
    guiWindow->accessibilityElements = nil;
    guiWindow->wakeCallback = nullptr;
    guiWindow->wakeContext = nullptr;
    guiWindow->screenCallback = nullptr;
    guiWindow->leadingBarItems = nil;
    guiWindow->trailingBarItems = nil;
    guiWindow->pendingLeadingBarItems = nil;
    guiWindow->pendingTrailingBarItems = nil;
    guiWindow->installedLeadingBarItems = nil;
    guiWindow->installedTrailingBarItems = nil;
    guiWindow->installedLeadingEntries = nil;
    guiWindow->installedTrailingEntries = nil;
    guiWindows.erase(std::remove(guiWindows.begin(), guiWindows.end(), guiWindow), guiWindows.end());
    [[NSNotificationCenter defaultCenter] removeObserver:guiWindow];
    [guiWindow detachFromScreen];
    CFBridgingRelease(ptr);
}

extern "C" void*
brixGuiWindowGetNativeWindow(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow && guiWindow->controller ? (__bridge void*)guiAppWindow : nullptr;
}

extern "C" void
brixGuiWindowShow(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow || guiWindow->closed) {
        return;
    }
    guiWindow->shown = true;
    guiPresentScreen(guiWindow);
}

extern "C" void
brixGuiWindowClose(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->shown = false;
    guiDismissScreen(guiWindow);
}

extern "C" void
brixGuiWindowSetInterfaceOrientations(void* ptr, uint32_t orientations) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    UIInterfaceOrientationMask mask = 0;
    if (orientations & 1) {
        mask |= UIInterfaceOrientationMaskPortrait;
    }
    if (orientations & 2) {
        mask |= UIInterfaceOrientationMaskPortraitUpsideDown;
    }
    if (orientations & 4) {
        mask |= UIInterfaceOrientationMaskLandscapeLeft;
    }
    if (orientations & 8) {
        mask |= UIInterfaceOrientationMaskLandscapeRight;
    }
    mask = mask ? mask : guiInfoOrientations();
    if (guiWindow->orientations == mask) {
        return;
    }
    guiWindow->orientations = mask;
    [guiWindow->controller setNeedsUpdateOfSupportedInterfaceOrientations];
}

extern "C" void
brixGuiWindowSetStatusBarHidden(void* ptr, bool hidden) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow || guiWindow->statusBarHidden == hidden) {
        return;
    }
    guiWindow->statusBarHidden = hidden;
    [guiWindow->controller setNeedsStatusBarAppearanceUpdate];
}

extern "C" void
brixGuiWindowSetStatusBarStyle(void* ptr, uint32_t style) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    UIStatusBarStyle next = style == 1 ? UIStatusBarStyleLightContent
        : style == 2 ? UIStatusBarStyleDarkContent
        : UIStatusBarStyleDefault;
    if (!guiWindow || guiWindow->statusBarStyle == next) {
        return;
    }
    guiWindow->statusBarStyle = next;
    guiPerformUIKit(^{
        [guiWindow->controller setNeedsStatusBarAppearanceUpdate];
    });
}

extern "C" void
brixGuiWindowSetHomeIndicatorAutoHidden(void* ptr, bool hidden) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow || guiWindow->homeIndicatorAutoHidden == hidden) {
        return;
    }
    guiWindow->homeIndicatorAutoHidden = hidden;
    [guiWindow->controller setNeedsUpdateOfHomeIndicatorAutoHidden];
}

extern "C" void
brixGuiWindowSetDeferredScreenEdges(void* ptr, uint32_t edges) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    UIRectEdge next = static_cast<UIRectEdge>(edges) & UIRectEdgeAll;
    if (!guiWindow || guiWindow->deferredScreenEdges == next) {
        return;
    }
    guiWindow->deferredScreenEdges = next;
    [guiWindow->controller setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
}

extern "C" void brixGuiWindowRejectDeferredClose(void* window) {}

extern "C" void
brixGuiWindowSetTitle(void* ptr, const char* title) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    NSString* next = title ? [NSString stringWithUTF8String:title] : @"";
    if ([guiWindow->screenTitle isEqualToString:next]) {
        return;
    }
    guiWindow->screenTitle = next;
    [guiWindow applyScreenItems];
}

extern "C" void
brixGuiWindowSetTransparent(void* ptr, bool windowTransparent, bool contentTransparent) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        guiWindow->metalLayer.opaque = !contentTransparent;
        guiWindow->showsSheetBackground = windowTransparent;
        [guiWindow applySheetBackground];
    }
}

extern "C" void brixGuiWindowSetAppearance(void* window, uint32_t appearance) {}
extern "C" void brixGuiWindowSetChrome(void* window, bool titlebarVisible, bool hasStoplightOffset, double x, double y, double anchor, double zoom) {}
extern "C" double brixGuiWindowGetStoplightEdge(void* window) { return 0; }
extern "C" void brixGuiWindowSetKind(void* window, uint32_t kind) {}
extern "C" void brixGuiWindowSetLevel(void* window, uint32_t level) {}
extern "C" uint32_t brixGuiWindowGetLevel(void* window) { return 0; }
extern "C" void brixGuiWindowSetAllowsZoom(void* window, bool allowsZoom) {}
extern "C" bool brixGuiWindowRequestDrag(void* window, uint64_t token) { return false; }
extern "C" void brixGuiWindowPerformTitlebarDoubleClick(void* window) {}
extern "C" void brixGuiWindowSetFullScreen(void* window, bool fullScreen) {}
extern "C" bool brixGuiWindowCanFullScreen(void* window) { return false; }
extern "C" void brixGuiWindowSetContentAnimatesFullScreen(void* window, bool animates) {}
extern "C" double brixGuiWindowGetFullScreenTransitionDuration(void* window) { return 0; }
extern "C" void brixGuiWindowSetContentSize(void* window, double width, double height) {}
extern "C" double brixGuiWindowGetPosition(void* window, uint32_t component) { return 0; }
extern "C" void brixGuiWindowSetPosition(void* window, double x, double y) {}
extern "C" void brixGuiWindowSetMovedCallback(void* window, BxGuiActionCallback callback, void* context) {}

extern "C" double
brixGuiWindowGetContentWidth(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->contentWidth : 0;
}

extern "C" double
brixGuiWindowGetContentHeight(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->contentHeight : 0;
}

extern "C" void*
brixGuiWindowGetDisplayColorSpace(void* ptr) {
    static CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return colorSpace;
}

extern "C" bool
brixGuiWindowDisplayIsWideGamut(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    UITraitCollection* traits = root.window ? root.window.traitCollection : root.traitCollection;
    if (!traits || traits.displayGamut == UIDisplayGamutUnspecified) {
        for (UIScene* scene in UIApplication.sharedApplication.connectedScenes) {
            if ([scene isKindOfClass:UIWindowScene.class]) {
                traits = static_cast<UIWindowScene*>(scene).traitCollection;
                break;
            }
        }
    }
    return traits.displayGamut == UIDisplayGamutP3;
}

extern "C" void
brixGuiWindowSetContentSizeChangedCallback(void* ptr, BxGuiSizeCallback callback, void* context) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->contentSizeCallback = callback;
    guiWindow->contentSizeContext = context;
    guiReplaceRoot(&guiWindow->contentSizeContextRoot, context);
}

extern "C" double
brixGuiWindowGetBackingScaleFactor(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow && guiWindow->scale > 0 ? guiWindow->scale : 1.0;
}

extern "C" void
brixGuiWindowSetBackingScaleChangedCallback(void* ptr, BxGuiActionCallback callback, void* context) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->backingScaleCallback = callback;
    guiWindow->backingScaleContext = context;
    guiReplaceRoot(&guiWindow->backingScaleContextRoot, context);
}

extern "C" void
brixGuiWindowSetPointerCallback(void* ptr, BxGuiPointerCallback callback, void* context) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->pointerCallback = callback;
    guiWindow->pointerContext = context;
    guiReplaceRoot(&guiWindow->pointerContextRoot, context);
}

extern "C" void
brixGuiWindowSetTouchCallback(void* ptr, BxGuiTouchCallback callback, void* context) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->touchCallback = callback;
    guiWindow->touchContext = context;
    guiReplaceRoot(&guiWindow->touchContextRoot, context);
}

extern "C" void
brixGuiWindowSetEventCallback(void* ptr, BxGuiWindowEventCallback callback, void* context) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->eventCallback = callback;
    guiWindow->eventContext = context;
    guiReplaceRoot(&guiWindow->eventContextRoot, context);
}

extern "C" void brixGuiWindowSetTextActionCallback(void* window, BxGuiWindowTextActionCallback callback, void* context) {}
extern "C" void brixGuiWindowSetTextInputActive(void* window, bool active) {}
extern "C" void brixGuiWindowSetKeyPressHandled(void* window, bool handled) {}
extern "C" void brixGuiWindowSetUndoState(void* window, bool canUndo, const char* undoTitle, bool canRedo, const char* redoTitle) {}
extern "C" void brixGuiWindowClearCommandShortcuts(void* window) {}
extern "C" void brixGuiWindowAddCommandShortcut(void* window, uint32_t key, const char* characters, uint64_t modifiers) {}
extern "C" void brixGuiWindowSetTextInputContext(
    void* window,
    const char* before,
    const char* selected,
    double x,
    double y,
    double width,
    double height
) {}
extern "C" void brixGuiWindowDiscardTextComposition(void* window) {}
extern "C" bool brixGuiWindowDebugTextInputActive(void* window) { return false; }
extern "C" void brixGuiWindowSetCursorStyle(void* window, uint32_t cursorStyle, void* cursorImage, bool captured) {}
extern "C" uint32_t brixGuiWindowDebugCursorStyle(void* window) { return 0; }
extern "C" void brixGuiWindowDebugSetPointerOverCanvas(void* window, bool value) {}
extern "C" uint64_t brixGuiWindowDebugCursorRectRefreshCount(void* window) { return 0; }
extern "C" bool brixGuiWindowDebugCursorRectsEnabled(void* window) { return false; }
extern "C" const char* brixGuiWindowGetEventText(void* window) { return ""; }
extern "C" bool brixGuiWindowFocusCanvas(void* window) { return true; }
extern "C" bool brixGuiWindowRequestPeerFocus(void* window, void* peer);
extern "C" bool brixGuiWindowPeerHasFocus(void* window, void* peer);

extern "C" double
brixGuiWindowGetKeyboardInset(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? [guiWindow keyboardInset] : 0;
}

extern "C" bool brixGuiWindowDebugPeerAt(void* window, void* peer, double x, double y) { return false; }

extern "C" void
brixGuiWindowBeginFrame(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        [guiWindow beginFrameUpdate];
    }
}

extern "C" void
brixGuiWindowCommitFrame(void* ptr, void* canvas, double damageX, double damageY, double damageWidth, double damageHeight) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        guiRefreshPrimaryScroller(guiWindow);
        [guiWindow finishFrameUpdate];
        [guiWindow noteAccessibilityChanged];
    }
}

extern "C" bool brixGuiWindowCopyPresentedPixels(void* window, void* canvas) { return false; }
extern "C" int64_t brixGuiWindowPresentedSurfaceCount(void* window) { return 0; }
extern "C" int64_t brixGuiWindowPresentationOrientationCheck(void* window) { return 0; }

extern "C" void
brixGuiWindowCommitMetalFrame(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        guiRefreshPrimaryScroller(guiWindow);
        [guiWindow finishFrameUpdate];
        [guiWindow noteAccessibilityChanged];
    }
}

extern "C" void*
brixGuiWindowGetMetalLayer(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow && !guiWindow->closed ? (__bridge void*)guiWindow->metalLayer : nullptr;
}

extern "C" bool
brixGuiWindowSetCanvasLayer(void* ptr, void* layerPointer) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    CALayer* layer = (__bridge CALayer*)layerPointer;
    if (!guiWindow || guiWindow->closed || layer != guiWindow->metalLayer) {
        return false;
    }
    layer.hidden = NO;
    return true;
}

extern "C" void
brixGuiWindowResetCanvasLayer(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        guiWindow->metalLayer.hidden = YES;
    }
}

extern "C" int32_t
brixGuiWindowPresentationVisibility(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow || !guiWindow->controller || guiWindow->closed || guiWindowSuspended(guiWindow)) {
        return BxGuiPresentationHidden;
    }
    return guiAppVisibility.load();
}

extern "C" void
brixGuiWindowSetPresentationPending(void* ptr, bool pending) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->presentationPending = pending;
    if (!pending && guiWindow->presentationHeldFrame) {
        guiWindow->presentationHeldFrame = false;
        if (guiWindow->renderScheduled && !guiWindow->closed) {
            guiFrameSchedulerRequest(guiWindow);
        }
    }
}

extern "C" uint64_t brixGuiWindowFrameFiredNanoseconds(void* window) { return 0; }
extern "C" void brixGuiWindowNoteFrameReady(void* window, uint64_t fired, uint64_t ready) {}

extern "C" int32_t
brixGuiWindowGetMaximumFramesPerSecond(void* window) {
    return static_cast<int32_t>(guiCurrentScreen(getWindow(window)).maximumFramesPerSecond);
}

extern "C" void
brixGuiWindowAbortFrame(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        [guiWindow finishFrameUpdate];
    }
}

extern "C" void
brixGuiWindowRequestFrame(void* ptr, BxGuiActionCallback callback, void* context, uint64_t notBeforeNanoseconds) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow && callback) {
        [guiWindow requestRenderFrameWithCallback:callback context:context notBefore:notBeforeNanoseconds];
    }
}

extern "C" void
brixGuiWindowWakeFrame(void* ptr) {
    [getWindow(ptr) wakeFrame];
}

extern "C" bool
brixGuiWindowPresentsCanvas(void* window) {
    return false;
}

extern "C" void
brixGuiWindowCancelFrame(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        [guiWindow cancelRenderFrame];
    }
}

extern "C" uint64_t
brixGuiWindowGetLastFrameTargetTimeNanoseconds(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->lastFrameTargetTimeNanoseconds : 0;
}

extern "C" uint64_t
brixGuiWindowGetLastFrameRefreshIntervalNanoseconds(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->lastFrameRefreshIntervalNanoseconds : 0;
}

extern "C" double
brixGuiWindowGetLastFrameEventTime(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->lastFrameEventTimeSeconds : 0;
}

extern "C" double
brixGuiEventClockSeconds(void) {
    return [[NSProcessInfo processInfo] systemUptime];
}

static const uint64_t kGuiAccessibilityBudgetNanoseconds = 100000000ull;
static const int64_t kGuiAccessibilityNoticeNanoseconds = 250000000ll;

enum : uint32_t {
    kGuiAccessibilityText = 1,
    kGuiAccessibilityHeading = 2,
    kGuiAccessibilityButton = 3,
    kGuiAccessibilityLink = 4,
    kGuiAccessibilityImage = 5,
    kGuiAccessibilityToggle = 6,
    kGuiAccessibilityTextField = 7,
};

enum : uint32_t {
    kGuiAccessibilityDisabled = 1,
    kGuiAccessibilitySelected = 2,
};

static UIAccessibilityTraits
guiAccessibilityTraits(uint32_t role, uint32_t flags) {
    UIAccessibilityTraits traits = UIAccessibilityTraitNone;
    switch (role) {
        case kGuiAccessibilityText: traits = UIAccessibilityTraitStaticText; break;
        case kGuiAccessibilityHeading: traits = UIAccessibilityTraitHeader | UIAccessibilityTraitStaticText; break;
        case kGuiAccessibilityButton: traits = UIAccessibilityTraitButton; break;
        case kGuiAccessibilityLink: traits = UIAccessibilityTraitLink; break;
        case kGuiAccessibilityImage: traits = UIAccessibilityTraitImage; break;
        case kGuiAccessibilityToggle: traits = UIAccessibilityTraitButton | UIAccessibilityTraitToggleButton; break;
        default: break;
    }
    if (flags & kGuiAccessibilityDisabled) {
        traits |= UIAccessibilityTraitNotEnabled;
    }
    if (flags & kGuiAccessibilitySelected) {
        traits |= UIAccessibilityTraitSelected;
    }
    return traits;
}

static UIView*
guiAccessibilityPeerView(void* peer) {
    id object = peer ? (__bridge id)peer : nil;
    if (![object isKindOfClass:[BxGuiTextInputHost class]]) {
        return nil;
    }
    UIView* control = static_cast<BxGuiTextInputHost*>(object)->control;
    return control.window && !control.hidden ? control : nil;
}

@implementation BxGuiWindowHost (BxGuiAccessibility)

- (NSArray*)rootAccessibilityElements {
    if ((!accessibilityElements || accessibilityStale) && accessibilityCallback && !closed && guiBrixDepth == 0) {
        accessibilityQuerying = true;
        BxGuiActionCallbackRecord* record =
            new BxGuiActionCallbackRecord(accessibilityCallback, accessibilityContext, 0, false);
        ++guiBrixDepth;
        uint64_t deadline = brixMonotonicTimeNanoseconds() + kGuiAccessibilityBudgetNanoseconds;
        if (brixRunMainTaskFromNativeUntilDeadline(guiRunActionCallback, record, deadline) == BxMainTaskDeadlineFailed) {
            delete record;
        }
        --guiBrixDepth;
        accessibilityQuerying = false;
    }
    return accessibilityElements ?: @[];
}

- (void)noteAccessibilityChanged {
    if (!accessibilityElements) {
        return;
    }
    accessibilityStale = true;
    if (accessibilityNoticeQueued || !UIAccessibilityIsVoiceOverRunning()) {
        return;
    }
    accessibilityNoticeQueued = true;
    __weak BxGuiWindowHost* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kGuiAccessibilityNoticeNanoseconds), dispatch_get_main_queue(), ^{
        BxGuiWindowHost* host = weakSelf;
        if (!host) {
            return;
        }
        host->accessibilityNoticeQueued = false;
        if (host->appeared && host->accessibilityStale && UIAccessibilityIsVoiceOverRunning()) {
            UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
        }
    });
}

- (BOOL)scrollForAccessibility:(UIAccessibilityScrollDirection)direction {
    UIScrollView* scroller = [controller contentScrollViewForEdge:NSDirectionalRectEdgeTop];
    if (!scroller || !scroller.scrollEnabled) {
        return NO;
    }
    CGFloat page = scroller.bounds.size.height;
    UIEdgeInsets inset = scroller.adjustedContentInset;
    CGFloat lowest = -inset.top;
    CGFloat highest = std::max(lowest, scroller.contentSize.height + inset.bottom - page);
    CGPoint offset = scroller.contentOffset;
    if (direction == UIAccessibilityScrollDirectionDown || direction == UIAccessibilityScrollDirectionNext) {
        offset.y = std::min(highest, offset.y + page * 0.8);
    } else if (direction == UIAccessibilityScrollDirectionUp || direction == UIAccessibilityScrollDirectionPrevious) {
        offset.y = std::max(lowest, offset.y - page * 0.8);
    } else {
        return NO;
    }
    if (offset.y == scroller.contentOffset.y) {
        return NO;
    }
    [scroller setContentOffset:offset animated:NO];
    UIAccessibilityPostNotification(UIAccessibilityPageScrolledNotification, nil);
    return YES;
}

@end

extern "C" void
brixGuiWindowSetAccessibilityCallback(void* ptr, BxGuiActionCallback callback, void* context) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return;
    }
    guiWindow->accessibilityCallback = callback;
    guiWindow->accessibilityContext = context;
    guiReplaceRoot(&guiWindow->accessibilityContextRoot, context);
}

extern "C" void
brixGuiWindowBeginAccessibility(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        guiWindow->pendingAccessibilityElements = [NSMutableArray array];
    }
}

extern "C" void
brixGuiWindowAddAccessibilityElement(
    void* ptr,
    uint32_t role,
    const char* label,
    const char* value,
    double x,
    double y,
    double width,
    double height,
    uint32_t flags,
    void* peer
) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    NSMutableArray* pending = guiWindow ? guiWindow->pendingAccessibilityElements : nil;
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    if (!pending || !root) {
        return;
    }
    UIView* peerView = guiAccessibilityPeerView(peer);
    if (peerView) {
        [pending addObject:peerView];
        return;
    }
    UIAccessibilityElement* element = [[UIAccessibilityElement alloc] initWithAccessibilityContainer:root];
    element.accessibilityLabel = guiOptionalString(label);
    element.accessibilityValue = guiOptionalString(value);
    element.accessibilityTraits = guiAccessibilityTraits(role, flags);
    element.accessibilityFrameInContainerSpace = CGRectMake(x, y, width, height);
    [pending addObject:element];
}

extern "C" void
brixGuiWindowCommitAccessibility(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow || !guiWindow->pendingAccessibilityElements) {
        return;
    }
    guiWindow->accessibilityElements = [guiWindow->pendingAccessibilityElements copy];
    guiWindow->pendingAccessibilityElements = nil;
    guiWindow->accessibilityStale = false;
    if (!guiWindow->accessibilityQuerying && guiWindow->appeared && UIAccessibilityIsVoiceOverRunning()) {
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
    }
}

extern "C" uint64_t brixGuiWindowDebugViewCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugLayerCount(void* window) { return 0; }
extern "C" void brixGuiWindowDebugInjectContentSize(void* window, double width, double height) {}
extern "C" bool brixGuiWindowDebugInjectTransactionalContentSize(
    void* window,
    double width,
    double height,
    uint64_t budgetNanoseconds
) { return false; }
extern "C" void brixGuiWindowDebugInjectBackingScaleChange(void* window) {}
extern "C" void
brixGuiWindowDebugSendMouseClick(void* ptr, double x, double y) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow || guiWindow->closed || !guiWindow->pointerCallback) {
        return;
    }
    uint64_t pointerId = ++guiWindow->nextTouchId;
    double time = CACurrentMediaTime();
    uintptr_t source = reinterpret_cast<uintptr_t>((__bridge void*)guiWindow);
    uint32_t kinds[] = {0, 1, 2, 5};
    uint64_t buttons[] = {0, 1, 0, 0};
    for (size_t index = 0; index < 4; ++index) {
        guiSchedulePointerCallback(
            guiWindow->inputStreamState,
            source,
            guiWindow->pointerCallback,
            guiWindow->pointerContext,
            kinds[index],
            pointerId,
            4,
            buttons[index],
            x,
            y,
            0,
            0,
            time,
            kinds[index] == 1 || kinds[index] == 2 ? 1 : 0
        );
    }
}

extern "C" void
brixGuiWindowDebugPostMouseClick(void* ptr, double x, double y) {
    brixGuiWindowDebugSendMouseClick(ptr, x, y);
}

extern "C" bool brixGuiWindowDebugPerformUndoMenu(void* window, bool redoes) { return false; }
extern "C" void brixGuiAppDebugMainLoopProbeStart(uint64_t intervalNanoseconds) {}
extern "C" int64_t brixGuiAppDebugMainLoopProbeValue(int32_t field) { return 0; }
extern "C" void brixGuiWindowDebugInjectPointerEvent(
    void* window,
    uint32_t eventKind,
    uint64_t pointerId,
    uint32_t deviceKind,
    uint32_t button,
    uint64_t buttons,
    uint64_t modifiers,
    double x,
    double y,
    double deltaX,
    double deltaY,
    double orderingTime,
    uint32_t clickCount,
    bool isPrecise,
    uint64_t phase,
    uint64_t momentumPhase
) {}

extern "C" uint64_t
brixGuiWindowDebugInputEventCount(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->inputStreamState->eventsReceived : 0;
}

extern "C" uint64_t
brixGuiWindowDebugInputCallbacksScheduled(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->inputStreamState->callbacksScheduled : 0;
}

extern "C" uint64_t
brixGuiWindowDebugInputCallbacksServiced(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->inputStreamState->callbacksServiced : 0;
}

extern "C" uint64_t
brixGuiWindowDebugInputCoalescedCount(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->inputStreamState->eventsCoalesced : 0;
}

extern "C" uint64_t
brixGuiWindowDebugInputBarrierCount(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->inputStreamState->barriersReceived : 0;
}

extern "C" uint64_t
brixGuiWindowDebugInputPendingCount(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->inputStreamState->pendingCallbacks : 0;
}

extern "C" uint64_t
brixGuiWindowDebugInputPendingHighWaterMark(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiWindow->inputStreamState->pendingHighWaterMark : 0;
}

extern "C" uint64_t brixGuiWindowDebugResizeNotificationCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugResizeCallbacksServiced(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugResizeCoalescedCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugResizePendingCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugResizePendingHighWaterMark(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugResizeFrameCommitCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugResizeFramesPerCallbackHighWaterMark(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugResizeObsoleteSizeRenderCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugBackingScaleNotificationCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugBackingScaleCallbacksServiced(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugBackingScaleCoalescedCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugBackingScalePendingCount(void* window) { return 0; }
extern "C" uint64_t brixGuiWindowDebugBackingScalePendingHighWaterMark(void* window) { return 0; }

extern "C" void* brixGuiMaterialCreate(void) { return nullptr; }
extern "C" void brixGuiMaterialRelease(void* material) {}
extern "C" void brixGuiMaterialSetContainer(void* material, void* window, void* boxHost, int32_t depth) {}
extern "C" void brixGuiMaterialSetFrame(
    void* material,
    double x,
    double y,
    double width,
    double height,
    uint32_t kind,
    double opacity,
    bool visible
) {}
extern "C" void brixGuiMaterialSetMask(void* material, void* canvas, double width, double height, double cap) {}

enum : uint32_t {
    kGuiScrollChangeOffset = 1,
    kGuiScrollChangeDragBegan = 2,
    kGuiScrollChangeDragEnded = 4,
    kGuiScrollChangeDecelerationBegan = 8,
    kGuiScrollChangeDecelerationEnded = 16,
};

enum : uint32_t {
    kGuiScrollOptionScrollsX = 1,
    kGuiScrollOptionScrollsY = 2,
    kGuiScrollOptionBouncesX = 4,
    kGuiScrollOptionBouncesY = 8,
    kGuiScrollOptionAlwaysBouncesX = 16,
    kGuiScrollOptionAlwaysBouncesY = 32,
};

@interface BxGuiBoxClipView : UIView

@property(nonatomic, weak) BxGuiBoxHost* host;

@end

@interface BxGuiBoxContentView : UIView
@end

@interface BxGuiScrollTouchView : BxGuiTouchForwardingView

@property(nonatomic, weak) BxGuiBoxHost* host;

@end

@interface BxGuiScrollHostView : UIScrollView

@property(nonatomic, weak) BxGuiBoxHost* host;
@property(nonatomic, strong) BxGuiScrollTouchView* touchView;

@end

@interface BxGuiBoxHost : NSObject <UIScrollViewDelegate> {
@public
    __weak BxGuiWindowHost* guiWindow;
    BxGuiBoxClipView* clipView;
    BxGuiScrollHostView* scrollView;
    BxGuiBoxContentView* contentView;
    UIEdgeInsets maskRadii;
    CGRect maskBounds;
    uint32_t scrollOptions;
    CGPoint rangeMinimum;
    CGPoint rangeMaximum;
    CGPoint placedScroll;
    CGRect contentFrame;
    CGPoint contentShift;
    bool hasScrollRange;
    bool suppressesScroll;
    bool dragging;
    bool decelerating;
    bool scrollViewPrecedesApp;
    uint32_t scrollChanges;
}

- (void)noteScrollChange:(uint32_t)change;
- (void)endDeceleration;
- (void)applyScrollOptions;
- (void)applyScrollRange;
- (void)applyContentFrame;
- (void)rebuildScrollView;

@end

static BxGuiBoxHost*
getBoxHost(void* ptr) {
    return (__bridge BxGuiBoxHost*)ptr;
}

static void
guiNotePrimaryScrollerChanged(BxGuiWindowHost* guiWindow) {
    if (guiWindow) {
        guiWindow->primaryScrollerDirty = true;
    }
}

static void
guiRefreshPrimaryScroller(BxGuiWindowHost* guiWindow) {
    if (!guiWindow || !guiWindow->primaryScrollerDirty) {
        return;
    }
    guiWindow->primaryScrollerDirty = false;
    BxGuiBoxHost* primary = nil;
    CGFloat primaryArea = 0;
    for (BxGuiBoxHost* host in guiWindow->boxHosts) {
        BxGuiBoxClipView* clipView = host->clipView;
        if (!(host->scrollOptions & kGuiScrollOptionScrollsY) || !clipView.window || clipView.hidden) {
            continue;
        }
        CGRect bounds = clipView.bounds;
        CGFloat area = bounds.size.width * bounds.size.height;
        if (area > primaryArea) {
            primary = host;
            primaryArea = area;
        }
    }
    for (BxGuiBoxHost* host in guiWindow->boxHosts) {
        BOOL scrollsToTop = host == primary;
        if (host->scrollView.scrollsToTop != scrollsToTop) {
            host->scrollView.scrollsToTop = scrollsToTop;
        }
    }
    UIScrollView* content = primary ? primary->scrollView : nil;
    UIViewController* controller = guiWindow->controller;
    if (controller && [controller contentScrollViewForEdge:NSDirectionalRectEdgeTop] != content) {
        [controller setContentScrollView:content forEdge:NSDirectionalRectEdgeAll];
    }
}

static bool
guiSetViewGeometry(UIView* view, CGRect frame, double a, double b, double c, double d) {
    double determinant = a * d - b * c;
    bool linear = std::isfinite(a) && std::isfinite(b) && std::isfinite(c) && std::isfinite(d) &&
        std::fabs(determinant) > 1e-12;
    CGAffineTransform transform = linear ? CGAffineTransformMake(a, b, c, d, 0, 0) : CGAffineTransformIdentity;
    CGSize size = CGSizeMake(std::max<CGFloat>(0, frame.size.width), std::max<CGFloat>(0, frame.size.height));
    CALayer* layer = view.layer;
    bool changed = false;
    if (!CGPointEqualToPoint(layer.anchorPoint, CGPointZero)) {
        layer.anchorPoint = CGPointZero;
        changed = true;
    }
    if (!CGAffineTransformEqualToTransform(view.transform, transform)) {
        view.transform = transform;
        changed = true;
    }
    CGRect bounds = view.bounds;
    if (!CGSizeEqualToSize(bounds.size, size)) {
        view.bounds = CGRectMake(bounds.origin.x, bounds.origin.y, size.width, size.height);
        changed = true;
    }
    if (!CGPointEqualToPoint(view.center, frame.origin)) {
        view.center = frame.origin;
        changed = true;
    }
    return changed;
}

@implementation BxGuiBoxClipView

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    if (self.hidden || self.alpha < 0.01 || !self.userInteractionEnabled || ![self pointInside:point withEvent:event]) {
        return nil;
    }
    CAShapeLayer* mask = (CAShapeLayer*)self.layer.mask;
    if ([mask isKindOfClass:[CAShapeLayer class]] && !CGPathContainsPoint(mask.path, nullptr, point, false)) {
        return nil;
    }
    if (guiViewCoversPoint(self, point)) {
        return nil;
    }
    UIView* hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}

@end

@implementation BxGuiBoxContentView

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* hit = [super hitTest:point withEvent:event];
    if (!hit || hit == self) {
        return nil;
    }
    return guiUncoveredHit(hit, self, point);
}

@end

@implementation BxGuiScrollTouchView

- (BxGuiWindowHost*)guiWindow {
    BxGuiBoxHost* host = self.host;
    return host ? host->guiWindow : nil;
}

@end

struct BxGuiTouchContext {
    uint32_t allows;
    bool inScroller;
};

static BxGuiTouchContext guiTouchContextAt(BxGuiWindowHost* guiWindow, UIView* hit, CGPoint rootPoint);
static UIView* guiBrixHitTest(BxGuiWindowHost* guiWindow, CGPoint rootPoint);

@implementation BxGuiScrollHostView

- (void)layoutSubviews {
    [super layoutSubviews];
    self.touchView.frame = self.bounds;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)recognizer {
    BxGuiBoxHost* host = self.host;
    BxGuiWindowHost* guiWindow = host ? host->guiWindow : nil;
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    if (root && recognizer == self.panGestureRecognizer) {
        UIPanGestureRecognizer* pan = self.panGestureRecognizer;
        CGPoint translation = [pan translationInView:root];
        CGPoint location = [pan locationInView:root];
        CGPoint start = CGPointMake(location.x - translation.x, location.y - translation.y);
        bool horizontal = std::fabs(translation.x) > std::fabs(translation.y);
        uint32_t scrolls = horizontal ? kGuiScrollOptionScrollsX : kGuiScrollOptionScrollsY;
        if (!(host->scrollOptions & scrolls)) {
            return NO;
        }
        BxGuiTouchContext context = guiTouchContextAt(guiWindow, guiBrixHitTest(guiWindow, start), start);
        if (!(context.allows & (horizontal ? kGuiTouchAllowsPanX : kGuiTouchAllowsPanY))) {
            return NO;
        }
    }
    return [super gestureRecognizerShouldBegin:recognizer];
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* hit = [super hitTest:point withEvent:event];
    return hit == self ? self.touchView : hit;
}

@end

static BxGuiScrollHostView*
guiMakeScrollView(BxGuiBoxHost* host) {
    BxGuiScrollHostView* scrollView = [[BxGuiScrollHostView alloc] initWithFrame:CGRectZero];
    scrollView.host = host;
    scrollView.delegate = host;
    scrollView.opaque = NO;
    scrollView.backgroundColor = nil;
    scrollView.clipsToBounds = NO;
    scrollView.multipleTouchEnabled = YES;
    scrollView.isAccessibilityElement = NO;
    scrollView.showsHorizontalScrollIndicator = NO;
    scrollView.showsVerticalScrollIndicator = NO;
    scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    scrollView.automaticallyAdjustsScrollIndicatorInsets = NO;
    scrollView.scrollsToTop = NO;
    scrollView.delaysContentTouches = NO;
    scrollView.canCancelContentTouches = YES;
    scrollView.scrollEnabled = NO;
    scrollView.bouncesHorizontally = NO;
    scrollView.bouncesVertically = NO;
    scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;

    BxGuiScrollTouchView* touchView = [[BxGuiScrollTouchView alloc] initWithFrame:CGRectZero];
    touchView.host = host;
    touchView.opaque = NO;
    touchView.backgroundColor = nil;
    touchView.multipleTouchEnabled = YES;
    touchView.isAccessibilityElement = NO;
    scrollView.touchView = touchView;
    [scrollView addSubview:touchView];
    return scrollView;
}

static void
guiAttachEarlyBoxHosts(BxGuiWindowHost* guiWindow) {
    UIView* root = guiWindow->rootView;
    for (BxGuiBoxHost* host in guiWindow->boxHosts.allObjects) {
        if (host->scrollViewPrecedesApp) {
            [host rebuildScrollView];
        }
        UIView* parent = host->clipView.superview;
        if (root && (!parent || ([parent isKindOfClass:[BxGuiRootView class]] && parent != root))) {
            [root addSubview:host->clipView];
        }
    }
    for (BxGuiBoxHost* host in guiWindow->boxHosts.allObjects) {
        guiCommitViewCovers(host->clipView, guiViewCovers(host->clipView));
    }
    guiNotePrimaryScrollerChanged(guiWindow);
}

@implementation BxGuiBoxHost

- (void)noteScrollChange:(uint32_t)change {
    if (suppressesScroll && change == kGuiScrollChangeOffset) {
        return;
    }
    scrollChanges |= change;
    [guiWindow wakeFrame];
}

- (void)applyScrollOptions {
    bool scrollsX = (scrollOptions & kGuiScrollOptionScrollsX) != 0;
    bool scrollsY = (scrollOptions & kGuiScrollOptionScrollsY) != 0;
    scrollView.scrollEnabled = scrollsX || scrollsY;
    scrollView.bouncesHorizontally = scrollsX && (scrollOptions & kGuiScrollOptionBouncesX) != 0;
    scrollView.bouncesVertically = scrollsY && (scrollOptions & kGuiScrollOptionBouncesY) != 0;
    scrollView.alwaysBounceHorizontal = scrollsX && (scrollOptions & kGuiScrollOptionAlwaysBouncesX) != 0;
    scrollView.alwaysBounceVertical = scrollsY && (scrollOptions & kGuiScrollOptionAlwaysBouncesY) != 0;
    scrollView.directionalLockEnabled = scrollsX && scrollsY;
}

- (void)rebuildScrollView {
    BxGuiScrollHostView* previous = scrollView;
    BxGuiScrollHostView* next = guiMakeScrollView(self);
    next.frame = previous.frame;
    next.scrollsToTop = previous.scrollsToTop;
    scrollView = next;
    [self applyScrollOptions];
    [self applyScrollRange];
    suppressesScroll = true;
    next.contentOffset = previous.contentOffset;
    suppressesScroll = false;
    [next addSubview:contentView];
    previous.delegate = nil;
    [clipView insertSubview:next aboveSubview:previous];
    [previous removeFromSuperview];
    scrollViewPrecedesApp = false;
}

- (void)applyScrollRange {
    if (!hasScrollRange) {
        return;
    }
    CGSize size = scrollView.bounds.size;
    UIEdgeInsets inset = UIEdgeInsetsMake(-rangeMinimum.y, -rangeMinimum.x, 0, 0);
    CGSize contentSize = CGSizeMake(
        std::max<CGFloat>(0, rangeMaximum.x + size.width),
        std::max<CGFloat>(0, rangeMaximum.y + size.height)
    );
    if (!UIEdgeInsetsEqualToEdgeInsets(scrollView.contentInset, inset)) {
        scrollView.contentInset = inset;
    }
    if (!CGSizeEqualToSize(scrollView.contentSize, contentSize)) {
        scrollView.contentSize = contentSize;
    }
}

- (void)applyContentFrame {
    CGRect frame = CGRectOffset(contentFrame, contentShift.x, contentShift.y);
    if (!CGRectEqualToRect(contentView.frame, frame)) {
        contentView.frame = frame;
    }
    if (!CGPointEqualToPoint(contentView.bounds.origin, contentFrame.origin)) {
        contentView.bounds = contentFrame;
    }
    if (!scrollView.scrollEnabled) {
        CGPoint offset = CGPointMake(placedScroll.x + contentShift.x, placedScroll.y + contentShift.y);
        if (!CGPointEqualToPoint(scrollView.contentOffset, offset)) {
            suppressesScroll = true;
            scrollView.contentOffset = offset;
            suppressesScroll = false;
        }
    }
}

- (void)scrollViewDidScroll:(UIScrollView*)view {
    [self noteScrollChange:kGuiScrollChangeOffset];
}

- (void)endDeceleration {
    if (!decelerating) {
        return;
    }
    decelerating = false;
    [self noteScrollChange:kGuiScrollChangeDecelerationEnded];
}

- (void)scrollViewWillBeginDragging:(UIScrollView*)view {
    [self endDeceleration];
    dragging = true;
    [self noteScrollChange:kGuiScrollChangeDragBegan];
}

- (void)scrollViewDidEndDragging:(UIScrollView*)view willDecelerate:(BOOL)decelerate {
    dragging = false;
    [self noteScrollChange:kGuiScrollChangeDragEnded];
}

- (void)scrollViewWillBeginDecelerating:(UIScrollView*)view {
    decelerating = true;
    [self noteScrollChange:kGuiScrollChangeDecelerationBegan];
}

- (void)scrollViewDidEndDecelerating:(UIScrollView*)view {
    [self endDeceleration];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView*)view {
    [self noteScrollChange:kGuiScrollChangeOffset];
}

- (void)scrollViewDidScrollToTop:(UIScrollView*)view {
    [self noteScrollChange:kGuiScrollChangeOffset];
}

@end

extern "C" void*
brixGuiBoxHostCreate(void* windowPtr) {
    BxGuiWindowHost* guiWindow = getWindow(windowPtr);
    if (!guiWindow || guiWindow->closed) {
        return nullptr;
    }
    BxGuiBoxHost* host = [[BxGuiBoxHost alloc] init];
    host->guiWindow = guiWindow;

    BxGuiBoxClipView* clipView = [[BxGuiBoxClipView alloc] initWithFrame:CGRectZero];
    clipView.host = host;
    clipView.clipsToBounds = YES;
    clipView.opaque = NO;
    clipView.backgroundColor = nil;
    clipView.multipleTouchEnabled = YES;
    clipView.isAccessibilityElement = NO;

    BxGuiScrollHostView* scrollView = guiMakeScrollView(host);

    BxGuiBoxContentView* contentView = [[BxGuiBoxContentView alloc] initWithFrame:CGRectZero];
    contentView.opaque = NO;
    contentView.backgroundColor = nil;
    contentView.multipleTouchEnabled = YES;
    contentView.isAccessibilityElement = NO;

    [scrollView addSubview:contentView];
    [clipView addSubview:scrollView];
    [guiWindow->rootView addSubview:clipView];

    host->clipView = clipView;
    host->scrollView = scrollView;
    host->contentView = contentView;
    host->scrollViewPrecedesApp = !UIApplication.sharedApplication;
    [guiWindow->boxHosts addObject:host];
    return (__bridge_retained void*)host;
}

extern "C" void
brixGuiBoxHostRelease(void* ptr) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return;
    }
    BxGuiWindowHost* guiWindow = host->guiWindow;
    UIView* parent = host->clipView.superview;
    for (UIView* child in [host->contentView.subviews copy]) {
        if (parent) {
            [parent addSubview:child];
        } else {
            [child removeFromSuperview];
        }
    }
    host->scrollView.delegate = nil;
    [host->clipView removeFromSuperview];
    if (guiWindow) {
        [guiWindow->boxHosts removeObject:host];
        guiNotePrimaryScrollerChanged(guiWindow);
    }
    CFBridgingRelease(ptr);
}

extern "C" void
brixGuiBoxHostSetParent(void* ptr, void* parentPtr) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    BxGuiBoxHost* parent = getBoxHost(parentPtr);
    if (!host) {
        return;
    }
    BxGuiWindowHost* guiWindow = host->guiWindow;
    UIView* nextParent = parent ? static_cast<UIView*>(parent->contentView) : guiWindow ? guiWindow->rootView : nil;
    if (!nextParent || host->clipView.superview == nextParent) {
        return;
    }
    [nextParent addSubview:host->clipView];
    guiNotePrimaryScrollerChanged(guiWindow);
}

extern "C" void
brixGuiBoxHostSetFrame(
    void* ptr,
    double x,
    double y,
    double width,
    double height,
    double a,
    double b,
    double c,
    double d,
    double contentX,
    double contentY,
    double contentWidth,
    double contentHeight,
    double scrollX,
    double scrollY,
    bool visible
) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return;
    }
    CGSize previousSize = host->clipView.bounds.size;
    BOOL wasHidden = host->clipView.hidden;
    guiSetViewGeometry(host->clipView, CGRectMake(x, y, width, height), a, b, c, d);
    CGRect bounds = host->clipView.bounds;
    if (!CGSizeEqualToSize(host->scrollView.frame.size, bounds.size) ||
        !CGPointEqualToPoint(host->scrollView.frame.origin, CGPointZero)) {
        host->scrollView.frame = bounds;
        [host applyScrollRange];
    }
    host->contentFrame = CGRectMake(
        contentX,
        contentY,
        std::max(0.0, contentWidth),
        std::max(0.0, contentHeight)
    );
    host->placedScroll = CGPointMake(scrollX, scrollY);
    [host applyContentFrame];
    host->clipView.hidden = !visible;
    if (!CGSizeEqualToSize(previousSize, bounds.size) || wasHidden != host->clipView.hidden) {
        guiNotePrimaryScrollerChanged(host->guiWindow);
    }
}

extern "C" void
brixGuiBoxHostSetCornerRadii(void* ptr, double left, double top, double right, double bottom) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return;
    }
    CALayer* layer = host->clipView.layer;
    if (left <= 0 && top <= 0 && right <= 0 && bottom <= 0) {
        if (layer.mask) {
            layer.mask = nil;
        }
        return;
    }
    UIEdgeInsets radii = UIEdgeInsetsMake(top, left, bottom, right);
    CGRect bounds = host->clipView.bounds;
    if (layer.mask && UIEdgeInsetsEqualToEdgeInsets(host->maskRadii, radii) &&
        CGRectEqualToRect(host->maskBounds, bounds)) {
        return;
    }
    host->maskRadii = radii;
    host->maskBounds = bounds;

    double width = bounds.size.width;
    double height = bounds.size.height;
    double k = 0.5522847498307936;
    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, nullptr, left, 0);
    CGPathAddLineToPoint(path, nullptr, width - right, 0);
    CGPathAddCurveToPoint(path, nullptr, width - right + right * k, 0, width, top - top * k, width, top);
    CGPathAddLineToPoint(path, nullptr, width, height - bottom);
    CGPathAddCurveToPoint(
        path, nullptr, width, height - bottom + bottom * k, width - right + right * k, height, width - right, height);
    CGPathAddLineToPoint(path, nullptr, left, height);
    CGPathAddCurveToPoint(path, nullptr, left - left * k, height, 0, height - bottom + bottom * k, 0, height - bottom);
    CGPathAddLineToPoint(path, nullptr, 0, top);
    CGPathAddCurveToPoint(path, nullptr, 0, top - top * k, left - left * k, 0, left, 0);
    CGPathCloseSubpath(path);

    CAShapeLayer* mask = [CAShapeLayer layer];
    mask.frame = bounds;
    mask.path = path;
    layer.mask = mask;
    CGPathRelease(path);
}

extern "C" bool
brixGuiBoxHostHasParent(void* ptr, void* parentPtr) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    BxGuiBoxHost* parent = getBoxHost(parentPtr);
    return host && parent && host->clipView.superview == parent->contentView;
}

extern "C" bool
brixGuiBoxHostFrameEquals(
    void* ptr,
    double x,
    double y,
    double width,
    double height,
    double contentX,
    double contentY,
    double contentWidth,
    double contentHeight
) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return false;
    }
    return CGRectEqualToRect(host->clipView.frame, CGRectMake(x, y, width, height)) &&
        CGRectEqualToRect(host->contentView.frame, CGRectMake(contentX, contentY, contentWidth, contentHeight));
}

extern "C" bool
brixGuiBoxHostContentOriginEquals(void* ptr, double x, double y) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    return host && CGPointEqualToPoint(host->contentView.bounds.origin, CGPointMake(x, y));
}

extern "C" bool
brixGuiBoxHostClips(void* ptr) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    return host && host->clipView.clipsToBounds;
}

extern "C" bool
brixGuiBoxHostHasRoundedClip(void* ptr) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    return host && host->clipView.layer.mask != nil;
}

extern "C" bool
brixGuiBoxHostIsAccessibilityTransparent(void* ptr) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    return host && !host->clipView.isAccessibilityElement && !host->scrollView.isAccessibilityElement &&
        !host->contentView.isAccessibilityElement;
}

extern "C" void
brixGuiBoxHostSetScrollOptions(void* ptr, uint32_t options) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host || host->scrollOptions == options) {
        return;
    }
    host->scrollOptions = options;
    [host applyScrollOptions];
    guiNotePrimaryScrollerChanged(host->guiWindow);
}

extern "C" void
brixGuiBoxHostSetScrollRange(
    void* ptr,
    double minX,
    double minY,
    double maxX,
    double maxY,
    double offsetX,
    double offsetY
) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return;
    }
    bool initial = !host->hasScrollRange;
    host->rangeMinimum = CGPointMake(std::min(0.0, minX), std::min(0.0, minY));
    host->rangeMaximum = CGPointMake(std::max(host->rangeMinimum.x, maxX), std::max(host->rangeMinimum.y, maxY));
    host->hasScrollRange = true;
    [host applyScrollRange];
    if (initial) {
        host->suppressesScroll = true;
        [host->scrollView setContentOffset:CGPointMake(offsetX, offsetY) animated:NO];
        host->suppressesScroll = false;
        host->scrollChanges &= ~kGuiScrollChangeOffset;
    }
}

extern "C" void
brixGuiBoxHostSetContentShift(void* ptr, double x, double y) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    CGPoint shift = CGPointMake(x, y);
    if (!host || CGPointEqualToPoint(host->contentShift, shift)) {
        return;
    }
    host->contentShift = shift;
    [host applyContentFrame];
}

extern "C" void
brixGuiBoxHostScrollTo(void* ptr, double x, double y) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return;
    }
    UIScrollView* scrollView = host->scrollView;
    host->suppressesScroll = true;
    [scrollView setContentOffset:CGPointMake(x, y) animated:NO];
    host->suppressesScroll = false;
    host->scrollChanges &= ~kGuiScrollChangeOffset;
    if (!scrollView.decelerating) {
        [host endDeceleration];
    }
}

extern "C" uint32_t
brixGuiBoxHostTakeScrollChanges(void* ptr) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return 0;
    }
    uint32_t changes = host->scrollChanges;
    host->scrollChanges = 0;
    return changes;
}

extern "C" double
brixGuiBoxHostGetScrollOffset(void* ptr, uint32_t component) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return 0;
    }
    CGPoint offset = host->scrollView.contentOffset;
    return component == 0 ? offset.x : offset.y;
}

extern "C" uint32_t
brixGuiBoxHostGetScrollState(void* ptr) {
    BxGuiBoxHost* host = getBoxHost(ptr);
    if (!host) {
        return 0;
    }
    return (host->scrollView.tracking ? 1u : 0u) | (host->dragging ? 2u : 0u) | (host->decelerating ? 4u : 0u);
}

static const double kGuiGlideStepSeconds = 1.0 / 120.0;
static const double kGuiMomentumMinimumSpeed = 60.0;
static const CFTimeInterval kGuiMomentumInterruptSeconds = 3.0;
static const uint32_t kGuiTouchDeviceKind = 4;
static const uint32_t kGuiPointerScroll = 4;
static const uint32_t kGuiPointerMagnify = 7;
static const uint64_t kGuiPhaseBegan = 1;
static const uint64_t kGuiPhaseChanged = 4;
static const uint64_t kGuiPhaseEnded = 8;
static const uint64_t kGuiPhaseCancelled = 16;

static uint32_t
guiTouchActionAllows(uint32_t action) {
    switch (action) {
        case kGuiTouchActionNone: return 0;
        case kGuiTouchActionPanX: return kGuiTouchAllowsPanX;
        case kGuiTouchActionPanY: return kGuiTouchAllowsPanY;
        default: return kGuiTouchAllowsAll;
    }
}

static BxGuiTouchContext
guiTouchContextAt(BxGuiWindowHost* guiWindow, UIView* hit, CGPoint rootPoint) {
    BxGuiTouchContext context = {kGuiTouchAllowsAll, false};
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    UIView* cover = guiWindow ? guiWindow->coverLayer : nil;
    if (!root || !([hit isDescendantOfView:root] || (cover && [hit isDescendantOfView:cover]))) {
        return context;
    }
    std::vector<BxGuiBoxHost*> hosts;
    for (UIView* cursor = hit; cursor && cursor != root && cursor != cover; cursor = cursor.superview) {
        if (![cursor isKindOfClass:[BxGuiBoxClipView class]]) {
            continue;
        }
        BxGuiBoxHost* host = static_cast<BxGuiBoxClipView*>(cursor).host;
        if (!host) {
            continue;
        }
        hosts.push_back(host);
        if (host->scrollView.scrollEnabled) {
            context.inScroller = true;
            break;
        }
    }
    for (const BxGuiTouchClaim& claim : guiWindow->touchClaims) {
        BxGuiBoxHost* host = claim.host;
        bool reached = claim.atRoot ? !context.inScroller : std::find(hosts.begin(), hosts.end(), host) != hosts.end();
        if (!reached) {
            continue;
        }
        CGPoint point = host ? [host->contentView convertPoint:rootPoint fromView:root] : rootPoint;
        if (CGRectContainsPoint(claim.rect, point)) {
            context.allows &= claim.allows;
        }
    }
    return context;
}

static UIView*
guiBrixHitTest(BxGuiWindowHost* guiWindow, CGPoint rootPoint) {
    UIView* root = guiWindow->rootView;
    UIView* cover = guiWindow->coverLayer;
    if (cover && cover.superview && !cover.hidden) {
        UIView* hit = [cover hitTest:[cover convertPoint:rootPoint fromView:root] withEvent:nil];
        if (hit) {
            return hit;
        }
    }
    return [root hitTest:rootPoint withEvent:nil];
}

static bool
guiIsBrixTouchView(BxGuiWindowHost* guiWindow, UIView* view) {
    return view && (view == guiWindow->rootView || [view isKindOfClass:[BxGuiScrollTouchView class]]);
}

extern "C" void
brixGuiWindowBeginTouchClaims(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        guiWindow->pendingTouchClaims.clear();
    }
}

extern "C" void
brixGuiWindowAddTouchClaim(
    void* ptr,
    void* hostPtr,
    double x,
    double y,
    double width,
    double height,
    uint32_t action
) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow || !(width > 0) || !(height > 0)) {
        return;
    }
    BxGuiTouchClaim claim;
    claim.host = getBoxHost(hostPtr);
    claim.atRoot = hostPtr == nullptr;
    claim.rect = CGRectMake(x, y, width, height);
    claim.allows = guiTouchActionAllows(action);
    guiWindow->pendingTouchClaims.push_back(claim);
}

extern "C" void
brixGuiWindowCommitTouchClaims(void* ptr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        guiWindow->touchClaims.swap(guiWindow->pendingTouchClaims);
        guiWindow->pendingTouchClaims.clear();
    }
}

@implementation BxGuiPanRecognizer

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.eventTime = event.timestamp;
    [super touchesBegan:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.eventTime = event.timestamp;
    [super touchesMoved:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.eventTime = event.timestamp;
    [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.eventTime = event.timestamp;
    [super touchesCancelled:touches withEvent:event];
}

@end

@implementation BxGuiPinchRecognizer

- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.eventTime = event.timestamp;
    [super touchesBegan:touches withEvent:event];
}

- (void)touchesMoved:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.eventTime = event.timestamp;
    [super touchesMoved:touches withEvent:event];
}

- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.eventTime = event.timestamp;
    [super touchesEnded:touches withEvent:event];
}

- (void)touchesCancelled:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    self.eventTime = event.timestamp;
    [super touchesCancelled:touches withEvent:event];
}

@end

@implementation BxGuiWindowHost (BxGuiGestures)

- (BxGuiPanRecognizer*)addPanRecognizerTo:(UIView*)view {
    BxGuiPanRecognizer* pan = [[BxGuiPanRecognizer alloc] initWithTarget:self action:@selector(rootPanChanged:)];
    pan.delegate = self;
    pan.cancelsTouchesInView = NO;
    pan.delaysTouchesEnded = NO;
    [view addGestureRecognizer:pan];
    return pan;
}

- (BxGuiPinchRecognizer*)addPinchRecognizerTo:(UIView*)view {
    BxGuiPinchRecognizer* pinch = [[BxGuiPinchRecognizer alloc] initWithTarget:self action:@selector(rootPinchChanged:)];
    pinch.delegate = self;
    pinch.cancelsTouchesInView = NO;
    pinch.delaysTouchesEnded = NO;
    [view addGestureRecognizer:pinch];
    return pinch;
}

- (void)installRootGestures:(UIView*)view {
    rootPan = [self addPanRecognizerTo:view];
    rootPinch = [self addPinchRecognizerTo:view];
}

- (void)installCoverGestures:(UIView*)view {
    coverPan = [self addPanRecognizerTo:view];
    coverPinch = [self addPinchRecognizerTo:view];
}

- (bool)isBrixPan:(UIGestureRecognizer*)recognizer {
    return recognizer && (recognizer == rootPan || recognizer == coverPan);
}

- (bool)isBrixPinch:(UIGestureRecognizer*)recognizer {
    return recognizer && (recognizer == rootPinch || recognizer == coverPinch);
}

- (void)dispatchGestureKind:(uint32_t)kind
                      point:(CGPoint)point
                     deltaX:(double)deltaX
                     deltaY:(double)deltaY
                      phase:(uint64_t)phase
                   momentum:(uint64_t)momentum
                  pointerId:(uint64_t)pointerId
                       time:(double)time {
    if (!pointerCallback || closed) {
        return;
    }
    guiSchedulePointerCallback(
        inputStreamState,
        reinterpret_cast<uintptr_t>(self),
        pointerCallback,
        pointerContext,
        kind,
        pointerId,
        kGuiTouchDeviceKind,
        0,
        point.x,
        point.y,
        deltaX,
        deltaY,
        time,
        0,
        true,
        phase,
        momentum
    );
}

- (void)interruptMomentumAt:(CGPoint)point time:(double)time {
    if (momentumUntil <= 0) {
        return;
    }
    bool active = CACurrentMediaTime() < momentumUntil;
    momentumUntil = 0;
    if (active) {
        [self dispatchGestureKind:kGuiPointerScroll
                            point:point
                           deltaX:0
                           deltaY:0
                            phase:0
                         momentum:kGuiPhaseCancelled
                        pointerId:momentumPointerId
                             time:time];
    }
}

- (void)rootPanChanged:(BxGuiPanRecognizer*)pan {
    UIView* root = rootView;
    if (!root || closed) {
        return;
    }
    CGPoint point = [pan locationInView:root];
    double time = pan.eventTime;
    auto scroll = [&](double deltaX, double deltaY, uint64_t phase, uint64_t momentum) {
        [self dispatchGestureKind:kGuiPointerScroll
                            point:point
                           deltaX:deltaX
                           deltaY:deltaY
                            phase:phase
                         momentum:momentum
                        pointerId:self->panPointerId
                             time:time];
    };
    auto scrollTranslation = [&] {
        CGPoint translation = [pan translationInView:root];
        if (translation.x == 0 && translation.y == 0) {
            return;
        }
        [pan setTranslation:CGPointZero inView:root];
        scroll(-translation.x, -translation.y, kGuiPhaseChanged, 0);
    };
    switch (pan.state) {
        case UIGestureRecognizerStateBegan:
            panPointerId = primaryTouch ? primaryTouchId : 0;
            [pan setTranslation:CGPointZero inView:root];
            scroll(0, 0, kGuiPhaseBegan, 0);
            break;
        case UIGestureRecognizerStateChanged:
            scrollTranslation();
            break;
        case UIGestureRecognizerStateEnded: {
            scrollTranslation();
            scroll(0, 0, kGuiPhaseEnded, 0);
            CGPoint velocity = [pan velocityInView:root];
            if (std::hypot(velocity.x, velocity.y) < kGuiMomentumMinimumSpeed) {
                break;
            }
            scroll(-velocity.x * kGuiGlideStepSeconds, -velocity.y * kGuiGlideStepSeconds, 0, kGuiPhaseBegan);
            scroll(0, 0, 0, kGuiPhaseChanged);
            scroll(0, 0, 0, kGuiPhaseEnded);
            momentumUntil = CACurrentMediaTime() + kGuiMomentumInterruptSeconds;
            momentumPointerId = panPointerId;
            break;
        }
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            scroll(0, 0, kGuiPhaseCancelled, 0);
            break;
        default:
            break;
    }
}

- (void)rootPinchChanged:(BxGuiPinchRecognizer*)pinch {
    UIView* root = rootView;
    if (!root || closed) {
        return;
    }
    CGPoint point = [pinch locationInView:root];
    double time = pinch.eventTime;
    double magnification = pinch.scale - 1;
    auto magnify = [&](double delta, uint64_t phase) {
        [self dispatchGestureKind:kGuiPointerMagnify
                            point:point
                           deltaX:delta
                           deltaY:0
                            phase:phase
                         momentum:0
                        pointerId:0
                             time:time];
    };
    switch (pinch.state) {
        case UIGestureRecognizerStateBegan:
            pinch.scale = 1;
            magnify(0, kGuiPhaseBegan);
            break;
        case UIGestureRecognizerStateChanged:
        case UIGestureRecognizerStateEnded:
            if (magnification != 0) {
                pinch.scale = 1;
                magnify(magnification, kGuiPhaseChanged);
            }
            if (pinch.state == UIGestureRecognizerStateEnded) {
                magnify(0, kGuiPhaseEnded);
            }
            break;
        case UIGestureRecognizerStateCancelled:
        case UIGestureRecognizerStateFailed:
            magnify(0, kGuiPhaseCancelled);
            break;
        default:
            break;
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)recognizer shouldReceiveTouch:(UITouch*)touch {
    bool isPan = [self isBrixPan:recognizer];
    if (!isPan && ![self isBrixPinch:recognizer]) {
        return YES;
    }
    UIView* root = rootView;
    UIView* view = touch.view;
    if (closed || !root || !guiIsBrixTouchView(self, view)) {
        return NO;
    }
    CGPoint point = [touch locationInView:root];
    BxGuiTouchContext context = guiTouchContextAt(self, view, point);
    if (context.inScroller && context.allows != 0) {
        return NO;
    }
    if (isPan) {
        [self interruptMomentumAt:point time:touch.timestamp];
    }
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)recognizer {
    UIView* root = rootView;
    if (closed || !root) {
        return NO;
    }
    if ([self isBrixPan:recognizer]) {
        UIPanGestureRecognizer* pan = static_cast<UIPanGestureRecognizer*>(recognizer);
        CGPoint translation = [pan translationInView:root];
        CGPoint location = [pan locationInView:root];
        CGPoint start = CGPointMake(location.x - translation.x, location.y - translation.y);
        BxGuiTouchContext context = guiTouchContextAt(self, guiBrixHitTest(self, start), start);
        if (context.allows == 0) {
            return YES;
        }
        bool horizontal = std::fabs(translation.x) > std::fabs(translation.y);
        return !context.inScroller && (context.allows & (horizontal ? kGuiTouchAllowsPanX : kGuiTouchAllowsPanY)) != 0;
    }
    if ([self isBrixPinch:recognizer]) {
        CGPoint location = [recognizer locationInView:root];
        BxGuiTouchContext context = guiTouchContextAt(self, guiBrixHitTest(self, location), location);
        return context.allows == 0 || (!context.inScroller && (context.allows & kGuiTouchAllowsZoom) != 0);
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)recognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer*)other {
    return ([self isBrixPan:recognizer] && [self isBrixPinch:other]) ||
        ([self isBrixPinch:recognizer] && [self isBrixPan:other]);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer*)recognizer
    shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer*)other {
    return [self isBrixPan:recognizer] && [other isKindOfClass:[UIScreenEdgePanGestureRecognizer class]];
}

@end

static UIView*
guiPeerView(void* peer) {
    if (!peer) {
        return nil;
    }
    id object = (__bridge id)peer;
    if ([object isKindOfClass:[BxGuiBoxHost class]]) {
        return static_cast<BxGuiBoxHost*>(object)->clipView;
    }
    if ([object isKindOfClass:[BxGuiTextInputHost class]]) {
        return static_cast<BxGuiTextInputHost*>(object)->peerView;
    }
    return [object isKindOfClass:[UIView class]] ? static_cast<UIView*>(object) : nil;
}

static BxGuiRootView*
guiPeerRootView(UIView* view) {
    for (UIView* cursor = view.superview; cursor; cursor = cursor.superview) {
        if ([cursor isKindOfClass:[BxGuiRootView class]]) {
            return static_cast<BxGuiRootView*>(cursor);
        }
    }
    return nil;
}

static BxGuiPeerCovers*
guiPeerCovers(void* peer, bool creates) {
    UIView* view = guiPeerView(peer);
    BxGuiPeerCovers* covers = guiViewCovers(view);
    if (!covers && creates && view) {
        covers = [[BxGuiPeerCovers alloc] init];
        objc_setAssociatedObject(view, &guiPeerCoversKey, covers, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return covers;
}

static void
guiApplyCoverMask(UIView* view, BxGuiPeerCovers* covers) {
    if ([view isKindOfClass:[BxGuiBoxClipView class]]) {
        return;
    }
    if (covers->local.empty()) {
        view.layer.mask = nil;
        return;
    }
    UIBezierPath* covered = [UIBezierPath bezierPath];
    for (const BxGuiCover& cover : covers->local) {
        [covered appendPath:[UIBezierPath bezierPathWithRoundedRect:cover.rect cornerRadius:cover.radius]];
    }
    CGPathRef open =
        CGPathCreateCopyBySubtractingPath([UIBezierPath bezierPathWithRect:view.bounds].CGPath, covered.CGPath, false);
    CAShapeLayer* mask = [CAShapeLayer layer];
    mask.frame = view.bounds;
    mask.path = open;
    CGPathRelease(open);
    view.layer.mask = mask;
}

extern "C" void
brixGuiWindowAddPeer(void* ptr, void* peer, bool ownsKeys, bool ownsCursor) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    UIView* view = guiPeerView(peer);
    if (guiWindow && view && !view.superview && guiWindow->rootView) {
        [guiWindow->rootView addSubview:view];
    }
}

extern "C" void
brixGuiPeerSetContainer(void* ptr, void* peer, void* boxHostPtr) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    BxGuiBoxHost* boxHost = getBoxHost(boxHostPtr);
    UIView* view = guiPeerView(peer);
    UIView* parent = boxHost ? static_cast<UIView*>(boxHost->contentView) : guiWindow ? guiWindow->rootView : nil;
    if (!view || !parent || view.superview == parent) {
        return;
    }
    BOOL hadFocus = view.isFirstResponder;
    [parent addSubview:view];
    if (hadFocus && view.window) {
        [view becomeFirstResponder];
    }
}

extern "C" void
brixGuiPeerDetach(void* peer) {
    [guiPeerView(peer) removeFromSuperview];
}

extern "C" void
brixGuiPeerSetFrame(
    void* peer,
    double x,
    double y,
    double width,
    double height,
    double a,
    double b,
    double c,
    double d
) {
    UIView* view = guiPeerView(peer);
    if (view && view.superview) {
        guiSetViewGeometry(view, CGRectMake(x, y, width, height), a, b, c, d);
    }
}

extern "C" void
brixGuiPeerSetVisible(void* peer, bool visible) {
    UIView* view = guiPeerView(peer);
    if (view && view.hidden == visible) {
        view.hidden = !visible;
    }
}

extern "C" void
brixGuiPeerSetOpacity(void* peer, double opacity) {
    UIView* view = guiPeerView(peer);
    if (view && view.alpha != opacity) {
        view.alpha = opacity;
    }
}

extern "C" void brixGuiPeerSetPassesScroll(void* peer, bool passesScroll) {}
extern "C" void brixGuiPeerDispatchKeyEvent(void* peer, void* event) {}

extern "C" void
brixGuiPeerBeginCovers(void* peer) {
    BxGuiPeerCovers* covers = guiPeerCovers(peer, false);
    if (covers) {
        covers->pending.clear();
    }
}

extern "C" void
brixGuiPeerAddCover(void* peer, double x, double y, double width, double height, double radius) {
    BxGuiPeerCovers* covers = guiPeerCovers(peer, true);
    if (covers) {
        covers->pending.push_back({CGRectMake(x, y, width, height), static_cast<CGFloat>(radius)});
    }
}

static void
guiCommitViewCovers(UIView* view, BxGuiPeerCovers* covers) {
    if (!covers || !view || (covers->pending.empty() && covers->local.empty())) {
        return;
    }
    CGRect bounds = view.bounds;
    UIView* root = covers->pending.empty() ? nil : guiPeerRootView(view);
    std::vector<BxGuiCover> local;
    if (root) {
        for (const BxGuiCover& cover : covers->pending) {
            CGRect rect = [view convertRect:cover.rect fromView:root];
            if (CGRectIntersectsRect(rect, bounds)) {
                local.push_back({rect, cover.radius});
            }
        }
    }
    bool same = local.size() == covers->local.size() && CGRectEqualToRect(bounds, covers->bounds);
    for (size_t index = 0; same && index < local.size(); ++index) {
        same = CGRectEqualToRect(local[index].rect, covers->local[index].rect) &&
            local[index].radius == covers->local[index].radius;
    }
    if (same) {
        return;
    }
    covers->local.swap(local);
    covers->bounds = bounds;
    guiApplyCoverMask(view, covers);
}

extern "C" void
brixGuiPeerCommitCovers(void* peer) {
    guiCommitViewCovers(guiPeerView(peer), guiPeerCovers(peer, false));
}

extern "C" bool
brixGuiPeerIsCoveredAt(void* peer, double windowX, double windowY) {
    UIView* view = guiPeerView(peer);
    UIView* root = guiPeerRootView(view);
    if (!view || !root) {
        return false;
    }
    return guiViewCoversPoint(view, [view convertPoint:CGPointMake(windowX, windowY) fromView:root]);
}

extern "C" uint32_t
brixGuiPeerDebugCoverCount(void* peer) {
    BxGuiPeerCovers* covers = guiPeerCovers(peer, false);
    return covers ? static_cast<uint32_t>(covers->pending.size()) : 0;
}

extern "C" double
brixGuiPeerDebugCoverBound(void* peer, uint32_t index, uint32_t component) {
    BxGuiPeerCovers* covers = guiPeerCovers(peer, false);
    if (!covers || index >= covers->pending.size()) {
        return 0;
    }
    const BxGuiCover& cover = covers->pending[index];
    switch (component) {
        case 0: return CGRectGetMinX(cover.rect);
        case 1: return CGRectGetMinY(cover.rect);
        case 2: return CGRectGetWidth(cover.rect);
        case 3: return CGRectGetHeight(cover.rect);
        default: return cover.radius;
    }
}

extern "C" bool
brixGuiPeerDebugShowsPoint(void* peer, double x, double y) {
    UIView* view = guiPeerView(peer);
    UIView* root = guiPeerRootView(view);
    if (!view || !root || view.hidden) {
        return false;
    }
    CGPoint local = [view convertPoint:CGPointMake(x, y) fromView:root];
    return CGRectContainsPoint(view.bounds, local) && !guiViewCoversPoint(view, local);
}

extern "C" bool brixGuiPeerDebugCursorAt(void* peer, double x, double y) { return false; }

static bool
guiFocusTextInput(BxGuiTextInputHost* input) {
    UIView<UITextInput>* control = input->control;
    if (!control.isFirstResponder && ![control becomeFirstResponder]) {
        return false;
    }
    NSRange selection = input->hasLastSelection ? guiClampRange(input->lastSelection, [input text].length) : NSMakeRange(0, 0);
    if (input->hasLastSelection && !NSEqualRanges([input selectedRange], selection)) {
        [input selectRange:selection];
    }
    return true;
}

static void
guiResumePendingFocus(BxGuiWindowHost* guiWindow) {
    if (!guiWindow || !guiWindow->pendingFocusInput) {
        return;
    }
    __weak BxGuiWindowHost* weakWindow = guiWindow;
    guiPerformUIKit(^{
        BxGuiWindowHost* window = weakWindow;
        BxGuiTextInputHost* input = window ? window->pendingFocusInput : nil;
        if (!input || input->releasing || !input->control.window) {
            return;
        }
        window->pendingFocusInput = nil;
        guiFocusTextInput(input);
    });
}

extern "C" bool
brixGuiWindowRequestPeerFocus(void* ptr, void* peer) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (guiWindow) {
        guiWindow->pendingFocusInput = nil;
    }
    id object = peer ? (__bridge id)peer : nil;
    if ([object isKindOfClass:[BxGuiTextInputHost class]]) {
        BxGuiTextInputHost* input = object;
        if (input->releasing) {
            return false;
        }
        if (!input->control.window) {
            if (guiWindow) {
                guiWindow->pendingFocusInput = input;
            }
            return false;
        }
        return guiFocusTextInput(input);
    }
    UIView* view = guiPeerView(peer);
    return view && view.window && (view.isFirstResponder || [view becomeFirstResponder]);
}

extern "C" bool
brixGuiWindowPeerHasFocus(void* ptr, void* peer) {
    id object = peer ? (__bridge id)peer : nil;
    if ([object isKindOfClass:[BxGuiTextInputHost class]]) {
        return static_cast<BxGuiTextInputHost*>(object)->control.isFirstResponder;
    }
    return guiPeerView(peer).isFirstResponder;
}

@interface BxGuiPopupMetalView : UIView
@end

@implementation BxGuiPopupMetalView

+ (Class)layerClass {
    return [CAMetalLayer class];
}

@end

@interface BxGuiPopupView : BxGuiTouchForwardingView

@property(nonatomic, weak) BxGuiPopupHost* popup;

@end

@interface BxGuiPopupLayerView : UIView
@end

@interface BxGuiPopupHost : NSObject {
@public
    __weak BxGuiWindowHost* guiWindow;
    BxGuiPopupView* view;
    BxGuiPopupMetalView* metalView;
    BxGuiBoxHost* boxHost;
    CGRect contentFrame;
    bool shown;
    bool passesPointer;
    bool hasShadow;
    bool coversChrome;
    bool hidesStatusBar;
    std::atomic<bool> presentationPending;
}

- (void)hide;

@end

static BxGuiPopupHost*
getPopup(void* ptr) {
    return (__bridge BxGuiPopupHost*)ptr;
}

static bool
guiPopupIsLive(BxGuiPopupHost* popup) {
    if (!popup) {
        return false;
    }
    BxGuiWindowHost* guiWindow = popup->guiWindow;
    return guiWindow && !guiWindow->closed;
}

static UIView*
guiHostChainContainer(BxGuiBoxHost* host, UIView* root) {
    while (host) {
        UIView* parent = host->clipView.superview;
        if ([parent isKindOfClass:[BxGuiBoxContentView class]] &&
            [parent.superview isKindOfClass:[BxGuiScrollHostView class]]) {
            host = static_cast<BxGuiScrollHostView*>(parent.superview).host;
        } else {
            return [parent isKindOfClass:[BxGuiPopupView class]] ? parent : root;
        }
    }
    return root;
}

static BxGuiPopupLayerView*
guiPopupLayer(BxGuiWindowHost* guiWindow) {
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    if (!root || guiWindow->closed) {
        return nil;
    }
    BxGuiPopupLayerView* layer = guiWindow->popupLayer;
    if (layer && layer.superview == root) {
        return layer;
    }
    layer = [[BxGuiPopupLayerView alloc] initWithFrame:root.bounds];
    layer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    layer.opaque = NO;
    layer.backgroundColor = nil;
    layer.multipleTouchEnabled = YES;
    layer.isAccessibilityElement = NO;
    guiWindow->popupLayer = layer;
    [root addSubview:layer];
    return layer;
}

static BxGuiPopupHost*
guiCoveringPopup(BxGuiWindowHost* guiWindow) {
    for (BxGuiPopupHost* popup in guiWindow->popupHosts.reverseObjectEnumerator) {
        if (popup->shown && popup->coversChrome) {
            return popup;
        }
    }
    return nil;
}

static bool
guiIsCovered(BxGuiWindowHost* guiWindow) {
    return guiCoveringPopup(guiWindow) != nil;
}

static bool
guiCoverHidesBars(BxGuiWindowHost* guiWindow) {
    BxGuiPopupHost* popup = guiCoveringPopup(guiWindow);
    return popup && popup->hidesStatusBar;
}

static void
guiCoverChanged(BxGuiWindowHost* guiWindow) {
    UIViewController* controller = guiWindow ? guiWindow->controller : nil;
    if (!controller) {
        return;
    }
    guiPerformUIKit(^{
        [UIView animateWithDuration:0.25 animations:^{
            [controller setNeedsStatusBarAppearanceUpdate];
        }];
        [controller setNeedsUpdateOfHomeIndicatorAutoHidden];
    });
}

static void
guiAlignCoverLayer(BxGuiWindowHost* guiWindow) {
    UIView* layer = guiWindow ? guiWindow->coverLayer : nil;
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    UIView* window = layer.superview;
    if (!layer || !root || !window || root.window != window) {
        return;
    }
    CGRect frame = [root convertRect:root.bounds toView:window];
    if (CGRectEqualToRect(layer.frame, frame)) {
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.frame = frame;
    [CATransaction commit];
}

static UIView*
guiCoverLayer(BxGuiWindowHost* guiWindow) {
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    UIWindow* window = root.window;
    if (!window || guiWindow->closed) {
        return nil;
    }
    UIView* layer = guiWindow->coverLayer;
    if (!layer) {
        layer = [[BxGuiPopupLayerView alloc] initWithFrame:root.bounds];
        layer.opaque = NO;
        layer.backgroundColor = nil;
        layer.multipleTouchEnabled = YES;
        layer.isAccessibilityElement = NO;
        [guiWindow installCoverGestures:layer];
        guiWindow->coverLayer = layer;
    }
    if (layer.superview != window || window.subviews.lastObject != layer) {
        [window addSubview:layer];
    }
    guiAlignCoverLayer(guiWindow);
    return layer;
}

static void
guiReleaseCoverLayer(BxGuiWindowHost* guiWindow) {
    [guiWindow->coverLayer removeFromSuperview];
    guiWindow->coverLayer = nil;
    guiWindow->coverPan = nil;
    guiWindow->coverPinch = nil;
}

static bool
guiPopupWantsCover(BxGuiPopupHost* popup) {
    if (popup->coversChrome) {
        return true;
    }
    for (BxGuiPopupHost* other in popup->guiWindow->popupHosts) {
        if (other == popup) {
            return false;
        }
        if (other->shown && other->coversChrome) {
            return true;
        }
    }
    return false;
}

static void
guiPopupAttach(BxGuiPopupHost* popup) {
    BxGuiWindowHost* guiWindow = popup->guiWindow;
    UIView* layer = guiPopupWantsCover(popup) ? guiCoverLayer(guiWindow) : guiPopupLayer(guiWindow);
    if (!layer || popup->view.superview == layer) {
        return;
    }
    BxGuiPopupView* above = nil;
    bool passed = false;
    for (BxGuiPopupHost* other in guiWindow->popupHosts) {
        if (other == popup) {
            passed = true;
        } else if (passed && other->view.superview == layer) {
            above = other->view;
            break;
        }
    }
    if (above) {
        [layer insertSubview:popup->view belowSubview:above];
    } else {
        [layer addSubview:popup->view];
    }
}

static void
guiPopupApplyShadow(BxGuiPopupHost* popup) {
    CALayer* layer = popup->view.layer;
    if (!popup->hasShadow) {
        layer.shadowOpacity = 0;
        return;
    }
    layer.shadowColor = [UIColor blackColor].CGColor;
    layer.shadowOpacity = 0.22;
    layer.shadowRadius = 8;
    layer.shadowOffset = CGSizeMake(0, 6);
}

@implementation BxGuiRootView (BxGuiPopups)

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        guiInstallContextMenuInteraction(self.guiWindow);
    }
}

- (void)didAddSubview:(UIView*)subview {
    [super didAddSubview:subview];
    BxGuiWindowHost* guiWindow = self.guiWindow;
    BxGuiPopupLayerView* layer = guiWindow ? guiWindow->popupLayer : nil;
    if (layer && subview != layer && layer.superview == self) {
        [self bringSubviewToFront:layer];
    }
}

@end

@implementation BxGuiPopupLayerView

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    if (self.hidden) {
        return nil;
    }
    for (UIView* subview in self.subviews.reverseObjectEnumerator) {
        UIView* hit = [subview hitTest:[subview convertPoint:point fromView:self] withEvent:event];
        if (hit) {
            return hit;
        }
    }
    return nil;
}

@end

@implementation BxGuiPopupView

- (BxGuiWindowHost*)guiWindow {
    BxGuiPopupHost* popup = self.popup;
    return popup ? popup->guiWindow : nil;
}

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    BxGuiPopupHost* popup = self.popup;
    if (!popup || !popup->shown || popup->passesPointer || self.hidden ||
        ![self pointInside:point withEvent:event]) {
        return nil;
    }
    UIView* hit = [super hitTest:point withEvent:event];
    if (!hit || hit == self || hit == popup->metalView) {
        return self;
    }
    UIView* uncovered = guiUncoveredHit(hit, self, point);
    return uncovered ? uncovered : self;
}

@end

@implementation BxGuiPopupHost

- (void)hide {
    if (!shown) {
        return;
    }
    shown = false;
    view.hidden = YES;
    [view removeFromSuperview];
    if (coversChrome) {
        guiCoverChanged(guiWindow);
    }
}

@end

extern "C" void*
brixGuiPopupCreate(void* windowPtr) {
    BxGuiWindowHost* guiWindow = getWindow(windowPtr);
    if (!guiWindow || guiWindow->closed) {
        return nullptr;
    }
    BxGuiPopupHost* popup = [[BxGuiPopupHost alloc] init];
    popup->guiWindow = guiWindow;
    popup->presentationPending.store(false);

    BxGuiPopupView* view = [[BxGuiPopupView alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
    view.popup = popup;
    view.opaque = NO;
    view.backgroundColor = nil;
    view.multipleTouchEnabled = YES;
    view.isAccessibilityElement = NO;
    view.hidden = YES;
    view.layer.contentsGravity = kCAGravityResize;
    view.layer.contentsScale = guiWindow->scale;

    BxGuiPopupMetalView* metalView = [[BxGuiPopupMetalView alloc] initWithFrame:view.bounds];
    metalView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    metalView.userInteractionEnabled = NO;
    metalView.opaque = NO;
    metalView.backgroundColor = nil;
    metalView.hidden = YES;
    metalView.layer.opaque = NO;
    metalView.layer.contentsGravity = kCAGravityResize;
    [view addSubview:metalView];

    BxGuiBoxHost* boxHost = [[BxGuiBoxHost alloc] init];
    boxHost->guiWindow = guiWindow;
    BxGuiBoxClipView* clipView = [[BxGuiBoxClipView alloc] initWithFrame:view.bounds];
    clipView.host = boxHost;
    guiSetViewGeometry(clipView, view.bounds, 1, 0, 0, 1);
    clipView.opaque = NO;
    clipView.backgroundColor = nil;
    clipView.multipleTouchEnabled = YES;
    clipView.isAccessibilityElement = NO;
    BxGuiScrollHostView* scrollView = guiMakeScrollView(boxHost);
    scrollView.frame = clipView.bounds;
    scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    BxGuiBoxContentView* contentView = [[BxGuiBoxContentView alloc] initWithFrame:clipView.bounds];
    contentView.opaque = NO;
    contentView.backgroundColor = nil;
    contentView.multipleTouchEnabled = YES;
    contentView.isAccessibilityElement = NO;
    [scrollView addSubview:contentView];
    [clipView addSubview:scrollView];
    [view addSubview:clipView];
    boxHost->clipView = clipView;
    boxHost->scrollView = scrollView;
    boxHost->contentView = contentView;

    popup->view = view;
    popup->metalView = metalView;
    popup->boxHost = boxHost;
    if (!guiWindow->popupHosts) {
        guiWindow->popupHosts = [NSMutableArray array];
    }
    [guiWindow->popupHosts addObject:popup];
    return (__bridge_retained void*)popup;
}

extern "C" void
brixGuiPopupRelease(void* ptr) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (!popup) {
        return;
    }
    [popup hide];
    popup->boxHost->scrollView.delegate = nil;
    popup->view.popup = nil;
    BxGuiWindowHost* guiWindow = popup->guiWindow;
    if (guiWindow) {
        [guiWindow->popupHosts removeObjectIdenticalTo:popup];
    }
    popup->guiWindow = nil;
    CFBridgingRelease(ptr);
}

extern "C" void*
brixGuiPopupGetHost(void* ptr) {
    BxGuiPopupHost* popup = getPopup(ptr);
    return popup ? (__bridge void*)popup->boxHost : nullptr;
}

extern "C" void*
brixGuiPopupGetMetalLayer(void* ptr) {
    BxGuiPopupHost* popup = getPopup(ptr);
    return guiPopupIsLive(popup) ? (__bridge void*)popup->metalView.layer : nullptr;
}

extern "C" bool
brixGuiPopupSetCanvasLayer(void* ptr, void* layerPointer) {
    BxGuiPopupHost* popup = getPopup(ptr);
    CALayer* layer = (__bridge CALayer*)layerPointer;
    if (!guiPopupIsLive(popup) || !layer || layer != popup->metalView.layer) {
        return false;
    }
    popup->view.layer.contents = nil;
    popup->metalView.hidden = NO;
    return true;
}

extern "C" void
brixGuiPopupResetCanvasLayer(void* ptr) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (popup) {
        popup->metalView.hidden = YES;
    }
}

extern "C" int32_t
brixGuiPopupPresentationVisibility(void* ptr) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (!guiPopupIsLive(popup) || !popup->shown) {
        return BxGuiPresentationHidden;
    }
    return brixGuiWindowPresentationVisibility((__bridge void*)popup->guiWindow);
}

extern "C" void*
brixGuiPopupGetWindow(void* ptr) {
    BxGuiPopupHost* popup = getPopup(ptr);
    return guiPopupIsLive(popup) ? (__bridge void*)popup->guiWindow : nullptr;
}

extern "C" void
brixGuiPopupSetFrame(void* ptr, double x, double y, double width, double height) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (!guiPopupIsLive(popup)) {
        return;
    }
    CGRect frame = CGRectMake(x, y, std::max(1.0, width), std::max(1.0, height));
    popup->contentFrame = frame;
    if (popup->shown) {
        guiPopupAttach(popup);
    }
    if (CGRectEqualToRect(popup->view.frame, frame)) {
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    popup->view.frame = frame;
    CGRect bounds = CGRectMake(0, 0, frame.size.width, frame.size.height);
    guiSetViewGeometry(popup->boxHost->clipView, bounds, 1, 0, 0, 1);
    popup->boxHost->contentView.frame = bounds;
    if (popup->hasShadow) {
        popup->view.layer.shadowPath = nil;
    }
    [CATransaction commit];
}

extern "C" void
brixGuiPopupSetShadow(void* ptr, bool shadow) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (!popup || popup->hasShadow == shadow) {
        return;
    }
    popup->hasShadow = shadow;
    guiPopupApplyShadow(popup);
}

extern "C" void
brixGuiPopupSetPresentationPending(void* ptr, bool pending) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (popup) {
        popup->presentationPending.store(pending);
    }
}

extern "C" void
brixGuiPopupSetShown(void* ptr, bool shown) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (!popup) {
        return;
    }
    if (!shown || !guiPopupIsLive(popup)) {
        [popup hide];
        return;
    }
    if (popup->shown) {
        return;
    }
    popup->shown = true;
    popup->view.layer.contentsScale = popup->guiWindow->scale;
    guiPopupAttach(popup);
    popup->view.hidden = NO;
    if (popup->coversChrome) {
        guiCoverChanged(popup->guiWindow);
    }
    guiResumePendingFocus(popup->guiWindow);
}

extern "C" bool
brixGuiPopupIsShown(void* ptr) {
    BxGuiPopupHost* popup = getPopup(ptr);
    return guiPopupIsLive(popup) && popup->shown && popup->view.window != nil;
}

extern "C" void
brixGuiPopupOrderFront(void* ptr) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (!guiPopupIsLive(popup) || !popup->shown) {
        return;
    }
    BxGuiWindowHost* guiWindow = popup->guiWindow;
    [guiWindow->popupHosts removeObjectIdenticalTo:popup];
    [guiWindow->popupHosts addObject:popup];
    UIView* layer = popup->view.superview;
    if (layer) {
        [layer bringSubviewToFront:popup->view];
    } else {
        guiPopupAttach(popup);
    }
}

extern "C" void
brixGuiPopupSetPassesPointer(void* ptr, bool passesPointer) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (popup) {
        popup->passesPointer = passesPointer;
    }
}

extern "C" void
brixGuiPopupSetCoversChrome(void* ptr, bool covers, bool hidesStatusBar) {
    BxGuiPopupHost* popup = getPopup(ptr);
    bool hides = covers && hidesStatusBar;
    if (!popup || (popup->coversChrome == covers && popup->hidesStatusBar == hides)) {
        return;
    }
    popup->coversChrome = covers;
    popup->hidesStatusBar = hides;
    if (!guiPopupIsLive(popup) || !popup->shown) {
        return;
    }
    guiPopupAttach(popup);
    guiCoverChanged(popup->guiWindow);
}

extern "C" void brixGuiPopupSetConstrained(void* popup, bool constrained) {}

extern "C" void
brixGuiPopupCommitFrame(void* ptr, void* canvas) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (!guiPopupIsLive(popup) || !canvas) {
        return;
    }
    CGImageRef image = static_cast<CGImageRef>(brixGraphicsCanvasCreateCGImage(canvas));
    if (!image) {
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    popup->view.layer.contentsScale = popup->guiWindow->scale;
    popup->view.layer.contents = (__bridge id)image;
    [CATransaction commit];
    CGImageRelease(image);
}

extern "C" double
brixGuiPopupGetScreenBound(void* ptr, uint32_t component) {
    BxGuiPopupHost* popup = getPopup(ptr);
    if (!guiPopupIsLive(popup)) {
        return 0;
    }
    UIView* root = popup->guiWindow->rootView;
    CGRect frame = root && root.window ? [root convertRect:popup->contentFrame toView:nil] : popup->contentFrame;
    switch (component) {
        case 0: return frame.origin.x;
        case 1: return frame.origin.y;
        case 2: return frame.size.width;
        default: return frame.size.height;
    }
}

extern "C" double
brixGuiWindowGetScreenBound(void* ptr, uint32_t component) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow) {
        return 0;
    }
    UIEdgeInsets insets = guiWindow->safeInsets;
    insets.bottom = std::max<CGFloat>(insets.bottom, [guiWindow keyboardInset]);
    CGRect visible = UIEdgeInsetsInsetRect(
        CGRectMake(0, 0, guiWindow->contentWidth, guiWindow->contentHeight),
        insets
    );
    switch (component) {
        case 0: return CGRectGetMinX(visible);
        case 1: return CGRectGetMinY(visible);
        case 2: return std::max<CGFloat>(0, CGRectGetWidth(visible));
        case 3: return std::max<CGFloat>(0, CGRectGetHeight(visible));
        default: return 0;
    }
}

static CGRect
guiWindowContentRect(BxGuiWindowHost* guiWindow, bool safe) {
    CGRect content = CGRectMake(0, 0, guiWindow->contentWidth, guiWindow->contentHeight);
    return safe ? UIEdgeInsetsInsetRect(content, guiWindow->safeInsets) : content;
}

static CGRect
guiWindowCoverRect(BxGuiWindowHost* guiWindow, bool safe) {
    UIView* root = guiWindow->rootView;
    UIWindow* window = root.window;
    if (!window) {
        return guiWindowContentRect(guiWindow, safe);
    }
    CGRect screen = safe ? UIEdgeInsetsInsetRect(window.bounds, window.safeAreaInsets) : window.bounds;
    return [root convertRect:screen fromView:window];
}

static double
guiRectComponent(CGRect rect, uint32_t component) {
    switch (component) {
        case 0: return CGRectGetMinX(rect);
        case 1: return CGRectGetMinY(rect);
        case 2: return std::max<CGFloat>(0, CGRectGetWidth(rect));
        default: return std::max<CGFloat>(0, CGRectGetHeight(rect));
    }
}

extern "C" double
brixGuiWindowGetFullScreenBound(void* ptr, uint32_t component) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiRectComponent(guiWindowContentRect(guiWindow, false), component) : 0;
}

extern "C" double
brixGuiWindowGetSafeScreenBound(void* ptr, uint32_t component) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiRectComponent(guiWindowContentRect(guiWindow, true), component) : 0;
}

extern "C" double
brixGuiWindowGetCoverBound(void* ptr, uint32_t component) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiRectComponent(guiWindowCoverRect(guiWindow, false), component) : 0;
}

extern "C" double
brixGuiWindowGetCoverSafeBound(void* ptr, uint32_t component) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    return guiWindow ? guiRectComponent(guiWindowCoverRect(guiWindow, true), component) : 0;
}

static NSString* const kGuiClipboardFileURLType = @"public.file-url";
static std::string guiClipboardReadBuffer;

static UIPasteboard*
guiClipboardPasteboard(const char* name) {
    NSString* pasteboardName = guiString(name);
    return pasteboardName.length
        ? [UIPasteboard pasteboardWithName:pasteboardName create:YES]
        : [UIPasteboard generalPasteboard];
}

static const char*
guiClipboardBuffered(NSString* value) {
    if (!value) {
        return nullptr;
    }
    guiClipboardReadBuffer = [value UTF8String] ?: "";
    return guiClipboardReadBuffer.c_str();
}

static id
guiClipboardValue(const char* name, uint64_t index, NSString* type) {
    UIPasteboard* pasteboard = guiClipboardPasteboard(name);
    if (index >= static_cast<uint64_t>(pasteboard.numberOfItems)) {
        return nil;
    }
    NSIndexSet* items = [NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(index)];
    return [[pasteboard valuesForPasteboardType:type inItemSet:items] firstObject];
}

static NSString*
guiClipboardText(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return value;
    }
    if ([value isKindOfClass:[NSAttributedString class]]) {
        return [static_cast<NSAttributedString*>(value) string];
    }
    if ([value isKindOfClass:[NSURL class]]) {
        return [static_cast<NSURL*>(value) absoluteString];
    }
    if ([value isKindOfClass:[NSData class]]) {
        return [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding];
    }
    return nil;
}

extern "C" uint64_t
brixGuiClipboardChangeCount(const char* name) {
    return static_cast<uint64_t>(guiClipboardPasteboard(name).changeCount);
}

extern "C" uint64_t
brixGuiClipboardItemCount(const char* name) {
    @autoreleasepool {
        return static_cast<uint64_t>(guiClipboardPasteboard(name).numberOfItems);
    }
}

extern "C" const char*
brixGuiClipboardItemTypes(const char* name, uint64_t index) {
    @autoreleasepool {
        UIPasteboard* pasteboard = guiClipboardPasteboard(name);
        if (index >= static_cast<uint64_t>(pasteboard.numberOfItems)) {
            return nullptr;
        }
        NSIndexSet* items = [NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(index)];
        NSArray* types = [[pasteboard pasteboardTypesForItemSet:items] firstObject];
        return types ? guiClipboardBuffered([types componentsJoinedByString:@"\n"]) : nullptr;
    }
}

extern "C" const char*
brixGuiClipboardItemString(const char* name, uint64_t index, const char* type) {
    @autoreleasepool {
        return guiClipboardBuffered(guiClipboardText(guiClipboardValue(name, index, guiString(type))));
    }
}

extern "C" void*
brixGuiClipboardItemData(const char* name, uint64_t index, const char* type) {
    @autoreleasepool {
        UIPasteboard* pasteboard = guiClipboardPasteboard(name);
        if (index >= static_cast<uint64_t>(pasteboard.numberOfItems)) {
            return nullptr;
        }
        NSIndexSet* items = [NSIndexSet indexSetWithIndex:static_cast<NSUInteger>(index)];
        NSData* data = [[pasteboard dataForPasteboardType:guiString(type) inItemSet:items] firstObject];
        if (![data isKindOfClass:[NSData class]]) {
            NSString* text = guiClipboardText(guiClipboardValue(name, index, guiString(type)));
            data = text ? [text dataUsingEncoding:NSUTF8StringEncoding] : nil;
        }
        return data ? (void*)CFBridgingRetain(data) : nullptr;
    }
}

extern "C" const char*
brixGuiClipboardItemPath(const char* name, uint64_t index) {
    @autoreleasepool {
        id value = guiClipboardValue(name, index, kGuiClipboardFileURLType);
        NSURL* url = [value isKindOfClass:[NSURL class]] ? value : nil;
        if (!url) {
            NSString* text = guiClipboardText(value);
            url = text ? [NSURL URLWithString:text] : nil;
        }
        return url.isFileURL ? guiClipboardBuffered(url.path) : nullptr;
    }
}

extern "C" uint64_t
brixGuiClipboardDataLength(void* data) {
    return static_cast<uint64_t>([(__bridge NSData*)data length]);
}

extern "C" void
brixGuiClipboardDataCopy(void* data, uint8_t* bytes, uint64_t length) {
    NSData* source = (__bridge NSData*)data;
    [source getBytes:bytes length:std::min<uint64_t>(length, source.length)];
}

extern "C" void
brixGuiClipboardDataRelease(void* data) {
    CFBridgingRelease(data);
}

struct BxGuiClipboardWriter {
    NSMutableArray<NSMutableDictionary<NSString*, id>*>* items;
};

static NSMutableDictionary<NSString*, id>*
guiClipboardWriterItem(void* writer) {
    NSMutableArray* items = static_cast<BxGuiClipboardWriter*>(writer)->items;
    if (!items.count) {
        [items addObject:[NSMutableDictionary dictionary]];
    }
    return items.lastObject;
}

extern "C" void*
brixGuiClipboardWriterCreate(void) {
    BxGuiClipboardWriter* writer = new BxGuiClipboardWriter();
    writer->items = [[NSMutableArray alloc] init];
    return writer;
}

extern "C" void
brixGuiClipboardWriterAddItem(void* writer) {
    [static_cast<BxGuiClipboardWriter*>(writer)->items addObject:[NSMutableDictionary dictionary]];
}

extern "C" bool
brixGuiClipboardWriterSetString(void* writer, const char* type, const char* value) {
    NSString* key = guiString(type);
    if (!key.length) {
        return false;
    }
    guiClipboardWriterItem(writer)[key] = guiString(value);
    return true;
}

extern "C" bool
brixGuiClipboardWriterSetData(void* writer, const char* type, const uint8_t* bytes, uint64_t length) {
    NSString* key = guiString(type);
    if (!key.length) {
        return false;
    }
    guiClipboardWriterItem(writer)[key] = [NSData dataWithBytes:bytes length:static_cast<NSUInteger>(length)];
    return true;
}

extern "C" bool
brixGuiClipboardWriterSetPath(void* writer, const char* path) {
    NSString* value = guiString(path);
    if (!value.length) {
        return false;
    }
    guiClipboardWriterItem(writer)[kGuiClipboardFileURLType] = [NSURL fileURLWithPath:value];
    return true;
}

extern "C" bool
brixGuiClipboardWriterCommit(void* writer, const char* name) {
    @autoreleasepool {
        guiClipboardPasteboard(name).items = static_cast<BxGuiClipboardWriter*>(writer)->items;
        return true;
    }
}

extern "C" void
brixGuiClipboardWriterRelease(void* writer) {
    delete static_cast<BxGuiClipboardWriter*>(writer);
}

extern "C" void
brixGuiClipboardDiscard(const char* name) {
    NSString* pasteboardName = guiString(name);
    if (pasteboardName.length) {
        [UIPasteboard removePasteboardWithName:pasteboardName];
    }
}
extern "C" const char* brixGuiWindowDropPasteboardName(void*) { return nullptr; }
extern "C" void brixGuiWindowSetDropOperation(void* window, uint32_t operation) {}
extern "C" bool brixGuiWindowBeginExportDrag(void* window, void* writer, void* canvas, double x, double y, double width, double height) { return false; }
extern "C" uint64_t brixGuiDragWaitPromisedFiles(uint64_t sequence, uint64_t timeoutMilliseconds) { return 0; }
extern "C" const char* brixGuiDragPromisedFile(uint64_t sequence, uint64_t index) { return nullptr; }
extern "C" void brixGuiDragReleasePromisedFiles(uint64_t sequence) {}
extern "C" bool brixGuiTypeConforms(const char* type, const char* parent) {
    @autoreleasepool {
        UTType* child = [UTType typeWithIdentifier:guiString(type)];
        UTType* ancestor = [UTType typeWithIdentifier:guiString(parent)];
        return child && ancestor && [child conformsToType:ancestor];
    }
}

extern "C" const char* brixGuiTypeOfPath(const char* path) {
    @autoreleasepool {
        NSURL* url = [NSURL fileURLWithPath:guiString(path)];
        UTType* type = nil;
        [url getResourceValue:&type forKey:NSURLContentTypeKey error:nil];
        type = type ?: [UTType typeWithFilenameExtension:[url pathExtension]];
        return type ? guiClipboardBuffered([type identifier]) : nullptr;
    }
}

extern "C" bool brixGuiTrashPath(const char* path) { return false; }
extern "C" bool brixGuiRevealPath(const char* path) { return false; }
extern "C" bool brixGuiShowPathInfo(const char* path) { return false; }

static UIViewController*
guiSharePresenter(void) {
    UIViewController* presenter = guiTopPresenter();
    return [presenter isKindOfClass:[UIActivityViewController class]] ? nil : presenter;
}

extern "C" bool
brixGuiSharePaths(
    void* window,
    const char* const* paths,
    int32_t count,
    double x,
    double y,
    double width,
    double height
) {
    BxGuiWindowHost* guiWindow = getWindow(window);
    UIView* root = guiWindow && !guiWindow->closed ? guiWindow->rootView : nil;
    if (!root.window || !guiSharePresenter()) {
        return false;
    }
    NSMutableArray<NSURL*>* urls = [NSMutableArray array];
    for (int32_t index = 0; index < count; ++index) {
        NSString* path = guiString(paths[index]);
        NSURL* url = path.length ? [NSURL fileURLWithPath:path] : nil;
        if (![url checkResourceIsReachableAndReturnError:nil]) {
            return false;
        }
        [urls addObject:url];
    }
    if (!urls.count) {
        return false;
    }
    CGRect anchor = CGRectMake(x, y, std::max(1.0, width), std::max(1.0, height));
    guiPerformUIKit(^{
        UIViewController* presenter = guiSharePresenter();
        if (!root.window || !presenter) {
            return;
        }
        UIActivityViewController* sheet =
            [[UIActivityViewController alloc] initWithActivityItems:urls applicationActivities:nil];
        if (![[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSPhotoLibraryAddUsageDescription"]) {
            sheet.excludedActivityTypes = @[UIActivityTypeSaveToCameraRoll];
        }
        UIPopoverPresentationController* popover = sheet.popoverPresentationController;
        popover.sourceView = root;
        popover.sourceRect = anchor;
        [presenter presentViewController:sheet animated:YES completion:nil];
    });
    return true;
}

extern "C" int32_t brixGuiLoginItemState(void) { return 3; }
extern "C" const char* brixGuiSetLoginItem(bool isOn) { return "Login items are only available on a Mac"; }
extern "C" void brixGuiOpenLoginItemSettings(void) {}

static void
guiFinishOpeningURL(int writeEnd, bool opened) {
    uint8_t value = opened ? 1 : 0;
    ssize_t written = write(writeEnd, &value, 1);
    (void)written;
    close(writeEnd);
}

extern "C" int32_t
brixGuiOpenURLStart(const char* url) {
    NSURL* target = url ? [NSURL URLWithString:guiString(url)] : nil;
    int ends[2];
    if (!target.scheme.length || pipe(ends) != 0) {
        return -1;
    }
    for (int end : ends) {
        fcntl(end, F_SETFD, FD_CLOEXEC);
        fcntl(end, F_SETFL, fcntl(end, F_GETFL) | O_NONBLOCK);
    }
    fcntl(ends[1], F_SETNOSIGPIPE, 1);
    int writeEnd = ends[1];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[UIApplication sharedApplication] openURL:target
                                           options:@{}
                                 completionHandler:^(BOOL opened) {
                                     guiFinishOpeningURL(writeEnd, opened);
                                 }];
    });
    return ends[0];
}

extern "C" bool
brixGuiOpenURLFinish(int32_t descriptor) {
    uint8_t value = 0;
    ssize_t count = 0;
    do {
        count = read(descriptor, &value, 1);
    } while (count < 0 && errno == EINTR);
    return count == 1 && value == 1;
}

static const CGFloat kGuiTextFieldInset = 2;

struct BxGuiTextInputCallbackRecord : BxGuiCallbackRecord {
    BxGuiTextInputCallbackRecord(
        BxGuiTextInputHost* anInput,
        BxGuiTextInputEventCallback aCallback,
        void* aContext,
        std::shared_ptr<BxGuiInputStreamState> aStream,
        BxGuiInputEvent&& anEvent):
        BxGuiCallbackRecord(aContext),
        input(anInput),
        callback(aCallback),
        stream(std::move(aStream)),
        event(std::move(anEvent)),
        pending(true)
    {
        stream->append(event);
    }

    ~BxGuiTextInputCallbackRecord() override {
        if (pending) {
            stream->abandon(event);
        }
    }

    __weak BxGuiTextInputHost* input;
    BxGuiTextInputEventCallback callback;
    std::shared_ptr<BxGuiInputStreamState> stream;
    BxGuiInputEvent event;
    bool pending;
};

static void
guiRunTextInputCallback(void* closure) {
    BxGuiTextInputCallbackRecord* record = static_cast<BxGuiTextInputCallbackRecord*>(closure);
    record->pending = false;
    bool active = record->stream->begin(record->event);
    BxGuiTextInputHost* input = record->input;
    if (active && input && !input->releasing && !brixProcessTerminationRequested()) {
        ++record->stream->callbacksServiced;
        record->callback(
            record->context,
            record->event.eventKind,
            record->event.text.c_str(),
            record->event.selectionStart,
            record->event.selectionEnd,
            record->event.modifiers
        );
    }
    guiFinishCallbackTask(record);
}

static void
guiScheduleTextInputCallback(
    const std::shared_ptr<BxGuiInputStreamState>& stream,
    BxGuiTextInputHost* input,
    uint32_t eventKind,
    NSString* text,
    NSRange selection) {
    BxGuiTextInputEventCallback callback = input ? input->callback : nullptr;
    if (!stream || stream->canceled || !callback || input->releasing) {
        return;
    }
    BxGuiInputEvent event(
        eventKind == 0 || eventKind == 5 ? BxGuiInputKind::TextChange : BxGuiInputKind::Barrier,
        reinterpret_cast<uintptr_t>((__bridge void*)input));
    event.eventKind = eventKind;
    event.text = [text ?: @"" UTF8String];
    event.selectionStart = guiCodepointCount(text, selection.location);
    event.selectionEnd = guiCodepointCount(text, selection.location + selection.length);
    if (stream->tryMerge(event)) {
        return;
    }
    BxGuiTextInputCallbackRecord* record =
        new BxGuiTextInputCallbackRecord(input, callback, input->context, stream, std::move(event));
    if (!brixScheduleMainTaskFromNative(guiRunTextInputCallback, record)) {
        delete record;
    }
}

static BxGuiTextInputHost*
getTextInput(void* ptr) {
    return (__bridge BxGuiTextInputHost*)ptr;
}

@implementation BxGuiTextPeerView

- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* hit = [super hitTest:point withEvent:event];
    return hit == self ? nil : hit;
}

@end

@implementation BxGuiTextField

- (CGRect)textRectForBounds:(CGRect)bounds {
    return CGRectInset([super textRectForBounds:bounds], kGuiTextFieldInset, 0);
}

- (CGRect)editingRectForBounds:(CGRect)bounds {
    return CGRectInset([super editingRectForBounds:bounds], kGuiTextFieldInset, 0);
}

- (CGRect)placeholderRectForBounds:(CGRect)bounds {
    return CGRectInset([super placeholderRectForBounds:bounds], kGuiTextFieldInset, 0);
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent*)event {
    BxGuiTextInputHost* input = self.input;
    if (input && input->hasHitRect) {
        return CGRectContainsPoint(input->hitRect, point);
    }
    return [super pointInside:point withEvent:event];
}

- (void)paste:(id)sender {
    BxGuiTextInputHost* input = self.input;
    if (input && !input->pastesThrough && input->callback) {
        [input sendEventKind:7];
        return;
    }
    [super paste:sender];
}

- (void)copy:(id)sender {
    [super copy:sender];
    [self.input sendEventKind:8];
}

@end

@implementation BxGuiTextView

- (void)refreshPlaceholder {
    BxGuiTextInputHost* input = self.input;
    UILabel* label = self.placeholderLabel;
    if (!input || !label) {
        return;
    }
    label.text = input->placeholder;
    label.font = input->font;
    label.textAlignment = input->alignment;
    label.hidden = self.text.length > 0 || input->placeholder.length == 0;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UILabel* label = self.placeholderLabel;
    if (!label) {
        return;
    }
    UIEdgeInsets inset = self.textContainerInset;
    CGFloat padding = self.textContainer.lineFragmentPadding;
    CGFloat width = std::max<CGFloat>(0, self.bounds.size.width - inset.left - inset.right - padding * 2);
    CGSize size = [label sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    label.frame = CGRectMake(inset.left + padding, inset.top, width, size.height);
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent*)event {
    BxGuiTextInputHost* input = self.input;
    if (input && input->hasHitRect) {
        return CGRectContainsPoint(CGRectOffset(input->hitRect, self.contentOffset.x, self.contentOffset.y), point);
    }
    return [super pointInside:point withEvent:event];
}

- (void)paste:(id)sender {
    BxGuiTextInputHost* input = self.input;
    if (input && !input->pastesThrough && input->callback) {
        [input sendEventKind:7];
        return;
    }
    [super paste:sender];
}

- (void)copy:(id)sender {
    [super copy:sender];
    [self.input sendEventKind:8];
}

@end

@implementation BxGuiTextInputHost

- (NSString*)text {
    if ([control isKindOfClass:[UITextView class]]) {
        return static_cast<UITextView*>(control).text ?: @"";
    }
    return static_cast<UITextField*>(control).text ?: @"";
}

- (bool)isEditing {
    return control.isFirstResponder;
}

- (NSRange)selectedRange {
    UITextRange* range = control.selectedTextRange;
    NSString* value = [self text];
    if (!range) {
        return hasLastSelection ? guiClampRange(lastSelection, value.length) : NSMakeRange(value.length, 0);
    }
    UITextPosition* start = control.beginningOfDocument;
    NSInteger from = [control offsetFromPosition:start toPosition:range.start];
    NSInteger to = [control offsetFromPosition:start toPosition:range.end];
    from = std::max<NSInteger>(0, from);
    to = std::max<NSInteger>(from, to);
    return guiClampRange(NSMakeRange(from, to - from), value.length);
}

- (void)selectRange:(NSRange)range {
    UITextPosition* start = [control positionFromPosition:control.beginningOfDocument offset:range.location];
    UITextPosition* end = start ? [control positionFromPosition:start offset:range.length] : nil;
    if (!start || !end) {
        return;
    }
    applyingSelection = true;
    control.selectedTextRange = [control textRangeFromPosition:start toPosition:end];
    applyingSelection = false;
}

- (void)sendEventKind:(uint32_t)eventKind {
    BxGuiWindowHost* window = guiWindow;
    if (!callback || !window || window->closed) {
        return;
    }
    NSString* value = [self text];
    NSRange selection = [self isEditing]
        ? [self selectedRange]
        : (hasLastSelection ? guiClampRange(lastSelection, value.length) : NSMakeRange(value.length, 0));
    guiScheduleTextInputCallback(window->inputStreamState, self, eventKind, value, selection);
}

- (void)captureState {
    if (![self isEditing]) {
        return;
    }
    lastSelection = [self selectedRange];
    hasLastSelection = true;
    if ([control isKindOfClass:[UITextView class]]) {
        lastScrollY = std::max<CGFloat>(0, static_cast<UITextView*>(control).contentOffset.y);
        hasLastScrollY = true;
    }
}

- (NSRange)focusSelection {
    NSUInteger length = [self text].length;
    if (hasPendingSelection) {
        return guiClampRange(pendingSelection, length);
    }
    if (selectsAllOnFocus) {
        return NSMakeRange(0, length);
    }
    return hasLastSelection ? guiClampRange(lastSelection, length) : NSMakeRange(length, 0);
}

- (void)applyFocusSelection {
    if (![self isEditing]) {
        return;
    }
    NSRange range = [self focusSelection];
    hasPendingSelection = false;
    lastSelection = range;
    hasLastSelection = true;
    [self selectRange:range];
}

- (void)applyScrollOffset:(double)scrollY {
    if (![control isKindOfClass:[UITextView class]]) {
        return;
    }
    UITextView* view = static_cast<UITextView*>(control);
    [view.layoutManager ensureLayoutForTextContainer:view.textContainer];
    CGFloat limit = std::max<CGFloat>(0, view.contentSize.height - view.bounds.size.height);
    CGFloat y = std::min<CGFloat>(limit, std::max<CGFloat>(0, scrollY));
    view.contentOffset = CGPointMake(view.contentOffset.x, y);
    lastScrollY = y;
    hasLastScrollY = true;
}

- (void)applyFocusScroll {
    if (hasPendingScroll) {
        hasPendingScroll = false;
        [self applyScrollOffset:pendingScrollY];
    } else if (!selectsAllOnFocus && hasLastScrollY) {
        [self applyScrollOffset:lastScrollY];
    }
}

- (void)applyUndo {
    NSUndoManager* manager = control.undoManager;
    if (!usesNativeUndo) {
        [manager removeAllActions];
    }
}

- (NSParagraphStyle*)paragraphStyle {
    NSMutableParagraphStyle* style = [[NSMutableParagraphStyle alloc] init];
    style.alignment = alignment;
    if (lineHeight > 0) {
        style.minimumLineHeight = lineHeight;
        style.maximumLineHeight = lineHeight;
    }
    style.lineSpacing = lineSpacing;
    return style;
}

- (NSDictionary*)textAttributes {
    return @{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: textColor,
        NSParagraphStyleAttributeName: [self paragraphStyle],
    };
}

- (void)applyTextStyle {
    if ([control isKindOfClass:[BxGuiTextView class]]) {
        BxGuiTextView* view = static_cast<BxGuiTextView*>(control);
        NSDictionary* attributes = [self textAttributes];
        view.typingAttributes = attributes;
        NSTextStorage* storage = view.textStorage;
        if (storage.length && !view.markedTextRange) {
            [storage beginEditing];
            [storage setAttributes:attributes range:NSMakeRange(0, storage.length)];
            [storage endEditing];
        }
        UIEdgeInsets inset = UIEdgeInsetsMake(textTopInset, 0, textBottomInset, 0);
        if (!UIEdgeInsetsEqualToEdgeInsets(view.textContainerInset, inset)) {
            view.textContainerInset = inset;
        }
        [view refreshPlaceholder];
        return;
    }
    UITextField* field = static_cast<UITextField*>(control);
    field.font = font;
    field.textColor = textColor;
    field.textAlignment = alignment;
    field.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:placeholder ?: @""
            attributes:@{
                NSFontAttributeName: font,
                NSForegroundColorAttributeName: [UIColor placeholderTextColor],
            }];
}

- (void)setControlText:(NSString*)value {
    if ([control isKindOfClass:[BxGuiTextView class]]) {
        BxGuiTextView* view = static_cast<BxGuiTextView*>(control);
        view.attributedText = [[NSAttributedString alloc] initWithString:value attributes:[self textAttributes]];
        [view refreshPlaceholder];
        return;
    }
    static_cast<UITextField*>(control).text = value;
}

- (UIView<UITextInput>*)makeControl {
    if (wraps) {
        BxGuiTextView* view = [BxGuiTextView textViewUsingTextLayoutManager:NO];
        view.input = self;
        view.delegate = self;
        view.opaque = NO;
        view.backgroundColor = nil;
        view.editable = editable;
        view.selectable = YES;
        view.secureTextEntry = secure;
        view.scrollEnabled = YES;
        view.showsHorizontalScrollIndicator = NO;
        view.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        view.textContainer.lineFragmentPadding = 0;
        view.textContainer.widthTracksTextView = YES;
        UILabel* label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.numberOfLines = 0;
        label.textColor = [UIColor placeholderTextColor];
        label.userInteractionEnabled = NO;
        label.isAccessibilityElement = NO;
        view.placeholderLabel = label;
        [view addSubview:label];
        return view;
    }
    BxGuiTextField* field = [[BxGuiTextField alloc] initWithFrame:CGRectZero];
    field.input = self;
    field.delegate = self;
    field.opaque = NO;
    field.backgroundColor = nil;
    field.borderStyle = UITextBorderStyleNone;
    field.secureTextEntry = secure;
    field.contentVerticalAlignment = UIControlContentVerticalAlignmentCenter;
    [field addTarget:self action:@selector(fieldChanged:) forControlEvents:UIControlEventEditingChanged];
    return field;
}

- (void)installControl:(UIView<UITextInput>*)next text:(NSString*)value {
    UIView<UITextInput>* previous = control;
    bool focused = previous.isFirstResponder;
    if (focused) {
        [self captureState];
    }
    control = next;
    [self applyTextStyle];
    [self setControlText:value];
    [peerView addSubview:next];
    if (previous) {
        next.hidden = previous.hidden;
        next.alpha = previous.alpha;
        next.userInteractionEnabled = previous.userInteractionEnabled;
        swapping = true;
        if (focused) {
            hasPendingSelection = hasLastSelection;
            pendingSelection = lastSelection;
            [next becomeFirstResponder];
        }
        [self detachControl:previous];
        swapping = false;
    }
    [self applyPlacement];
}

- (void)detachControl:(UIView<UITextInput>*)old {
    if ([old isKindOfClass:[BxGuiTextField class]]) {
        BxGuiTextField* field = static_cast<BxGuiTextField*>(old);
        [field removeTarget:self action:nil forControlEvents:UIControlEventAllEvents];
        field.delegate = nil;
        field.input = nil;
    } else if ([old isKindOfClass:[BxGuiTextView class]]) {
        BxGuiTextView* view = static_cast<BxGuiTextView*>(old);
        view.delegate = nil;
        view.input = nil;
    }
    if (old.isFirstResponder) {
        [old resignFirstResponder];
    }
    [old removeFromSuperview];
}

- (void)detach {
    [self detachControl:control];
    [peerView removeFromSuperview];
}

- (void)applyPlacement {
    BxGuiWindowHost* window = guiWindow;
    UIView* root = window ? window->rootView : nil;
    if (!root || !hasPlacement || !control) {
        return;
    }
    UIView* container = guiHostChainContainer(boxHost, root);
    if (peerView.superview != container) {
        [container addSubview:peerView];
    } else if (container.subviews.lastObject != peerView) {
        [container bringSubviewToFront:peerView];
    }
    CGAffineTransform total = CGAffineTransformIdentity;
    CGRect clip = container.bounds;
    bool attached = true;
    BxGuiBoxHost* host = boxHost;
    while (host) {
        BxGuiBoxClipView* clipView = host->clipView;
        UIView* parent = clipView.superview;
        if (!parent || clipView.hidden) {
            attached = false;
            break;
        }
        CGAffineTransform place = clipView.transform;
        place.tx = clipView.center.x;
        place.ty = clipView.center.y;
        CGAffineTransform step = CGAffineTransformConcat(
            CGAffineTransformMakeTranslation(-host->placedScroll.x, -host->placedScroll.y), place);
        CGRect bounds = clipView.bounds;
        CGRect hostClip = CGRectApplyAffineTransform(CGRectMake(0, 0, bounds.size.width, bounds.size.height), place);
        clip = host == boxHost ? hostClip : CGRectIntersection(CGRectApplyAffineTransform(clip, step), hostClip);
        total = CGAffineTransformConcat(total, step);
        if ([parent isKindOfClass:[BxGuiBoxContentView class]] &&
            [parent.superview isKindOfClass:[BxGuiScrollHostView class]]) {
            host = static_cast<BxGuiScrollHostView*>(parent.superview).host;
        } else {
            host = nil;
            attached = parent == container;
        }
    }
    clip = CGRectIntersection(clip, container.bounds);
    if (!attached || CGRectIsNull(clip)) {
        clip = CGRectZero;
    }
    CGPoint corner = CGPointApplyAffineTransform(placement.origin, total);
    CGAffineTransform linear = CGAffineTransformConcat(placementTransform, CGAffineTransformMake(total.a, total.b, total.c, total.d, 0, 0));
    bool changed = !CGRectEqualToRect(peerView.frame, clip);
    if (changed) {
        peerView.frame = clip;
    }
    CGRect frame = CGRectMake(
        corner.x - clip.origin.x,
        corner.y - clip.origin.y,
        placement.size.width,
        placement.size.height
    );
    if (guiSetViewGeometry(control, frame, linear.a, linear.b, linear.c, linear.d)) {
        changed = true;
    }
    if (changed) {
        [window couplePresentation];
    }
}

- (void)fieldChanged:(id)sender {
    [self captureState];
    [self sendEventKind:0];
}

- (bool)allowsChangeIn:(NSRange)range replacement:(NSString*)string {
    if (!editable) {
        return false;
    }
    if (maxLength == 0 || !string) {
        return true;
    }
    NSString* value = [self text];
    NSUInteger kept = value.length - std::min<NSUInteger>(range.length, value.length);
    if (kept + string.length <= maxLength) {
        return true;
    }
    NSUInteger room = maxLength > kept ? maxLength - kept : 0;
    NSUInteger cut = room < string.length ? [string rangeOfComposedCharacterSequenceAtIndex:room].location : room;
    if (cut > 0) {
        UITextPosition* start = [control positionFromPosition:control.beginningOfDocument offset:range.location];
        UITextPosition* end = start ? [control positionFromPosition:start offset:range.length] : nil;
        if (start && end) {
            [control replaceRange:[control textRangeFromPosition:start toPosition:end]
                         withText:[string substringToIndex:cut]];
        }
    }
    return false;
}

- (void)beganEditing {
    [self applyUndo];
    [self applyFocusSelection];
    [self applyFocusScroll];
    [self sendEventKind:3];
    [self sendEventKind:5];
}

- (void)endedEditing {
    [self sendEventKind:1];
    if (!releasing && !swapping) {
        [self sendEventKind:9];
    }
}

- (void)textFieldDidBeginEditing:(UITextField*)textField {
    [self beganEditing];
}

- (void)textFieldDidChangeSelection:(UITextField*)textField {
    if (applyingSelection || ![self isEditing]) {
        return;
    }
    [self captureState];
    [self sendEventKind:5];
}

- (BOOL)textField:(UITextField*)textField shouldChangeCharactersInRange:(NSRange)range replacementString:(NSString*)string {
    return [self allowsChangeIn:range replacement:string];
}

- (BOOL)textFieldShouldReturn:(UITextField*)textField {
    [self sendEventKind:2];
    return NO;
}

- (BOOL)textFieldShouldEndEditing:(UITextField*)textField {
    [self captureState];
    return YES;
}

- (void)textFieldDidEndEditing:(UITextField*)textField {
    [self endedEditing];
}

- (void)textViewDidBeginEditing:(UITextView*)textView {
    [self beganEditing];
}

- (void)textViewDidChange:(UITextView*)textView {
    [static_cast<BxGuiTextView*>(control) refreshPlaceholder];
    [self captureState];
    [self sendEventKind:0];
}

- (void)textViewDidChangeSelection:(UITextView*)textView {
    if (applyingSelection || ![self isEditing]) {
        return;
    }
    [self captureState];
    [self sendEventKind:5];
}

- (BOOL)textView:(UITextView*)textView shouldChangeTextInRange:(NSRange)range replacementText:(NSString*)text {
    if ([text isEqualToString:@"\n"] && !acceptsNewlines) {
        [self sendEventKind:2];
        return NO;
    }
    return [self allowsChangeIn:range replacement:text];
}

- (BOOL)textViewShouldEndEditing:(UITextView*)textView {
    [self captureState];
    return YES;
}

- (void)textViewDidEndEditing:(UITextView*)textView {
    [self endedEditing];
}

- (void)scrollViewDidScroll:(UIScrollView*)scrollView {
    if ([self isEditing]) {
        lastScrollY = std::max<CGFloat>(0, scrollView.contentOffset.y);
        hasLastScrollY = true;
    }
}

@end

extern "C" void*
brixGuiTextInputCreate(
    void* windowPtr,
    double x,
    double y,
    double width,
    double height,
    const char* text,
    const char* placeholder
) {
    BxGuiWindowHost* guiWindow = getWindow(windowPtr);
    if (!guiWindow || guiWindow->closed || !guiWindow->rootView || !guiAppLaunched ||
        !UIApplication.sharedApplication) {
        return nullptr;
    }
    BxGuiTextInputHost* input = [[BxGuiTextInputHost alloc] init];
    input->guiWindow = guiWindow;
    input->editable = true;
    input->selectsAllOnFocus = true;
    input->usesNativeUndo = true;
    input->alignment = NSTextAlignmentLeft;
    input->font = [UIFont systemFontOfSize:[UIFont systemFontSize]];
    input->textColor = [UIColor labelColor];
    input->placeholder = guiString(placeholder);
    input->placementTransform = CGAffineTransformIdentity;
    BxGuiTextPeerView* peerView = [[BxGuiTextPeerView alloc] initWithFrame:CGRectZero];
    peerView.input = input;
    peerView.clipsToBounds = YES;
    peerView.opaque = NO;
    peerView.backgroundColor = nil;
    input->peerView = peerView;
    [guiWindow->rootView addSubview:peerView];
    [input installControl:[input makeControl] text:guiString(text)];
    if (width > 0 || height > 0) {
        input->placement = CGRectMake(x, y, width, height);
        input->hasPlacement = true;
        [input applyPlacement];
    }
    [guiWindow->textInputs addObject:input];
    return (__bridge_retained void*)input;
}

extern "C" void
brixGuiTextInputRelease(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    input->releasing = true;
    input->callback = nullptr;
    input->context = nullptr;
    guiReplaceRoot(&input->contextRoot, nullptr);
    input->peerView.hidden = YES;
    BxGuiWindowHost* guiWindow = input->guiWindow;
    if (guiWindow) {
        [guiWindow->textInputs removeObject:input];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [input detach];
    });
    CFBridgingRelease(ptr);
}

extern "C" void
brixGuiTextInputSetFrame(
    void* ptr,
    double x,
    double y,
    double width,
    double height,
    double a,
    double b,
    double c,
    double d
) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input || input->releasing) {
        return;
    }
    double determinant = a * d - b * c;
    bool linear = std::isfinite(a) && std::isfinite(b) && std::isfinite(c) && std::isfinite(d) &&
        std::fabs(determinant) > 1e-12;
    input->placement = CGRectMake(x, y, std::max(0.0, width), std::max(0.0, height));
    input->placementTransform = linear ? CGAffineTransformMake(a, b, c, d, 0, 0) : CGAffineTransformIdentity;
    input->hasPlacement = true;
    [input applyPlacement];
}

extern "C" void
brixGuiTextInputSetText(void* ptr, const char* text) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    NSString* value = guiString(text);
    if ([[input text] isEqualToString:value]) {
        return;
    }
    if ([input isEditing]) {
        NSRange selection = [input selectedRange];
        [input setControlText:value];
        NSRange clamped = guiClampRange(selection, value.length);
        [input selectRange:clamped];
        input->lastSelection = clamped;
        input->hasLastSelection = true;
        return;
    }
    [input setControlText:value];
}

extern "C" const char*
brixGuiTextInputGetText(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    return input ? [[input text] UTF8String] : "";
}

extern "C" void
brixGuiTextInputSetEventCallback(void* ptr, BxGuiTextInputEventCallback callback, void* context) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    input->callback = callback;
    input->context = context;
    guiReplaceRoot(&input->contextRoot, context);
}

extern "C" void
brixGuiTextInputSetPlaceholder(void* ptr, const char* placeholder) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    NSString* value = guiString(placeholder);
    if (!input || [input->placeholder isEqualToString:value]) {
        return;
    }
    input->placeholder = value;
    [input applyTextStyle];
}

extern "C" void
brixGuiTextInputSetTextColor(void* ptr, double red, double green, double blue, double alpha) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    input->textColor = [UIColor colorWithRed:red green:green blue:blue alpha:alpha];
    [input applyTextStyle];
}

extern "C" void
brixGuiTextInputSetFont(void* ptr, const char* family, double size, double weight) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    CGFloat pointSize = size > 0 ? size : [UIFont systemFontSize];
    UIFontWeight fontWeight = std::isfinite(weight) ? std::max(-1.0, std::min(weight, 1.0)) : 0.0;
    UIFont* font = family && family[0] ? [UIFont fontWithName:guiString(family) size:pointSize] : nil;
    if (!font) {
        font = [UIFont systemFontOfSize:pointSize weight:fontWeight];
    } else if (fontWeight != 0) {
        UIFontDescriptor* descriptor = [font.fontDescriptor fontDescriptorByAddingAttributes:@{
            UIFontDescriptorTraitsAttribute: @{UIFontWeightTrait: @(fontWeight)}
        }];
        font = [UIFont fontWithDescriptor:descriptor size:pointSize] ?: font;
    }
    if ([input->font isEqual:font]) {
        return;
    }
    input->font = font;
    [input applyTextStyle];
}

extern "C" void
brixGuiTextInputSetAlignment(void* ptr, int32_t alignment) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    NSTextAlignment value = alignment == 1 ? NSTextAlignmentCenter : alignment == 2 ? NSTextAlignmentRight : NSTextAlignmentLeft;
    if (input->alignment == value) {
        return;
    }
    input->alignment = value;
    [input applyTextStyle];
}

extern "C" void
brixGuiTextInputSetEnabled(void* ptr, bool enabled) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input || input->control.userInteractionEnabled == enabled) {
        return;
    }
    input->control.userInteractionEnabled = enabled;
    if ([input->control isKindOfClass:[UITextField class]]) {
        static_cast<UITextField*>(input->control).enabled = enabled;
    }
}

extern "C" void
brixGuiTextInputSetEditable(void* ptr, bool editable) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    input->editable = editable;
    if ([input->control isKindOfClass:[UITextView class]]) {
        static_cast<UITextView*>(input->control).editable = editable;
    }
}

extern "C" void
brixGuiTextInputSetSecure(void* ptr, bool secure) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input || input->secure == secure) {
        return;
    }
    input->secure = secure;
    if ([input->control isKindOfClass:[UITextField class]]) {
        static_cast<UITextField*>(input->control).secureTextEntry = secure;
    } else {
        static_cast<UITextView*>(input->control).secureTextEntry = secure;
    }
}

extern "C" void
brixGuiTextInputSetMaxLength(void* ptr, uint32_t maxLength) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (input) {
        input->maxLength = maxLength;
    }
}

extern "C" void
brixGuiTextInputSetVisible(void* ptr, bool visible) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input || input->releasing) {
        return;
    }
    if (!visible) {
        [input captureState];
    }
    if (input->peerView.hidden == visible) {
        input->peerView.hidden = !visible;
        [input->guiWindow couplePresentation];
    }
}

extern "C" void
brixGuiTextInputSetOpacity(void* ptr, double opacity) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (input && input->peerView.alpha != opacity) {
        input->peerView.alpha = opacity;
        [input->guiWindow couplePresentation];
    }
}

extern "C" double
brixGuiTextInputGetOpacity(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    return input ? input->peerView.alpha : 1;
}

extern "C" void brixGuiTextInputSetCursorStyle(void* input, uint32_t cursorStyle, void* cursorImage) {}
extern "C" uint32_t brixGuiTextInputDebugCursorStyle(void* input) { return 0; }

extern "C" void
brixGuiTextInputSetContainer(void* ptr, void* boxHostPtr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    BxGuiBoxHost* host = getBoxHost(boxHostPtr);
    if (!input || input->boxHost == host) {
        return;
    }
    input->boxHost = host;
    [input applyPlacement];
}

extern "C" bool
brixGuiTextInputHasContainer(void* ptr, void* boxHostPtr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    BxGuiBoxHost* host = getBoxHost(boxHostPtr);
    return input && host && input->boxHost == host;
}

extern "C" double
brixGuiTextInputGetFittingWidth(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return 0;
    }
    CGSize size = [input->control sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    return std::ceil(size.width);
}

extern "C" double
brixGuiTextInputGetFittingHeight(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return 0;
    }
    if ([input->control isKindOfClass:[UITextView class]]) {
        return std::ceil(input->font.lineHeight + input->textTopInset + input->textBottomInset);
    }
    return std::ceil(input->font.lineHeight);
}

extern "C" double
brixGuiTextInputGetFittingHeightForWidth(void* ptr, double width) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return 0;
    }
    CGSize size = [input->control sizeThatFits:CGSizeMake(std::max(width, 1.0), CGFLOAT_MAX)];
    return std::ceil(size.height);
}

extern "C" void
brixGuiTextInputSetWraps(void* ptr, bool wraps) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input || input->wraps == wraps) {
        return;
    }
    input->wraps = wraps;
    [input installControl:[input makeControl] text:[input text]];
}

extern "C" void
brixGuiTextInputSetAcceptsNewlines(void* ptr, bool acceptsNewlines) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (input) {
        input->acceptsNewlines = acceptsNewlines;
    }
}

extern "C" void
brixGuiTextInputSetSelectsAllOnFocus(void* ptr, bool selectsAll) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (input) {
        input->selectsAllOnFocus = selectsAll;
    }
}

extern "C" void
brixGuiTextInputSetSelection(void* ptr, const char* before, const char* selected) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    NSRange range = NSMakeRange(guiString(before).length, guiString(selected).length);
    input->pendingSelection = range;
    input->hasPendingSelection = true;
    input->lastSelection = range;
    input->hasLastSelection = true;
    if ([input isEditing]) {
        input->hasPendingSelection = false;
        NSRange clamped = guiClampRange(range, [input text].length);
        input->lastSelection = clamped;
        [input selectRange:clamped];
    }
}

extern "C" bool
brixGuiTextInputHasSelection(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    return input && ([input isEditing] || input->hasPendingSelection || input->hasLastSelection);
}

static NSRange
guiTextInputCurrentRange(BxGuiTextInputHost* input) {
    NSUInteger length = [input text].length;
    if ([input isEditing]) {
        return [input selectedRange];
    }
    if (input->hasPendingSelection) {
        return guiClampRange(input->pendingSelection, length);
    }
    if (input->hasLastSelection) {
        return guiClampRange(input->lastSelection, length);
    }
    return NSMakeRange(length, 0);
}

extern "C" uint32_t
brixGuiTextInputGetSelectionStart(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    return input ? guiCodepointCount([input text], guiTextInputCurrentRange(input).location) : 0;
}

extern "C" uint32_t
brixGuiTextInputGetSelectionEnd(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return 0;
    }
    NSRange range = guiTextInputCurrentRange(input);
    return guiCodepointCount([input text], range.location + range.length);
}

extern "C" bool
brixGuiTextInputHasScrollY(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return false;
    }
    [input captureState];
    return input->hasPendingScroll || input->hasLastScrollY;
}

extern "C" double
brixGuiTextInputGetScrollY(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return 0;
    }
    [input captureState];
    if (input->hasPendingScroll && ![input isEditing]) {
        return input->pendingScrollY;
    }
    return input->hasLastScrollY ? input->lastScrollY : 0;
}

extern "C" void
brixGuiTextInputSetScrollY(void* ptr, double y) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    double value = std::isfinite(y) ? std::max(0.0, y) : 0.0;
    input->pendingScrollY = value;
    input->hasPendingScroll = true;
    input->lastScrollY = value;
    input->hasLastScrollY = true;
    if ([input isEditing]) {
        input->hasPendingScroll = false;
        [input applyScrollOffset:value];
    }
}

extern "C" void
brixGuiTextInputClearScrollY(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (input) {
        input->hasPendingScroll = false;
        input->hasLastScrollY = false;
        input->pendingScrollY = 0;
        input->lastScrollY = 0;
    }
}

extern "C" void brixGuiTextInputSetPassedKeys(void* input, uint32_t keys) {}

extern "C" void
brixGuiTextInputSetLineMetrics(void* ptr, double lineHeight, double lineSpacing) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    double height = std::isfinite(lineHeight) ? std::max(0.0, lineHeight) : 0.0;
    double spacing = std::isfinite(lineSpacing) ? std::max(0.0, lineSpacing) : 0.0;
    if (input->lineHeight == height && input->lineSpacing == spacing) {
        return;
    }
    input->lineHeight = height;
    input->lineSpacing = spacing;
    [input applyTextStyle];
}

extern "C" void
brixGuiTextInputSetTextInsets(void* ptr, double top, double bottom) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    double topValue = std::isfinite(top) ? std::max(0.0, top) : 0.0;
    double bottomValue = std::isfinite(bottom) ? std::max(0.0, bottom) : 0.0;
    if (input->textTopInset == topValue && input->textBottomInset == bottomValue) {
        return;
    }
    input->textTopInset = topValue;
    input->textBottomInset = bottomValue;
    [input applyTextStyle];
}

extern "C" void
brixGuiTextInputSetHitRect(void* ptr, double x, double y, double width, double height) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (input) {
        input->hitRect = CGRectMake(x, y, std::max(0.0, width), std::max(0.0, height));
        input->hasHitRect = true;
    }
}

extern "C" double
brixGuiTextInputDebugLineMetric(void* ptr, uint32_t metric) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    BxGuiWindowHost* guiWindow = input ? input->guiWindow : nil;
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    if (!input || !root || !input->control.superview) {
        return -1;
    }
    CGPoint origin = [root convertPoint:CGPointZero fromView:input->control];
    return metric == 0 ? origin.x : metric == 1 ? origin.y : -1;
}

extern "C" void
brixGuiTextInputReplaceText(void* ptr, const char* text) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    NSString* value = guiString(text);
    NSRange end = NSMakeRange(value.length, 0);
    input->hasPendingSelection = false;
    input->lastSelection = end;
    input->hasLastSelection = true;
    input->hasPendingScroll = false;
    input->hasLastScrollY = false;
    [input setControlText:value];
    if ([input isEditing]) {
        [input selectRange:end];
    }
}

extern "C" void
brixGuiTextInputPasteText(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input || ![input isEditing]) {
        return;
    }
    input->pastesThrough = true;
    [static_cast<UIResponder*>(input->control) paste:nil];
    input->pastesThrough = false;
}

extern "C" void
brixGuiTextInputMoveCaretToEnd(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    NSRange end = NSMakeRange([input text].length, 0);
    input->lastSelection = end;
    input->hasLastSelection = true;
    if ([input isEditing]) {
        input->hasPendingSelection = false;
        [input selectRange:end];
        return;
    }
    input->pendingSelection = end;
    input->hasPendingSelection = true;
}

extern "C" void
brixGuiTextInputSyncText(void* ptr, const char* text) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return;
    }
    NSString* value = guiString(text);
    if ([[input text] isEqualToString:value]) {
        return;
    }
    bool editing = [input isEditing];
    NSRange selection = editing ? [input selectedRange] : NSMakeRange(value.length, 0);
    [input->control.undoManager removeAllActions];
    [input setControlText:value];
    input->hasPendingSelection = false;
    input->hasPendingScroll = false;
    input->hasLastScrollY = false;
    if (!editing) {
        input->hasLastSelection = false;
        return;
    }
    NSRange clamped = guiClampRange(selection, value.length);
    [input selectRange:clamped];
    input->lastSelection = clamped;
    input->hasLastSelection = true;
}

extern "C" void
brixGuiTextInputSetUsesNativeUndo(void* ptr, bool usesNativeUndo) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (input) {
        input->usesNativeUndo = usesNativeUndo;
        [input applyUndo];
    }
}

extern "C" bool
brixGuiTextInputCanUndo(void* ptr, bool redoes) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    NSUndoManager* manager = input && input->usesNativeUndo ? input->control.undoManager : nil;
    return manager && (redoes ? manager.canRedo : manager.canUndo);
}

extern "C" void
brixGuiTextInputUndo(void* ptr, bool redoes) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    NSUndoManager* manager = input && input->usesNativeUndo ? input->control.undoManager : nil;
    if (redoes ? manager.canRedo : manager.canUndo) {
        if (redoes) {
            [manager redo];
        } else {
            [manager undo];
        }
    }
}

extern "C" bool
brixGuiTextInputGetCaretRect(void* ptr, bool hasOffset, uint32_t offset, double* outRect) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input || !outRect) {
        return false;
    }
    UIView<UITextInput>* control = input->control;
    if ([control isKindOfClass:[UITextView class]]) {
        UITextView* view = static_cast<UITextView*>(control);
        [view.layoutManager ensureLayoutForTextContainer:view.textContainer];
    }
    NSString* value = [input text];
    NSUInteger index = hasOffset ? guiUTF16Index(value, offset) : guiTextInputCurrentRange(input).location;
    UITextPosition* position = [control positionFromPosition:control.beginningOfDocument offset:index];
    if (!position) {
        return false;
    }
    CGRect caret = [control caretRectForPosition:position];
    if (CGRectIsNull(caret) || CGRectIsInfinite(caret)) {
        return false;
    }
    if ([control isKindOfClass:[UIScrollView class]]) {
        CGPoint offsetPoint = static_cast<UIScrollView*>(control).contentOffset;
        caret = CGRectOffset(caret, -offsetPoint.x, -offsetPoint.y);
    }
    outRect[0] = caret.origin.x;
    outRect[1] = caret.origin.y;
    outRect[2] = caret.size.width;
    outRect[3] = caret.size.height;
    return true;
}

extern "C" uint32_t
brixGuiTextInputGetOffsetAtPoint(void* ptr, double x, double y) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return 0;
    }
    UIView<UITextInput>* control = input->control;
    CGPoint point = CGPointMake(x, y);
    if ([control isKindOfClass:[UITextView class]]) {
        UITextView* view = static_cast<UITextView*>(control);
        [view.layoutManager ensureLayoutForTextContainer:view.textContainer];
        point.x += view.contentOffset.x;
        point.y += view.contentOffset.y;
    }
    UITextPosition* position = [control closestPositionToPoint:point];
    if (!position) {
        return 0;
    }
    NSInteger index = [control offsetFromPosition:control.beginningOfDocument toPosition:position];
    return guiCodepointCount([input text], static_cast<NSUInteger>(std::max<NSInteger>(0, index)));
}

extern "C" double
brixGuiTextInputGetTextOriginX(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return 0;
    }
    if ([input->control isKindOfClass:[UITextView class]]) {
        UITextView* view = static_cast<UITextView*>(input->control);
        return view.textContainerInset.left + view.textContainer.lineFragmentPadding;
    }
    return kGuiTextFieldInset;
}

extern "C" double
brixGuiTextInputGetTextBaseline(void* ptr) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    if (!input) {
        return 0;
    }
    UIFont* font = input->font;
    if ([input->control isKindOfClass:[UITextView class]]) {
        UITextView* view = static_cast<UITextView*>(input->control);
        NSLayoutManager* layoutManager = view.layoutManager;
        [layoutManager ensureLayoutForTextContainer:view.textContainer];
        double top = view.textContainerInset.top;
        if (layoutManager.numberOfGlyphs > 0) {
            CGRect fragment = [layoutManager lineFragmentRectForGlyphAtIndex:0 effectiveRange:nullptr];
            CGPoint location = [layoutManager locationForGlyphAtIndex:0];
            return top + fragment.origin.y + location.y;
        }
        double extra = input->lineHeight > 0 ? std::max(0.0, input->lineHeight - font.lineHeight) : 0.0;
        return top + extra + font.ascender;
    }
    UITextField* field = static_cast<UITextField*>(input->control);
    CGRect rect = [field textRectForBounds:field.bounds];
    return rect.origin.y + (rect.size.height - font.lineHeight) / 2 + font.ascender;
}

extern "C" void
brixGuiTextInputDebugInjectEvent(void* ptr, uint32_t eventKind, const char* text) {
    BxGuiTextInputHost* input = getTextInput(ptr);
    BxGuiWindowHost* guiWindow = input ? input->guiWindow : nil;
    if (!guiWindow || guiWindow->closed) {
        return;
    }
    NSString* value = guiString(text);
    guiScheduleTextInputCallback(guiWindow->inputStreamState, input, eventKind, value, NSMakeRange(value.length, 0));
}

extern "C" void
brixGuiWindowDebugPostKey(void* ptr, uint32_t nativeKeyCode, uint64_t modifiers, const char* characters) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    if (!guiWindow || !characters) {
        return;
    }
    for (BxGuiTextInputHost* input in guiWindow->textInputs.allObjects) {
        UIView<UITextInput>* control = input->control;
        if (!control.isFirstResponder) {
            continue;
        }
        NSString* text = guiString(characters);
        if (modifiers & 8) {
            SEL action = [text isEqualToString:@"c"] ? @selector(copy:)
                : [text isEqualToString:@"v"] ? @selector(paste:)
                : [text isEqualToString:@"x"] ? @selector(cut:)
                : [text isEqualToString:@"a"] ? @selector(selectAll:)
                : nullptr;
            if (action && [control canPerformAction:action withSender:nil]) {
                [UIApplication.sharedApplication sendAction:action to:control from:nil forEvent:nil];
            }
        } else if (nativeKeyCode == 51 && !text.length) {
            [control deleteBackward];
        } else if (nativeKeyCode == 36 && !text.length) {
            [control insertText:@"\n"];
        } else {
            [control insertText:text];
        }
        return;
    }
}

extern "C" void
brixGuiWindowDebugPostScroll(void* ptr, double x, double y, double deltaY) {
    BxGuiWindowHost* guiWindow = getWindow(ptr);
    UIView* root = guiWindow ? guiWindow->rootView : nil;
    if (!root) {
        return;
    }
    BxGuiBoxHost* target = nil;
    CGFloat targetArea = CGFLOAT_MAX;
    for (BxGuiBoxHost* host in guiWindow->boxHosts) {
        BxGuiBoxClipView* clipView = host->clipView;
        if (!host->scrollView.scrollEnabled || !clipView.window || clipView.hidden) {
            continue;
        }
        CGPoint local = [clipView convertPoint:CGPointMake(x, y) fromView:root];
        CGRect bounds = clipView.bounds;
        CGFloat area = bounds.size.width * bounds.size.height;
        if (CGRectContainsPoint(bounds, local) && area < targetArea) {
            target = host;
            targetArea = area;
        }
    }
    if (!target) {
        return;
    }
    UIScrollView* scrollView = target->scrollView;
    CGPoint offset = scrollView.contentOffset;
    CGFloat lowest = -scrollView.contentInset.top;
    CGFloat highest = std::max(lowest, scrollView.contentSize.height - scrollView.bounds.size.height);
    offset.y = std::min(highest, std::max(lowest, offset.y + deltaY));
    scrollView.contentOffset = offset;
}

// **********************************************************************************************

static const uint32_t kGuiHapticImpactCount = 5;
static const uint32_t kGuiHapticSelection = 5;
static const uint32_t kGuiHapticNotificationFirst = 6;
static const uint32_t kGuiHapticNotificationLast = 8;
static __weak UIView* guiHapticView = nil;
static UIImpactFeedbackGenerator* guiHapticImpacts[kGuiHapticImpactCount];
static UISelectionFeedbackGenerator* guiHapticSelectionGenerator = nil;
static UINotificationFeedbackGenerator* guiHapticNotificationGenerator = nil;

static UIFeedbackGenerator*
guiHapticGenerator(uint32_t style) {
    UIView* view = guiAppWindow;
    if (!view) {
        return nil;
    }
    if (guiHapticView != view) {
        guiHapticView = view;
        for (uint32_t index = 0; index < kGuiHapticImpactCount; ++index) {
            guiHapticImpacts[index] = nil;
        }
        guiHapticSelectionGenerator = nil;
        guiHapticNotificationGenerator = nil;
    }
    if (style < kGuiHapticImpactCount) {
        static const UIImpactFeedbackStyle styles[kGuiHapticImpactCount] = {
            UIImpactFeedbackStyleLight,
            UIImpactFeedbackStyleMedium,
            UIImpactFeedbackStyleHeavy,
            UIImpactFeedbackStyleSoft,
            UIImpactFeedbackStyleRigid,
        };
        if (!guiHapticImpacts[style]) {
            guiHapticImpacts[style] = [UIImpactFeedbackGenerator feedbackGeneratorWithStyle:styles[style] forView:view];
        }
        return guiHapticImpacts[style];
    }
    if (style == kGuiHapticSelection) {
        if (!guiHapticSelectionGenerator) {
            guiHapticSelectionGenerator = [UISelectionFeedbackGenerator feedbackGeneratorForView:view];
        }
        return guiHapticSelectionGenerator;
    }
    if (style <= kGuiHapticNotificationLast) {
        if (!guiHapticNotificationGenerator) {
            guiHapticNotificationGenerator = [UINotificationFeedbackGenerator feedbackGeneratorForView:view];
        }
        return guiHapticNotificationGenerator;
    }
    return nil;
}

extern "C" void
brixGuiHapticPrepare(uint32_t style) {
    [guiHapticGenerator(style) prepare];
}

extern "C" void
brixGuiHapticPlay(uint32_t style, double intensity) {
    UIFeedbackGenerator* generator = guiHapticGenerator(style);
    if (!generator) {
        return;
    }
    if (style < kGuiHapticImpactCount) {
        CGFloat strength = static_cast<CGFloat>(std::isfinite(intensity) ? std::min(1.0, std::max(0.0, intensity)) : 1.0);
        [static_cast<UIImpactFeedbackGenerator*>(generator) impactOccurredWithIntensity:strength];
    } else if (style == kGuiHapticSelection) {
        [static_cast<UISelectionFeedbackGenerator*>(generator) selectionChanged];
    } else {
        static const UINotificationFeedbackType types[] = {
            UINotificationFeedbackTypeSuccess,
            UINotificationFeedbackTypeWarning,
            UINotificationFeedbackTypeError,
        };
        [static_cast<UINotificationFeedbackGenerator*>(generator)
            notificationOccurred:types[style - kGuiHapticNotificationFirst]];
    }
}

extern "C" void* brixGuiCursorCreate(void* canvas, double hotspotX, double hotspotY) { return nullptr; }
extern "C" void brixGuiCursorRelease(void* cursor) {}
extern "C" double brixGuiCursorWidth(void* cursor) { return 0; }
extern "C" double brixGuiCursorHotspotX(void* cursor) { return 0; }
extern "C" double brixGuiCursorHotspotY(void* cursor) { return 0; }

extern "C" void* brixGuiWindowCreateWithKind(const char* title, double width, double height, uint32_t kind) {
    return brixGuiWindowCreate(title, width, height);
}
extern "C" void brixGuiWindowSetHasShadow(void* window, bool hasShadow) {}
extern "C" void brixGuiWindowSetIgnoresPointer(void* window, bool ignoresPointer) {}
extern "C" void brixGuiWindowHide(void* window) {}
extern "C" bool brixGuiWindowIsVisible(void* window) { return false; }
extern "C" double brixGuiMouseScreenBound(uint32_t component) { return 0; }
extern "C" void brixGuiMaterialSetCornerRadius(void* material, double radius) {}
extern "C" bool brixGuiOpenPath(const char* path) { return false; }
extern "C" bool brixGuiOpenPathWithApp(const char* path, const char* appPath) { return false; }
extern "C" const char* brixGuiPathDisplayName(const char* path) { return ""; }
extern "C" void* brixGuiPathIconCanvas(const char* path, double size, double scale) { return nullptr; }
extern "C" void* brixGuiHotKeyRegister(
    uint32_t nativeKeyCode,
    uint64_t modifiers,
    BxGuiActionCallback callback,
    void* context
) { return nullptr; }
extern "C" void brixGuiHotKeyUnregister(void* hotKey) {}
extern "C" void* brixGuiModifierDoubleTapRegister(
    uint64_t modifiers,
    BxGuiActionCallback callback,
    void* context
) { return nullptr; }
extern "C" void brixGuiModifierDoubleTapUnregister(void* monitor) {}
extern "C" void* brixGuiQuickLookCreate(void* window) { return nullptr; }
extern "C" void brixGuiQuickLookRelease(void* quickLook) {}
extern "C" void brixGuiQuickLookSetPath(void* quickLook, const char* path) {}
extern "C" void brixGuiQuickLookPanelShow(void* window, const char* path) {}
extern "C" void brixGuiQuickLookPanelUpdate(void* window, const char* path) {}
extern "C" void brixGuiQuickLookPanelClose(void* window) {}
extern "C" bool brixGuiQuickLookPanelIsVisible(void) { return false; }
extern "C" void brixGuiQuickLookExtensionRun(
    BxGuiQuickLookPreviewCallback previewCallback,
    BxGuiQuickLookCloseCallback closeCallback,
    void* context
) {}
extern "C" void brixGuiQuickLookExtensionFinish(
    void* completion,
    const char* errorMessage
) {}

struct BxGuiEmptyFileDialogRecord : BxGuiCallbackRecord {
    BxGuiEmptyFileDialogRecord(BxFileDialogCallback aCallback, void* aContext):
        BxGuiCallbackRecord(aContext),
        callback(aCallback)
    {}
    BxFileDialogCallback callback;
};

static void
guiRunEmptyFileDialogCallback(void* closure) {
    BxGuiEmptyFileDialogRecord* record = static_cast<BxGuiEmptyFileDialogRecord*>(closure);
    if (!brixProcessTerminationRequested() && record->callback) {
        record->callback(record->context, nullptr, 0);
    }
    guiFinishCallbackTask(record);
}

static void
guiScheduleEmptyFileDialogCallback(BxFileDialogCallback callback, void* context) {
    if (!callback) {
        return;
    }
    BxGuiEmptyFileDialogRecord* record = new BxGuiEmptyFileDialogRecord(callback, context);
    if (!brixScheduleMainTaskFromNative(guiRunEmptyFileDialogCallback, record)) {
        delete record;
    }
}

extern "C" void* brixFileDialogSave(
    void* window,
    const char* name,
    const char* const* types,
    int32_t typeCount,
    const char* directory,
    const char* message,
    const char* prompt,
    BxFileDialogCallback callback,
    void* context
) {
    guiScheduleEmptyFileDialogCallback(callback, context);
    return nullptr;
}

extern "C" void* brixFileDialogOpen(
    void* window,
    const char* const* types,
    int32_t typeCount,
    const char* directory,
    bool allowsMultiple,
    bool choosesFiles,
    bool choosesDirectories,
    const char* message,
    const char* prompt,
    BxFileDialogCallback callback,
    void* context
) {
    guiScheduleEmptyFileDialogCallback(callback, context);
    return nullptr;
}

extern "C" void brixFileDialogRelease(void* dialog) {}
