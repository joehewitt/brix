#include "include/BxVideoPlayer.h"
#include "BxMediaAssetState.h"
#include "BxEvents/BxEventPipe.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <IOSurface/IOSurfaceRef.h>
#include <errno.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static const int32_t kBxNanosPerSecond = 1000000000;
static const int64_t kBxAheadNanos = 50000000;
static const int64_t kBxPlayingWaitNanos = 4000000;
static const int64_t kBxLoadingWaitNanos = 5000000;
static const int64_t kBxIdleWaitNanos = 100000000;
static const int64_t kBxFrameAwaitNanos = 250000000;
static const int64_t kBxDefaultLagNanos = 16666667;
static const int64_t kBxLagLimitNanos = 100000000;
static const int64_t kBxLagWeight = 8;
static const int64_t kBxDueToleranceNanos = 1000000;
static const int64_t kBxConsumerPatienceNanos = 500000000;
static const int64_t kBxScrubToleranceNanos = 80000000;
static const int64_t kBxSeekSlackNanos = 50000000;
static const int64_t kBxSeekStallNanos = 120000000;
static const int64_t kBxChaseWaitNanos = 20000000;
static const int64_t kBxFrameSlackFlicks = 1411200;
static const size_t kBxQueueLimit = 8;
static const size_t kBxShownRing = 8;
static const double kBxLoopSpanSeconds = 1800;
static const int64_t kBxRepeatLimit = 1000;
static const double kBxRateMinimum = 0.0625;
static const double kBxRateMaximum = 8;

enum BxVideoCommandKind {
    kBxCommandPlay,
    kBxCommandPause,
    kBxCommandSeek,
    kBxCommandRate,
    kBxCommandLoops,
    kBxCommandVolume,
    kBxCommandMuted,
};

struct BxVideoCommand {
    BxVideoCommandKind kind;
    int64_t time;
    bool flag;
    double value;
};

struct BxVideoSignal {
    std::mutex lock;
    std::condition_variable wake;
    std::deque<BxVideoCommand> commands;
    bool closing = false;
    uint64_t seekDone = 0;
    bool endReached = false;
    bool playFailed = false;
};

struct BxVideoFrame {
    CVPixelBufferRef buffer = nullptr;
    CMTime itemTime = kCMTimeInvalid;
    int64_t time = 0;
    int64_t index = -1;
    uint64_t serial = 0;
};

struct BxVideoShown {
    uint64_t serial = 0;
    CMTime itemTime = kCMTimeInvalid;
};

struct BxVideoEngine {
    AVPlayer* player = nil;
    AVPlayerItem* item = nil;
    AVPlayerItemVideoOutput* output = nil;
    id endObserver = nil;
    id failObserver = nil;
    std::deque<BxVideoCommand> deferred;
    int64_t repeats = 1;
    bool isOpen = false;
    bool isReady = false;
    bool loops = false;
    bool wantsPlay = false;
    double rate = 1;
    double volume = 1;
    bool muted = false;
    bool seekInFlight = false;
    bool seekIsUser = false;
    bool seekExact = true;
    bool seekPatient = true;
    bool seekLanded = false;
    CMTime seekAim = kCMTimeInvalid;
    int64_t chaseAt = 0;
    int64_t seekRepeat = 0;
    bool clearsTarget = false;
    uint64_t seekGeneration = 0;
    int64_t seekStarted = 0;
    bool hasPendingSeek = false;
    int64_t pendingTime = 0;
    bool pendingExact = true;
    int64_t awaitsFrameUntil = 0;
    CMTime lastQueued = kCMTimeNegativeInfinity;
    uint64_t nextSerial = 1;
};

struct BxVideoSlots {
    std::mutex lock;
    std::condition_variable freed;
    int64_t active = 0;
};

struct BxVideoPlayer {
    BxMediaAsset* asset = nullptr;
    std::shared_ptr<BxVideoSignal> signal;
    int64_t limit = 1;
    CMTime duration = kCMTimeInvalid;
    int64_t durationFlicks = 0;
    int64_t start = 0;
    std::mutex frames;
    std::deque<BxVideoFrame> queue;
    BxVideoFrame current;
    BxVideoShown shown[kBxShownRing];
    bool hasAnchor = false;
    int64_t anchorHost = 0;
    CMTime anchorItem = kCMTimeZero;
    double anchorRate = 0;
    bool showsNewest = true;
    int64_t lagNanos = kBxDefaultLagNanos;
    bool isLagMeasured = false;
    std::atomic<int32_t> status{kBxVideoPlayerLoading};
    std::atomic<int64_t> seekTarget{-1};
    std::atomic<int64_t> seekNanos{-1};
    std::atomic<uint64_t> framesCopied{0};
    std::atomic<uint64_t> framesShown{0};
    std::atomic<uint64_t> framesSkipped{0};
    std::atomic<int64_t> presentLag{kBxDefaultLagNanos};
    std::atomic<int64_t> syncOffset{0};
    std::atomic<int64_t> lastTake{0};
    std::atomic<bool> loops{false};
    std::atomic<bool> isWaiting{false};
    std::string error;
    int eventRead = -1;
    int eventWrite = -1;
    BxVideoEngine engine;
};

static BxVideoPlayer*
getPlayer(void* ptr) {
    return static_cast<BxVideoPlayer*>(ptr);
}

static BxVideoSlots&
videoSlots() {
    static BxVideoSlots* slots = new BxVideoSlots();
    return *slots;
}

static bool
isClosing(BxVideoPlayer* player) {
    std::lock_guard<std::mutex> guard(player->signal->lock);
    return player->signal->closing;
}

static bool
acquireSlot(BxVideoPlayer* player) {
    BxVideoSlots& slots = videoSlots();
    std::unique_lock<std::mutex> lock(slots.lock);
    while (true) {
        if (isClosing(player)) {
            return false;
        }
        if (slots.active < player->limit) {
            slots.active += 1;
            return true;
        }
        slots.freed.wait(lock);
    }
}

static void
releaseSlot() {
    BxVideoSlots& slots = videoSlots();
    std::lock_guard<std::mutex> guard(slots.lock);
    slots.active -= 1;
    slots.freed.notify_all();
}

static const mach_timebase_info_data_t&
machTimebase() {
    static mach_timebase_info_data_t info = [] {
        mach_timebase_info_data_t found = {};
        mach_timebase_info(&found);
        return found;
    }();
    return info;
}

static int64_t
machToNanos(uint64_t ticks) {
    const mach_timebase_info_data_t& info = machTimebase();
    return static_cast<int64_t>(static_cast<__int128>(ticks) * info.numer / info.denom);
}

static uint64_t
nanosToMach(int64_t nanos) {
    const mach_timebase_info_data_t& info = machTimebase();
    return static_cast<uint64_t>(static_cast<__int128>(nanos) * info.denom / info.numer);
}

static int64_t
hostNanos() {
    return machToNanos(mach_absolute_time());
}

static int64_t
continuousOffsetNanos() {
    uint64_t absolute = mach_absolute_time();
    uint64_t continuous = mach_continuous_time();
    return machToNanos(continuous - absolute);
}

static double
clampRate(double rate) {
    if (!std::isfinite(rate)) {
        return 1;
    }
    return std::min(kBxRateMaximum, std::max(kBxRateMinimum, rate));
}

static void
post(BxVideoPlayer* player, uint8_t events) {
    if (player->eventWrite < 0) {
        return;
    }
    ssize_t written = write(player->eventWrite, &events, 1);
    (void)written;
}

static void
setStatus(BxVideoPlayer* player, int32_t status) {
    int32_t previous = player->status.load(std::memory_order_acquire);
    if (previous == status || previous == kBxVideoPlayerFailed) {
        return;
    }
    player->status.store(status, std::memory_order_release);
    post(player, kBxVideoPlayerEventStatus);
}

static void
fail(BxVideoPlayer* player, NSError* failure, const char* fallback) {
    if (player->status.load(std::memory_order_acquire) == kBxVideoPlayerFailed) {
        return;
    }
    const char* text = [[failure localizedDescription] UTF8String];
    player->error = text ? text : fallback;
    player->status.store(kBxVideoPlayerFailed, std::memory_order_release);
    post(player, kBxVideoPlayerEventStatus | kBxVideoPlayerEventFailed);
}

static CMTime
loopTime(BxVideoPlayer* player, CMTime time) {
    CMTime span = player->duration;
    double length = CMTimeGetSeconds(span);
    if (!CMTIME_IS_NUMERIC(time) || !(length > 0)) {
        return time;
    }
    if (CMTimeCompare(time, kCMTimeZero) < 0) {
        return kCMTimeZero;
    }
    if (!player->loops.load(std::memory_order_acquire)) {
        if (CMTimeCompare(time, span) > 0) {
            return span;
        }
        return time;
    }
    int64_t repeat = static_cast<int64_t>(std::floor(CMTimeGetSeconds(time) / length));
    CMTime rest = CMTimeSubtract(time, CMTimeMultiply(span, static_cast<int32_t>(repeat)));
    if (CMTimeCompare(rest, kCMTimeZero) < 0) {
        rest = CMTimeAdd(rest, span);
    } else if (CMTimeCompare(rest, span) >= 0) {
        rest = CMTimeSubtract(rest, span);
    }
    return rest;
}

static int64_t
currentRepeat(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    double length = CMTimeGetSeconds(player->duration);
    CMTime now = [engine.item currentTime];
    if (!(length > 0) || !CMTIME_IS_NUMERIC(now)) {
        return 0;
    }
    int64_t repeat = static_cast<int64_t>(std::floor(CMTimeGetSeconds(now) / length));
    CMTime begins = CMTimeMultiply(player->duration, static_cast<int32_t>(repeat));
    if (CMTimeCompare(now, begins) < 0) {
        repeat -= 1;
    } else if (player->status.load() == kBxVideoPlayerEnded && repeat > 0 && CMTimeCompare(now, begins) == 0) {
        repeat -= 1;
    }
    return std::max<int64_t>(0, std::min(repeat, engine.repeats - 1));
}

static int64_t
repeatNow(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    return engine.seekInFlight ? engine.seekRepeat : currentRepeat(player);
}

static CMTime
extrapolate(BxVideoPlayer* player, int64_t host) {
    if (player->anchorRate == 0) {
        return player->anchorItem;
    }
    CMTime delta = CMTimeMake(host - player->anchorHost, kBxNanosPerSecond);
    return CMTimeAdd(player->anchorItem, CMTimeMultiplyByFloat64(delta, player->anchorRate));
}

static void
clearQueue(BxVideoPlayer* player, size_t kept) {
    std::lock_guard<std::mutex> guard(player->frames);
    while (player->queue.size() > kept) {
        CVPixelBufferRelease(player->queue.front().buffer);
        player->queue.pop_front();
    }
}

static void
dropAhead(BxVideoPlayer* player, CMTime stopped) {
    if (!CMTIME_IS_NUMERIC(stopped)) {
        return;
    }
    std::lock_guard<std::mutex> guard(player->frames);
    while (!player->queue.empty() && CMTimeCompare(player->queue.back().itemTime, stopped) > 0) {
        CVPixelBufferRelease(player->queue.back().buffer);
        player->queue.pop_back();
    }
}

static CMTime
seekTolerance(bool exact) {
    return exact ? kCMTimeZero : CMTimeMake(kBxScrubToleranceNanos, kBxNanosPerSecond);
}

static void
issueSeek(BxVideoPlayer* player, int64_t repeat, CMTime offset, bool exact, bool isUser, bool isPatient) {
    BxVideoEngine& engine = player->engine;
    CMTime target = CMTimeAdd(CMTimeMultiply(player->duration, static_cast<int32_t>(repeat)), offset);
    if (engine.seekInFlight) {
        [engine.item cancelPendingSeeks];
    }
    engine.seekGeneration += 1;
    engine.seekRepeat = repeat;
    uint64_t generation = engine.seekGeneration;
    std::shared_ptr<BxVideoSignal> signal = player->signal;
    CMTime tolerance = seekTolerance(exact);
    engine.seekInFlight = true;
    engine.seekIsUser = isUser;
    engine.seekExact = exact;
    engine.seekPatient = isPatient;
    engine.seekLanded = false;
    engine.seekAim = target;
    engine.seekStarted = hostNanos();
    engine.lastQueued = kCMTimeNegativeInfinity;
    clearQueue(player, engine.wantsPlay ? 0 : 1);
    [engine.player seekToTime:target toleranceBefore:tolerance toleranceAfter:tolerance completionHandler:^(BOOL) {
        std::lock_guard<std::mutex> guard(signal->lock);
        signal->seekDone = std::max(signal->seekDone, generation);
        signal->wake.notify_one();
    }];
}

static void
requestSeek(BxVideoPlayer* player, int64_t time, bool exact) {
    BxVideoEngine& engine = player->engine;
    int64_t last = std::max<int64_t>(0, player->durationFlicks - 1);
    int64_t clamped = std::max<int64_t>(0, std::min(time, last));
    int64_t repeat = repeatNow(player);
    player->seekTarget.store(clamped);
    if (player->status.load() == kBxVideoPlayerEnded) {
        setStatus(player, kBxVideoPlayerPaused);
    }
    if (engine.seekInFlight || engine.hasPendingSeek) {
        engine.hasPendingSeek = true;
        engine.pendingTime = clamped;
        engine.pendingExact = exact;
        return;
    }
    issueSeek(player, repeat, bxTimeFromFlicks(clamped), exact, true, true);
}

static void
issuePending(BxVideoPlayer* player, bool isPatient) {
    BxVideoEngine& engine = player->engine;
    engine.hasPendingSeek = false;
    engine.chaseAt = 0;
    issueSeek(player, engine.seekRepeat, bxTimeFromFlicks(engine.pendingTime), engine.pendingExact, true, isPatient);
}

static void
chase(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    if (!engine.hasPendingSeek) {
        return;
    }
    if (engine.seekInFlight) {
        if (engine.seekLanded || (engine.seekExact != engine.pendingExact)) {
            issuePending(player, true);
        } else if (engine.seekPatient && hostNanos() - engine.seekStarted > kBxSeekStallNanos) {
            issuePending(player, false);
        }
        return;
    }
    if (engine.awaitsFrameUntil != 0 && hostNanos() < engine.chaseAt) {
        return;
    }
    issuePending(player, true);
}

static void
finishSeek(BxVideoPlayer* player, uint64_t done) {
    BxVideoEngine& engine = player->engine;
    if (!engine.seekInFlight || done < engine.seekGeneration) {
        return;
    }
    engine.seekInFlight = false;
    engine.awaitsFrameUntil = engine.seekLanded ? 0 : hostNanos() + kBxFrameAwaitNanos;
    if (engine.seekIsUser) {
        player->seekNanos.store(hostNanos() - engine.seekStarted);
    }
    if (engine.hasPendingSeek) {
        engine.chaseAt = hostNanos() + kBxChaseWaitNanos;
        return;
    }
    engine.clearsTarget = engine.seekIsUser;
}

static void
setEndTime(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    if (engine.loops) {
        engine.item.forwardPlaybackEndTime = kCMTimeInvalid;
    } else {
        int32_t next = static_cast<int32_t>(repeatNow(player) + 1);
        engine.item.forwardPlaybackEndTime = CMTimeMultiply(player->duration, next);
    }
}

static void
apply(BxVideoPlayer* player, const BxVideoCommand& command) {
    BxVideoEngine& engine = player->engine;
    switch (command.kind) {
        case kBxCommandPlay:
            if (player->status.load() == kBxVideoPlayerEnded) {
                requestSeek(player, 0, true);
            }
            engine.wantsPlay = true;
            setEndTime(player);
            [engine.player playImmediatelyAtRate:static_cast<float>(engine.rate)];
            setStatus(player, kBxVideoPlayerPlaying);
            break;
        case kBxCommandPause:
            engine.wantsPlay = false;
            [engine.player pause];
            dropAhead(player, [engine.item currentTime]);
            if (player->status.load() != kBxVideoPlayerEnded) {
                setStatus(player, kBxVideoPlayerPaused);
            }
            break;
        case kBxCommandSeek:
            requestSeek(player, command.time, command.flag);
            break;
        case kBxCommandRate:
            engine.rate = clampRate(command.value);
            if (engine.wantsPlay) {
                engine.player.rate = static_cast<float>(engine.rate);
            }
            break;
        case kBxCommandLoops:
            engine.loops = command.flag;
            player->loops.store(command.flag, std::memory_order_release);
            setEndTime(player);
            break;
        case kBxCommandVolume:
            engine.volume = std::min(1.0, std::max(0.0, command.value));
            engine.player.volume = static_cast<float>(engine.volume);
            break;
        case kBxCommandMuted:
            engine.muted = command.flag;
            engine.player.muted = engine.muted;
            break;
    }
}

static NSDictionary*
outputSettings() {
    NSDictionary* color = @{
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    };
    return @{
        (NSString*)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
        (NSString*)kCVPixelBufferIOSurfacePropertiesKey: @{},
        AVVideoColorPropertiesKey: color,
    };
}

static void
engineOpen(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    BxMediaAsset* asset = player->asset;
    double length = CMTimeGetSeconds(player->duration);
    if (!asset->error.empty() || !asset->asset || !(length > 0)) {
        fail(player, nil, asset->error.empty() ? "The media has no duration" : asset->error.c_str());
        return;
    }
    AVAsset* sourceAsset = asset->asset;
    if (!asset->loader && (engine.loops || asset->sources.empty())) {
        engine.repeats = std::max<int64_t>(2, std::min<int64_t>(kBxRepeatLimit, static_cast<int64_t>(std::ceil(kBxLoopSpanSeconds / length))));
        AVMutableComposition* composition = [AVMutableComposition composition];
        CMTimeRange range = CMTimeRangeMake(kCMTimeZero, player->duration);
        for (int64_t index = 0; index < engine.repeats; ++index) {
            if (isClosing(player)) {
                return;
            }
            NSError* failure = nil;
            CMTime at = CMTimeMultiply(player->duration, static_cast<int32_t>(index));
            if (![composition insertTimeRange:range ofAsset:asset->asset atTime:at error:&failure]) {
                fail(player, failure, "The media could not be prepared for playback");
                return;
            }
        }
        sourceAsset = composition;
    } else {
        engine.repeats = 1;
    }
    if (isClosing(player)) {
        return;
    }
    engine.item = [[AVPlayerItem alloc] initWithAsset:sourceAsset];
    AVAudioMix* audioMix = bxMediaAssetCreateAudioMix(sourceAsset, asset->audioTrackEnvelopes, engine.repeats, bxFlicksFromTime(player->duration));
    if (audioMix) {
        engine.item.audioMix = audioMix;
    }
    engine.item.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmSpectral;
    engine.item.forwardPlaybackEndTime = engine.loops ? kCMTimeInvalid : player->duration;
    if (!asset->video.empty()) {
        @try {
            engine.output = [[AVPlayerItemVideoOutput alloc] initWithOutputSettings:outputSettings()];
        } @catch (NSException* exception) {
            engine.output = nil;
        }
        if (!engine.output) {
            fail(player, nil, "The video cannot be decoded to BGRA");
            return;
        }
        engine.output.suppressesPlayerRendering = YES;
        [engine.item addOutput:engine.output];
    }
    if (isClosing(player)) {
        return;
    }
    engine.player = [[AVPlayer alloc] initWithPlayerItem:engine.item];
    engine.player.actionAtItemEnd = AVPlayerActionAtItemEndPause;
    engine.player.allowsExternalPlayback = NO;
    engine.player.volume = static_cast<float>(engine.volume);
    engine.player.muted = engine.muted;
    std::shared_ptr<BxVideoSignal> signal = player->signal;
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    engine.endObserver = [[center addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
        object:engine.item
        queue:nil
        usingBlock:^(NSNotification*) {
            std::lock_guard<std::mutex> guard(signal->lock);
            signal->endReached = true;
            signal->wake.notify_one();
        }] retain];
    engine.failObserver = [[center addObserverForName:AVPlayerItemFailedToPlayToEndTimeNotification
        object:engine.item
        queue:nil
        usingBlock:^(NSNotification*) {
            std::lock_guard<std::mutex> guard(signal->lock);
            signal->playFailed = true;
            signal->wake.notify_one();
        }] retain];
    engine.isOpen = true;
}

static void
engineClose(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    [engine.player pause];
    NSNotificationCenter* center = [NSNotificationCenter defaultCenter];
    if (engine.endObserver) {
        [center removeObserver:engine.endObserver];
        [engine.endObserver release];
        engine.endObserver = nil;
    }
    if (engine.failObserver) {
        [center removeObserver:engine.failObserver];
        [engine.failObserver release];
        engine.failObserver = nil;
    }
    if (engine.output) {
        [engine.item removeOutput:engine.output];
        [engine.output release];
        engine.output = nil;
    }
    [engine.player replaceCurrentItemWithPlayerItem:nil];
    [engine.player release];
    [engine.item release];
    engine.player = nil;
    engine.item = nil;
}

static void
queueFrame(BxVideoPlayer* player, CVPixelBufferRef buffer, CMTime shown) {
    BxVideoEngine& engine = player->engine;
    engine.lastQueued = shown;
    engine.awaitsFrameUntil = 0;
    player->framesCopied.fetch_add(1, std::memory_order_relaxed);
    BxVideoFrame frame;
    frame.buffer = buffer;
    frame.itemTime = shown;
    frame.time = std::min(bxFlicksFromTime(loopTime(player, shown)), std::max<int64_t>(0, player->durationFlicks - 1));
    frame.index = player->asset->video.empty() ? -1 : bxMediaFrameIndexAt(player->asset->video.front(), frame.time);
    frame.serial = engine.nextSerial++;
    std::lock_guard<std::mutex> guard(player->frames);
    player->queue.push_back(frame);
    while (player->queue.size() > kBxQueueLimit) {
        CVPixelBufferRelease(player->queue.front().buffer);
        player->queue.pop_front();
        player->framesSkipped.fetch_add(1, std::memory_order_relaxed);
    }
}

static void
pullSeekFrame(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    CMTime aim = engine.seekAim;
    if (engine.seekExact || engine.seekLanded || engine.wantsPlay || !CMTIME_IS_NUMERIC(aim)) {
        return;
    }
    if (![engine.output hasNewPixelBufferForItemTime:aim]) {
        return;
    }
    CMTime shown = kCMTimeInvalid;
    CVPixelBufferRef buffer = [engine.output copyPixelBufferForItemTime:aim itemTimeForDisplay:&shown];
    if (!buffer) {
        return;
    }
    CMTime slack = CMTimeAdd(seekTolerance(false), CMTimeMake(kBxSeekSlackNanos, kBxNanosPerSecond));
    CMTime distance = CMTIME_IS_NUMERIC(shown) ? CMTimeAbsoluteValue(CMTimeSubtract(shown, aim)) : kCMTimePositiveInfinity;
    if (CMTimeCompare(distance, slack) > 0 || CMTimeCompare(shown, engine.lastQueued) <= 0 || !CVPixelBufferGetIOSurface(buffer)) {
        CVPixelBufferRelease(buffer);
        return;
    }
    queueFrame(player, buffer, shown);
    engine.seekLanded = true;
    post(player, kBxVideoPlayerEventFrame);
}

static void
pullFrames(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    uint64_t ticks = mach_absolute_time();
    CMTime now = engine.output ? [engine.output itemTimeForMachAbsoluteTime:static_cast<int64_t>(ticks)] : [engine.item currentTime];
    CMTimebaseRef timebase = [engine.item timebase];
    double rate = timebase ? CMTimebaseGetRate(timebase) : 0;
    bool isQueued = false;
    int64_t lag = kBxDefaultLagNanos;
    {
        std::lock_guard<std::mutex> guard(player->frames);
        isQueued = !player->queue.empty();
        lag = player->lagNanos;
        player->anchorHost = machToNanos(ticks);
        player->anchorItem = now;
        player->anchorRate = rate;
        player->hasAnchor = CMTIME_IS_NUMERIC(now);
        player->showsNewest = !engine.wantsPlay;
    }
    if (engine.clearsTarget) {
        engine.clearsTarget = false;
        player->seekTarget.store(-1);
        post(player, kBxVideoPlayerEventSeeked);
    }
    if (engine.output && engine.seekInFlight) {
        pullSeekFrame(player);
        return;
    }
    if (!engine.output || !CMTIME_IS_NUMERIC(now)) {
        return;
    }
    if (rate != 0 && isQueued && machToNanos(ticks) - player->lastTake.load(std::memory_order_relaxed) > kBxConsumerPatienceNanos) {
        return;
    }
    CMTime wanted = now;
    if (rate != 0) {
        int64_t ahead = std::max<int64_t>(kBxAheadNanos, std::min<int64_t>(kBxLagLimitNanos, lag) + 20000000);
        wanted = [engine.output itemTimeForMachAbsoluteTime:static_cast<int64_t>(ticks + nanosToMach(ahead))];
    }
    if (![engine.output hasNewPixelBufferForItemTime:wanted]) {
        return;
    }
    CMTime shown = kCMTimeInvalid;
    CVPixelBufferRef buffer = [engine.output copyPixelBufferForItemTime:wanted itemTimeForDisplay:&shown];
    if (!buffer) {
        return;
    }
    if (!CMTIME_IS_NUMERIC(shown) || CMTimeCompare(shown, engine.lastQueued) <= 0 || !CVPixelBufferGetIOSurface(buffer)) {
        CVPixelBufferRelease(buffer);
        return;
    }
    queueFrame(player, buffer, shown);
    if (rate == 0) {
        post(player, kBxVideoPlayerEventFrame);
    }
}

static void
wrapLoop(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    if (!engine.loops || engine.seekInFlight || engine.repeats < 3) {
        return;
    }
    CMTime now = [engine.item currentTime];
    CMTime limit = CMTimeMultiply(player->duration, static_cast<int32_t>(engine.repeats - 1));
    if (!CMTIME_IS_NUMERIC(now) || CMTimeCompare(now, limit) < 0) {
        return;
    }
    int64_t repeat = std::max<int64_t>(0, currentRepeat(player) - (engine.repeats - 2));
    issueSeek(player, repeat, loopTime(player, now), true, false, true);
}

static void
noteWaiting(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    bool waiting = engine.wantsPlay && engine.player.timeControlStatus == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate;
    if (player->isWaiting.exchange(waiting, std::memory_order_acq_rel) != waiting) {
        post(player, kBxVideoPlayerEventStatus);
    }
}

static void
engineStep(BxVideoPlayer* player, std::deque<BxVideoCommand>& commands, uint64_t seekDone, bool ended, bool failed) {
    BxVideoEngine& engine = player->engine;
    if (player->status.load() == kBxVideoPlayerFailed) {
        return;
    }
    if (!engine.isReady) {
        AVPlayerItemStatus status = [engine.item status];
        if (status == AVPlayerItemStatusFailed) {
            fail(player, [engine.item error], "The media could not be played");
            return;
        }
        engine.deferred.insert(engine.deferred.end(), commands.begin(), commands.end());
        commands.clear();
        if (status != AVPlayerItemStatusReadyToPlay) {
            return;
        }
        engine.isReady = true;
        setStatus(player, kBxVideoPlayerPaused);
        requestSeek(player, player->start, true);
        commands.swap(engine.deferred);
    }
    for (const BxVideoCommand& command : commands) {
        apply(player, command);
    }
    if (seekDone) {
        finishSeek(player, seekDone);
    }
    if (ended && !engine.loops) {
        engine.wantsPlay = false;
        setStatus(player, kBxVideoPlayerEnded);
        post(player, kBxVideoPlayerEventEnded);
    } else if (ended) {
        requestSeek(player, 0, true);
        player->seekTarget.store(-1);
        [engine.player playImmediatelyAtRate:static_cast<float>(engine.rate)];
    }
    if (failed) {
        fail(player, [engine.item error], "Playback stopped with an error");
        return;
    }
    wrapLoop(player);
    pullFrames(player);
    chase(player);
    noteWaiting(player);
}

static int64_t
engineWait(BxVideoPlayer* player) {
    BxVideoEngine& engine = player->engine;
    if (!engine.isOpen || player->status.load() == kBxVideoPlayerFailed) {
        return kBxIdleWaitNanos;
    }
    if (!engine.isReady) {
        return kBxLoadingWaitNanos;
    }
    if (engine.wantsPlay || engine.seekInFlight || engine.hasPendingSeek || engine.awaitsFrameUntil > hostNanos()) {
        return kBxPlayingWaitNanos;
    }
    return kBxIdleWaitNanos;
}

static void
playerFree(BxVideoPlayer* player) {
    {
        std::lock_guard<std::mutex> guard(player->frames);
        for (BxVideoFrame& frame : player->queue) {
            CVPixelBufferRelease(frame.buffer);
        }
        player->queue.clear();
        if (player->current.buffer) {
            CVPixelBufferRelease(player->current.buffer);
            player->current.buffer = nullptr;
        }
    }
    if (player->eventWrite >= 0) {
        close(player->eventWrite);
    }
    bxMediaAssetRelease(player->asset);
    delete player;
}

static void
engineRun(BxVideoPlayer* player) {
    pthread_setname_np("brix.video.engine");
    std::shared_ptr<BxVideoSignal> signal = player->signal;
    if (!acquireSlot(player)) {
        playerFree(player);
        return;
    }
    @autoreleasepool {
        engineOpen(player);
    }
    while (true) {
        std::deque<BxVideoCommand> commands;
        uint64_t seekDone = 0;
        bool ended = false;
        bool failed = false;
        {
            std::lock_guard<std::mutex> guard(signal->lock);
            if (signal->closing) {
                break;
            }
            commands.swap(signal->commands);
            seekDone = signal->seekDone;
            signal->seekDone = 0;
            ended = signal->endReached;
            signal->endReached = false;
            failed = signal->playFailed;
            signal->playFailed = false;
        }
        if (player->engine.isOpen) {
            @autoreleasepool {
                engineStep(player, commands, seekDone, ended, failed);
            }
        }
        int64_t wait = engineWait(player);
        std::unique_lock<std::mutex> lock(signal->lock);
        if (signal->commands.empty() && !signal->closing && !signal->seekDone && !signal->endReached && !signal->playFailed) {
            signal->wake.wait_for(lock, std::chrono::nanoseconds(wait));
        }
    }
    @autoreleasepool {
        engineClose(player);
    }
    playerFree(player);
    releaseSlot();
}

static void
send(void* ptr, BxVideoCommand command) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return;
    }
    std::lock_guard<std::mutex> guard(player->signal->lock);
    std::deque<BxVideoCommand>& commands = player->signal->commands;
    if (command.kind == kBxCommandSeek && !commands.empty() && commands.back().kind == kBxCommandSeek) {
        commands.back() = command;
    } else {
        commands.push_back(command);
    }
    player->signal->wake.notify_one();
}

extern "C" void*
brixVideoPlayerCreate(void* assetPtr, int64_t start, bool loops, double rate, double volume, bool muted, int64_t limit) {
    BxMediaAsset* asset = static_cast<BxMediaAsset*>(assetPtr);
    if (!asset) {
        return nullptr;
    }
    BxVideoPlayer* player = new BxVideoPlayer();
    bxMediaAssetRetain(asset);
    player->asset = asset;
    player->signal = std::make_shared<BxVideoSignal>();
    player->limit = std::max<int64_t>(1, limit);
    player->duration = asset->duration;
    player->durationFlicks = asset->durationFlicks;
    player->start = std::max<int64_t>(0, std::min(start, std::max<int64_t>(0, asset->durationFlicks - 1)));
    player->loops.store(loops, std::memory_order_release);
    player->engine.loops = loops;
    player->engine.rate = clampRate(rate);
    player->engine.volume = std::min(1.0, std::max(0.0, volume));
    player->engine.muted = muted;
    int ends[2];
    if (bxOpenEventPipe(ends)) {
        player->eventRead = ends[0];
        player->eventWrite = ends[1];
    }
    std::thread engine(engineRun, player);
    engine.detach();
    return player;
}

extern "C" void
brixVideoPlayerRelease(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return;
    }
    std::shared_ptr<BxVideoSignal> signal = player->signal;
    {
        std::lock_guard<std::mutex> guard(signal->lock);
        signal->closing = true;
        signal->wake.notify_one();
    }
    BxVideoSlots& slots = videoSlots();
    std::lock_guard<std::mutex> guard(slots.lock);
    slots.freed.notify_all();
}

extern "C" int32_t
brixVideoPlayerGetEventDescriptor(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player ? player->eventRead : -1;
}

extern "C" int32_t
brixVideoPlayerDrainEvents(int32_t descriptor) {
    uint8_t bytes[64];
    int32_t events = 0;
    bool any = false;
    while (true) {
        ssize_t count = read(descriptor, bytes, sizeof(bytes));
        if (count > 0) {
            any = true;
            for (ssize_t index = 0; index < count; ++index) {
                events |= bytes[index];
            }
        } else if (count == 0) {
            return any ? events : -1;
        } else if (errno != EINTR) {
            return events;
        }
    }
}

extern "C" void
brixVideoPlayerPlay(void* player) {
    send(player, BxVideoCommand{kBxCommandPlay, 0, false, 0});
}

extern "C" void
brixVideoPlayerPause(void* player) {
    send(player, BxVideoCommand{kBxCommandPause, 0, false, 0});
}

extern "C" void
brixVideoPlayerSeek(void* ptr, int64_t time, bool exact) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return;
    }
    int64_t last = std::max<int64_t>(0, player->durationFlicks - 1);
    player->seekTarget.store(std::max<int64_t>(0, std::min(time, last)));
    send(player, BxVideoCommand{kBxCommandSeek, time, exact, 0});
}

extern "C" void
brixVideoPlayerSetRate(void* player, double rate) {
    send(player, BxVideoCommand{kBxCommandRate, 0, false, rate});
}

extern "C" void
brixVideoPlayerSetLoops(void* player, bool loops) {
    send(player, BxVideoCommand{kBxCommandLoops, 0, loops, 0});
}

extern "C" void
brixVideoPlayerSetVolume(void* player, double volume) {
    send(player, BxVideoCommand{kBxCommandVolume, 0, false, volume});
}

extern "C" void
brixVideoPlayerSetMuted(void* player, bool muted) {
    send(player, BxVideoCommand{kBxCommandMuted, 0, muted, 0});
}

extern "C" int32_t
brixVideoPlayerGetStatus(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player ? player->status.load(std::memory_order_acquire) : kBxVideoPlayerFailed;
}

extern "C" const char*
brixVideoPlayerGetError(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player || player->status.load(std::memory_order_acquire) != kBxVideoPlayerFailed) {
        return "";
    }
    return player->error.c_str();
}

extern "C" int64_t
brixVideoPlayerGetPosition(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return 0;
    }
    if (player->status.load(std::memory_order_acquire) == kBxVideoPlayerEnded) {
        return player->durationFlicks;
    }
    int64_t target = player->seekTarget.load();
    if (target >= 0) {
        return target;
    }
    CMTime now;
    {
        std::lock_guard<std::mutex> guard(player->frames);
        if (!player->hasAnchor) {
            return player->start;
        }
        now = extrapolate(player, hostNanos());
    }
    int64_t position = bxFlicksFromTime(loopTime(player, now));
    return std::max<int64_t>(0, std::min(position, player->durationFlicks));
}

extern "C" bool
brixVideoPlayerIsSeeking(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player && player->seekTarget.load() >= 0;
}

extern "C" bool
brixVideoPlayerIsWaiting(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player && player->isWaiting.load(std::memory_order_acquire);
}

extern "C" bool
brixVideoPlayerHasCurrentFrame(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player || player->seekTarget.load() >= 0 || player->asset->video.empty()) {
        return false;
    }
    int64_t position = brixVideoPlayerGetPosition(ptr);
    const BxMediaVideoTrack& track = player->asset->video.front();
    std::lock_guard<std::mutex> guard(player->frames);
    const BxVideoFrame& newest = player->queue.empty() ? player->current : player->queue.back();
    if (!newest.buffer) {
        return false;
    }
    return bxMediaFrameIndexAt(track, newest.time + kBxFrameSlackFlicks) == bxMediaFrameIndexAt(track, position + kBxFrameSlackFlicks);
}

extern "C" int64_t
brixVideoPlayerGetSeekNanos(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player ? player->seekNanos.load() : -1;
}

extern "C" uint64_t
brixVideoPlayerTakeFrame(void* ptr, int64_t targetNanos) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return 0;
    }
    int64_t offset = continuousOffsetNanos();
    player->lastTake.store(hostNanos(), std::memory_order_relaxed);
    std::lock_guard<std::mutex> guard(player->frames);
    if (player->queue.empty() || !player->hasAnchor) {
        return player->current.serial;
    }
    CMTime wanted = extrapolate(player, targetNanos - offset + player->lagNanos + kBxDueToleranceNanos);
    size_t due = player->queue.size() - 1;
    bool found = player->showsNewest;
    for (size_t index = 0; !player->showsNewest && index < player->queue.size(); ++index) {
        if (CMTimeCompare(player->queue[index].itemTime, wanted) > 0) {
            break;
        }
        due = index;
        found = true;
    }
    if (!found) {
        return player->current.serial;
    }
    for (size_t index = 0; index < due; ++index) {
        CVPixelBufferRelease(player->queue.front().buffer);
        player->queue.pop_front();
        player->framesSkipped.fetch_add(1, std::memory_order_relaxed);
    }
    BxVideoFrame next = player->queue.front();
    player->queue.pop_front();
    CVPixelBufferRelease(player->current.buffer);
    player->current = next;
    BxVideoShown& shown = player->shown[next.serial % kBxShownRing];
    shown.serial = next.serial;
    shown.itemTime = next.itemTime;
    player->framesShown.fetch_add(1, std::memory_order_relaxed);
    return next.serial;
}

extern "C" int64_t
brixVideoPlayerGetNextDue(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return 0;
    }
    int64_t offset = continuousOffsetNanos();
    std::lock_guard<std::mutex> guard(player->frames);
    if (player->queue.empty() || !player->hasAnchor || !(player->anchorRate > 0)) {
        return 0;
    }
    double ahead = CMTimeGetSeconds(CMTimeSubtract(player->queue.front().itemTime, player->anchorItem)) / player->anchorRate;
    int64_t host = player->anchorHost + static_cast<int64_t>(llround(ahead * kBxNanosPerSecond));
    return host - player->lagNanos - kBxDueToleranceNanos + offset;
}

extern "C" void*
brixVideoPlayerCopyFrame(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return nullptr;
    }
    std::lock_guard<std::mutex> guard(player->frames);
    return player->current.buffer ? CVPixelBufferRetain(player->current.buffer) : nullptr;
}

extern "C" void
brixVideoFrameRelease(void* frame) {
    CVPixelBufferRelease(static_cast<CVPixelBufferRef>(frame));
}

extern "C" void*
brixVideoFrameGetSurface(void* frame) {
    return frame ? CVPixelBufferGetIOSurface(static_cast<CVPixelBufferRef>(frame)) : nullptr;
}

extern "C" uint32_t
brixVideoFrameGetSurfaceId(void* frame) {
    IOSurfaceRef surface = static_cast<IOSurfaceRef>(brixVideoFrameGetSurface(frame));
    return surface ? IOSurfaceGetID(surface) : 0;
}

extern "C" int64_t
brixVideoPlayerGetFrameTime(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return 0;
    }
    std::lock_guard<std::mutex> guard(player->frames);
    return player->current.time;
}

extern "C" int64_t
brixVideoPlayerGetFrameIndex(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player) {
        return -1;
    }
    std::lock_guard<std::mutex> guard(player->frames);
    return player->current.buffer ? player->current.index : -1;
}

extern "C" void
brixVideoPlayerNotePresent(void* ptr, uint64_t serial, int64_t targetNanos, int64_t presentedNanos) {
    BxVideoPlayer* player = getPlayer(ptr);
    if (!player || presentedNanos <= 0) {
        return;
    }
    int64_t lag = presentedNanos - (targetNanos - continuousOffsetNanos());
    std::lock_guard<std::mutex> guard(player->frames);
    if (lag >= 0 && lag <= kBxLagLimitNanos) {
        player->lagNanos = player->isLagMeasured ? (player->lagNanos * (kBxLagWeight - 1) + lag) / kBxLagWeight : lag;
        player->isLagMeasured = true;
        player->presentLag.store(player->lagNanos, std::memory_order_relaxed);
    }
    const BxVideoShown& shown = player->shown[serial % kBxShownRing];
    if (shown.serial != serial || !player->hasAnchor || !CMTIME_IS_NUMERIC(shown.itemTime)) {
        return;
    }
    CMTime heard = extrapolate(player, presentedNanos);
    double late = CMTimeGetSeconds(CMTimeSubtract(heard, shown.itemTime));
    player->syncOffset.store(static_cast<int64_t>(llround(late * kBxNanosPerSecond)), std::memory_order_relaxed);
}

extern "C" uint64_t
brixVideoPlayerGetFramesCopied(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player ? player->framesCopied.load(std::memory_order_relaxed) : 0;
}

extern "C" uint64_t
brixVideoPlayerGetFramesShown(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player ? player->framesShown.load(std::memory_order_relaxed) : 0;
}

extern "C" uint64_t
brixVideoPlayerGetFramesSkipped(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player ? player->framesSkipped.load(std::memory_order_relaxed) : 0;
}

extern "C" int64_t
brixVideoPlayerGetPresentLagNanos(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player ? player->presentLag.load(std::memory_order_relaxed) : 0;
}

extern "C" int64_t
brixVideoPlayerGetSyncOffsetNanos(void* ptr) {
    BxVideoPlayer* player = getPlayer(ptr);
    return player ? player->syncOffset.load(std::memory_order_relaxed) : 0;
}
