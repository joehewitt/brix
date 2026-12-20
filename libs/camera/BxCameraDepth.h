#pragma once

#import <AVFoundation/AVFoundation.h>

#include <stdint.h>

#include <memory>

struct BxCameraState;
struct BxCameraDepth;

std::shared_ptr<BxCameraDepth> bxCameraDepthCreate();
void bxCameraDepthConfigure(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session, AVCaptureDevice* device);
void bxCameraDepthTeardown(BxCameraState& state, AVCaptureSession* session);
void bxCameraDepthPublishSynthetic(BxCameraState& state, int64_t time);
