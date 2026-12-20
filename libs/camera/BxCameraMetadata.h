#pragma once

#import <AVFoundation/AVFoundation.h>
#include <stdint.h>

#include <memory>

struct BxCameraState;
struct BxCameraMetadata;

std::shared_ptr<BxCameraMetadata> bxCameraMetadataCreate();
BxCameraMetadata& bxCameraMetadataOf(BxCameraState& state);
void bxCameraMetadataConfigure(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session);
void bxCameraMetadataTeardown(BxCameraState& state, AVCaptureSession* session);
void bxCameraMetadataSynthetic(
    BxCameraState& state,
    double seconds,
    uint64_t tick,
    double zoom,
    int32_t width,
    int32_t height,
    int32_t angle,
    bool mirrored
);
