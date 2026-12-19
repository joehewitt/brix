/*
; benchmark.meta description: Hand-written Objective-C++ Metal baseline that rewrites a float4x4 per-instance buffer for 100k boxes across 240 orbiting frames.
; benchmark.meta timing: recommended
; benchmark.meta profiles: timing
*/

#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceRef.h>
#import <Metal/Metal.h>

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <simd/simd.h>
#include <vector>

namespace {

struct PackedVec3 {
    float x;
    float y;
    float z;
};

struct PackedVec2 {
    float x;
    float y;
};

struct Quat {
    float x;
    float y;
    float z;
    float w;
};

struct FrameUniforms {
    simd_float4x4 viewProjection;
    simd_float4 cameraPosition;
    simd_float4 lightDirection;
    simd_float4 lightColorIntensity;
    simd_float4 ambientColorIntensity;
};

struct DrawUniforms {
    simd_float4 baseColor;
    simd_float2 materialParams;
    uint32_t pad0;
    uint32_t pad1;
};

static const char* kShaderSource = R"(
#include <metal_stdlib>
using namespace metal;

struct FrameUniforms {
    float4x4 viewProjection;
    float4 cameraPosition;
    float4 lightDirection;
    float4 lightColorIntensity;
    float4 ambientColorIntensity;
};

struct DrawUniforms {
    float4 baseColor;
    float2 materialParams;
    uint pad0;
    uint pad1;
};

struct VertexOut {
    float4 clipPosition [[position]];
    float3 worldPosition;
    float3 worldNormal;
    float2 uv;
    float4 baseColor;
    float2 materialParams;
};

vertex VertexOut g3d_vertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    device const packed_float3* positions [[buffer(0)]],
    device const packed_float3* normals [[buffer(1)]],
    device const float2* uvs [[buffer(2)]],
    constant FrameUniforms& frame [[buffer(3)]],
    constant DrawUniforms& draw [[buffer(4)]],
    device const float4x4* models [[buffer(5)]],
    device const packed_float3* tints [[buffer(6)]]
) {
    float4x4 model = models[iid];
    float3 localPos = float3(positions[vid]);
    float3 localNormal = float3(normals[vid]);
    float4 worldPos = model * float4(localPos, 1.0f);
    float3 worldNormal = normalize((model * float4(localNormal, 0.0f)).xyz);
    VertexOut out;
    out.clipPosition = frame.viewProjection * worldPos;
    out.worldPosition = worldPos.xyz;
    out.worldNormal = worldNormal;
    out.uv = uvs[vid];
    out.baseColor = float4(draw.baseColor.rgb * float3(tints[iid]), draw.baseColor.a);
    out.materialParams = draw.materialParams;
    return out;
}

static inline float3 aces_tonemap(float3 x) {
    float3 a = x * (2.51f * x + 0.03f);
    float3 b = x * (2.43f * x + 0.59f) + 0.14f;
    return clamp(a / b, 0.0f, 1.0f);
}

static inline float linear_to_srgb_channel(float c) {
    c = clamp(c, 0.0f, 1.0f);
    return c <= 0.0031308f ? c * 12.92f : 1.055f * pow(c, 1.0f / 2.4f) - 0.055f;
}

static inline float3 linear_to_srgb(float3 c) {
    return float3(linear_to_srgb_channel(c.x), linear_to_srgb_channel(c.y), linear_to_srgb_channel(c.z));
}

fragment float4 g3d_fragment(
    VertexOut in [[stage_in]],
    constant FrameUniforms& frame [[buffer(3)]]
) {
    float3 N = normalize(in.worldNormal);
    float3 V = normalize(frame.cameraPosition.xyz - in.worldPosition);
    float3 L = normalize(-frame.lightDirection.xyz);
    float3 H = normalize(V + L);

    float3 albedo = in.baseColor.rgb;
    float roughness = clamp(in.materialParams.x, 0.04f, 1.0f);
    float metalness = clamp(in.materialParams.y, 0.0f, 1.0f);
    float alpha = roughness * roughness;
    float alpha2 = alpha * alpha;

    float NdotL = max(dot(N, L), 0.0f);
    float NdotV = max(dot(N, V), 0.001f);
    float NdotH = max(dot(N, H), 0.0f);
    float HdotV = max(dot(H, V), 0.0f);

    float denom = NdotH * NdotH * (alpha2 - 1.0f) + 1.0f;
    float D = alpha2 / (M_PI_F * denom * denom + 1e-6f);

    float k = (roughness + 1.0f) * (roughness + 1.0f) * 0.125f;
    float gv = NdotV / (NdotV * (1.0f - k) + k);
    float gl = NdotL / (NdotL * (1.0f - k) + k);
    float G = gv * gl;

    float3 F0 = mix(float3(0.04f), albedo, metalness);
    float fresnelTerm = pow(1.0f - HdotV, 5.0f);
    float3 F = F0 + (1.0f - F0) * fresnelTerm;

    float3 specular = (D * G * F) / (4.0f * NdotV * NdotL + 1e-4f);
    float3 kD = (1.0f - F) * (1.0f - metalness);
    float3 diffuse = kD * albedo / M_PI_F;

    float3 lightRadiance = frame.lightColorIntensity.rgb * frame.lightColorIntensity.w;
    float3 direct = (diffuse + specular) * lightRadiance * NdotL;

    float hemi = clamp(N.z * 0.5f + 0.5f, 0.0f, 1.0f);
    float3 skyColor = frame.ambientColorIntensity.rgb;
    float3 groundColor = skyColor * float3(0.32f, 0.30f, 0.28f);
    float3 ambientDiffuse = mix(groundColor, skyColor, hemi) * (1.0f - metalness) * albedo * frame.ambientColorIntensity.w;

    float3 R = reflect(-V, N);
    float rHemi = smoothstep(-0.25f, 0.65f, R.z);
    float3 envColor = mix(groundColor * 0.8f, skyColor * 1.35f, rHemi);
    float3 envFresnel = F0 + (max(float3(1.0f - roughness), F0) - F0) * pow(1.0f - NdotV, 5.0f);
    float3 ambientSpec = envColor * envFresnel * frame.ambientColorIntensity.w * (1.0f - roughness * 0.65f);

    float3 linearColor = direct + ambientDiffuse + ambientSpec;
    float3 mapped = aces_tonemap(linearColor);
    float3 srgb = linear_to_srgb(mapped);
    return float4(srgb, 1.0f);
}
)";

static Quat quatNormalized(Quat q) {
    float len = std::sqrt(std::fma(q.x, q.x, std::fma(q.y, q.y, std::fma(q.z, q.z, q.w * q.w))));
    if (len <= 0.0f) {
        return {0.0f, 0.0f, 0.0f, 1.0f};
    }
    float inv = 1.0f / len;
    return {q.x * inv, q.y * inv, q.z * inv, q.w * inv};
}

static simd_float4x4 perspectiveMatrix(float fovYRad, float aspect, float nearZ, float farZ) {
    float ys = 1.0f / std::tan(fovYRad * 0.5f);
    float xs = ys / aspect;
    float zs = farZ / (nearZ - farZ);
    simd_float4x4 m;
    m.columns[0] = simd_make_float4(xs, 0.0f, 0.0f, 0.0f);
    m.columns[1] = simd_make_float4(0.0f, ys, 0.0f, 0.0f);
    m.columns[2] = simd_make_float4(0.0f, 0.0f, zs, -1.0f);
    m.columns[3] = simd_make_float4(0.0f, 0.0f, zs * nearZ, 0.0f);
    return m;
}

static simd_float4x4 lookAtMatrix(simd_float3 eye, simd_float3 target) {
    simd_float3 up = simd_make_float3(0.0f, 0.0f, 1.0f);
    simd_float3 forward = simd_normalize(target - eye);
    simd_float3 right = simd_normalize(simd_cross(forward, up));
    simd_float3 camUp = simd_cross(right, forward);
    simd_float3 back = -forward;
    simd_float4x4 m;
    m.columns[0] = simd_make_float4(right.x, camUp.x, back.x, 0.0f);
    m.columns[1] = simd_make_float4(right.y, camUp.y, back.y, 0.0f);
    m.columns[2] = simd_make_float4(right.z, camUp.z, back.z, 0.0f);
    m.columns[3] = simd_make_float4(-simd_dot(right, eye), -simd_dot(camUp, eye), -simd_dot(back, eye), 1.0f);
    return m;
}

static void buildBoxMesh(
    float halfExtent,
    std::vector<PackedVec3>& positions,
    std::vector<PackedVec3>& normals,
    std::vector<PackedVec2>& uvs,
    std::vector<uint32_t>& indices
) {
    const float h = halfExtent;
    auto addFace = [&](PackedVec3 a, PackedVec3 b, PackedVec3 c, PackedVec3 d, PackedVec3 n) {
        uint32_t base = static_cast<uint32_t>(positions.size());
        positions.push_back(a);
        positions.push_back(b);
        positions.push_back(c);
        positions.push_back(d);
        normals.push_back(n);
        normals.push_back(n);
        normals.push_back(n);
        normals.push_back(n);
        uvs.push_back({0.0f, 0.0f});
        uvs.push_back({1.0f, 0.0f});
        uvs.push_back({1.0f, 1.0f});
        uvs.push_back({0.0f, 1.0f});
        indices.push_back(base + 0);
        indices.push_back(base + 1);
        indices.push_back(base + 2);
        indices.push_back(base + 0);
        indices.push_back(base + 2);
        indices.push_back(base + 3);
    };
    addFace({-h, -h, h}, {h, -h, h}, {h, h, h}, {-h, h, h}, {0.0f, 0.0f, 1.0f});
    addFace({-h, h, -h}, {h, h, -h}, {h, -h, -h}, {-h, -h, -h}, {0.0f, 0.0f, -1.0f});
    addFace({-h, -h, -h}, {h, -h, -h}, {h, -h, h}, {-h, -h, h}, {0.0f, -1.0f, 0.0f});
    addFace({h, h, -h}, {-h, h, -h}, {-h, h, h}, {h, h, h}, {0.0f, 1.0f, 0.0f});
    addFace({h, -h, -h}, {h, h, -h}, {h, h, h}, {h, -h, h}, {1.0f, 0.0f, 0.0f});
    addFace({-h, h, -h}, {-h, -h, -h}, {-h, -h, h}, {-h, h, h}, {-1.0f, 0.0f, 0.0f});
}

__attribute__((noinline))
static void rewriteInstanceMatrices(
    simd_float4x4* __restrict dst,
    const PackedVec3* __restrict positions,
    const Quat* __restrict rotations,
    const float* __restrict scales,
    size_t count
) {
    for (size_t i = 0; i < count; ++i) {
        const Quat q = rotations[i];
        const float s = scales[i];
        const float twoS = 2.0f * s;
        const float xx = q.x * q.x;
        const float yy = q.y * q.y;
        const float zz = q.z * q.z;
        const float xy = q.x * q.y;
        const float xz = q.x * q.z;
        const float yz = q.y * q.z;
        const float wx = q.w * q.x;
        const float wy = q.w * q.y;
        const float wz = q.w * q.z;
        const PackedVec3 p = positions[i];
        simd_float4x4 m;
        m.columns[0] = simd_make_float4((1.0f - 2.0f * (yy + zz)) * s, (xy + wz) * twoS, (xz - wy) * twoS, 0.0f);
        m.columns[1] = simd_make_float4((xy - wz) * twoS, (1.0f - 2.0f * (xx + zz)) * s, (yz + wx) * twoS, 0.0f);
        m.columns[2] = simd_make_float4((xz + wy) * twoS, (yz - wx) * twoS, (1.0f - 2.0f * (xx + yy)) * s, 0.0f);
        m.columns[3] = simd_make_float4(p.x, p.y, p.z, 1.0f);
        dst[i] = m;
    }
}

}

int main(void) {
    @autoreleasepool {
        const size_t count = 100000;
        const size_t frames = 240;
        const uint32_t width = 256;
        const uint32_t height = 256;

        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            return 1;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (!queue) {
            return 1;
        }

        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:[NSString stringWithUTF8String:kShaderSource]
                                                      options:nil
                                                        error:&error];
        if (!library) {
            return 1;
        }
        MTLRenderPipelineDescriptor* pipeDesc = [[MTLRenderPipelineDescriptor alloc] init];
        pipeDesc.vertexFunction = [library newFunctionWithName:@"g3d_vertex"];
        pipeDesc.fragmentFunction = [library newFunctionWithName:@"g3d_fragment"];
        pipeDesc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        pipeDesc.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:pipeDesc error:&error];
        if (!pipeline) {
            return 1;
        }

        MTLDepthStencilDescriptor* depthDesc = [[MTLDepthStencilDescriptor alloc] init];
        depthDesc.depthWriteEnabled = YES;
        depthDesc.depthCompareFunction = MTLCompareFunctionLess;
        id<MTLDepthStencilState> depthStencil = [device newDepthStencilStateWithDescriptor:depthDesc];

        NSDictionary* surfaceProps = @{
            (id)kIOSurfaceWidth: @(width),
            (id)kIOSurfaceHeight: @(height),
            (id)kIOSurfaceBytesPerElement: @(4),
            (id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'),
        };
        IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)surfaceProps);
        if (!surface) {
            return 1;
        }

        MTLTextureDescriptor* colorDesc = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                         width:width
                                        height:height
                                     mipmapped:NO];
        colorDesc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        colorDesc.storageMode = MTLStorageModeShared;
        id<MTLTexture> colorTexture = [device newTextureWithDescriptor:colorDesc iosurface:surface plane:0];

        MTLTextureDescriptor* depthTexDesc = [MTLTextureDescriptor
            texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                         width:width
                                        height:height
                                     mipmapped:NO];
        depthTexDesc.usage = MTLTextureUsageRenderTarget;
        depthTexDesc.storageMode = MTLStorageModePrivate;
        id<MTLTexture> depthTexture = [device newTextureWithDescriptor:depthTexDesc];

        std::vector<PackedVec3> meshPositions;
        std::vector<PackedVec3> meshNormals;
        std::vector<PackedVec2> meshUvs;
        std::vector<uint32_t> meshIndices;
        buildBoxMesh(0.225f, meshPositions, meshNormals, meshUvs, meshIndices);

        id<MTLBuffer> vPosBuf = [device newBufferWithBytes:meshPositions.data()
                                                    length:meshPositions.size() * sizeof(PackedVec3)
                                                   options:MTLResourceStorageModeShared];
        id<MTLBuffer> vNrmBuf = [device newBufferWithBytes:meshNormals.data()
                                                    length:meshNormals.size() * sizeof(PackedVec3)
                                                   options:MTLResourceStorageModeShared];
        id<MTLBuffer> vUvBuf = [device newBufferWithBytes:meshUvs.data()
                                                   length:meshUvs.size() * sizeof(PackedVec2)
                                                  options:MTLResourceStorageModeShared];
        id<MTLBuffer> idxBuf = [device newBufferWithBytes:meshIndices.data()
                                                   length:meshIndices.size() * sizeof(uint32_t)
                                                  options:MTLResourceStorageModeShared];

        std::vector<PackedVec3> instPos(count);
        std::vector<Quat> instRot(count);
        std::vector<float> instScale(count);
        std::vector<PackedVec3> instTint(count);
        const size_t cols = 317;
        const float spacing = 0.65f;
        const float half = static_cast<float>(cols - 1) * spacing * 0.5f;
        for (size_t i = 0; i < count; ++i) {
            const size_t gx = i % cols;
            const size_t gy = i / cols;
            instPos[i] = {
                static_cast<float>(gx) * spacing - half,
                static_cast<float>(gy) * spacing - half,
                static_cast<float>((gx + gy * 3) % 7) * 0.12f
            };
            Quat raw = {
                static_cast<float>(static_cast<int64_t>((i * 7 + 11) & 63) - 32) * 0.015625f,
                static_cast<float>(static_cast<int64_t>((i * 11 + 5) & 63) - 32) * 0.015625f,
                static_cast<float>(static_cast<int64_t>((i * 13 + 17) & 63) - 32) * 0.03125f,
                1.0f
            };
            instRot[i] = quatNormalized(raw);
            instScale[i] = 0.75f + static_cast<float>(i & 7) * 0.0625f;
            instTint[i] = {
                0.35f + static_cast<float>(gx & 15) * 0.04f,
                0.35f + static_cast<float>(gy & 15) * 0.04f,
                0.40f + static_cast<float>((gx + gy) & 15) * 0.035f
            };
        }

        const uint64_t matrixBytes = static_cast<uint64_t>(count) * sizeof(simd_float4x4);
        id<MTLBuffer> modelBuf = [device newBufferWithLength:static_cast<NSUInteger>(matrixBytes)
                                                     options:MTLResourceStorageModeShared];
        id<MTLBuffer> tintBuf = [device newBufferWithBytes:instTint.data()
                                                    length:count * sizeof(PackedVec3)
                                                   options:MTLResourceStorageModeShared];
        id<MTLBuffer> frameBuf = [device newBufferWithLength:sizeof(FrameUniforms)
                                                     options:MTLResourceStorageModeShared];
        DrawUniforms drawData;
        drawData.baseColor = simd_make_float4(1.0f, 1.0f, 1.0f, 1.0f);
        drawData.materialParams = simd_make_float2(0.45f, 0.05f);
        drawData.pad0 = 0;
        drawData.pad1 = 0;
        id<MTLBuffer> drawBuf = [device newBufferWithBytes:&drawData
                                                    length:sizeof(DrawUniforms)
                                                   options:MTLResourceStorageModeShared];

        const float sunAz = 135.0f * static_cast<float>(M_PI) / 180.0f;
        const float sunEl = 48.0f * static_cast<float>(M_PI) / 180.0f;
        const simd_float3 towardSun = simd_make_float3(
            std::sin(sunAz) * std::cos(sunEl),
            std::cos(sunAz) * std::cos(sunEl),
            std::sin(sunEl)
        );
        const simd_float3 lightDir = -simd_normalize(towardSun);
        const simd_float4x4 proj = perspectiveMatrix(45.0f * static_cast<float>(M_PI) / 180.0f, 1.0f, 0.1f, 1000.0f);
        const double elev = 36.0 * M_PI / 180.0;
        const double cosE = std::cos(elev);
        const double sinE = std::sin(elev);

        auto renderFrame = [&](double az) {
            rewriteInstanceMatrices(
                static_cast<simd_float4x4*>(modelBuf.contents),
                instPos.data(),
                instRot.data(),
                instScale.data(),
                count
            );
            const simd_float3 eye = simd_make_float3(
                static_cast<float>(60.0 * std::sin(az) * cosE),
                static_cast<float>(-60.0 * std::cos(az) * cosE),
                static_cast<float>(60.0 * sinE)
            );
            FrameUniforms frame;
            frame.viewProjection = simd_mul(proj, lookAtMatrix(eye, simd_make_float3(0.0f, 0.0f, 0.0f)));
            frame.cameraPosition = simd_make_float4(eye.x, eye.y, eye.z, 1.0f);
            frame.lightDirection = simd_make_float4(lightDir.x, lightDir.y, lightDir.z, 0.0f);
            frame.lightColorIntensity = simd_make_float4(1.0f, 0.955973f, 0.871367f, 3.2f);
            frame.ambientColorIntensity = simd_make_float4(0.296138f, 0.417885f, 0.708376f, 0.35f);
            std::memcpy(frameBuf.contents, &frame, sizeof(FrameUniforms));

            @autoreleasepool {
                id<MTLCommandBuffer> cmdBuf = [queue commandBuffer];
                MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture = colorTexture;
                pass.colorAttachments[0].loadAction = MTLLoadActionClear;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                pass.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.07, 0.11, 1.0);
                pass.depthAttachment.texture = depthTexture;
                pass.depthAttachment.loadAction = MTLLoadActionClear;
                pass.depthAttachment.storeAction = MTLStoreActionDontCare;
                pass.depthAttachment.clearDepth = 1.0;

                id<MTLRenderCommandEncoder> enc = [cmdBuf renderCommandEncoderWithDescriptor:pass];
                MTLViewport vp = {0.0, 0.0, static_cast<double>(width), static_cast<double>(height), 0.0, 1.0};
                [enc setViewport:vp];
                MTLScissorRect sc = {0, 0, width, height};
                [enc setScissorRect:sc];
                [enc setRenderPipelineState:pipeline];
                [enc setDepthStencilState:depthStencil];
                [enc setCullMode:MTLCullModeBack];
                [enc setFrontFacingWinding:MTLWindingCounterClockwise];
                [enc setVertexBuffer:vPosBuf offset:0 atIndex:0];
                [enc setVertexBuffer:vNrmBuf offset:0 atIndex:1];
                [enc setVertexBuffer:vUvBuf offset:0 atIndex:2];
                [enc setVertexBuffer:frameBuf offset:0 atIndex:3];
                [enc setVertexBuffer:drawBuf offset:0 atIndex:4];
                [enc setVertexBuffer:modelBuf offset:0 atIndex:5];
                [enc setVertexBuffer:tintBuf offset:0 atIndex:6];
                [enc setFragmentBuffer:frameBuf offset:0 atIndex:3];
                [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                                indexCount:meshIndices.size()
                                 indexType:MTLIndexTypeUInt32
                               indexBuffer:idxBuf
                         indexBufferOffset:0
                             instanceCount:count
                                baseVertex:0
                              baseInstance:0];
                [enc endEncoding];
                [cmdBuf commit];
                [cmdBuf waitUntilCompleted];
            }
        };

        renderFrame(25.0 * M_PI / 180.0);

        uint64_t orbitUploads = 0;
        for (size_t f = 0; f < frames; ++f) {
            const double az = 0.4363323129985824 + static_cast<double>(f) * 0.05;
            renderFrame(az);
            orbitUploads += matrixBytes + sizeof(FrameUniforms);
        }

        IOSurfaceLock(surface, kIOSurfaceLockReadOnly, nullptr);
        const uint8_t* base = static_cast<const uint8_t*>(IOSurfaceGetBaseAddress(surface));
        const size_t stride = IOSurfaceGetBytesPerRow(surface);
        const uint8_t* px = base + 128 * stride + 128 * 4;
        const uint64_t rgbSum = static_cast<uint64_t>(px[2]) + static_cast<uint64_t>(px[1]) + static_cast<uint64_t>(px[0]);
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, nullptr);
        CFRelease(surface);

        const uint64_t checksum = orbitUploads + static_cast<uint64_t>(frames) * 1000003ull + rgbSum;
        std::printf("bench-result graphics3d-metal/instanced-draw checksum=%llu\n", (unsigned long long)checksum);
        return 0;
    }
}