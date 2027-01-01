#include "BxSpeechDetector.h"

#import <CoreMedia/CoreMedia.h>
#import <SoundAnalysis/SoundAnalysis.h>
#include <dispatch/dispatch.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <limits>

static const double kBxScriptedSpeech = 3.0;
static const double kBxScriptedPeriod = 8.0;
static const double kBxMostOverlap = 0.9;
static const double kBxHighestSpeechRate = 192000;
static const double kBxLongestBacklog = 30;

@interface BxSpeechObserver : NSObject <SNResultsObserving> {
@public
    std::weak_ptr<BxSpeechDetectorState> owner;
}
@end

struct BxSpeechDetectorState {
    dispatch_queue_t queue = nil;
    BxSpeechDetectorRequest request;
    BxSpeechListener listener;
    std::atomic<bool> closed;
    std::atomic<bool> failed;
    std::atomic<int64_t> waiting;
    int64_t fed = 0;
    int64_t last = std::numeric_limits<int64_t>::max();
    int64_t scriptedStart = 0;
    AVAudioFormat* format = nil;
    SNAudioStreamAnalyzer* analyzer = nil;
    BxSpeechObserver* observer = nil;
    NSArray<NSString*>* labels = nil;

    BxSpeechDetectorState() : closed(false), failed(false), waiting(0) {}
};

static int64_t
framesIn(const BxSpeechDetectorState& state, double seconds) {
    return std::llround(seconds * state.request.sampleRate);
}

static void
fail(BxSpeechDetectorState& state, const std::string& message) {
    if (!state.closed && !state.failed.exchange(true)) {
        state.listener.failed(message);
    }
}

static void
report(BxSpeechDetectorState& state, int64_t start, int64_t end, double score) {
    if (!state.failed && !state.closed && start < state.last) {
        state.listener.heard(BxSpeechWindow{start, std::min(end, state.last), score});
    }
}

static std::string
describe(NSError* error, const char* fallback) {
    return error.localizedDescription.UTF8String ?: fallback;
}

@implementation BxSpeechObserver

- (void)request:(id<SNRequest>)request didProduceResult:(id<SNResult>)result {
    (void)request;
    std::shared_ptr<BxSpeechDetectorState> state = owner.lock();
    if (!state || ![result isKindOfClass:SNClassificationResult.class]) {
        return;
    }
    SNClassificationResult* sounds = (SNClassificationResult*)result;
    double score = 0;
    for (NSString* label in state->labels) {
        score = std::max(score, [sounds classificationForIdentifier:label].confidence);
    }
    CMTimeRange range = sounds.timeRange;
    report(
        *state,
        framesIn(*state, CMTimeGetSeconds(range.start)),
        framesIn(*state, CMTimeGetSeconds(CMTimeRangeGetEnd(range))),
        score
    );
}

- (void)request:(id<SNRequest>)request didFailWithError:(NSError*)error {
    (void)request;
    std::shared_ptr<BxSpeechDetectorState> state = owner.lock();
    if (state) {
        fail(*state, describe(error, "The speech detector stopped"));
    }
}

@end

static double
permittedWindow(SNTimeDurationConstraint* constraint, double wanted) {
    if (constraint.type == SNTimeDurationConstraintTypeRange) {
        double shortest = CMTimeGetSeconds(constraint.durationRange.start);
        double longest = CMTimeGetSeconds(CMTimeRangeGetEnd(constraint.durationRange));
        return std::min(std::max(wanted, shortest), longest);
    }
    double nearest = wanted;
    double distance = std::numeric_limits<double>::infinity();
    for (NSValue* value in constraint.enumeratedDurations) {
        CMTime duration = kCMTimeZero;
        [value getValue:&duration size:sizeof(duration)];
        double seconds = CMTimeGetSeconds(duration);
        if (std::fabs(seconds - wanted) < distance) {
            distance = std::fabs(seconds - wanted);
            nearest = seconds;
        }
    }
    return nearest;
}

static void
openClassifier(const std::shared_ptr<BxSpeechDetectorState>& owner) {
    BxSpeechDetectorState& state = *owner;
    if (state.request.sampleRate > kBxHighestSpeechRate) {
        fail(state, "The speech detector hears sample rates up to 192000");
        return;
    }
    NSError* error = nil;
    SNClassifySoundRequest* request = [[SNClassifySoundRequest alloc] initWithClassifierIdentifier:SNClassifierIdentifierVersion1
                                                                                             error:&error];
    if (!request) {
        fail(state, describe(error, "The sound classifier is not available"));
        return;
    }
    NSArray<NSString*>* known = request.knownClassifications;
    if (![known containsObject:@"speech"]) {
        fail(state, "The sound classifier does not recognize speech");
        return;
    }
    NSPredicate* recognized = [NSPredicate predicateWithFormat:@"SELF IN %@", known];
    state.labels = [@[@"speech", @"shout", @"yell", @"whispering"] filteredArrayUsingPredicate:recognized];
    double window = permittedWindow(request.windowDurationConstraint, state.request.window);
    state.request.window = window;
    request.windowDuration = CMTimeMakeWithSeconds(window, static_cast<int32_t>(state.request.sampleRate));
    request.overlapFactor = std::min(std::max(1 - state.request.hop / window, 0.0), kBxMostOverlap);
    state.analyzer = [[SNAudioStreamAnalyzer alloc] initWithFormat:state.format];
    state.observer = [BxSpeechObserver new];
    state.observer->owner = owner;
    if (![state.analyzer addRequest:request withObserver:state.observer error:&error]) {
        fail(state, describe(error, "The sound classifier could not read this audio"));
    }
}

static void
runScript(BxSpeechDetectorState& state) {
    int64_t window = framesIn(state, state.request.window);
    int64_t hop = std::max<int64_t>(framesIn(state, state.request.hop), 1);
    int64_t speech = framesIn(state, kBxScriptedSpeech);
    int64_t period = framesIn(state, kBxScriptedPeriod);
    while (state.scriptedStart + window <= state.fed) {
        int64_t start = state.scriptedStart;
        bool speaking = start % period + window <= speech;
        report(state, start, start + window, speaking ? 1 : 0);
        state.scriptedStart += hop;
    }
}

static void
judge(BxSpeechDetectorState& state, AVAudioPCMBuffer* sound, int64_t frame) {
    if (state.failed || state.closed) {
        return;
    }
    state.fed = frame + sound.frameLength;
    if (state.request.scripted) {
        runScript(state);
    } else {
        [state.analyzer analyzeAudioBuffer:sound atAudioFramePosition:frame];
    }
}

static AVAudioPCMBuffer*
makeSilence(AVAudioFormat* format, AVAudioFrameCount count) {
    AVAudioPCMBuffer* sound = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:std::max<AVAudioFrameCount>(count, 1)];
    sound.frameLength = count;
    std::fill_n(sound.floatChannelData[0], count, 0.0f);
    return sound;
}

static AVAudioPCMBuffer*
mixToMono(AVAudioPCMBuffer* buffer, AVAudioFormat* format) {
    AVAudioChannelCount channels = buffer.format.channelCount;
    float* const* samples = buffer.floatChannelData;
    if (!samples || buffer.format.sampleRate != format.sampleRate) {
        return nil;
    }
    AVAudioPCMBuffer* sound = makeSilence(format, buffer.frameLength);
    float* mixed = sound.floatChannelData[0];
    NSUInteger stride = buffer.stride;
    for (AVAudioChannelCount channel = 0; channel < channels; ++channel) {
        for (AVAudioFrameCount index = 0; index < buffer.frameLength; ++index) {
            mixed[index] += samples[channel][index * stride] / channels;
        }
    }
    return sound;
}

BxSpeechDetector::BxSpeechDetector(const BxSpeechDetectorRequest& request, const BxSpeechListener& listener)
    : state(std::make_shared<BxSpeechDetectorState>()) {
    state->queue = dispatch_queue_create(
        "brix.media.speech",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_USER_INITIATED, 0)
    );
    state->request = request;
    state->listener = listener;
    state->format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:request.sampleRate channels:1];
    if (!request.scripted) {
        std::shared_ptr<BxSpeechDetectorState> owner = state;
        dispatch_async(owner->queue, ^{
            openClassifier(owner);
        });
    }
}

BxSpeechDetector::~BxSpeechDetector() {
    state->closed = true;
}

void
BxSpeechDetector::feed(AVAudioPCMBuffer* buffer, int64_t frame) {
    std::shared_ptr<BxSpeechDetectorState> owner = state;
    if (owner->failed) {
        return;
    }
    int64_t count = buffer.frameLength;
    if (owner->waiting.fetch_add(count) + count > framesIn(*owner, kBxLongestBacklog)) {
        fail(*owner, "The speech detector fell too far behind");
        return;
    }
    AVAudioPCMBuffer* sound = mixToMono(buffer, owner->format);
    dispatch_async(owner->queue, ^{
        if (sound) {
            judge(*owner, sound, frame);
        } else {
            fail(*owner, "The speech detector reads floating-point audio at its own sample rate");
        }
        owner->waiting -= count;
    });
}

void
BxSpeechDetector::finish(const std::function<void()>& done) {
    std::shared_ptr<BxSpeechDetectorState> owner = state;
    std::function<void()> settled = done;
    dispatch_async(owner->queue, ^{
        owner->last = owner->fed;
        AVAudioFrameCount window = static_cast<AVAudioFrameCount>(framesIn(*owner, owner->request.window));
        judge(*owner, makeSilence(owner->format, window), owner->fed);
        [owner->analyzer completeAnalysis];
        settled();
    });
}

void
BxSpeechDetector::drain() {
    dispatch_sync(state->queue, ^{});
}
