#pragma once

#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#include <dispatch/dispatch.h>
#include <os/lock.h>
#include <stdint.h>

#include <atomic>
#include <deque>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

struct BxAREvent {
    int32_t kind = 0;
    int32_t code = 0;
    std::string message;
};

struct BxARConfig {
    int32_t depth = 0;
    bool mesh = false;
    bool classification = false;
};

struct BxARFrameSlot {
    void* frame = nullptr;
    void* calibration = nullptr;
    uint64_t serial = 0;
    int64_t time = 0;
    int32_t angle = 0;
    int32_t tracking = 0;
    int32_t reason = 0;
    double pose[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
};

struct BxARMesh {
    std::string id;
    uint64_t version = 0;
    double transform[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    std::vector<float> vertices;
    std::vector<float> normals;
    std::vector<uint32_t> faces;
    std::vector<uint8_t> classes;
};

struct BxARPicture {
    CVPixelBufferRef image = nullptr;
    int64_t time = 0;
    double pose[16];
    double intrinsics[9];
    double width = 0;
    double height = 0;
    int32_t angle = 0;
    int32_t tracking = 0;
    int32_t reason = 0;
    CVPixelBufferRef depth = nullptr;
    CVPixelBufferRef confidence = nullptr;
    bool smoothed = false;
};

struct BxARState {
    std::atomic<int32_t> status{0};
    std::atomic<int32_t> tracking{0};
    std::atomic<int32_t> reason{0};
    std::atomic<int32_t> angle{0};
    std::atomic<int32_t> width{0};
    std::atomic<int32_t> height{0};
    std::atomic<bool> synthetic{false};
    std::atomic<bool> closing{false};
    std::atomic<uint64_t> published{0};
    std::atomic<uint64_t> dropped{0};
    std::atomic<uint64_t> depthPublished{0};
    std::atomic<uint64_t> meshSerial{0};

    os_unfair_lock slotLock = OS_UNFAIR_LOCK_INIT;
    BxARFrameSlot slot;
    void* depth = nullptr;

    std::mutex eventLock;
    std::deque<BxAREvent> events;
    int eventWrite = -1;

    std::mutex configLock;
    BxARConfig config;

    std::mutex meshLock;
    std::map<std::string, std::shared_ptr<const BxARMesh>> meshes;

    dispatch_queue_t sessionQueue = nil;
    dispatch_queue_t frameQueue = nil;
    bool wantsRunning = false;

    void* calibration = nullptr;
    CVPixelBufferPoolRef copyPool = nullptr;

    dispatch_source_t timer = nil;
    CVPixelBufferPoolRef videoPool = nullptr;
    CVPixelBufferPoolRef depthPool = nullptr;
    CVPixelBufferPoolRef confidencePool = nullptr;
    int64_t started = 0;
    bool meshPublished = false;

    id backend = nil;
    __weak CALayer* layer = nil;

    ~BxARState();
};

BxARConfig bxARConfigOf(BxARState& state);
int64_t bxARHostNanos();
void bxARPost(BxARState& state, int32_t kind, int32_t code);
void bxARSetStatus(BxARState& state, int32_t status);
void bxARFail(BxARState& state, int32_t code, NSString* message);
void bxARSetTracking(BxARState& state, int32_t tracking, int32_t reason);
void bxARPublish(BxARState& state, const BxARPicture& picture);
void bxARPutMesh(BxARState& state, const std::shared_ptr<const BxARMesh>& mesh);
void bxARRemoveMesh(BxARState& state, const std::string& identifier);
void bxARClearMeshes(BxARState& state);

int32_t bxARKitSupport();
void bxARKitRun(const std::shared_ptr<BxARState>& owner, const BxARConfig& config, bool reset);
void bxARKitPause(BxARState& state);
void bxARKitRelease(BxARState& state);
