#pragma once

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <dispatch/dispatch.h>

#include <memory>

struct BxCameraRecorder;

std::shared_ptr<BxCameraRecorder> bxCameraRecorderCreate(dispatch_queue_t sessionQueue);
std::shared_ptr<BxCameraRecorder> bxCameraRecorderOf(void* session);

void bxCameraRecorderConfigure(
    BxCameraRecorder& recorder,
    AVCaptureSession* session,
    AVCaptureVideoDataOutput* viewfinder,
    AVCaptureDevice* device,
    int32_t stabilization
);
void bxCameraRecorderDetach(BxCameraRecorder& recorder);
void bxCameraRecorderFinish(BxCameraRecorder& recorder);
void bxCameraRecorderSetAngle(BxCameraRecorder& recorder, int32_t angle);
void bxCameraRecorderAppendVideo(BxCameraRecorder& recorder, CMSampleBufferRef sample);
void bxCameraRecorderNoteDropped(BxCameraRecorder& recorder);
void bxCameraRecorderAppendSynthetic(BxCameraRecorder& recorder, CVPixelBufferRef buffer, int64_t nanoseconds, int32_t angle);
