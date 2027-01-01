#ifndef BX_SPEECH_SPANS_H
#define BX_SPEECH_SPANS_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

extern "C" void* brixSpeechSpansCreate(
    double lead,
    double hang,
    double window,
    double hop,
    double onset,
    double sureOnset,
    double release
);
extern "C" void brixSpeechSpansRelease(void* analysis);
extern "C" int32_t brixSpeechSpansRead(void* analysis, const char* path, bool scripted);

extern "C" BRIX_WITHOUT_GC const char* brixSpeechSpansGetGateError(void* analysis);
extern "C" BRIX_WITHOUT_GC const char* brixSpeechSpansGetFileError(void* analysis);
extern "C" BRIX_WITHOUT_GC const char* brixSpeechSpansGetDetectorError(void* analysis);
extern "C" BRIX_WITHOUT_GC double brixSpeechSpansGetDuration(void* analysis);
extern "C" BRIX_WITHOUT_GC int32_t brixSpeechSpansGetSpanCount(void* analysis);
extern "C" BRIX_WITHOUT_GC double brixSpeechSpansGetSpanStart(void* analysis, int32_t index);
extern "C" BRIX_WITHOUT_GC double brixSpeechSpansGetSpanEnd(void* analysis, int32_t index);
extern "C" BRIX_WITHOUT_GC int32_t brixSpeechSpansGetWindowCount(void* analysis);
extern "C" BRIX_WITHOUT_GC double brixSpeechSpansGetWindowStart(void* analysis, int32_t index);
extern "C" BRIX_WITHOUT_GC double brixSpeechSpansGetWindowEnd(void* analysis, int32_t index);
extern "C" BRIX_WITHOUT_GC double brixSpeechSpansGetWindowScore(void* analysis, int32_t index);

#endif
