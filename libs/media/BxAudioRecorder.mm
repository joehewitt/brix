#include "BxAudioSession.h"
#include "BxEvents/BxEventPipe.h"
#include "include/BxAudioRecorder.h"
#include "include/BxMedia.h"

#import <AVFAudio/AVFAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#include <CoreAudio/CoreAudio.h>
#endif
#include <dispatch/dispatch.h>
#include <errno.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

static const float kBxLevelFloor = -160.0f;
static const double kBxShortestMeterInterval = 0.01;
static const double kBxLowestSampleRate = 8000;
static const double kBxHighestSampleRate = 192000;
static const uint64_t kBxStallLimit = 1000000000;
static const double kBxSyntheticTone = 440;
static const AVAudioFrameCount kBxSyntheticSlice = 4096;

struct BxAudioRecorderEvent {
    int32_t kind = 0;
    int32_t code = 0;
    double time = 0;
    float peak = kBxLevelFloor;
    float average = kBxLevelFloor;
    std::string message;
};

struct BxAudioRecorderRequest {
    std::string path;
    int32_t format = kBxAudioFormatAAC;
    double sampleRate = 0;
    int32_t channels = 1;
    int32_t bitRate = 0;
    double meterInterval = 0;
    bool resumes = false;
};

struct BxAudioProblem {
    int32_t kind = 0;
    std::string message;
};

struct BxAudioSource {
    virtual ~BxAudioSource() {}
    virtual bool start() = 0;
    virtual void pause() = 0;
    virtual void finish() = 0;
    virtual bool isRunning() = 0;
    virtual double time() = 0;
    virtual void measure(float& peak, float& average) = 0;
};

struct BxAudioRecorderState {
    dispatch_queue_t queue = nil;
    bool synthetic = false;
    int32_t state = kBxAudioRecorderIdle;
    uint64_t generation = 0;
    BxAudioRecorderRequest request;
    std::unique_ptr<BxAudioSource> source;
    dispatch_source_t timer = nil;
    uint64_t stalledSince = 0;
    bool holdsSession = false;
    bool resumePending = false;
    double time = 0;
    std::vector<id> observers;

    std::mutex eventLock;
    std::deque<BxAudioRecorderEvent> events;
    int eventWrite = -1;

    ~BxAudioRecorderState() {
        if (eventWrite >= 0) {
            close(eventWrite);
        }
    }
};

struct BxAudioRecorderHandle {
    std::shared_ptr<BxAudioRecorderState> state;
    int eventRead = -1;
    BxAudioRecorderEvent current;
};

@interface BxAudioRecorderDelegate : NSObject <AVAudioRecorderDelegate> {
@public
    std::weak_ptr<BxAudioRecorderState> owner;
    uint64_t generation;
}
@end

static BxAudioRecorderHandle*
handleOf(void* pointer) {
    return static_cast<BxAudioRecorderHandle*>(pointer);
}

static void
signalPipe(int descriptor, uint8_t value) {
    ssize_t written = write(descriptor, &value, 1);
    (void)written;
}

static std::string
describe(NSError* error, const char* fallback) {
    return error.localizedDescription.UTF8String ?: fallback;
}

static uint64_t
uptime() {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static float
decibels(double level) {
    return level > 0 ? std::max(kBxLevelFloor, static_cast<float>(20 * std::log10(level))) : kBxLevelFloor;
}

static void
postEvent(BxAudioRecorderState& state, BxAudioRecorderEvent event) {
    event.time = state.time;
    {
        std::lock_guard<std::mutex> guard(state.eventLock);
        state.events.push_back(std::move(event));
    }
    if (state.eventWrite >= 0) {
        signalPipe(state.eventWrite, 1);
    }
}

static void
postProblem(BxAudioRecorderState& state, const BxAudioProblem& problem) {
    BxAudioRecorderEvent event;
    event.kind = kBxAudioRecorderEventError;
    event.code = problem.kind;
    event.message = problem.message;
    postEvent(state, event);
}

static void
setState(BxAudioRecorderState& state, int32_t next) {
    if (state.state == next) {
        return;
    }
    state.state = next;
    BxAudioRecorderEvent event;
    event.kind = kBxAudioRecorderEventState;
    event.code = next;
    postEvent(state, event);
}

struct BxMicrophoneSource : BxAudioSource {
    AVAudioRecorder* recorder = nil;
    BxAudioRecorderDelegate* delegate = nil;

    bool start() override {
        return [recorder record];
    }

    void pause() override {
        [recorder pause];
    }

    void finish() override {
        recorder.delegate = nil;
        [recorder stop];
    }

    bool isRunning() override {
        return recorder.recording;
    }

    double time() override {
        return recorder.currentTime;
    }

    void measure(float& peak, float& average) override {
        [recorder updateMeters];
        NSUInteger channels = recorder.format.channelCount;
        double power = 0;
        for (NSUInteger channel = 0; channel < channels; ++channel) {
            peak = std::max(peak, [recorder peakPowerForChannel:channel]);
            power += std::pow(10.0, [recorder averagePowerForChannel:channel] / 10.0);
        }
        average = decibels(std::sqrt(power / std::max<NSUInteger>(channels, 1)));
    }
};

struct BxSyntheticSource : BxAudioSource {
    AVAudioFile* file = nil;
    AVAudioPCMBuffer* buffer = nil;
    bool running = false;
    bool failed = false;
    uint64_t anchor = 0;
    int64_t cursor = 0;
    int64_t total = 0;
    float peak = 0;
    double squares = 0;
    int64_t measured = 0;

    void advance() {
        if (!running) {
            return;
        }
        double rate = file.processingFormat.sampleRate;
        AVAudioChannelCount channels = file.processingFormat.channelCount;
        int64_t target = static_cast<int64_t>((uptime() - anchor) / 1e9 * rate);
        while (!failed && cursor < target) {
            AVAudioFrameCount count = static_cast<AVAudioFrameCount>(std::min<int64_t>(target - cursor, kBxSyntheticSlice));
            buffer.frameLength = count;
            for (AVAudioFrameCount index = 0; index < count; ++index) {
                double seconds = (total + index) / rate;
                double envelope = 0.5 * (0.55 + 0.45 * std::sin(2 * M_PI * 0.6 * seconds));
                double value = envelope * std::sin(2 * M_PI * kBxSyntheticTone * seconds);
                for (AVAudioChannelCount channel = 0; channel < channels; ++channel) {
                    buffer.floatChannelData[channel][index] = static_cast<float>(value);
                }
                peak = std::max(peak, static_cast<float>(std::fabs(value)));
                squares += value * value;
            }
            failed = ![file writeFromBuffer:buffer error:nil];
            cursor += count;
            total += count;
            measured += count;
        }
    }

    bool start() override {
        anchor = uptime();
        cursor = 0;
        running = !failed;
        return running;
    }

    void pause() override {
        advance();
        running = false;
    }

    void finish() override {
        pause();
        file = nil;
    }

    bool isRunning() override {
        return running && !failed;
    }

    double time() override {
        return total / file.processingFormat.sampleRate;
    }

    void measure(float& loudest, float& average) override {
        advance();
        loudest = decibels(peak);
        average = decibels(measured > 0 ? std::sqrt(squares / measured) : 0);
        peak = 0;
        squares = 0;
        measured = 0;
    }
};

static bool
checkPath(const std::string& path, BxAudioProblem& problem) {
    problem.kind = kBxAudioRecorderErrorFile;
    NSString* text = [NSString stringWithUTF8String:path.c_str()];
    if (text.length == 0 || path.back() == '/') {
        problem.message = "The recording path does not name a file";
        return false;
    }
    struct stat info;
    if (lstat(path.c_str(), &info) == 0) {
        problem.message = "A file already exists at the recording path";
        return false;
    }
    std::string parent = text.stringByDeletingLastPathComponent.UTF8String ?: "";
    if (parent.empty()) {
        parent = ".";
    }
    if (stat(parent.c_str(), &info) != 0 || !S_ISDIR(info.st_mode)) {
        problem.message = "The recording directory does not exist";
        return false;
    }
    if (access(parent.c_str(), W_OK) != 0) {
        problem.message = std::string("The recording directory is not writable: ") + strerror(errno);
        return false;
    }
    return true;
}

static NSNumber*
nearestBitRate(NSArray<NSNumber*>* rates, int32_t wanted) {
    NSNumber* nearest = nil;
    for (NSNumber* rate in rates) {
        if (!nearest || std::abs(rate.intValue - wanted) < std::abs(nearest.intValue - wanted)) {
            nearest = rate;
        }
    }
    return nearest;
}

static NSDictionary*
fileSettings(const BxAudioRecorderRequest& request, BxAudioProblem& problem) {
    problem.kind = kBxAudioRecorderErrorSettings;
    if (request.channels < 1 || request.channels > 2) {
        problem.message = "A recording has one or two channels";
        return nil;
    }
    if (!(request.sampleRate >= kBxLowestSampleRate && request.sampleRate <= kBxHighestSampleRate)) {
        problem.message = "A recording's sample rate is from 8000 to 192000";
        return nil;
    }
    NSMutableDictionary* settings = [NSMutableDictionary dictionary];
    settings[AVSampleRateKey] = @(request.sampleRate);
    settings[AVNumberOfChannelsKey] = @(request.channels);
    if (request.format == kBxAudioFormatWave) {
        settings[AVFormatIDKey] = @(kAudioFormatLinearPCM);
        settings[AVAudioFileTypeKey] = @(kAudioFileWAVEType);
        settings[AVLinearPCMBitDepthKey] = @16;
        settings[AVLinearPCMIsFloatKey] = @NO;
        settings[AVLinearPCMIsBigEndianKey] = @NO;
        return settings;
    }
    if (request.format == kBxAudioFormatLossless) {
        settings[AVFormatIDKey] = @(kAudioFormatAppleLossless);
        settings[AVAudioFileTypeKey] = @(kAudioFileM4AType);
        settings[AVEncoderBitDepthHintKey] = @16;
        return settings;
    }
    settings[AVFormatIDKey] = @(kAudioFormatMPEG4AAC);
    AVAudioFormat* sound = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:request.sampleRate
                                                                         channels:static_cast<AVAudioChannelCount>(request.channels)];
    AVAudioFormat* encoded = [[AVAudioFormat alloc] initWithSettings:settings];
    AVAudioConverter* encoder = sound && encoded ? [[AVAudioConverter alloc] initFromFormat:sound toFormat:encoded] : nil;
    if (![encoder.applicableEncodeSampleRates containsObject:@(request.sampleRate)]) {
        problem.message = "AAC does not support a sample rate of " + std::to_string(std::llround(request.sampleRate));
        return nil;
    }
    settings[AVAudioFileTypeKey] = request.format == kBxAudioFormatAACStream ? @(kAudioFileAAC_ADTSType) : @(kAudioFileM4AType);
    settings[AVEncoderBitRateKey] = nearestBitRate(encoder.applicableEncodeBitRates, request.bitRate);
    return settings;
}

static bool
hasMicrophone() {
#if TARGET_OS_IPHONE
    return AVAudioSession.sharedInstance.inputAvailable;
#else
    AudioObjectPropertyAddress address = {
        kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    return AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, nullptr, &size, &device) == noErr &&
        device != kAudioObjectUnknown;
#endif
}

static std::unique_ptr<BxAudioSource>
openSynthetic(NSURL* url, NSDictionary* settings, BxAudioProblem& problem) {
    NSError* failure = nil;
    std::unique_ptr<BxSyntheticSource> source(new BxSyntheticSource());
    source->file = [[AVAudioFile alloc] initForWriting:url
                                              settings:settings
                                          commonFormat:AVAudioPCMFormatFloat32
                                           interleaved:NO
                                                 error:&failure];
    if (!source->file) {
        problem.kind = kBxAudioRecorderErrorFile;
        problem.message = describe(failure, "The recording could not be created");
        return nullptr;
    }
    source->buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:source->file.processingFormat frameCapacity:kBxSyntheticSlice];
    return std::move(source);
}

static std::unique_ptr<BxAudioSource>
openMicrophone(const std::shared_ptr<BxAudioRecorderState>& owner, NSURL* url, NSDictionary* settings, BxAudioProblem& problem) {
    BxAudioRecorderState& state = *owner;
    problem.kind = kBxAudioRecorderErrorRuntime;
    if (!bxAudioSessionAcquire(kBxAudioSessionMicrophone, problem.message)) {
        return nullptr;
    }
    state.holdsSession = true;
    if (!hasMicrophone()) {
        problem.kind = kBxAudioRecorderErrorNoMicrophone;
        problem.message = "No microphone is available";
        return nullptr;
    }
    NSError* failure = nil;
    std::unique_ptr<BxMicrophoneSource> source(new BxMicrophoneSource());
    source->recorder = [[AVAudioRecorder alloc] initWithURL:url settings:settings error:&failure];
    if (!source->recorder || ![source->recorder prepareToRecord]) {
        problem.kind = kBxAudioRecorderErrorFile;
        problem.message = describe(failure, "The recording could not be created");
        return nullptr;
    }
    source->delegate = [BxAudioRecorderDelegate new];
    source->delegate->owner = owner;
    source->delegate->generation = state.generation;
    source->recorder.delegate = source->delegate;
    source->recorder.meteringEnabled = YES;
    return std::move(source);
}

static double
recordedSeconds(const std::string& path) {
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:path.c_str() isDirectory:NO relativeToURL:nil];
    AVAudioFile* file = [[AVAudioFile alloc] initForReading:url error:nil];
    double rate = file.fileFormat.sampleRate;
    return rate > 0 ? file.length / rate : 0;
}

static void
releaseSession(BxAudioRecorderState& state) {
    if (state.holdsSession) {
        state.holdsSession = false;
        bxAudioSessionRelease(kBxAudioSessionMicrophone);
    }
}

static void
stopTimer(BxAudioRecorderState& state) {
    if (state.timer) {
        dispatch_source_cancel(state.timer);
        state.timer = nil;
    }
}

static void
closeSource(BxAudioRecorderState& state) {
    stopTimer(state);
    state.resumePending = false;
    if (state.source) {
        state.source->finish();
        state.source.reset();
    }
}

static void
finishRecording(BxAudioRecorderState& state, const BxAudioProblem* problem) {
    if (!state.source) {
        return;
    }
    closeSource(state);
    double seconds = recordedSeconds(state.request.path);
    if (problem) {
        postProblem(state, *problem);
    }
    if (seconds > 0) {
        state.time = seconds;
        setState(state, kBxAudioRecorderFinished);
    } else {
        unlink(state.request.path.c_str());
        if (!problem) {
            BxAudioProblem silence;
            silence.kind = kBxAudioRecorderErrorNoAudio;
            silence.message = "The recording ended before any sound arrived";
            postProblem(state, silence);
        }
        setState(state, kBxAudioRecorderFailed);
    }
    releaseSession(state);
}

static void
discardRecording(BxAudioRecorderState& state) {
    if (state.source || state.state == kBxAudioRecorderFinished) {
        closeSource(state);
        unlink(state.request.path.c_str());
    }
    state.time = 0;
    setState(state, kBxAudioRecorderIdle);
    releaseSession(state);
}

static void
holdRecording(BxAudioRecorderState& state, int32_t next) {
    if (state.state != kBxAudioRecorderActive) {
        return;
    }
    stopTimer(state);
    state.source->pause();
    state.time = std::max(state.time, state.source->time());
    setState(state, next);
}

static void
readLevel(BxAudioRecorderState& state) {
    if (state.state != kBxAudioRecorderActive) {
        return;
    }
    if (!state.source->isRunning()) {
        uint64_t now = uptime();
        if (state.stalledSince == 0) {
            state.stalledSince = now;
        } else if (now - state.stalledSince >= kBxStallLimit) {
            holdRecording(state, kBxAudioRecorderInterrupted);
        }
        return;
    }
    state.stalledSince = 0;
    BxAudioRecorderEvent event;
    event.kind = kBxAudioRecorderEventLevel;
    state.source->measure(event.peak, event.average);
    state.time = state.source->time();
    postEvent(state, event);
}

static bool
runSource(const std::shared_ptr<BxAudioRecorderState>& owner, BxAudioProblem& problem) {
    BxAudioRecorderState& state = *owner;
    problem.kind = kBxAudioRecorderErrorRuntime;
    if (state.holdsSession && !bxAudioSessionReactivate(problem.message)) {
        return false;
    }
    if (!state.source->start()) {
        problem.message = "The microphone did not start";
        return false;
    }
    state.resumePending = false;
    state.stalledSince = 0;
    setState(state, kBxAudioRecorderActive);
    uint64_t interval = static_cast<uint64_t>(std::max(state.request.meterInterval, kBxShortestMeterInterval) * NSEC_PER_SEC);
    std::weak_ptr<BxAudioRecorderState> weak = owner;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, state.queue);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(interval)), interval, interval / 10);
    dispatch_source_set_event_handler(timer, ^{
        std::shared_ptr<BxAudioRecorderState> current = weak.lock();
        if (current) {
            readLevel(*current);
        }
    });
    state.timer = timer;
    dispatch_resume(timer);
    return true;
}

static void
failStart(BxAudioRecorderState& state, const BxAudioProblem& problem) {
    if (state.source) {
        closeSource(state);
        unlink(state.request.path.c_str());
    }
    postProblem(state, problem);
    setState(state, kBxAudioRecorderFailed);
    releaseSession(state);
}

static void
beginRecording(const std::shared_ptr<BxAudioRecorderState>& owner) {
    BxAudioRecorderState& state = *owner;
    BxAudioProblem problem;
    if (!checkPath(state.request.path, problem)) {
        failStart(state, problem);
        return;
    }
    NSDictionary* settings = fileSettings(state.request, problem);
    if (!settings) {
        failStart(state, problem);
        return;
    }
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:state.request.path.c_str() isDirectory:NO relativeToURL:nil];
    state.source = state.synthetic ? openSynthetic(url, settings, problem) : openMicrophone(owner, url, settings, problem);
    if (!state.source) {
        unlink(state.request.path.c_str());
        failStart(state, problem);
        return;
    }
    if (!runSource(owner, problem)) {
        failStart(state, problem);
    }
}

static void
settleAccess(const std::shared_ptr<BxAudioRecorderState>& owner) {
    BxAudioProblem problem;
    switch (brixMicrophoneGetAccess()) {
        case kBxMicrophoneAccessAuthorized:
            beginRecording(owner);
            return;
        case kBxMicrophoneAccessRestricted:
            problem.kind = kBxAudioRecorderErrorAccessRestricted;
            problem.message = "The app has no microphone usage description";
            break;
        default:
            problem.kind = kBxAudioRecorderErrorAccessDenied;
            problem.message = "Microphone access is denied";
            break;
    }
    failStart(*owner, problem);
}

static void
startRecording(const std::shared_ptr<BxAudioRecorderState>& owner, const BxAudioRecorderRequest& request) {
    BxAudioRecorderState& state = *owner;
    if (state.source || state.state == kBxAudioRecorderStarting) {
        return;
    }
    state.request = request;
    state.time = 0;
    uint64_t generation = ++state.generation;
    setState(state, kBxAudioRecorderStarting);
    if (state.synthetic) {
        beginRecording(owner);
        return;
    }
    if (brixMicrophoneGetAccess() != kBxMicrophoneAccessNotDetermined) {
        settleAccess(owner);
        return;
    }
    std::weak_ptr<BxAudioRecorderState> weak = owner;
    dispatch_queue_t queue = state.queue;
    [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL granted) {
        (void)granted;
        dispatch_async(queue, ^{
            std::shared_ptr<BxAudioRecorderState> current = weak.lock();
            if (current && current->generation == generation && current->state == kBxAudioRecorderStarting) {
                settleAccess(current);
            }
        });
    }];
}

static void
resumeRecording(const std::shared_ptr<BxAudioRecorderState>& owner) {
    BxAudioRecorderState& state = *owner;
    if (state.state != kBxAudioRecorderPaused && state.state != kBxAudioRecorderInterrupted) {
        return;
    }
    BxAudioProblem problem;
    if (!runSource(owner, problem)) {
        postProblem(state, problem);
    }
}

static void
resumeInterrupted(const std::shared_ptr<BxAudioRecorderState>& owner) {
    BxAudioRecorderState& state = *owner;
    if (state.state != kBxAudioRecorderInterrupted || !state.request.resumes) {
        return;
    }
    BxAudioProblem problem;
    state.resumePending = !runSource(owner, problem);
}

#if TARGET_OS_IPHONE
static void
observe(
    const std::shared_ptr<BxAudioRecorderState>& owner,
    NSNotificationName name,
    void (^handler)(const std::shared_ptr<BxAudioRecorderState>& owner, NSDictionary* info)
) {
    std::weak_ptr<BxAudioRecorderState> weak = owner;
    dispatch_queue_t queue = owner->queue;
    owner->observers.push_back([NSNotificationCenter.defaultCenter addObserverForName:name
                                                                               object:nil
                                                                                queue:nil
                                                                           usingBlock:^(NSNotification* notification) {
        NSDictionary* info = notification.userInfo;
        dispatch_async(queue, ^{
            std::shared_ptr<BxAudioRecorderState> current = weak.lock();
            if (current) {
                handler(current, info);
            }
        });
    }]);
}

static bool
recordsInBackground() {
    NSArray* modes = [NSBundle.mainBundle objectForInfoDictionaryKey:@"UIBackgroundModes"];
    return [modes isKindOfClass:NSArray.class] && [modes containsObject:@"audio"];
}

static void
watchSystem(const std::shared_ptr<BxAudioRecorderState>& owner) {
    observe(owner, AVAudioSessionInterruptionNotification, ^(const std::shared_ptr<BxAudioRecorderState>& current, NSDictionary* info) {
        NSNumber* type = info[AVAudioSessionInterruptionTypeKey];
        NSNumber* options = info[AVAudioSessionInterruptionOptionKey];
        if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeBegan) {
            holdRecording(*current, kBxAudioRecorderInterrupted);
        } else if (options.unsignedIntegerValue & AVAudioSessionInterruptionOptionShouldResume) {
            resumeInterrupted(current);
        }
    });
    observe(owner, AVAudioSessionMediaServicesWereResetNotification, ^(const std::shared_ptr<BxAudioRecorderState>& current, NSDictionary* info) {
        (void)info;
        if (current->synthetic) {
            return;
        }
        BxAudioProblem problem;
        problem.kind = kBxAudioRecorderErrorRuntime;
        problem.message = "The system's audio services restarted";
        finishRecording(*current, &problem);
    });
    observe(owner, UIApplicationDidEnterBackgroundNotification, ^(const std::shared_ptr<BxAudioRecorderState>& current, NSDictionary* info) {
        (void)info;
        if (current->state == kBxAudioRecorderActive && !recordsInBackground()) {
            holdRecording(*current, kBxAudioRecorderInterrupted);
            current->resumePending = true;
        }
    });
    observe(owner, UIApplicationDidBecomeActiveNotification, ^(const std::shared_ptr<BxAudioRecorderState>& current, NSDictionary* info) {
        (void)info;
        if (current->resumePending) {
            resumeInterrupted(current);
        }
    });
}
#endif

@implementation BxAudioRecorderDelegate

- (void)endWithMessage:(NSString*)message {
    std::shared_ptr<BxAudioRecorderState> current = owner.lock();
    if (!current) {
        return;
    }
    uint64_t expected = generation;
    dispatch_async(current->queue, ^{
        if (current->generation != expected || !current->source) {
            return;
        }
        BxAudioProblem problem;
        problem.kind = kBxAudioRecorderErrorRuntime;
        problem.message = message.UTF8String ?: "The recording ended early";
        finishRecording(*current, &problem);
    });
}

- (void)audioRecorderDidFinishRecording:(AVAudioRecorder*)recorder successfully:(BOOL)successful {
    (void)recorder;
    (void)successful;
    [self endWithMessage:nil];
}

- (void)audioRecorderEncodeErrorDidOccur:(AVAudioRecorder*)recorder error:(NSError*)error {
    (void)recorder;
    [self endWithMessage:error.localizedDescription];
}

@end

extern "C" int32_t
brixMicrophoneGetAccess(void) {
    NSBundle* bundle = NSBundle.mainBundle;
    if ([bundle.bundlePath.pathExtension isEqualToString:@"app"] && ![bundle objectForInfoDictionaryKey:@"NSMicrophoneUsageDescription"]) {
        return kBxMicrophoneAccessRestricted;
    }
    switch (AVAudioApplication.sharedInstance.recordPermission) {
        case AVAudioApplicationRecordPermissionGranted:
            return kBxMicrophoneAccessAuthorized;
        case AVAudioApplicationRecordPermissionDenied:
            return kBxMicrophoneAccessDenied;
        default:
            return kBxMicrophoneAccessNotDetermined;
    }
}

extern "C" int32_t
brixMicrophoneRequestAccess(void) {
    int ends[2];
    if (!bxOpenEventPipe(ends)) {
        return -1;
    }
    int writeEnd = ends[1];
    [AVAudioApplication requestRecordPermissionWithCompletionHandler:^(BOOL granted) {
        (void)granted;
        signalPipe(writeEnd, static_cast<uint8_t>(brixMicrophoneGetAccess()));
        close(writeEnd);
    }];
    return ends[0];
}

extern "C" int32_t
brixMicrophoneFinishAccessRequest(int32_t descriptor) {
    uint8_t value = 0;
    while (true) {
        ssize_t count = read(descriptor, &value, 1);
        if (count == 1) {
            return value;
        }
        if (count < 0 && errno == EINTR) {
            continue;
        }
        return brixMicrophoneGetAccess();
    }
}

extern "C" void*
brixAudioRecorderCreate(bool synthetic) {
    BxAudioRecorderHandle* handle = new BxAudioRecorderHandle();
    std::shared_ptr<BxAudioRecorderState> state = std::make_shared<BxAudioRecorderState>();
    state->queue = dispatch_queue_create(
        "brix.media.recorder",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INITIATED, 0)
    );
    state->synthetic = synthetic;
    int ends[2];
    if (bxOpenEventPipe(ends)) {
        handle->eventRead = ends[0];
        state->eventWrite = ends[1];
    }
#if TARGET_OS_IPHONE
    watchSystem(state);
#endif
    handle->state = state;
    return handle;
}

extern "C" void
brixAudioRecorderRelease(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_sync(owner->queue, ^{
        for (id observer : owner->observers) {
            [NSNotificationCenter.defaultCenter removeObserver:observer];
        }
        owner->observers.clear();
        owner->generation += 1;
        finishRecording(*owner, nullptr);
    });
    delete handle;
}

extern "C" void
brixAudioRecorderStart(
    void* pointer,
    const char* path,
    int32_t format,
    double sampleRate,
    int32_t channels,
    int32_t bitRate,
    double meterInterval,
    bool resumes
) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    BxAudioRecorderRequest request;
    request.path = path ? path : "";
    request.format = format;
    request.sampleRate = sampleRate;
    request.channels = channels;
    request.bitRate = bitRate;
    request.meterInterval = meterInterval;
    request.resumes = resumes;
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        startRecording(owner, request);
    });
}

extern "C" void
brixAudioRecorderPause(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        holdRecording(*owner, kBxAudioRecorderPaused);
        if (owner->state == kBxAudioRecorderInterrupted) {
            owner->resumePending = false;
            setState(*owner, kBxAudioRecorderPaused);
        }
    });
}

extern "C" void
brixAudioRecorderResume(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        resumeRecording(owner);
    });
}

extern "C" int32_t
brixAudioRecorderStop(void* pointer, bool discard) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    int ends[2];
    if (!handle || !bxOpenEventPipe(ends)) {
        return -1;
    }
    int waiter = ends[1];
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        if (discard || owner->state == kBxAudioRecorderStarting) {
            discardRecording(*owner);
        } else {
            finishRecording(*owner, nullptr);
        }
        signalPipe(waiter, 1);
        close(waiter);
    });
    return ends[0];
}

extern "C" void
brixAudioRecorderSimulate(void* pointer, int32_t kind) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        if (kind == kBxAudioRecorderSimulateInterruption) {
            holdRecording(*owner, kBxAudioRecorderInterrupted);
        } else if (kind == kBxAudioRecorderSimulateResume) {
            resumeInterrupted(owner);
        }
    });
}

extern "C" int32_t
brixAudioRecorderGetEventDescriptor(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    return handle ? handle->eventRead : -1;
}

extern "C" int32_t
brixAudioRecorderDrainEvents(int32_t descriptor) {
    return bxDrainEventCount(descriptor);
}

extern "C" bool
brixAudioRecorderNextEvent(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return false;
    }
    BxAudioRecorderState& state = *handle->state;
    std::lock_guard<std::mutex> guard(state.eventLock);
    if (state.events.empty()) {
        return false;
    }
    handle->current = std::move(state.events.front());
    state.events.pop_front();
    return true;
}

extern "C" int32_t
brixAudioRecorderGetEventKind(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    return handle ? handle->current.kind : 0;
}

extern "C" int32_t
brixAudioRecorderGetEventCode(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    return handle ? handle->current.code : 0;
}

extern "C" const char*
brixAudioRecorderGetEventMessage(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    return handle ? handle->current.message.c_str() : "";
}

extern "C" double
brixAudioRecorderGetEventTime(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    return handle ? handle->current.time : 0;
}

extern "C" double
brixAudioRecorderGetEventPeak(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    return handle ? handle->current.peak : kBxLevelFloor;
}

extern "C" double
brixAudioRecorderGetEventAverage(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    return handle ? handle->current.average : kBxLevelFloor;
}
