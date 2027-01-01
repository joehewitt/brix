#include "BxAudioSession.h"
#include "BxAudioTap.h"
#include "BxEvents/BxEventPipe.h"
#include "BxSpeechDetector.h"
#include "BxSpeechGate.h"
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
static const double kBxLongestMeterInterval = 60;
static const double kBxLowestSampleRate = 8000;
static const double kBxHighestSampleRate = 192000;
static const uint64_t kBxStallLimit = 1000000000;
static const double kBxSyntheticTone = 440;
static const AVAudioFrameCount kBxSyntheticSlice = 4096;
static const int64_t kBxDetectorSettleLimit = NSEC_PER_SEC;

struct BxAudioRecorderEvent {
    int32_t kind = 0;
    int32_t code = 0;
    double time = 0;
    double moment = 0;
    float peak = kBxLevelFloor;
    float average = kBxLevelFloor;
    std::string message;
};

struct BxAudioRecorderRequest {
    std::string path;
    std::string folder;
    bool listens = false;
    int32_t format = kBxAudioFormatAAC;
    double sampleRate = 0;
    int32_t channels = 1;
    int32_t bitRate = 0;
    double meterInterval = 0;
    bool resumes = false;
    bool allowsHaptics = false;
    BxSpeechGateSettings gate;
};

struct BxAudioProblem {
    int32_t kind = 0;
    std::string message;
};

struct BxAudioSource {
    std::unique_ptr<BxAudioProblem> problem;

    virtual ~BxAudioSource() {}
    virtual bool start() = 0;
    virtual void pause() = 0;
    virtual void finish() = 0;
    virtual bool isRunning() = 0;
    virtual double time() = 0;
    virtual bool measure(float& peak, float& average) = 0;
    virtual bool revive() { return false; }
    virtual void discard() {}
    virtual void keepOpen() {}
    virtual void roll() {}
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
    bool keepsOpen = false;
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

    bool measure(float& peak, float& average) override {
        [recorder updateMeters];
        NSUInteger channels = recorder.format.channelCount;
        double power = 0;
        for (NSUInteger channel = 0; channel < channels; ++channel) {
            peak = std::max(peak, [recorder peakPowerForChannel:channel]);
            power += std::pow(10.0, [recorder averagePowerForChannel:channel] / 10.0);
        }
        average = decibels(std::sqrt(power / std::max<NSUInteger>(channels, 1)));
        return true;
    }
};

static float
syntheticSample(int64_t frame, double rate) {
    double seconds = frame / rate;
    double envelope = 0.5 * (0.55 + 0.45 * std::sin(2 * M_PI * 0.6 * seconds));
    return static_cast<float>(envelope * std::sin(2 * M_PI * kBxSyntheticTone * seconds));
}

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
                float value = syntheticSample(total + index, rate);
                for (AVAudioChannelCount channel = 0; channel < channels; ++channel) {
                    buffer.floatChannelData[channel][index] = value;
                }
                peak = std::max(peak, std::fabs(value));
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

    bool measure(float& loudest, float& average) override {
        advance();
        loudest = decibels(peak);
        average = decibels(measured > 0 ? std::sqrt(squares / measured) : 0);
        peak = 0;
        squares = 0;
        measured = 0;
        return true;
    }
};

struct BxLevelMeter {
    double rate = 1;
    double interval = 1;
    int64_t slot = 0;
    int64_t count = 0;
    int64_t measured = 0;
    float peak = 0;
    double squares = 0;

    void restart() {
        slot = 0;
        count = 0;
        clear();
    }

    void turn() {
        slot += 1;
        clear();
    }

    int64_t room() const {
        return std::llround((slot + 1) * interval * rate) - count;
    }

    void add(AVAudioPCMBuffer* buffer, AVAudioFrameCount start, AVAudioFrameCount frames) {
        AVAudioChannelCount channels = buffer.format.channelCount;
        for (AVAudioChannelCount channel = 0; channel < channels; ++channel) {
            const float* samples = buffer.floatChannelData[channel] + start;
            for (AVAudioFrameCount index = 0; index < frames; ++index) {
                peak = std::max(peak, std::fabs(samples[index]));
                squares += samples[index] * samples[index];
            }
        }
        count += frames;
        measured += frames * channels;
    }

private:
    void clear() {
        measured = 0;
        peak = 0;
        squares = 0;
    }
};

struct BxSpeechReport {
    BxSpeechWindow window;
    bool failed;
    std::string message;
};

struct BxGatedSource;

struct BxSpeechInbox {
    BxGatedSource* reader = nullptr;
    std::mutex lock;
    std::deque<BxSpeechReport> reports;
};

struct BxStretch {
    int64_t run = 0;
    BxSpeechGate gate;
    std::shared_ptr<BxSpeechInbox> inbox;
    std::unique_ptr<BxSpeechDetector> detector;
    std::deque<BxTappedSound> sounds;
    int64_t captured = 0;
    int64_t written = 0;

    BxStretch(const BxSpeechGateSettings& settings, double rate) : gate(settings, rate) {}

    ~BxStretch() {
        inbox->reader = nullptr;
    }
};

struct BxAudioClipFile {
    std::string path;
    AVAudioFile* file = nil;
    double moment = 0;
    int64_t start = 0;
};

static AVAudioPCMBuffer*
soundAfter(AVAudioPCMBuffer* buffer, AVAudioFrameCount start) {
    if (start == 0) {
        return buffer;
    }
    AVAudioFrameCount count = buffer.frameLength - start;
    AVAudioPCMBuffer* rest = [[AVAudioPCMBuffer alloc] initWithPCMFormat:buffer.format frameCapacity:count];
    rest.frameLength = count;
    for (AVAudioChannelCount channel = 0; channel < buffer.format.channelCount; ++channel) {
        std::copy_n(buffer.floatChannelData[channel] + start, count, rest.floatChannelData[channel]);
    }
    return rest;
}

static AVAudioFile*
createFile(const std::string& path, NSDictionary* settings, NSError** failure) {
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:path.c_str() isDirectory:NO relativeToURL:nil];
    return [[AVAudioFile alloc] initForWriting:url
                                      settings:settings
                                  commonFormat:AVAudioPCMFormatFloat32
                                   interleaved:NO
                                         error:failure];
}

static const char*
fileExtension(int32_t format) {
    switch (format) {
        case kBxAudioFormatAACStream:
            return ".aac";
        case kBxAudioFormatWave:
            return ".wav";
        default:
            return ".m4a";
    }
}

static void finishRecording(BxAudioRecorderState& state, const BxAudioProblem* problem);

struct BxGatedSource : BxAudioSource {
    std::weak_ptr<BxAudioRecorderState> owner;
    BxAudioRecorderState& state;
    NSDictionary* settings;
    AVAudioFormat* format;
    double rate;
    int64_t reach;
    BxLevelMeter meter;
    std::unique_ptr<BxAudioTap> tap;
    std::unique_ptr<BxStretch> stretch;
    std::unique_ptr<BxAudioClipFile> clip;
    bool toning = false;
    uint64_t anchor = 0;
    double anchorMoment = 0;
    int64_t cursor = 0;

    BxGatedSource(const std::shared_ptr<BxAudioRecorderState>& owner, NSDictionary* settings)
        : owner(owner),
          state(*owner),
          settings(settings),
          rate(owner->request.sampleRate),
          reach(BxSpeechGate(owner->request.gate, owner->request.sampleRate).longestReach()) {
        format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:rate
                                                                channels:static_cast<AVAudioChannelCount>(state.request.channels)];
        meter.rate = rate;
        meter.interval = std::max(state.request.meterInterval, kBxShortestMeterInterval);
    }

    bool start() override {
        if (state.synthetic) {
            anchor = uptime();
            anchorMoment = NSDate.date.timeIntervalSince1970;
            cursor = 0;
            toning = true;
            return true;
        }
        BxAudioTapListener listener;
        listener.heard = [this](const BxTappedSound& sound) { take(sound); };
        listener.changed = [this]() {
            if (state.state == kBxAudioRecorderActive) {
                revive();
            }
        };
        tap.reset(new BxAudioTap(format, state.queue, listener));
        if (!tap->start()) {
            tap.reset();
        }
        return tap != nullptr;
    }

    void pause() override {
        advance();
        toning = false;
        tap.reset();
        endStretch();
    }

    void finish() override {
        pause();
    }

    bool isRunning() override {
        return state.synthetic ? toning : tap && tap->isRunning();
    }

    double time() override {
        return clip ? (stretch->written - clip->start) / rate : 0;
    }

    bool measure(float&, float&) override {
        advance();
        return false;
    }

    bool revive() override {
        tap.reset();
        endStretch();
        return start();
    }

    void discard() override {
        toning = false;
        tap.reset();
        closeClip(false);
        stretch.reset();
    }

    void keepOpen() override {
        if (stretch) {
            apply(stretch->gate.keepOpen(state.keepsOpen, stretch->captured));
        }
    }

    void roll() override {
        if (!clip || stretch->written == clip->start) {
            return;
        }
        double moment = clip->moment + time();
        closeClip(true);
        openClip(stretch->written, moment);
    }

    void advance() {
        int64_t target = toning ? static_cast<int64_t>((uptime() - anchor) / 1e9 * rate) : cursor;
        while (cursor < target) {
            BxTappedSound sound;
            AVAudioFrameCount count = static_cast<AVAudioFrameCount>(std::min<int64_t>(target - cursor, kBxSyntheticSlice));
            sound.buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:count];
            sound.buffer.frameLength = count;
            sound.frame = cursor;
            sound.moment = anchorMoment + cursor / rate;
            for (AVAudioFrameCount index = 0; index < count; ++index) {
                float value = syntheticSample(cursor + index, rate);
                for (AVAudioChannelCount channel = 0; channel < format.channelCount; ++channel) {
                    sound.buffer.floatChannelData[channel][index] = value;
                }
            }
            cursor += count;
            take(sound);
        }
    }

    void take(const BxTappedSound& sound) {
        if (problem) {
            return;
        }
        if (stretch && stretch->run != sound.run) {
            endStretch();
        }
        if (!stretch) {
            beginStretch(sound.run);
        }
        stretch->sounds.push_back(sound);
        stretch->captured = sound.frame + sound.buffer.frameLength;
        if (clip) {
            write(sound, kBxAudioRecorderLevelInClip);
        } else {
            meterSound(sound.buffer, kBxAudioRecorderLevelPlain);
        }
        stretch->detector->feed(sound.buffer, sound.frame);
        if (state.synthetic) {
            stretch->detector->drain();
        }
        readInbox();
        keepOpen();
        apply(stretch->gate.capture(stretch->captured));
        while (stretch->sounds.size() > 1 && endOf(stretch->sounds.front()) <= sound.frame - reach) {
            stretch->sounds.pop_front();
        }
    }

    void beginStretch(int64_t run) {
        stretch.reset(new BxStretch(state.request.gate, rate));
        stretch->run = run;
        std::shared_ptr<BxSpeechInbox> inbox = std::make_shared<BxSpeechInbox>();
        inbox->reader = this;
        stretch->inbox = inbox;
        dispatch_queue_t queue = state.queue;
        std::function<void(const BxSpeechReport&)> deliver = [inbox, queue](const BxSpeechReport& report) {
            {
                std::lock_guard<std::mutex> guard(inbox->lock);
                inbox->reports.push_back(report);
            }
            dispatch_async(queue, ^{
                if (inbox->reader) {
                    inbox->reader->readInbox();
                }
            });
        };
        BxSpeechListener listener;
        listener.heard = [deliver](const BxSpeechWindow& window) { deliver(BxSpeechReport{window, false, ""}); };
        listener.failed = [deliver](const std::string& message) { deliver(BxSpeechReport{BxSpeechWindow{0, 0, 0}, true, message}); };
        BxSpeechDetectorRequest request;
        request.sampleRate = rate;
        request.window = state.request.gate.window;
        request.hop = state.request.gate.hop;
        request.scripted = state.synthetic;
        stretch->detector.reset(new BxSpeechDetector(request, listener));
        meter.restart();
    }

    void endStretch() {
        if (!stretch) {
            return;
        }
        dispatch_semaphore_t settled = dispatch_semaphore_create(0);
        stretch->detector->finish([settled]() { dispatch_semaphore_signal(settled); });
        bool judged = dispatch_semaphore_wait(settled, dispatch_time(DISPATCH_TIME_NOW, kBxDetectorSettleLimit)) == 0;
        readInbox();
        if (!judged) {
            apply(stretch->gate.failOpen(true, stretch->captured));
        }
        apply(stretch->gate.finish(stretch->captured));
        stretch.reset();
    }

    void readInbox() {
        std::deque<BxSpeechReport> reports;
        {
            std::lock_guard<std::mutex> guard(stretch->inbox->lock);
            reports.swap(stretch->inbox->reports);
        }
        for (const BxSpeechReport& report : reports) {
            if (report.failed) {
                BxAudioProblem deafness;
                deafness.kind = kBxAudioRecorderErrorRuntime;
                deafness.message = report.message;
                postProblem(state, deafness);
                apply(stretch->gate.failOpen(true, stretch->captured));
                continue;
            }
            BxAudioRecorderEvent event;
            event.kind = kBxAudioRecorderEventSpeech;
            event.peak = static_cast<float>(report.window.score);
            postEvent(state, event);
            apply(stretch->gate.hear(report.window.start, report.window.end, report.window.score));
        }
    }

    void apply(const BxSpeechGateAction& action) {
        if (action.move == kBxSpeechGateOpen) {
            int64_t earliest = std::max(stretch->written, stretch->sounds.front().frame);
            int64_t frame = std::min(std::max(action.frame, earliest), stretch->captured);
            openClip(frame, momentAt(frame));
        } else if (action.move == kBxSpeechGateClose) {
            closeClip(action.kept);
        }
    }

    void openClip(int64_t frame, double moment) {
        if (problem) {
            return;
        }
        std::string path = state.request.folder;
        if (path.back() != '/') {
            path += '/';
        }
        path += NSUUID.UUID.UUIDString.lowercaseString.UTF8String;
        path += fileExtension(state.request.format);
        NSError* failure = nil;
        AVAudioFile* file = createFile(path, settings, &failure);
        if (!file) {
            unlink(path.c_str());
            fail(describe(failure, "The recording could not be created"));
            return;
        }
        clip.reset(new BxAudioClipFile());
        clip->path = path;
        clip->file = file;
        clip->moment = moment;
        clip->start = frame;
        stretch->written = frame;
        state.time = 0;
        meter.restart();
        postClip(kBxAudioRecorderEventClipOpened, 0);
        for (const BxTappedSound& sound : stretch->sounds) {
            if (endOf(sound) > stretch->written && !write(sound, kBxAudioRecorderLevelReplayed)) {
                break;
            }
        }
    }

    void closeClip(bool kept) {
        if (!clip) {
            return;
        }
        if (meter.measured > 0) {
            postLevel(kBxAudioRecorderLevelInClip);
        }
        state.time = time();
        clip->file = nil;
        bool keeps = kept && state.time > 0;
        if (!keeps) {
            unlink(clip->path.c_str());
        }
        postClip(kBxAudioRecorderEventClipClosed, keeps ? kBxAudioRecorderClipKept : kBxAudioRecorderClipDropped);
        clip.reset();
        state.time = 0;
        meter.restart();
    }

    bool write(const BxTappedSound& sound, int32_t code) {
        int64_t start = stretch->written - sound.frame;
        if (problem || start < 0 || start >= sound.buffer.frameLength) {
            return false;
        }
        AVAudioPCMBuffer* fresh = soundAfter(sound.buffer, static_cast<AVAudioFrameCount>(start));
        NSError* failure = nil;
        if (![clip->file writeFromBuffer:fresh error:&failure]) {
            fail(describe(failure, "The recording could not be written"));
            return false;
        }
        stretch->written += fresh.frameLength;
        meterSound(fresh, code);
        return true;
    }

    void meterSound(AVAudioPCMBuffer* buffer, int32_t code) {
        AVAudioFrameCount start = 0;
        while (start < buffer.frameLength) {
            AVAudioFrameCount count = static_cast<AVAudioFrameCount>(std::min<int64_t>(buffer.frameLength - start, meter.room()));
            meter.add(buffer, start, count);
            start += count;
            if (meter.room() == 0) {
                postLevel(code);
            }
        }
    }

    void postLevel(int32_t code) {
        BxAudioRecorderEvent event;
        event.kind = kBxAudioRecorderEventLevel;
        event.code = code;
        event.peak = decibels(meter.peak);
        event.average = decibels(std::sqrt(meter.squares / meter.measured));
        state.time = clip ? meter.count / rate : 0;
        postEvent(state, event);
        meter.turn();
    }

    void postClip(int32_t kind, int32_t code) {
        BxAudioRecorderEvent event;
        event.kind = kind;
        event.code = code;
        event.moment = clip->moment;
        event.message = clip->path;
        postEvent(state, event);
    }

    void fail(const std::string& message) {
        if (problem) {
            return;
        }
        problem.reset(new BxAudioProblem());
        problem->kind = kBxAudioRecorderErrorFile;
        problem->message = message;
        uint64_t generation = state.generation;
        std::weak_ptr<BxAudioRecorderState> weak = owner;
        dispatch_async(state.queue, ^{
            std::shared_ptr<BxAudioRecorderState> current = weak.lock();
            if (current && current->generation == generation) {
                finishRecording(*current, nullptr);
            }
        });
    }

    double momentAt(int64_t frame) const {
        const BxTappedSound* nearest = &stretch->sounds.front();
        for (const BxTappedSound& sound : stretch->sounds) {
            if (sound.frame <= frame) {
                nearest = &sound;
            }
        }
        return nearest->moment + (frame - nearest->frame) / rate;
    }

    static int64_t endOf(const BxTappedSound& sound) {
        return sound.frame + sound.buffer.frameLength;
    }
};

static bool
checkFolder(const std::string& folder, BxAudioProblem& problem) {
    problem.kind = kBxAudioRecorderErrorFile;
    struct stat info;
    if (stat(folder.c_str(), &info) != 0 || !S_ISDIR(info.st_mode)) {
        problem.message = "The recording directory does not exist";
        return false;
    }
    if (access(folder.c_str(), W_OK) != 0) {
        problem.message = std::string("The recording directory is not writable: ") + strerror(errno);
        return false;
    }
    return true;
}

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
    return checkFolder(parent.empty() ? "." : parent, problem);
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
    if (!(request.meterInterval <= kBxLongestMeterInterval)) {
        problem.message = "A recording's meter interval is at most 60 seconds";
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
openSynthetic(const std::string& path, NSDictionary* settings, BxAudioProblem& problem) {
    NSError* failure = nil;
    std::unique_ptr<BxSyntheticSource> source(new BxSyntheticSource());
    source->file = createFile(path, settings, &failure);
    if (!source->file) {
        problem.kind = kBxAudioRecorderErrorFile;
        problem.message = describe(failure, "The recording could not be created");
        return nullptr;
    }
    source->buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:source->file.processingFormat frameCapacity:kBxSyntheticSlice];
    return std::move(source);
}

static int32_t
sessionPolicy(const BxAudioRecorderState& state) {
    return state.request.allowsHaptics ? kBxAudioSessionMicrophoneWithHaptics : kBxAudioSessionMicrophone;
}

static bool
acquireMicrophone(BxAudioRecorderState& state, BxAudioProblem& problem) {
    problem.kind = kBxAudioRecorderErrorRuntime;
    if (!bxAudioSessionAcquire(sessionPolicy(state), problem.message)) {
        return false;
    }
    state.holdsSession = true;
    if (!hasMicrophone()) {
        problem.kind = kBxAudioRecorderErrorNoMicrophone;
        problem.message = "No microphone is available";
        return false;
    }
    return true;
}

static std::unique_ptr<BxAudioSource>
openMicrophone(const std::shared_ptr<BxAudioRecorderState>& owner, NSDictionary* settings, BxAudioProblem& problem) {
    BxAudioRecorderState& state = *owner;
    if (!acquireMicrophone(state, problem)) {
        return nullptr;
    }
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:state.request.path.c_str() isDirectory:NO relativeToURL:nil];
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

static std::unique_ptr<BxAudioSource>
openGated(const std::shared_ptr<BxAudioRecorderState>& owner, NSDictionary* settings, BxAudioProblem& problem) {
    if (!owner->synthetic && !acquireMicrophone(*owner, problem)) {
        return nullptr;
    }
    return std::unique_ptr<BxAudioSource>(new BxGatedSource(owner, settings));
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
        bxAudioSessionRelease(sessionPolicy(state));
    }
}

static void
stopTimer(BxAudioRecorderState& state) {
    if (state.timer) {
        dispatch_source_cancel(state.timer);
        state.timer = nil;
    }
}

static std::unique_ptr<BxAudioProblem>
closeSource(BxAudioRecorderState& state) {
    stopTimer(state);
    state.resumePending = false;
    std::unique_ptr<BxAudioProblem> problem;
    if (state.source) {
        state.source->finish();
        problem = std::move(state.source->problem);
        state.source.reset();
    }
    return problem;
}

static void
finishRecording(BxAudioRecorderState& state, const BxAudioProblem* problem) {
    if (!state.source) {
        return;
    }
    std::unique_ptr<BxAudioProblem> found = closeSource(state);
    if (found) {
        problem = found.get();
    }
    if (problem) {
        postProblem(state, *problem);
    }
    if (state.request.listens) {
        setState(state, problem ? kBxAudioRecorderFailed : kBxAudioRecorderIdle);
        releaseSession(state);
        return;
    }
    double seconds = recordedSeconds(state.request.path);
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
    if (state.source) {
        state.source->discard();
    }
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
        } else if (now - state.stalledSince >= kBxStallLimit && !state.source->revive()) {
            holdRecording(state, kBxAudioRecorderInterrupted);
        }
        return;
    }
    state.stalledSince = 0;
    BxAudioRecorderEvent event;
    event.kind = kBxAudioRecorderEventLevel;
    if (state.source->measure(event.peak, event.average)) {
        state.time = state.source->time();
        postEvent(state, event);
    }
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
    bool listens = state.request.listens;
    if (listens ? !checkFolder(state.request.folder, problem) : !checkPath(state.request.path, problem)) {
        failStart(state, problem);
        return;
    }
    NSDictionary* settings = fileSettings(state.request, problem);
    if (!settings) {
        failStart(state, problem);
        return;
    }
    const char* objection = listens ? bxSpeechGateObjection(state.request.gate) : nullptr;
    if (objection) {
        problem.kind = kBxAudioRecorderErrorSettings;
        problem.message = objection;
        failStart(state, problem);
        return;
    }
    if (listens) {
        state.source = openGated(owner, settings, problem);
    } else if (state.synthetic) {
        state.source = openSynthetic(state.request.path, settings, problem);
    } else {
        state.source = openMicrophone(owner, settings, problem);
    }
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
    state.keepsOpen = false;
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
    bool resumes,
    bool allowsHaptics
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
    request.allowsHaptics = allowsHaptics;
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        startRecording(owner, request);
    });
}

extern "C" void
brixAudioRecorderListen(
    void* pointer,
    const char* folder,
    int32_t format,
    double sampleRate,
    int32_t channels,
    int32_t bitRate,
    double meterInterval,
    bool resumes,
    bool allowsHaptics,
    double lead,
    double hang,
    double window,
    double hop,
    double onset,
    double sureOnset,
    double release
) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    BxAudioRecorderRequest request;
    request.listens = true;
    request.folder = folder ? folder : "";
    request.format = format;
    request.sampleRate = sampleRate;
    request.channels = channels;
    request.bitRate = bitRate;
    request.meterInterval = meterInterval;
    request.resumes = resumes;
    request.allowsHaptics = allowsHaptics;
    request.gate.lead = lead;
    request.gate.hang = hang;
    request.gate.window = window;
    request.gate.hop = hop;
    request.gate.onset = onset;
    request.gate.sureOnset = sureOnset;
    request.gate.release = release;
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        startRecording(owner, request);
    });
}

extern "C" void
brixAudioRecorderKeepOpen(void* pointer, bool held) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        owner->keepsOpen = held;
        if (owner->source) {
            owner->source->keepOpen();
        }
    });
}

extern "C" void
brixAudioRecorderRoll(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    std::shared_ptr<BxAudioRecorderState> owner = handle->state;
    dispatch_async(owner->queue, ^{
        if (owner->source) {
            owner->source->roll();
        }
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
brixAudioRecorderGetEventMoment(void* pointer) {
    BxAudioRecorderHandle* handle = handleOf(pointer);
    return handle ? handle->current.moment : 0;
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
