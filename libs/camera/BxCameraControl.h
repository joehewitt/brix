#pragma once

#import <AVFoundation/AVFoundation.h>

#include <memory>

struct BxCameraState;
struct BxCameraControl;

std::shared_ptr<BxCameraControl> bxCameraControlCreate();
BxCameraControl& bxCameraControlOf(BxCameraState& state);
void bxCameraControlConfigure(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session, AVCaptureDevice* device);
void bxCameraControlTeardown(BxCameraState& state, AVCaptureSession* session);
void bxCameraNoteZoom(BxCameraState& state, double factor);
void bxCameraNoteBias(BxCameraState& state, double bias);
