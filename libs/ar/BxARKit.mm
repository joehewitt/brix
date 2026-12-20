#include "include/BxAR.h"
#include "BxARInternal.h"

#include <TargetConditionals.h>

#if TARGET_OS_IPHONE
#import <ARKit/ARKit.h>
#import <Metal/Metal.h>

#include <algorithm>

@interface BxARKitBackend : NSObject <ARSessionDelegate> {
@public
    std::weak_ptr<BxARState> state;
    std::map<std::string, uint64_t> versions;
}
@property(nonatomic, strong) ARSession* session;
@end

static void
copyTransform(simd_float4x4 matrix, double* values) {
    for (int column = 0; column < 4; ++column) {
        for (int row = 0; row < 4; ++row) {
            values[column * 4 + row] = matrix.columns[column][row];
        }
    }
}

static int32_t
trackingOf(ARTrackingState tracking) {
    switch (tracking) {
        case ARTrackingStateNormal:
            return kBxARTrackingNormal;
        case ARTrackingStateLimited:
            return kBxARTrackingLimited;
        default:
            return kBxARTrackingNotAvailable;
    }
}

static int32_t
reasonOf(ARTrackingStateReason reason) {
    switch (reason) {
        case ARTrackingStateReasonInitializing:
            return kBxARTrackingReasonInitializing;
        case ARTrackingStateReasonExcessiveMotion:
            return kBxARTrackingReasonExcessiveMotion;
        case ARTrackingStateReasonInsufficientFeatures:
            return kBxARTrackingReasonInsufficientFeatures;
        case ARTrackingStateReasonRelocalizing:
            return kBxARTrackingReasonRelocalizing;
        default:
            return kBxARTrackingReasonNone;
    }
}

static int32_t
errorOf(NSError* error) {
    if (![error.domain isEqualToString:ARErrorDomain]) {
        return kBxARErrorRuntime;
    }
    switch (error.code) {
        case ARErrorCodeUnsupportedConfiguration:
            return kBxARErrorUnsupported;
        case ARErrorCodeCameraUnauthorized:
            return kBxARErrorAccessDenied;
        case ARErrorCodeSensorUnavailable:
        case ARErrorCodeSensorFailed:
            return kBxARErrorSensor;
        default:
            return kBxARErrorRuntime;
    }
}

static void
copySource(ARGeometrySource* source, std::vector<float>& into) {
    if (!source || source.componentsPerVector < 3) {
        return;
    }
    const uint8_t* base = static_cast<const uint8_t*>(source.buffer.contents) + source.offset;
    into.resize(static_cast<size_t>(source.count) * 3);
    for (NSInteger index = 0; base && index < source.count; ++index) {
        const float* vector = reinterpret_cast<const float*>(base + index * source.stride);
        std::copy(vector, vector + 3, into.begin() + index * 3);
    }
}

static std::shared_ptr<const BxARMesh>
meshOf(ARMeshAnchor* anchor, uint64_t version) {
    std::shared_ptr<BxARMesh> mesh = std::make_shared<BxARMesh>();
    mesh->id = std::string(anchor.identifier.UUIDString.UTF8String ?: "");
    mesh->version = version;
    copyTransform(anchor.transform, mesh->transform);
    ARMeshGeometry* geometry = anchor.geometry;
    copySource(geometry.vertices, mesh->vertices);
    copySource(geometry.normals, mesh->normals);
    ARGeometryElement* faces = geometry.faces;
    const uint8_t* indices = static_cast<const uint8_t*>(faces.buffer.contents);
    NSInteger perFace = faces.indexCountPerPrimitive;
    if (indices && perFace == 3) {
        mesh->faces.resize(static_cast<size_t>(faces.count) * 3);
        for (NSInteger index = 0; index < faces.count * 3; ++index) {
            const uint8_t* at = indices + index * faces.bytesPerIndex;
            uint32_t value = faces.bytesPerIndex == 2 ? *reinterpret_cast<const uint16_t*>(at) : *reinterpret_cast<const uint32_t*>(at);
            mesh->faces[static_cast<size_t>(index)] = value;
        }
    }
    ARGeometrySource* classification = geometry.classification;
    if (classification) {
        const uint8_t* base = static_cast<const uint8_t*>(classification.buffer.contents) + classification.offset;
        mesh->classes.resize(static_cast<size_t>(classification.count));
        for (NSInteger index = 0; base && index < classification.count; ++index) {
            uint8_t kind = base[index * classification.stride];
            mesh->classes[static_cast<size_t>(index)] = kind <= kBxARMeshClassDoor ? kind : kBxARMeshClassNone;
        }
    }
    return mesh;
}

@implementation BxARKitBackend

- (void)session:(ARSession*)session didUpdateFrame:(ARFrame*)frame {
    std::shared_ptr<BxARState> owner = state.lock();
    if (!owner || owner->closing.load(std::memory_order_acquire)) {
        return;
    }
    ARCamera* camera = frame.camera;
    BxARPicture picture;
    picture.image = frame.capturedImage;
    picture.time = static_cast<int64_t>(frame.timestamp * 1e9);
    picture.angle = owner->angle.load(std::memory_order_acquire);
    copyTransform(camera.transform, picture.pose);
    simd_float3x3 intrinsics = camera.intrinsics;
    for (int row = 0; row < 3; ++row) {
        for (int column = 0; column < 3; ++column) {
            picture.intrinsics[row * 3 + column] = intrinsics.columns[column][row];
        }
    }
    picture.width = camera.imageResolution.width;
    picture.height = camera.imageResolution.height;
    picture.tracking = trackingOf(camera.trackingState);
    picture.reason = reasonOf(camera.trackingStateReason);
    ARDepthData* depth = frame.smoothedSceneDepth ?: frame.sceneDepth;
    if (depth) {
        picture.depth = depth.depthMap;
        picture.confidence = depth.confidenceMap;
        picture.smoothed = depth == frame.smoothedSceneDepth;
    }
    bxARPublish(*owner, picture);
    if (owner->status.load(std::memory_order_acquire) == kBxARStatusStarting) {
        bxARSetStatus(*owner, kBxARStatusRunning);
    }
}

- (void)keepAnchors:(NSArray<ARAnchor*>*)anchors {
    std::shared_ptr<BxARState> owner = state.lock();
    if (!owner) {
        return;
    }
    for (ARAnchor* anchor in anchors) {
        if (![anchor isKindOfClass:ARMeshAnchor.class]) {
            continue;
        }
        std::string identifier(anchor.identifier.UUIDString.UTF8String ?: "");
        uint64_t version = ++versions[identifier];
        bxARPutMesh(*owner, meshOf(static_cast<ARMeshAnchor*>(anchor), version));
    }
}

- (void)session:(ARSession*)session didAddAnchors:(NSArray<ARAnchor*>*)anchors {
    [self keepAnchors:anchors];
}

- (void)session:(ARSession*)session didUpdateAnchors:(NSArray<ARAnchor*>*)anchors {
    [self keepAnchors:anchors];
}

- (void)session:(ARSession*)session didRemoveAnchors:(NSArray<ARAnchor*>*)anchors {
    std::shared_ptr<BxARState> owner = state.lock();
    if (!owner) {
        return;
    }
    for (ARAnchor* anchor in anchors) {
        std::string identifier(anchor.identifier.UUIDString.UTF8String ?: "");
        versions.erase(identifier);
        bxARRemoveMesh(*owner, identifier);
    }
}

- (void)session:(ARSession*)session didFailWithError:(NSError*)error {
    std::shared_ptr<BxARState> owner = state.lock();
    if (owner) {
        bxARFail(*owner, errorOf(error), error.localizedDescription);
    }
}

- (void)session:(ARSession*)session cameraDidChangeTrackingState:(ARCamera*)camera {
    std::shared_ptr<BxARState> owner = state.lock();
    if (owner) {
        bxARSetTracking(*owner, trackingOf(camera.trackingState), reasonOf(camera.trackingStateReason));
    }
}

- (void)sessionWasInterrupted:(ARSession*)session {
    std::shared_ptr<BxARState> owner = state.lock();
    if (owner) {
        bxARPost(*owner, kBxAREventInterrupted, 0);
        bxARSetStatus(*owner, kBxARStatusInterrupted);
    }
}

- (void)sessionInterruptionEnded:(ARSession*)session {
    std::shared_ptr<BxARState> owner = state.lock();
    if (owner) {
        bxARPost(*owner, kBxAREventResumed, 0);
        bxARSetStatus(*owner, kBxARStatusRunning);
    }
}

@end

int32_t
bxARKitSupport() {
    if (!ARWorldTrackingConfiguration.isSupported) {
        return 0;
    }
    int32_t support = kBxARSupportsWorldTracking;
    if ([ARWorldTrackingConfiguration supportsFrameSemantics:ARFrameSemanticSceneDepth]) {
        support |= kBxARSupportsSceneDepth;
    }
    if ([ARWorldTrackingConfiguration supportsFrameSemantics:ARFrameSemanticSmoothedSceneDepth]) {
        support |= kBxARSupportsSmoothedDepth;
    }
    if ([ARWorldTrackingConfiguration supportsSceneReconstruction:ARSceneReconstructionMesh]) {
        support |= kBxARSupportsSceneMesh;
    }
    if ([ARWorldTrackingConfiguration supportsSceneReconstruction:ARSceneReconstructionMeshWithClassification]) {
        support |= kBxARSupportsMeshClassification;
    }
    return support;
}

void
bxARKitRun(const std::shared_ptr<BxARState>& owner, const BxARConfig& config, bool reset) {
    BxARState& state = *owner;
    BxARKitBackend* backend = state.backend;
    if (!backend) {
        backend = [BxARKitBackend new];
        backend->state = owner;
        backend.session = [ARSession new];
        backend.session.delegate = backend;
        backend.session.delegateQueue = state.frameQueue;
        state.backend = backend;
    }
    ARWorldTrackingConfiguration* configuration = [ARWorldTrackingConfiguration new];
    ARFrameSemantics semantics = ARFrameSemanticNone;
    if (config.depth == kBxARDepthSmoothed && [ARWorldTrackingConfiguration supportsFrameSemantics:ARFrameSemanticSmoothedSceneDepth]) {
        semantics |= ARFrameSemanticSmoothedSceneDepth;
    } else if (config.depth != kBxARDepthNone && [ARWorldTrackingConfiguration supportsFrameSemantics:ARFrameSemanticSceneDepth]) {
        semantics |= ARFrameSemanticSceneDepth;
    }
    configuration.frameSemantics = semantics;
    if (config.mesh) {
        if (config.classification &&
                [ARWorldTrackingConfiguration supportsSceneReconstruction:ARSceneReconstructionMeshWithClassification]) {
            configuration.sceneReconstruction = ARSceneReconstructionMeshWithClassification;
        } else if ([ARWorldTrackingConfiguration supportsSceneReconstruction:ARSceneReconstructionMesh]) {
            configuration.sceneReconstruction = ARSceneReconstructionMesh;
        }
    }
    ARSessionRunOptions options = reset ? (ARSessionRunOptionResetTracking | ARSessionRunOptionRemoveExistingAnchors) : 0;
    [backend.session runWithConfiguration:configuration options:options];
    if (!config.mesh) {
        bxARClearMeshes(state);
    }
}

void
bxARKitPause(BxARState& state) {
    BxARKitBackend* backend = state.backend;
    [backend.session pause];
}

void
bxARKitRelease(BxARState& state) {
    BxARKitBackend* backend = state.backend;
    [backend.session pause];
    backend.session.delegate = nil;
    state.backend = nil;
}

#else

int32_t
bxARKitSupport() {
    return 0;
}

void
bxARKitRun(const std::shared_ptr<BxARState>& owner, const BxARConfig& config, bool reset) {
    (void)config;
    (void)reset;
    bxARFail(*owner, kBxARErrorUnsupported, @"World tracking is not available on this platform");
}

void
bxARKitPause(BxARState& state) {
    (void)state;
}

void
bxARKitRelease(BxARState& state) {
    (void)state;
}

#endif
