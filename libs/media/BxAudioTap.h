#pragma once

#import <AVFAudio/AVFAudio.h>
#include <dispatch/dispatch.h>

#include <stdint.h>

#include <functional>
#include <memory>

struct BxTappedSound {
    AVAudioPCMBuffer* buffer = nil;
    int64_t run = 0;
    int64_t frame = 0;
    double moment = 0;
};

struct BxAudioTapListener {
    std::function<void(const BxTappedSound& sound)> heard;
    std::function<void()> changed;
};

class BxTapConverter {
public:
    explicit BxTapConverter(AVAudioFormat* format);

    bool convert(AVAudioPCMBuffer* buffer, AVAudioTime* when, BxTappedSound& sound);

private:
    AVAudioFormat* format;
    AVAudioConverter* converter = nil;
    int64_t run = 0;
    int64_t consumed = 0;
    int64_t made = 0;
    double expected = 0;

    void begin(AVAudioFormat* heard);
};

struct BxAudioTapState;

class BxAudioTap {
public:
    BxAudioTap(AVAudioFormat* format, dispatch_queue_t queue, const BxAudioTapListener& listener);
    ~BxAudioTap();
    BxAudioTap(const BxAudioTap&) = delete;
    BxAudioTap& operator=(const BxAudioTap&) = delete;

    bool start();
    bool isRunning() const;

private:
    std::shared_ptr<BxAudioTapState> state;
};
