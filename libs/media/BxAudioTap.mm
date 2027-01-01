#include "BxAudioTap.h"

#import <Foundation/Foundation.h>
#include <mach/mach_time.h>
#include <time.h>

#include <cmath>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static const double kBxTapSeconds = 0.1;
static const double kBxLongestGap = 0.1;
static const uint64_t kBxSilentTapLimit = 3000000000;
static const AVAudioFrameCount kBxConverterSlack = 256;

struct BxAudioTapState {
    dispatch_queue_t queue = nil;
    AVAudioFormat* format = nil;
    BxAudioTapListener listener;
    AVAudioEngine* engine = nil;
    id observer = nil;
    bool closed = false;
    uint64_t heardAt = 0;
};

static uint64_t
uptime() {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static double
momentOf(AVAudioPCMBuffer* buffer, AVAudioTime* when) {
    double now = NSDate.date.timeIntervalSince1970;
    if (!when.isHostTimeValid) {
        return now - buffer.frameLength / buffer.format.sampleRate;
    }
    return now - ([AVAudioTime secondsForHostTime:mach_absolute_time()] - [AVAudioTime secondsForHostTime:when.hostTime]);
}

BxTapConverter::BxTapConverter(AVAudioFormat* format) : format(format) {}

void
BxTapConverter::begin(AVAudioFormat* heard) {
    converter = [[AVAudioConverter alloc] initFromFormat:heard toFormat:format];
    if (heard.channelCount == 2 && format.channelCount == 1) {
        converter.downmix = YES;
    } else if (heard.channelCount != format.channelCount) {
        NSMutableArray<NSNumber*>* map = [NSMutableArray array];
        for (AVAudioChannelCount channel = 0; channel < format.channelCount; ++channel) {
            [map addObject:@(channel < heard.channelCount ? channel : 0)];
        }
        converter.channelMap = map;
    }
    run += 1;
    consumed = 0;
    made = 0;
}

bool
BxTapConverter::convert(AVAudioPCMBuffer* buffer, AVAudioTime* when, BxTappedSound& sound) {
    double heardRate = buffer.format.sampleRate;
    double madeRate = format.sampleRate;
    double moment = momentOf(buffer, when);
    bool follows = [converter.inputFormat isEqual:buffer.format] && std::fabs(moment - expected) <= kBxLongestGap;
    if (!follows) {
        begin(buffer.format);
    }
    expected = moment + buffer.frameLength / heardRate;
    AVAudioFrameCount room = static_cast<AVAudioFrameCount>(std::ceil(buffer.frameLength * madeRate / heardRate)) + kBxConverterSlack;
    sound.buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:room];
    __block bool given = false;
    AVAudioConverterOutputStatus status = [converter convertToBuffer:sound.buffer
                                                               error:nil
                                                  withInputFromBlock:^AVAudioBuffer*(AVAudioPacketCount, AVAudioConverterInputStatus* supply) {
        *supply = given ? AVAudioConverterInputStatus_NoDataNow : AVAudioConverterInputStatus_HaveData;
        AVAudioPCMBuffer* next = given ? nil : buffer;
        given = true;
        return next;
    }];
    if (!converter || status == AVAudioConverterOutputStatus_Error) {
        converter = nil;
        return false;
    }
    sound.run = run;
    sound.frame = made;
    sound.moment = moment + made / madeRate - consumed / heardRate;
    consumed += buffer.frameLength;
    made += sound.buffer.frameLength;
    return sound.buffer.frameLength > 0;
}

static bool
openEngine(const std::shared_ptr<BxAudioTapState>& state) {
    AVAudioEngine* engine = [AVAudioEngine new];
    AVAudioInputNode* input = engine.inputNode;
    AVAudioFormat* heard = [input outputFormatForBus:0];
    if (!(heard.sampleRate > 0) || heard.channelCount == 0) {
        return false;
    }
    std::shared_ptr<BxAudioTapState> owner = state;
    std::shared_ptr<BxTapConverter> converter = std::make_shared<BxTapConverter>(owner->format);
    owner->engine = engine;
    owner->heardAt = uptime();
    owner->observer = [NSNotificationCenter.defaultCenter addObserverForName:AVAudioEngineConfigurationChangeNotification
                                                                      object:engine
                                                                       queue:nil
                                                                  usingBlock:^(NSNotification*) {
        dispatch_async(owner->queue, ^{
            if (!owner->closed) {
                owner->listener.changed();
            }
        });
    }];
    [input installTapOnBus:0
                bufferSize:static_cast<AVAudioFrameCount>(heard.sampleRate * kBxTapSeconds)
                    format:heard
                     block:^(AVAudioPCMBuffer* buffer, AVAudioTime* when) {
        BxTappedSound sound;
        if (!converter->convert(buffer, when, sound)) {
            return;
        }
        dispatch_async(owner->queue, ^{
            if (!owner->closed) {
                owner->heardAt = uptime();
                owner->listener.heard(sound);
            }
        });
    }];
    return [engine startAndReturnError:nil];
}

BxAudioTap::BxAudioTap(AVAudioFormat* format, dispatch_queue_t queue, const BxAudioTapListener& listener)
    : state(std::make_shared<BxAudioTapState>()) {
    state->queue = queue;
    state->format = format;
    state->listener = listener;
}

BxAudioTap::~BxAudioTap() {
    state->closed = true;
    if (state->observer) {
        [NSNotificationCenter.defaultCenter removeObserver:state->observer];
    }
    [state->engine.inputNode removeTapOnBus:0];
    [state->engine stop];
    state->engine = nil;
}

bool
BxAudioTap::start() {
    @try {
        return openEngine(state);
    } @catch (NSException*) {
        return false;
    }
}

bool
BxAudioTap::isRunning() const {
    return state->engine.isRunning && uptime() - state->heardAt < kBxSilentTapLimit;
}
