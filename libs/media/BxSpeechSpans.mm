#include "BxEvents/BxEventPipe.h"
#include "BxSpeechDetector.h"
#include "BxSpeechGate.h"
#include "include/BxSpeechSpans.h"

#import <AVFAudio/AVFAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <string.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <memory>
#include <string>
#include <vector>

static const double kBxSpeechSlice = 1.0;

struct BxSpeechSpan {
    int64_t start;
    int64_t end;
};

struct BxSpeechAnalysis {
    BxSpeechGateSettings settings;
    std::atomic<bool> cancelled;
    double rate = 1;
    int64_t length = 0;
    std::string gateError;
    std::string fileError;
    std::string detectorError;
    std::vector<BxSpeechSpan> spans;
    std::vector<BxSpeechWindow> windows;

    BxSpeechAnalysis() : cancelled(false) {}
};

struct BxSpeechAnalysisHandle {
    std::shared_ptr<BxSpeechAnalysis> analysis;
};

static BxSpeechAnalysis&
analysisOf(void* pointer) {
    return *static_cast<BxSpeechAnalysisHandle*>(pointer)->analysis;
}

static void
apply(BxSpeechAnalysis& analysis, const BxSpeechGateAction& action) {
    if (action.move == kBxSpeechGateOpen) {
        analysis.spans.push_back(BxSpeechSpan{action.frame, action.frame});
    } else if (action.move == kBxSpeechGateClose) {
        analysis.spans.back().end = action.frame;
        if (!action.kept) {
            analysis.spans.pop_back();
        }
    }
}

static void
analyze(BxSpeechAnalysis& analysis, AVAudioFile* file, bool scripted) {
    double rate = file.processingFormat.sampleRate;
    analysis.rate = rate;
    BxSpeechGate gate(analysis.settings, rate);
    BxSpeechGate* open = &gate;
    BxSpeechAnalysis* found = &analysis;

    BxSpeechDetectorRequest request;
    request.sampleRate = rate;
    request.window = analysis.settings.window;
    request.hop = analysis.settings.hop;
    request.scripted = scripted;
    BxSpeechListener listener;
    listener.heard = [=](const BxSpeechWindow& window) {
        found->windows.push_back(window);
        apply(*found, open->hear(window.start, window.end, window.score));
    };
    listener.failed = [=](const std::string& message) {
        found->detectorError = message;
        apply(*found, open->failOpen(true, found->length));
    };

    BxSpeechDetector detector(request, listener);
    AVAudioFrameCount slice = static_cast<AVAudioFrameCount>(rate * kBxSpeechSlice);
    while (!analysis.cancelled && file.framePosition < file.length) {
        @autoreleasepool {
            NSError* error = nil;
            AVAudioPCMBuffer* buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:slice];
            bool read = [file readIntoBuffer:buffer error:&error];
            if (!read || buffer.frameLength == 0) {
                bool endsEarly = !error || error.code == kAudioFileEndOfFileError;
                analysis.fileError = endsEarly ? "The sound ends early" : error.localizedDescription.UTF8String;
                break;
            }
            detector.feed(buffer, analysis.length);
            detector.drain();
            analysis.length += buffer.frameLength;
        }
    }
    detector.finish([] {});
    detector.drain();
    apply(analysis, gate.finish(analysis.length));
}

static void
readFile(BxSpeechAnalysis& analysis, const std::string& path, bool scripted) {
    if (!analysis.gateError.empty()) {
        return;
    }
    if (access(path.c_str(), R_OK) != 0) {
        analysis.fileError = strerror(errno);
        return;
    }
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:path.c_str() isDirectory:NO relativeToURL:nil];
    AVAudioFile* file = [[AVAudioFile alloc] initForReading:url error:nil];
    if (!file) {
        analysis.fileError = "It holds no sound in a known format";
        return;
    }
    analyze(analysis, file, scripted);
}

extern "C" void*
brixSpeechSpansCreate(
    double lead,
    double hang,
    double window,
    double hop,
    double onset,
    double sureOnset,
    double release
) {
    BxSpeechAnalysisHandle* handle = new BxSpeechAnalysisHandle();
    handle->analysis = std::make_shared<BxSpeechAnalysis>();
    BxSpeechGateSettings& settings = handle->analysis->settings;
    settings.lead = lead;
    settings.hang = hang;
    settings.window = window;
    settings.hop = hop;
    settings.onset = onset;
    settings.sureOnset = sureOnset;
    settings.release = release;
    handle->analysis->gateError = bxSpeechGateObjection(settings) ?: "";
    return handle;
}

extern "C" void
brixSpeechSpansRelease(void* pointer) {
    analysisOf(pointer).cancelled = true;
    delete static_cast<BxSpeechAnalysisHandle*>(pointer);
}

extern "C" int32_t
brixSpeechSpansRead(void* pointer, const char* path, bool scripted) {
    int ends[2];
    if (!bxOpenEventPipe(ends)) {
        return -1;
    }
    int done = ends[1];
    std::shared_ptr<BxSpeechAnalysis> analysis = static_cast<BxSpeechAnalysisHandle*>(pointer)->analysis;
    std::string location = path;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            readFile(*analysis, location, scripted);
        }
        uint8_t value = 1;
        ssize_t written = write(done, &value, 1);
        (void)written;
        close(done);
    });
    return ends[0];
}

extern "C" const char*
brixSpeechSpansGetGateError(void* pointer) {
    return analysisOf(pointer).gateError.c_str();
}

extern "C" const char*
brixSpeechSpansGetFileError(void* pointer) {
    return analysisOf(pointer).fileError.c_str();
}

extern "C" const char*
brixSpeechSpansGetDetectorError(void* pointer) {
    return analysisOf(pointer).detectorError.c_str();
}

extern "C" double
brixSpeechSpansGetDuration(void* pointer) {
    BxSpeechAnalysis& analysis = analysisOf(pointer);
    return analysis.length / analysis.rate;
}

extern "C" int32_t
brixSpeechSpansGetSpanCount(void* pointer) {
    return static_cast<int32_t>(analysisOf(pointer).spans.size());
}

extern "C" double
brixSpeechSpansGetSpanStart(void* pointer, int32_t index) {
    BxSpeechAnalysis& analysis = analysisOf(pointer);
    return analysis.spans[index].start / analysis.rate;
}

extern "C" double
brixSpeechSpansGetSpanEnd(void* pointer, int32_t index) {
    BxSpeechAnalysis& analysis = analysisOf(pointer);
    return analysis.spans[index].end / analysis.rate;
}

extern "C" int32_t
brixSpeechSpansGetWindowCount(void* pointer) {
    return static_cast<int32_t>(analysisOf(pointer).windows.size());
}

extern "C" double
brixSpeechSpansGetWindowStart(void* pointer, int32_t index) {
    BxSpeechAnalysis& analysis = analysisOf(pointer);
    return analysis.windows[index].start / analysis.rate;
}

extern "C" double
brixSpeechSpansGetWindowEnd(void* pointer, int32_t index) {
    BxSpeechAnalysis& analysis = analysisOf(pointer);
    return analysis.windows[index].end / analysis.rate;
}

extern "C" double
brixSpeechSpansGetWindowScore(void* pointer, int32_t index) {
    return analysisOf(pointer).windows[index].score;
}
