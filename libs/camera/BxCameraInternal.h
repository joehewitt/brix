#ifndef BX_CAMERA_INTERNAL_H
#define BX_CAMERA_INTERNAL_H

#import <AVFoundation/AVFoundation.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <stdint.h>
#include <unistd.h>

#include <atomic>
#include <memory>

inline bool
bxCameraOpenPipe(int ends[2]) {
    if (pipe(ends) != 0) {
        return false;
    }
    for (int index = 0; index < 2; ++index) {
        fcntl(ends[index], F_SETFD, FD_CLOEXEC);
        fcntl(ends[index], F_SETFL, fcntl(ends[index], F_GETFL) | O_NONBLOCK);
    }
    fcntl(ends[1], F_SETNOSIGPIPE, 1);
    return true;
}

struct BxCameraChangePipe {
    std::atomic<uint32_t> pending{0};
    std::atomic<bool> taken{false};
    int readEnd = -1;
    int writeEnd = -1;

    BxCameraChangePipe() {
        int ends[2];
        if (bxCameraOpenPipe(ends)) {
            readEnd = ends[0];
            writeEnd = ends[1];
        }
    }

    ~BxCameraChangePipe() {
        if (writeEnd >= 0) {
            close(writeEnd);
        }
        if (readEnd >= 0 && !taken.load(std::memory_order_acquire)) {
            close(readEnd);
        }
    }

    void notify(uint32_t bits) {
        if (pending.fetch_or(bits, std::memory_order_acq_rel) == 0 && writeEnd >= 0) {
            uint8_t signal = 1;
            ssize_t written = write(writeEnd, &signal, 1);
            (void)written;
        }
    }

    int32_t takeDescriptor() {
        if (readEnd < 0 || taken.exchange(true, std::memory_order_acq_rel)) {
            return -1;
        }
        return readEnd;
    }

    uint32_t takeChanges() {
        return pending.exchange(0, std::memory_order_acq_rel);
    }
};

struct BxCameraState;
struct BxCameraPhoto;

std::shared_ptr<BxCameraState> bxCameraOwner(void* handle);
BxCameraPhoto& bxCameraPhotoOf(BxCameraState& state);
void bxCameraPost(BxCameraState& state, int32_t kind, int32_t code);
dispatch_queue_t bxCameraSessionQueue(BxCameraState& state);
AVCaptureSession* bxCameraCaptureSession(BxCameraState& state);
AVCaptureDevice* bxCameraCaptureDevice(BxCameraState& state);
bool bxCameraIsSynthetic(BxCameraState& state);
bool bxCameraIsClosing(BxCameraState& state);
bool bxCameraIsFront(BxCameraState& state);
int32_t bxCameraStatus(BxCameraState& state);
int32_t bxCameraAngle(BxCameraState& state);

struct BxCameraDepth;

BxCameraDepth& bxCameraDepthOf(BxCameraState& state);
dispatch_queue_t bxCameraOutputQueue(BxCameraState& state);
AVCaptureVideoDataOutput* bxCameraVideoOutput(BxCameraState& state);
id<AVCaptureVideoDataOutputSampleBufferDelegate> bxCameraVideoDelegate(BxCameraState& state);
uint64_t bxCameraFrameSerial(BxCameraState& state);
int32_t bxCameraFrameWidth(BxCameraState& state);
int32_t bxCameraFrameHeight(BxCameraState& state);
double bxCameraCapability(BxCameraState& state, int32_t key);

std::shared_ptr<BxCameraPhoto> bxCameraPhotoCreate();
void bxCameraPhotoConfigure(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session, AVCaptureDevice* device);
void bxCameraPhotoTeardown(BxCameraState& state, AVCaptureSession* session);

#endif
