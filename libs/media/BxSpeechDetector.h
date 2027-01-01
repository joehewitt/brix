#pragma once

#import <AVFAudio/AVFAudio.h>

#include <stdint.h>

#include <functional>
#include <memory>
#include <string>

struct BxSpeechWindow {
    int64_t start;
    int64_t end;
    double score;
};

struct BxSpeechListener {
    std::function<void(const BxSpeechWindow& window)> heard;
    std::function<void(const std::string& message)> failed;
};

struct BxSpeechDetectorRequest {
    double sampleRate = 0;
    double window = 0;
    double hop = 0;
    bool scripted = false;
};

struct BxSpeechDetectorState;

class BxSpeechDetector {
public:
    BxSpeechDetector(const BxSpeechDetectorRequest& request, const BxSpeechListener& listener);
    ~BxSpeechDetector();
    BxSpeechDetector(const BxSpeechDetector&) = delete;
    BxSpeechDetector& operator=(const BxSpeechDetector&) = delete;

    void feed(AVAudioPCMBuffer* buffer, int64_t frame);
    void finish(const std::function<void()>& done);
    void drain();

private:
    std::shared_ptr<BxSpeechDetectorState> state;
};
