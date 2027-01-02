#ifndef BX_APPLE_GUI_H
#define BX_APPLE_GUI_H

#include <stdbool.h>
#include <stdint.h>

#if defined(__clang__)
#define BX_GUI_WITHOUT_BLOCKING __attribute__((annotate("brix:gc_polling")))
#else
#define BX_GUI_WITHOUT_BLOCKING
#endif

// **********************************************************************************************

typedef void (*BxGuiActionCallback)(void* context);
typedef void (*BxGuiOpenCallback)(void* context, const char* const* paths, int32_t count);
typedef void (*BxGuiOpenURLCallback)(void* context, const char* url);
typedef void (*BxGuiAppActionCallback)(void* context, const char* name, const char* argument);
typedef void (*BxGuiSizeCallback)(void* context, double width, double height);
typedef void (*BxGuiTextInputEventCallback)(
    void* context,
    uint32_t eventKind,
    const char* text,
    uint32_t selectionStart,
    uint32_t selectionEnd,
    uint64_t modifiers
);
typedef void (*BxGuiWindowEventCallback)(
    void* context,
    uint32_t eventKind,
    uint32_t key,
    uint32_t nativeKeyCode,
    uint64_t modifiers,
    bool isRepeat,
    const char* text
);
typedef void (*BxGuiWindowTextActionCallback)(
    void* context,
    uint32_t actionKind,
    const char* text,
    uint32_t start,
    uint32_t length,
    bool keyed
);
typedef void (*BxGuiPointerCallback)(
    void* context,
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
    uint64_t momentumPhase,
    uint64_t windowDragToken
);
typedef void (*BxGuiTouchCallback)(
    void* context,
    uint32_t phase,
    uint64_t touchId,
    double x,
    double y,
    double orderingTime,
    uint32_t tapCount,
    double radius
);

enum BxGuiPresentationVisibility {
    BxGuiPresentationHidden = 0,
    BxGuiPresentationOccluded = 1,
    BxGuiPresentationUnoccluded = 2,
};

// **********************************************************************************************

extern "C" void* brixGuiAppCreate(void);
extern "C" void brixGuiAppRelease(void* app);
extern "C" BX_GUI_WITHOUT_BLOCKING void brixGuiAppRun(void* app);
extern "C" void brixGuiAppStop(void* app);
extern "C" BX_GUI_WITHOUT_BLOCKING void brixGuiRunLoopRun(void);
extern "C" void brixGuiRunLoopStop(void);
extern "C" void brixGuiAppScheduleStop(void* app, uint64_t delayNanoseconds);
extern "C" void brixGuiAppSetTitle(void* app, const char* title);
extern "C" void brixGuiAppSetQuitCallback(void* app, BxGuiActionCallback callback, void* context);
extern "C" void brixGuiAppSetBackgroundCallback(void* app, BxGuiActionCallback callback, void* context);
extern "C" void brixGuiAppSetForegroundCallback(void* app, BxGuiActionCallback callback, void* context);
extern "C" void brixGuiAppSetOpenCallback(void* app, BxGuiOpenCallback callback, void* context);
extern "C" void brixGuiAppSetOpenURLCallback(void* app, BxGuiOpenURLCallback callback, void* context);
extern "C" void brixGuiAppSetActionCallback(void* app, BxGuiAppActionCallback callback, void* context);
extern "C" void brixGuiAppRequestAction(const char* name, const char* argument);
extern "C" void brixGuiAppSetKeepsDisplayAwake(void* app, bool keeps);
extern "C" uint32_t brixGuiSystemAppearance(void);
extern "C" void brixGuiAppSetSystemCallback(void* app, BxGuiActionCallback callback, void* context);
extern "C" uint32_t brixGuiSystemColor(uint32_t color, uint32_t appearance);
extern "C" uint32_t brixGuiSystemOptions(void);

// **********************************************************************************************

typedef void (*BxGuiMenuCallback)(void* context, uint32_t eventKind, uint64_t index);
typedef void (*BxGuiStatusItemCallback)(void* context, uint32_t eventKind);

extern "C" void* brixGuiMenuBarCreate(void);
extern "C" void brixGuiMenuBarInstall(void* menuBar);
extern "C" void brixGuiMenuBarUninstall(void* menuBar);
extern "C" void* brixGuiMenuCreate(const char* title, BxGuiMenuCallback callback, void* context);
extern "C" void brixGuiMenuRelease(void* menu);
extern "C" void brixGuiMenuRemoveAllItems(void* menu);
extern "C" void brixGuiMenuAddItem(
    void* menu,
    const char* title,
    const char* keyCharacters,
    uint32_t keyKind,
    uint64_t modifiers,
    bool enabled,
    bool checked,
    uint32_t role,
    void* submenu
);
extern "C" void brixGuiMenuAddSeparator(void* menu);
extern "C" void brixGuiMenuPerformRole(uint32_t role);
extern "C" bool brixGuiMenuPresent(void* menu, void* window, double x, double y, double width, double height);

// **********************************************************************************************

extern "C" void* brixGuiStatusItemCreate(void);
extern "C" void brixGuiStatusItemRelease(void* item);
extern "C" void brixGuiStatusItemSetTitle(void* item, const char* title);
extern "C" void brixGuiStatusItemSetAutosaveName(void* item, const char* name);
extern "C" void brixGuiStatusItemSetImage(void* item, void* canvas, double width, double height, bool isTemplate);
extern "C" void brixGuiStatusItemSetMenu(void* item, void* menu);
extern "C" void brixGuiStatusItemSetContextMenu(void* item, void* menu);
extern "C" void brixGuiStatusItemSetCallback(void* item, BxGuiStatusItemCallback callback, void* context);
extern "C" void brixGuiStatusItemSetPanel(void* item, void* window);
extern "C" void* brixGuiStatusItemCreatePopover(void* item, double width, double height);
extern "C" void brixGuiStatusItemShowPopover(void* item);
extern "C" void brixGuiStatusItemClosePopover(void* item);
extern "C" double brixGuiStatusItemGetBound(void* item, uint32_t component);
extern "C" double brixGuiStatusItemGetScreenBound(void* item, uint32_t component);

// **********************************************************************************************

extern "C" void* brixGuiWindowCreate(const char* title, double width, double height);
extern "C" void* brixGuiWindowCreateWithKind(const char* title, double width, double height, uint32_t kind);
extern "C" void brixGuiWindowRetain(void* window);
extern "C" void brixGuiWindowRelease(void* window);
extern "C" void* brixGuiWindowGetNativeWindow(void* window);
extern "C" void brixGuiWindowShow(void* window);
extern "C" void brixGuiWindowHide(void* window);
extern "C" bool brixGuiWindowIsVisible(void* window);
extern "C" void brixGuiWindowClose(void* window);
extern "C" void brixGuiWindowRejectDeferredClose(void* window);
extern "C" void brixGuiWindowSetTitle(void* window, const char* title);
extern "C" void brixGuiWindowSetTransparent(void* window, bool windowTransparent, bool contentTransparent);
extern "C" void brixGuiWindowSetAppearance(void* window, uint32_t appearance);
extern "C" void brixGuiWindowSetChrome(void* window, bool titlebarVisible, bool hasStoplightOffset, double x, double y, double anchor, double zoom);
extern "C" double brixGuiWindowGetStoplightEdge(void* window);
extern "C" void brixGuiWindowSetAllowsZoom(void* window, bool allowsZoom);
extern "C" void brixGuiWindowSetKind(void* window, uint32_t kind);
extern "C" void brixGuiWindowSetLevel(void* window, uint32_t level);
extern "C" uint32_t brixGuiWindowGetLevel(void* window);
extern "C" void brixGuiWindowSetHasShadow(void* window, bool hasShadow);
extern "C" void brixGuiWindowSetIgnoresPointer(void* window, bool ignoresPointer);
extern "C" bool brixGuiWindowRequestDrag(void* window, uint64_t token);
extern "C" void brixGuiWindowPerformTitlebarDoubleClick(void* window);
extern "C" void brixGuiWindowSetFullScreen(void* window, bool fullScreen);
extern "C" bool brixGuiWindowCanFullScreen(void* window);
extern "C" void brixGuiWindowSetContentAnimatesFullScreen(void* window, bool animates);
extern "C" double brixGuiWindowGetFullScreenTransitionDuration(void* window);
extern "C" void brixGuiWindowSetContentSize(void* window, double width, double height);
extern "C" double brixGuiWindowGetPosition(void* window, uint32_t component);
extern "C" void brixGuiWindowSetPosition(void* window, double x, double y);
extern "C" void brixGuiWindowSetMovedCallback(
    void* window,
    BxGuiActionCallback callback,
    void* context
);
extern "C" double brixGuiWindowGetContentWidth(void* window);
extern "C" double brixGuiWindowGetContentHeight(void* window);
extern "C" void* brixGuiWindowGetDisplayColorSpace(void* window);
extern "C" bool brixGuiWindowDisplayIsWideGamut(void* window);
extern "C" void brixGuiWindowSetContentSizeChangedCallback(
    void* window,
    BxGuiSizeCallback callback,
    void* context
);
extern "C" double brixGuiWindowGetBackingScaleFactor(void* window);
extern "C" void brixGuiWindowSetBackingScaleChangedCallback(
    void* window,
    BxGuiActionCallback callback,
    void* context
);
extern "C" void brixGuiWindowSetPointerCallback(
    void* window,
    BxGuiPointerCallback callback,
    void* context
);
extern "C" void brixGuiWindowSetTouchCallback(
    void* window,
    BxGuiTouchCallback callback,
    void* context
);
extern "C" void brixGuiWindowSetEventCallback(
    void* window,
    BxGuiWindowEventCallback callback,
    void* context
);
extern "C" void brixGuiWindowSetTextActionCallback(
    void* window,
    BxGuiWindowTextActionCallback callback,
    void* context
);
extern "C" void brixGuiWindowSetTextInputActive(void* window, bool active);
extern "C" void brixGuiWindowSetKeyPressHandled(void* window, bool handled);
extern "C" void brixGuiWindowSetUndoState(void* window, bool canUndo, const char* undoTitle, bool canRedo, const char* redoTitle);
extern "C" void brixGuiWindowClearCommandShortcuts(void* window);
extern "C" void brixGuiWindowAddCommandShortcut(void* window, uint32_t key, const char* characters, uint64_t modifiers);
extern "C" void brixGuiWindowSetTextInputContext(
    void* window,
    const char* before,
    const char* selected,
    double x,
    double y,
    double width,
    double height
);
extern "C" void brixGuiWindowDiscardTextComposition(void* window);
extern "C" bool brixGuiWindowDebugTextInputActive(void* window);
extern "C" void brixGuiWindowSetCursorStyle(void* window, uint32_t cursorStyle, void* cursorImage, bool captured);
extern "C" uint32_t brixGuiWindowDebugCursorStyle(void* window);
extern "C" void brixGuiWindowDebugSetPointerOverCanvas(void* window, bool value);
extern "C" uint64_t brixGuiWindowDebugCursorRectRefreshCount(void* window);
extern "C" bool brixGuiWindowDebugCursorRectsEnabled(void* window);
extern "C" const char* brixGuiWindowGetEventText(void* window);
extern "C" bool brixGuiWindowFocusCanvas(void* window);
extern "C" bool brixGuiWindowRequestPeerFocus(void* window, void* peer);
extern "C" bool brixGuiWindowPeerHasFocus(void* window, void* peer);
extern "C" bool brixGuiWindowDebugPeerAt(void* window, void* peer, double x, double y);
extern "C" void brixGuiWindowBeginFrame(void* window);
extern "C" void brixGuiWindowCommitFrame(void* window, void* canvas, double damageX, double damageY, double damageWidth, double damageHeight);
extern "C" bool brixGuiWindowCopyPresentedPixels(void* window, void* canvas);
extern "C" int64_t brixGuiWindowPresentedSurfaceCount(void* window);
extern "C" int64_t brixGuiWindowPresentationOrientationCheck(void* window);
extern "C" void brixGuiWindowCommitMetalFrame(void* window);
extern "C" void* brixGuiWindowGetMetalLayer(void* window);
extern "C" bool brixGuiWindowSetCanvasLayer(void* window, void* layer);
extern "C" void brixGuiWindowResetCanvasLayer(void* window);
extern "C" int32_t brixGuiWindowPresentationVisibility(void* window);
extern "C" void brixGuiWindowSetPresentationPending(void* window, bool pending);
extern "C" uint64_t brixGuiWindowFrameFiredNanoseconds(void* window);
extern "C" void brixGuiWindowNoteFrameReady(void* window, uint64_t fired, uint64_t ready);
extern "C" int32_t brixGuiWindowGetMaximumFramesPerSecond(void* window);
extern "C" void brixGuiWindowAbortFrame(void* window);
extern "C" void brixGuiWindowRequestFrame(
    void* window,
    BxGuiActionCallback callback,
    void* context,
    uint64_t notBeforeNanoseconds
);
extern "C" void brixGuiWindowCancelFrame(void* window);
extern "C" void brixGuiWindowWakeFrame(void* window);
extern "C" bool brixGuiWindowPresentsCanvas(void* window);
extern "C" uint64_t brixGuiWindowGetLastFrameTargetTimeNanoseconds(void* window);
extern "C" uint64_t brixGuiWindowGetLastFrameRefreshIntervalNanoseconds(void* window);
extern "C" double brixGuiWindowGetLastFrameEventTime(void* window);
extern "C" double brixGuiEventClockSeconds(void);
extern "C" uint64_t brixGuiWindowDebugViewCount(void* window);
extern "C" uint64_t brixGuiWindowDebugLayerCount(void* window);
extern "C" void brixGuiWindowDebugInjectContentSize(
    void* window,
    double width,
    double height
);
extern "C" bool brixGuiWindowDebugInjectTransactionalContentSize(
    void* window,
    double width,
    double height,
    uint64_t budgetNanoseconds
);
extern "C" void brixGuiWindowDebugInjectBackingScaleChange(void* window);
extern "C" void brixGuiWindowDebugSendMouseClick(void* window, double x, double y);
extern "C" void brixGuiWindowDebugPostMouseClick(void* window, double x, double y);
extern "C" void brixGuiWindowDebugPostKey(void* window, uint32_t nativeKeyCode, uint64_t modifiers, const char* characters);
extern "C" void brixGuiWindowDebugPostScroll(void* window, double x, double y, double deltaY);
extern "C" bool brixGuiWindowDebugPerformUndoMenu(void* window, bool redoes);
extern "C" void brixGuiAppDebugMainLoopProbeStart(uint64_t intervalNanoseconds);
extern "C" int64_t brixGuiAppDebugMainLoopProbeValue(int32_t field);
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
);
extern "C" uint64_t brixGuiWindowDebugInputEventCount(void* window);
extern "C" uint64_t brixGuiWindowDebugInputCallbacksScheduled(void* window);
extern "C" uint64_t brixGuiWindowDebugInputCallbacksServiced(void* window);
extern "C" uint64_t brixGuiWindowDebugInputCoalescedCount(void* window);
extern "C" uint64_t brixGuiWindowDebugInputBarrierCount(void* window);
extern "C" uint64_t brixGuiWindowDebugInputPendingCount(void* window);
extern "C" uint64_t brixGuiWindowDebugInputPendingHighWaterMark(void* window);
extern "C" uint64_t brixGuiWindowDebugResizeNotificationCount(void* window);
extern "C" uint64_t brixGuiWindowDebugResizeCallbacksServiced(void* window);
extern "C" uint64_t brixGuiWindowDebugResizeCoalescedCount(void* window);
extern "C" uint64_t brixGuiWindowDebugResizePendingCount(void* window);
extern "C" uint64_t brixGuiWindowDebugResizePendingHighWaterMark(void* window);
extern "C" uint64_t brixGuiWindowDebugResizeFrameCommitCount(void* window);
extern "C" uint64_t brixGuiWindowDebugResizeFramesPerCallbackHighWaterMark(void* window);
extern "C" uint64_t brixGuiWindowDebugResizeObsoleteSizeRenderCount(void* window);
extern "C" uint64_t brixGuiWindowDebugBackingScaleNotificationCount(void* window);
extern "C" uint64_t brixGuiWindowDebugBackingScaleCallbacksServiced(void* window);
extern "C" uint64_t brixGuiWindowDebugBackingScaleCoalescedCount(void* window);
extern "C" uint64_t brixGuiWindowDebugBackingScalePendingCount(void* window);
extern "C" uint64_t brixGuiWindowDebugBackingScalePendingHighWaterMark(void* window);

// **********************************************************************************************

extern "C" void* brixGuiMaterialCreate(void);
extern "C" void brixGuiMaterialRelease(void* material);
extern "C" void brixGuiMaterialSetContainer(void* material, void* window, void* boxHost, int32_t depth);
extern "C" void brixGuiMaterialSetFrame(
    void* material,
    double x,
    double y,
    double width,
    double height,
    uint32_t kind,
    double opacity,
    bool visible
);
extern "C" void brixGuiMaterialSetMask(void* material, void* canvas, double width, double height, double cap);
extern "C" void brixGuiMaterialSetCornerRadius(void* material, double radius);
extern "C" void* brixGuiBoxHostCreate(void* window);
extern "C" void brixGuiBoxHostRelease(void* host);
extern "C" void brixGuiBoxHostSetParent(void* host, void* parentHost);
extern "C" void brixGuiBoxHostSetFrame(
    void* host,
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
);
extern "C" void brixGuiBoxHostSetCornerRadii(
    void* host,
    double left,
    double top,
    double right,
    double bottom
);
extern "C" bool brixGuiBoxHostHasParent(void* host, void* parentHost);
extern "C" bool brixGuiBoxHostFrameEquals(
    void* host,
    double x,
    double y,
    double width,
    double height,
    double contentX,
    double contentY,
    double contentWidth,
    double contentHeight
);
extern "C" bool brixGuiBoxHostContentOriginEquals(void* host, double x, double y);
extern "C" bool brixGuiBoxHostClips(void* host);
extern "C" bool brixGuiBoxHostHasRoundedClip(void* host);
extern "C" bool brixGuiBoxHostIsAccessibilityTransparent(void* host);
extern "C" void brixGuiBoxHostSetScrollOptions(void* host, uint32_t options);
extern "C" void brixGuiBoxHostSetScrollRange(
    void* host,
    double minX,
    double minY,
    double maxX,
    double maxY,
    double offsetX,
    double offsetY
);
extern "C" void brixGuiBoxHostSetContentShift(void* host, double x, double y);
extern "C" void brixGuiBoxHostScrollTo(void* host, double x, double y);
extern "C" uint32_t brixGuiBoxHostTakeScrollChanges(void* host);
extern "C" double brixGuiBoxHostGetScrollOffset(void* host, uint32_t component);
extern "C" uint32_t brixGuiBoxHostGetScrollState(void* host);

// **********************************************************************************************

extern "C" void brixGuiWindowAddPeer(void* window, void* peer, bool ownsKeys, bool ownsCursor);
extern "C" void brixGuiPeerSetContainer(void* window, void* peer, void* boxHost);
extern "C" void brixGuiPeerDetach(void* peer);
extern "C" void brixGuiPeerSetFrame(
    void* peer,
    double x,
    double y,
    double width,
    double height,
    double a,
    double b,
    double c,
    double d
);
extern "C" void brixGuiPeerSetVisible(void* peer, bool visible);
extern "C" void brixGuiPeerSetOpacity(void* peer, double opacity);
extern "C" void brixGuiPeerSetPassesScroll(void* peer, bool passesScroll);
extern "C" void brixGuiPeerDispatchKeyEvent(void* peer, void* event);
extern "C" void brixGuiPeerBeginCovers(void* peer);
extern "C" void brixGuiPeerAddCover(void* peer, double x, double y, double width, double height, double radius);
extern "C" void brixGuiPeerCommitCovers(void* peer);
extern "C" bool brixGuiPeerIsCoveredAt(void* peer, double windowX, double windowY);
extern "C" uint32_t brixGuiPeerDebugCoverCount(void* peer);
extern "C" double brixGuiPeerDebugCoverBound(void* peer, uint32_t index, uint32_t component);
extern "C" bool brixGuiPeerDebugShowsPoint(void* peer, double x, double y);
extern "C" bool brixGuiPeerDebugCursorAt(void* peer, double x, double y);

// **********************************************************************************************

extern "C" void* brixGuiPopupCreate(void* window);
extern "C" void brixGuiPopupRelease(void* popup);
extern "C" void* brixGuiPopupGetHost(void* popup);
extern "C" void* brixGuiPopupGetMetalLayer(void* popup);
extern "C" bool brixGuiPopupSetCanvasLayer(void* popup, void* layer);
extern "C" void brixGuiPopupResetCanvasLayer(void* popup);
extern "C" int32_t brixGuiPopupPresentationVisibility(void* popup);
extern "C" void* brixGuiPopupGetWindow(void* popup);
extern "C" void brixGuiPopupSetFrame(void* popup, double x, double y, double width, double height);
extern "C" void brixGuiPopupSetShadow(void* popup, bool shadow);
extern "C" void brixGuiPopupSetPresentationPending(void* popup, bool pending);
extern "C" void brixGuiPopupSetShown(void* popup, bool shown);
extern "C" bool brixGuiPopupIsShown(void* popup);
extern "C" void brixGuiPopupOrderFront(void* popup);
extern "C" void brixGuiPopupSetPassesPointer(void* popup, bool passesPointer);
extern "C" void brixGuiPopupSetCoversChrome(void* popup, bool covers, bool hidesStatusBar);
extern "C" void brixGuiPopupSetConstrained(void* popup, bool constrained);
extern "C" void brixGuiPopupCommitFrame(void* popup, void* canvas);
extern "C" double brixGuiPopupGetScreenBound(void* popup, uint32_t component);
extern "C" double brixGuiWindowGetScreenBound(void* window, uint32_t component);
extern "C" double brixGuiWindowGetFullScreenBound(void* window, uint32_t component);
extern "C" double brixGuiWindowGetSafeScreenBound(void* window, uint32_t component);
extern "C" double brixGuiWindowGetCoverBound(void* window, uint32_t component);
extern "C" double brixGuiWindowGetCoverSafeBound(void* window, uint32_t component);
extern "C" void brixGuiWindowSetInterfaceOrientations(void* window, uint32_t orientations);
extern "C" void brixGuiWindowSetStatusBarHidden(void* window, bool hidden);
extern "C" void brixGuiWindowSetStatusBarStyle(void* window, uint32_t style);
extern "C" void brixGuiWindowSetHomeIndicatorAutoHidden(void* window, bool hidden);
extern "C" void brixGuiWindowSetDeferredScreenEdges(void* window, uint32_t edges);
extern "C" double brixGuiWindowGetKeyboardInset(void* window);
extern "C" void brixGuiWindowBeginTouchClaims(void* window);
extern "C" void brixGuiWindowAddTouchClaim(
    void* window,
    void* boxHost,
    double x,
    double y,
    double width,
    double height,
    uint32_t action
);
extern "C" void brixGuiWindowCommitTouchClaims(void* window);
extern "C" void brixGuiHapticPrepare(uint32_t style);
extern "C" void brixGuiHapticPlay(uint32_t style, double intensity);
extern "C" double brixGuiMouseScreenBound(uint32_t component);

// **********************************************************************************************

typedef void (*BxGuiControllerCallback)(void* context, uint32_t eventKind, uint64_t value);
typedef void* (*BxGuiContextMenuCallback)(void* context, double x, double y);

extern "C" void* brixGuiScreenCreate(void);
extern "C" void brixGuiScreenSetCallback(void* screen, BxGuiControllerCallback callback, void* context);
extern "C" void brixGuiScreenSetNavigationBarHidden(void* screen, bool hidden);
extern "C" void brixGuiScreenSetHidesTabBar(void* screen, bool hides);
extern "C" void brixGuiScreenBeginBarItems(void* screen);
extern "C" void brixGuiScreenAddBarItem(
    void* screen,
    uint32_t placement,
    uint64_t identifier,
    const char* title,
    const char* systemImage,
    bool enabled,
    bool prominent,
    bool hasAction,
    void* menu
);
extern "C" void brixGuiScreenCommitBarItems(void* screen);
extern "C" void
brixGuiScreenPresentSheet(void* screen, uint32_t detents, uint32_t undimmed, bool grabber, bool dismissible);
extern "C" void brixGuiScreenDismissSheet(void* screen);
extern "C" void brixGuiControllerSetTabItem(void* host, const char* title, const char* symbol);
extern "C" void* brixGuiContainerCreate(uint32_t kind);
extern "C" void brixGuiContainerRelease(void* container);
extern "C" void brixGuiContainerSetCallback(void* container, BxGuiControllerCallback callback, void* context);
extern "C" void brixGuiContainerBeginChildren(void* container);
extern "C" void brixGuiContainerAddChild(void* container, void* child);
extern "C" void brixGuiContainerCommitChildren(void* container, uint64_t serial);
extern "C" void brixGuiContainerSetSelected(void* container, uint32_t index);
extern "C" void brixGuiContainerShow(void* container);
extern "C" void brixGuiWindowSetContextMenuCallback(void* window, BxGuiContextMenuCallback callback, void* context);
extern "C" void brixGuiWindowSetContextMenuSource(void* window, double x, double y, double width, double height);
extern "C" void brixGuiWindowSetAccessibilityCallback(void* window, BxGuiActionCallback callback, void* context);
extern "C" void brixGuiWindowBeginAccessibility(void* window);
extern "C" void brixGuiWindowAddAccessibilityElement(
    void* window,
    uint32_t role,
    const char* label,
    const char* value,
    double x,
    double y,
    double width,
    double height,
    uint32_t flags,
    void* peer
);
extern "C" void brixGuiWindowCommitAccessibility(void* window);

extern "C" uint64_t brixGuiClipboardChangeCount(const char* name);
extern "C" uint64_t brixGuiClipboardItemCount(const char* name);
extern "C" const char* brixGuiClipboardItemTypes(const char* name, uint64_t index);
extern "C" const char* brixGuiClipboardItemString(const char* name, uint64_t index, const char* type);
extern "C" void* brixGuiClipboardItemData(const char* name, uint64_t index, const char* type);
extern "C" const char* brixGuiClipboardItemPath(const char* name, uint64_t index);
extern "C" uint64_t brixGuiClipboardDataLength(void* data);
extern "C" void brixGuiClipboardDataCopy(void* data, uint8_t* bytes, uint64_t length);
extern "C" void brixGuiClipboardDataRelease(void* data);
extern "C" void* brixGuiClipboardWriterCreate(void);
extern "C" void brixGuiClipboardWriterAddItem(void* writer);
extern "C" bool brixGuiClipboardWriterSetString(void* writer, const char* type, const char* value);
extern "C" bool brixGuiClipboardWriterSetData(void* writer, const char* type, const uint8_t* bytes, uint64_t length);
extern "C" bool brixGuiClipboardWriterSetPath(void* writer, const char* path);
extern "C" bool brixGuiClipboardWriterCommit(void* writer, const char* name);
extern "C" void brixGuiClipboardWriterRelease(void* writer);
extern "C" void brixGuiClipboardDiscard(const char* name);
extern "C" const char* brixGuiWindowDropPasteboardName(void* window);
extern "C" void brixGuiWindowSetDropOperation(void* window, uint32_t operation);
extern "C" bool brixGuiWindowBeginExportDrag(void* window, void* writer, void* canvas, double x, double y, double width, double height);
extern "C" uint64_t brixGuiDragWaitPromisedFiles(uint64_t sequence, uint64_t timeoutMilliseconds);
extern "C" const char* brixGuiDragPromisedFile(uint64_t sequence, uint64_t index);
extern "C" void brixGuiDragReleasePromisedFiles(uint64_t sequence);
extern "C" bool brixGuiTypeConforms(const char* type, const char* parent);
extern "C" const char* brixGuiTypeOfPath(const char* path);

// **********************************************************************************************

extern "C" bool brixGuiTrashPath(const char* path);
extern "C" bool brixGuiRevealPath(const char* path);
extern "C" bool brixGuiShowPathInfo(const char* path);
extern "C" bool brixGuiSharePaths(
    void* window,
    const char* const* paths,
    int32_t count,
    double x,
    double y,
    double width,
    double height
);
extern "C" int32_t brixGuiLoginItemState(void);
extern "C" const char* brixGuiSetLoginItem(bool isOn);
extern "C" void brixGuiOpenLoginItemSettings(void);
extern "C" bool brixGuiOpenURL(const char* url);
extern "C" int32_t brixGuiOpenURLStart(const char* url);
extern "C" bool brixGuiOpenURLFinish(int32_t descriptor);
extern "C" bool brixGuiOpenPath(const char* path);
extern "C" bool brixGuiOpenPathWithApp(const char* path, const char* appPath);
extern "C" const char* brixGuiPathDisplayName(const char* path);
extern "C" void* brixGuiPathIconCanvas(const char* path, double size, double scale);
extern "C" const char* brixGuiBundleInfoValue(const char* bundlePath, const char* keyPath);
extern "C" const char* brixGuiBundleLocalizedString(const char* bundlePath, const char* key, const char* table);
extern "C" void* brixGuiBundleIconCanvas(const char* bundlePath, const char* iconName, double size, double scale);

extern "C" void* brixGuiHotKeyRegister(
    uint32_t nativeKeyCode,
    uint64_t modifiers,
    BxGuiActionCallback callback,
    void* context
);
extern "C" void brixGuiHotKeyUnregister(void* hotKey);
extern "C" void* brixGuiModifierDoubleTapRegister(
    uint64_t modifiers,
    BxGuiActionCallback callback,
    void* context
);
extern "C" void brixGuiModifierDoubleTapUnregister(void* monitor);

extern "C" void* brixGuiQuickLookCreate(void* window);
extern "C" void brixGuiQuickLookRelease(void* quickLook);
extern "C" void brixGuiQuickLookSetPath(void* quickLook, const char* path);
extern "C" void brixGuiQuickLookPanelShow(void* window, const char* path);
extern "C" void brixGuiQuickLookPanelUpdate(void* window, const char* path);
extern "C" void brixGuiQuickLookPanelClose(void* window);
extern "C" bool brixGuiQuickLookPanelIsVisible(void);

typedef void (*BxGuiQuickLookPreviewCallback)(
    void* context,
    void* hostWindow,
    const char* path,
    void* completion
);
typedef void (*BxGuiQuickLookCloseCallback)(
    void* context,
    void* hostWindow
);

extern "C" BX_GUI_WITHOUT_BLOCKING void brixGuiQuickLookExtensionRun(
    BxGuiQuickLookPreviewCallback previewCallback,
    BxGuiQuickLookCloseCallback closeCallback,
    void* context
);
extern "C" void brixGuiQuickLookExtensionFinish(
    void* completion,
    const char* errorMessage
);

// **********************************************************************************************

extern "C" void* brixGuiTextInputCreate(
    void* window,
    double x,
    double y,
    double width,
    double height,
    const char* text,
    const char* placeholder
);
extern "C" void brixGuiTextInputRelease(void* input);
extern "C" void brixGuiTextInputSetFrame(
    void* input,
    double x,
    double y,
    double width,
    double height,
    double a,
    double b,
    double c,
    double d
);
extern "C" void brixGuiTextInputSetText(void* input, const char* text);
extern "C" const char* brixGuiTextInputGetText(void* input);
extern "C" void brixGuiTextInputSetEventCallback(
    void* input,
    BxGuiTextInputEventCallback callback,
    void* context
);
extern "C" void brixGuiTextInputSetPlaceholder(void* input, const char* placeholder);
extern "C" void brixGuiTextInputSetTextColor(
    void* input,
    double red,
    double green,
    double blue,
    double alpha
);
extern "C" void brixGuiTextInputSetFont(
    void* input,
    const char* family,
    double size,
    double weight
);
extern "C" void brixGuiTextInputSetAlignment(void* input, int32_t alignment);
extern "C" void brixGuiTextInputSetEnabled(void* input, bool enabled);
extern "C" void brixGuiTextInputSetEditable(void* input, bool editable);
extern "C" void brixGuiTextInputSetSecure(void* input, bool secure);
extern "C" void brixGuiTextInputSetMaxLength(void* input, uint32_t maxLength);
extern "C" void brixGuiTextInputSetVisible(void* input, bool visible);
extern "C" void brixGuiTextInputSetOpacity(void* input, double opacity);
extern "C" double brixGuiTextInputGetOpacity(void* input);
extern "C" void brixGuiTextInputSetCursorStyle(void* input, uint32_t cursorStyle, void* cursorImage);
extern "C" uint32_t brixGuiTextInputDebugCursorStyle(void* input);
extern "C" void brixGuiTextInputSetContainer(void* input, void* boxHost);
extern "C" bool brixGuiTextInputHasContainer(void* input, void* boxHost);
extern "C" double brixGuiTextInputGetFittingWidth(void* input);
extern "C" double brixGuiTextInputGetFittingHeight(void* input);
extern "C" double brixGuiTextInputGetFittingHeightForWidth(void* input, double width);
extern "C" void brixGuiTextInputSetWraps(void* input, bool wraps);
extern "C" void brixGuiTextInputSetAcceptsNewlines(void* input, bool acceptsNewlines);
extern "C" void brixGuiTextInputSetSelectsAllOnFocus(void* input, bool selectsAll);
extern "C" void brixGuiTextInputSetSelection(void* input, const char* before, const char* selected);
extern "C" bool brixGuiTextInputHasSelection(void* input);
extern "C" uint32_t brixGuiTextInputGetSelectionStart(void* input);
extern "C" uint32_t brixGuiTextInputGetSelectionEnd(void* input);
extern "C" bool brixGuiTextInputHasScrollY(void* input);
extern "C" double brixGuiTextInputGetScrollY(void* input);
extern "C" void brixGuiTextInputSetScrollY(void* input, double y);
extern "C" void brixGuiTextInputClearScrollY(void* input);
extern "C" void brixGuiTextInputSetPassedKeys(void* input, uint32_t keys);
extern "C" void brixGuiTextInputSetLineMetrics(void* input, double lineHeight, double lineSpacing);
extern "C" void brixGuiTextInputSetTextInsets(void* input, double top, double bottom);
extern "C" void brixGuiTextInputSetHitRect(void* input, double x, double y, double width, double height);
extern "C" double brixGuiTextInputDebugLineMetric(void* input, uint32_t metric);
extern "C" void brixGuiTextInputReplaceText(void* input, const char* text);
extern "C" void brixGuiTextInputPasteText(void* input);
extern "C" void brixGuiTextInputMoveCaretToEnd(void* input);
extern "C" void brixGuiTextInputSyncText(void* input, const char* text);
extern "C" void brixGuiTextInputSetUsesNativeUndo(void* input, bool usesNativeUndo);
extern "C" bool brixGuiTextInputCanUndo(void* input, bool redoes);
extern "C" void brixGuiTextInputUndo(void* input, bool redoes);
extern "C" bool brixGuiTextInputGetCaretRect(
    void* input,
    bool hasOffset,
    uint32_t offset,
    double* outRect
);
extern "C" uint32_t brixGuiTextInputGetOffsetAtPoint(void* input, double x, double y);
extern "C" double brixGuiTextInputGetTextOriginX(void* input);
extern "C" double brixGuiTextInputGetTextBaseline(void* input);
extern "C" void brixGuiTextInputDebugInjectEvent(
    void* input,
    uint32_t eventKind,
    const char* text
);

#undef BX_GUI_WITHOUT_BLOCKING

extern "C" void* brixGuiCursorCreate(void* canvas, double hotspotX, double hotspotY);
extern "C" void brixGuiCursorRelease(void* cursor);
extern "C" double brixGuiCursorWidth(void* cursor);
extern "C" double brixGuiCursorHotspotX(void* cursor);
extern "C" double brixGuiCursorHotspotY(void* cursor);

#endif
