#include "include/BxCamera.h"
#include "include/BxCameraMetadata.h"
#include "BxCameraInternal.h"
#include "BxCameraMetadata.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <TargetConditionals.h>
#include <dispatch/dispatch.h>
#include <time.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <deque>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

static const int64_t kBxCodeRepeat = 1000000000;
static const int64_t kBxCodeForget = 5000000000;
static const size_t kBxCodeQueueLimit = 32;
static const uint32_t kBxSyntheticDetections =
    (1u << kBxDetectFace) | (1u << kBxDetectHumanBody) | (1u << kBxDetectQRCode) | (1u << kBxDetectBarcode);

struct BxDetectionRecord {
    int32_t kind = 0;
    int64_t id = 0;
    double values[kBxDetectionValueCount];
    std::vector<double> corners;
    std::string payload;

    BxDetectionRecord() {
        std::fill(values, values + kBxDetectionValueCount, 0.0);
    }

    bool operator==(const BxDetectionRecord& other) const {
        return kind == other.kind && id == other.id && std::equal(values, values + kBxDetectionValueCount, other.values) &&
            corners == other.corners && payload == other.payload;
    }
};

@interface BxMetadataDelegate : NSObject <AVCaptureMetadataOutputObjectsDelegate> {
@public
    std::weak_ptr<BxCameraState> state;
}
@end

struct BxCameraMetadata {
    std::atomic<uint32_t> kinds{0};
    std::atomic<uint32_t> supported{0};
    std::mutex lock;
    std::vector<BxDetectionRecord> snapshot;
    uint64_t serial = 0;
    std::deque<BxDetectionRecord> codes;
    std::vector<std::pair<std::string, int64_t>> seen;
    std::vector<BxDetectionRecord> readable;
    BxDetectionRecord current;
    std::vector<BxDetectionRecord> scratch;
    std::vector<BxDetectionRecord> syntheticScratch;
    BxCameraChangePipe changes;

    dispatch_queue_t queue = dispatch_queue_create("brix.camera.metadata", DISPATCH_QUEUE_SERIAL);
    AVCaptureSession* session = nil;
    AVCaptureMetadataOutput* output = nil;
    BxMetadataDelegate* delegate = nil;
};

static int64_t
nowNanos() {
    return static_cast<int64_t>(clock_gettime_nsec_np(CLOCK_UPTIME_RAW));
}

static int32_t
quarterTurns(int32_t angle) {
    return ((angle + 45) / 90 % 4 + 4) % 4;
}

static double
normalizeDegrees(double degrees) {
    double turned = std::fmod(degrees + 180.0, 360.0);
    if (turned < 0) {
        turned += 360.0;
    }
    return turned - 180.0;
}

static void
uprightPoint(double x, double y, int32_t turns, bool mirrored, double& u, double& v) {
    switch (turns) {
        case 1:
            u = 1 - y;
            v = x;
            break;
        case 2:
            u = 1 - x;
            v = 1 - y;
            break;
        case 3:
            u = y;
            v = 1 - x;
            break;
        default:
            u = x;
            v = y;
            break;
    }
    if (mirrored) {
        u = 1 - u;
    }
}

static bool
storeRect(double left, double top, double right, double bottom, double* values) {
    left = std::max(0.0, std::min(1.0, left));
    right = std::max(0.0, std::min(1.0, right));
    top = std::max(0.0, std::min(1.0, top));
    bottom = std::max(0.0, std::min(1.0, bottom));
    if (right <= left || bottom <= top) {
        return false;
    }
    values[kBxDetectionX] = left;
    values[kBxDetectionY] = top;
    values[kBxDetectionWidth] = right - left;
    values[kBxDetectionHeight] = bottom - top;
    return true;
}

static bool
uprightRect(CGRect rect, int32_t turns, bool mirrored, double* values) {
    double firstU = 0;
    double firstV = 0;
    double lastU = 0;
    double lastV = 0;
    uprightPoint(CGRectGetMinX(rect), CGRectGetMinY(rect), turns, mirrored, firstU, firstV);
    uprightPoint(CGRectGetMaxX(rect), CGRectGetMaxY(rect), turns, mirrored, lastU, lastV);
    return storeRect(std::min(firstU, lastU), std::min(firstV, lastV), std::max(firstU, lastU), std::max(firstV, lastV), values);
}

struct BxMetadataRow {
    __unsafe_unretained AVMetadataObjectType type;
    int32_t kind;
    int32_t symbology;
};

static AVMetadataObjectType
humanFullBodyType() {
    if (@available(macOS 14.0, iOS 17.0, *)) {
        return AVMetadataObjectTypeHumanFullBody;
    }
    return nil;
}

static const BxMetadataRow kBxMetadataCatalog[] = {
    {AVMetadataObjectTypeFace, kBxDetectFace, kBxSymbologyNone},
    {AVMetadataObjectTypeHumanBody, kBxDetectHumanBody, kBxSymbologyNone},
    {humanFullBodyType(), kBxDetectHumanFullBody, kBxSymbologyNone},
    {AVMetadataObjectTypeCatBody, kBxDetectCatBody, kBxSymbologyNone},
    {AVMetadataObjectTypeDogBody, kBxDetectDogBody, kBxSymbologyNone},
    {AVMetadataObjectTypeSalientObject, kBxDetectSalientObject, kBxSymbologyNone},
    {AVMetadataObjectTypeQRCode, kBxDetectQRCode, kBxSymbologyQR},
    {AVMetadataObjectTypeMicroQRCode, kBxDetectQRCode, kBxSymbologyMicroQR},
    {AVMetadataObjectTypeAztecCode, kBxDetectMatrixCode, kBxSymbologyAztec},
    {AVMetadataObjectTypeDataMatrixCode, kBxDetectMatrixCode, kBxSymbologyDataMatrix},
    {AVMetadataObjectTypePDF417Code, kBxDetectMatrixCode, kBxSymbologyPDF417},
    {AVMetadataObjectTypeMicroPDF417Code, kBxDetectMatrixCode, kBxSymbologyMicroPDF417},
    {AVMetadataObjectTypeEAN13Code, kBxDetectBarcode, kBxSymbologyEAN13},
    {AVMetadataObjectTypeEAN8Code, kBxDetectBarcode, kBxSymbologyEAN8},
    {AVMetadataObjectTypeUPCECode, kBxDetectBarcode, kBxSymbologyUPCE},
    {AVMetadataObjectTypeCode39Code, kBxDetectBarcode, kBxSymbologyCode39},
    {AVMetadataObjectTypeCode39Mod43Code, kBxDetectBarcode, kBxSymbologyCode39Mod43},
    {AVMetadataObjectTypeCode93Code, kBxDetectBarcode, kBxSymbologyCode93},
    {AVMetadataObjectTypeCode128Code, kBxDetectBarcode, kBxSymbologyCode128},
    {AVMetadataObjectTypeITF14Code, kBxDetectBarcode, kBxSymbologyITF14},
    {AVMetadataObjectTypeInterleaved2of5Code, kBxDetectBarcode, kBxSymbologyInterleaved2of5},
    {AVMetadataObjectTypeCodabarCode, kBxDetectBarcode, kBxSymbologyCodabar},
    {AVMetadataObjectTypeGS1DataBarCode, kBxDetectBarcode, kBxSymbologyGS1DataBar},
    {AVMetadataObjectTypeGS1DataBarExpandedCode, kBxDetectBarcode, kBxSymbologyGS1DataBarExpanded},
    {AVMetadataObjectTypeGS1DataBarLimitedCode, kBxDetectBarcode, kBxSymbologyGS1DataBarLimited},
};

static const BxMetadataRow*
catalogRow(AVMetadataObjectType type) {
    for (const BxMetadataRow& row : kBxMetadataCatalog) {
        if (row.type && [type isEqualToString:row.type]) {
            return &row;
        }
    }
    return nullptr;
}

static bool
describe(AVMetadataObject* object, uint32_t kinds, int32_t turns, bool mirrored, BxDetectionRecord& record) {
    const BxMetadataRow* row = catalogRow(object.type);
    if (!row || !(kinds & (1u << row->kind))) {
        return false;
    }
    double* values = record.values;
    record.kind = row->kind;
    if ([object isKindOfClass:AVMetadataFaceObject.class]) {
        AVMetadataFaceObject* face = static_cast<AVMetadataFaceObject*>(object);
        record.id = face.faceID;
        if (face.hasRollAngle) {
            double roll = normalizeDegrees(face.rollAngle + turns * 90.0);
            values[kBxDetectionHasRoll] = 1;
            values[kBxDetectionRoll] = mirrored ? normalizeDegrees(-roll) : roll;
        }
        if (face.hasYawAngle) {
            double yaw = normalizeDegrees(face.yawAngle);
            values[kBxDetectionHasYaw] = 1;
            values[kBxDetectionYaw] = mirrored ? normalizeDegrees(-yaw) : yaw;
        }
    } else if ([object isKindOfClass:AVMetadataBodyObject.class]) {
        record.id = static_cast<AVMetadataBodyObject*>(object).bodyID;
    } else if ([object isKindOfClass:AVMetadataSalientObject.class]) {
        record.id = static_cast<AVMetadataSalientObject*>(object).objectID;
    } else if ([object isKindOfClass:AVMetadataMachineReadableCodeObject.class]) {
        AVMetadataMachineReadableCodeObject* code = static_cast<AVMetadataMachineReadableCodeObject*>(object);
        values[kBxDetectionSymbology] = row->symbology;
        record.payload = code.stringValue.UTF8String ?: "";
        for (NSDictionary* corner in code.corners) {
            CGPoint point = CGPointZero;
            if (CGPointMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)corner, &point)) {
                double u = 0;
                double v = 0;
                uprightPoint(point.x, point.y, turns, mirrored, u, v);
                record.corners.push_back(u);
                record.corners.push_back(v);
            }
        }
    }
    return uprightRect(object.bounds, turns, mirrored, values);
}

static std::string
codeKey(const BxDetectionRecord& record) {
    return std::to_string(static_cast<int32_t>(record.values[kBxDetectionSymbology])) + ":" + record.payload;
}

static void
publish(BxCameraMetadata& metadata, std::vector<BxDetectionRecord>& records, int64_t now) {
    bool changed = false;
    bool scanned = false;
    {
        std::lock_guard<std::mutex> guard(metadata.lock);
        if (metadata.snapshot != records) {
            metadata.snapshot.swap(records);
            metadata.serial += 1;
            changed = true;
        }
        for (const BxDetectionRecord& record : metadata.snapshot) {
            if (record.values[kBxDetectionSymbology] == kBxSymbologyNone) {
                continue;
            }
            std::string key = codeKey(record);
            auto found = std::find_if(metadata.seen.begin(), metadata.seen.end(), [&key](const std::pair<std::string, int64_t>& entry) {
                return entry.first == key;
            });
            bool fresh = found == metadata.seen.end() || now - found->second > kBxCodeRepeat;
            if (found == metadata.seen.end()) {
                metadata.seen.push_back(std::make_pair(key, now));
            } else {
                found->second = now;
            }
            if (fresh) {
                if (metadata.codes.size() >= kBxCodeQueueLimit) {
                    metadata.codes.pop_front();
                }
                metadata.codes.push_back(record);
                scanned = true;
            }
        }
        metadata.seen.erase(
            std::remove_if(metadata.seen.begin(), metadata.seen.end(), [now](const std::pair<std::string, int64_t>& entry) {
                return now - entry.second > kBxCodeForget;
            }),
            metadata.seen.end()
        );
    }
    if (changed) {
        metadata.changes.notify(kBxDetectionChangeObjects);
    }
    if (scanned) {
        metadata.changes.notify(kBxDetectionChangeCodes);
    }
}

static void
clearSnapshot(BxCameraMetadata& metadata) {
    bool changed = false;
    {
        std::lock_guard<std::mutex> guard(metadata.lock);
        if (!metadata.snapshot.empty()) {
            metadata.snapshot.clear();
            metadata.serial += 1;
            changed = true;
        }
    }
    if (changed) {
        metadata.changes.notify(kBxDetectionChangeObjects);
    }
}

@implementation BxMetadataDelegate

- (void)captureOutput:(AVCaptureOutput*)output
    didOutputMetadataObjects:(NSArray<__kindof AVMetadataObject*>*)objects
              fromConnection:(AVCaptureConnection*)connection {
    std::shared_ptr<BxCameraState> owner = state.lock();
    if (!owner || bxCameraIsClosing(*owner)) {
        return;
    }
    BxCameraMetadata& metadata = bxCameraMetadataOf(*owner);
    int32_t turns = quarterTurns(bxCameraAngle(*owner));
    bool mirrored = bxCameraIsFront(*owner);
    uint32_t kinds = metadata.kinds.load(std::memory_order_acquire);
    std::vector<BxDetectionRecord>& records = metadata.scratch;
    records.clear();
    for (AVMetadataObject* object in objects) {
        BxDetectionRecord record;
        if (describe(object, kinds, turns, mirrored, record)) {
            records.push_back(std::move(record));
        }
    }
    publish(metadata, records, nowNanos());
}

@end

static void
attach(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraMetadata& metadata = bxCameraMetadataOf(*owner);
    AVCaptureSession* session = metadata.session;
    if (!session) {
        return;
    }
    if (!metadata.kinds.load(std::memory_order_acquire)) {
        if (metadata.output) {
            [metadata.output setMetadataObjectsDelegate:nil queue:nil];
            [session removeOutput:metadata.output];
            metadata.output = nil;
        }
        return;
    }
    if (metadata.output) {
        return;
    }
    AVCaptureMetadataOutput* output = [AVCaptureMetadataOutput new];
    if (![session canAddOutput:output]) {
        return;
    }
    [session addOutput:output];
    if (!metadata.delegate) {
        metadata.delegate = [BxMetadataDelegate new];
        metadata.delegate->state = owner;
    }
    [output setMetadataObjectsDelegate:metadata.delegate queue:metadata.queue];
    metadata.output = output;
}

static void
applyTypes(const std::shared_ptr<BxCameraState>& owner) {
    BxCameraMetadata& metadata = bxCameraMetadataOf(*owner);
    AVCaptureMetadataOutput* output = metadata.output;
    uint32_t supported = 0;
    if (output) {
        NSArray<AVMetadataObjectType>* available = output.availableMetadataObjectTypes;
        uint32_t kinds = metadata.kinds.load(std::memory_order_acquire);
        NSMutableArray<AVMetadataObjectType>* wanted = [NSMutableArray array];
        for (const BxMetadataRow& row : kBxMetadataCatalog) {
            if (!row.type || ![available containsObject:row.type]) {
                continue;
            }
            supported |= 1u << row.kind;
            if (kinds & (1u << row.kind)) {
                [wanted addObject:row.type];
            }
        }
        @try {
            output.metadataObjectTypes = wanted;
        } @catch (NSException* exception) {
            (void)exception;
        }
    }
    if (metadata.supported.exchange(supported, std::memory_order_acq_rel) != supported) {
        metadata.changes.notify(kBxDetectionChangeSupport);
    }
}

std::shared_ptr<BxCameraMetadata>
bxCameraMetadataCreate() {
    return std::make_shared<BxCameraMetadata>();
}

void
bxCameraMetadataConfigure(const std::shared_ptr<BxCameraState>& owner, AVCaptureSession* session) {
    BxCameraMetadata& metadata = bxCameraMetadataOf(*owner);
    if (metadata.session != session && metadata.output) {
        [metadata.output setMetadataObjectsDelegate:nil queue:nil];
        [metadata.session removeOutput:metadata.output];
        metadata.output = nil;
    }
    metadata.session = session;
    attach(owner);
    std::weak_ptr<BxCameraState> weak = owner;
    dispatch_async(bxCameraSessionQueue(*owner), ^{
        std::shared_ptr<BxCameraState> current = weak.lock();
        if (current && !bxCameraIsClosing(*current)) {
            applyTypes(current);
        }
    });
}

void
bxCameraMetadataTeardown(BxCameraState& state, AVCaptureSession* session) {
    BxCameraMetadata& metadata = bxCameraMetadataOf(state);
    if (metadata.output) {
        [metadata.output setMetadataObjectsDelegate:nil queue:nil];
        if (session) {
            [session removeOutput:metadata.output];
        }
        metadata.output = nil;
    }
    metadata.session = nil;
    if (metadata.supported.exchange(0, std::memory_order_acq_rel) != 0) {
        metadata.changes.notify(kBxDetectionChangeSupport);
    }
    clearSnapshot(metadata);
}

struct BxSceneMap {
    double width;
    double height;
    double zoom;
    bool mirrored;
};

static double
sceneU(const BxSceneMap& map, double x) {
    double center = map.width / 2;
    double u = (center + (x - center) * map.zoom) / map.width;
    return map.mirrored ? 1 - u : u;
}

static double
sceneV(const BxSceneMap& map, double y) {
    double center = map.height / 2;
    return (center + (y - center) * map.zoom) / map.height;
}

static bool
sceneRect(const BxSceneMap& map, double x, double y, double width, double height, BxDetectionRecord& record) {
    double first = sceneU(map, x);
    double last = sceneU(map, x + width);
    return storeRect(std::min(first, last), sceneV(map, y), std::max(first, last), sceneV(map, y + height), record.values);
}

static void
sceneCorners(const BxSceneMap& map, double x, double y, double width, double height, BxDetectionRecord& record) {
    const double points[4][2] = {{x, y}, {x + width, y}, {x + width, y + height}, {x, y + height}};
    for (const auto& point : points) {
        record.corners.push_back(sceneU(map, point[0]));
        record.corners.push_back(sceneV(map, point[1]));
    }
}

void
bxCameraMetadataSynthetic(
    BxCameraState& state,
    double seconds,
    uint64_t tick,
    double zoom,
    int32_t width,
    int32_t height,
    int32_t angle,
    bool mirrored
) {
    BxCameraMetadata& metadata = bxCameraMetadataOf(state);
    uint32_t kinds = metadata.kinds.load(std::memory_order_acquire);
    std::vector<BxDetectionRecord>& records = metadata.syntheticScratch;
    records.clear();
    if (kinds && width > 0 && height > 0) {
        bool sideways = quarterTurns(angle) % 2 != 0;
        BxSceneMap map = {
            static_cast<double>(sideways ? height : width),
            static_cast<double>(sideways ? width : height),
            zoom > 0 ? zoom : 1,
            mirrored,
        };
        double unit = std::min(map.width, map.height);
        double centerX = map.width / 2;
        double centerY = map.height / 2;
        double box = unit * 0.28;
        if (kinds & (1u << kBxDetectFace)) {
            double turn = static_cast<double>(tick % 60) / 60.0 * 2 * M_PI;
            double orbit = box * 0.7;
            double size = unit * 0.09;
            BxDetectionRecord face;
            face.kind = kBxDetectFace;
            face.id = 1;
            double roll = normalizeDegrees(turn * 180.0 / M_PI);
            double yaw = 15.0 * std::sin(seconds * 0.5);
            face.values[kBxDetectionHasRoll] = 1;
            face.values[kBxDetectionRoll] = mirrored ? normalizeDegrees(-roll) : roll;
            face.values[kBxDetectionHasYaw] = 1;
            face.values[kBxDetectionYaw] = mirrored ? -yaw : yaw;
            double x = centerX + std::sin(turn) * orbit - size / 2;
            double y = centerY - std::cos(turn) * orbit - size / 2;
            if (sceneRect(map, x, y, size, size, face)) {
                records.push_back(std::move(face));
            }
        }
        if (kinds & (1u << kBxDetectHumanBody)) {
            BxDetectionRecord body;
            body.kind = kBxDetectHumanBody;
            body.id = 2;
            if (sceneRect(map, centerX - box, centerY - box, box * 2, box * 2, body)) {
                records.push_back(std::move(body));
            }
        }
        if (kinds & (1u << kBxDetectQRCode)) {
            double marker = unit * 0.05;
            double top = map.height * 0.04;
            BxDetectionRecord code;
            code.kind = kBxDetectQRCode;
            code.values[kBxDetectionSymbology] = kBxSymbologyQR;
            code.payload = "brix:synthetic-camera";
            if (sceneRect(map, centerX - marker, top, marker * 2, marker, code)) {
                sceneCorners(map, centerX - marker, top, marker * 2, marker, code);
                records.push_back(std::move(code));
            }
        }
        if (kinds & (1u << kBxDetectBarcode)) {
            double block = unit * 0.035;
            double run = 16 * block + 15 * block * 0.35;
            double rampBottom = map.height * 0.8;
            double top = rampBottom + (map.height - rampBottom - block) / 2;
            double left = (map.width - run) / 2;
            BxDetectionRecord code;
            code.kind = kBxDetectBarcode;
            code.values[kBxDetectionSymbology] = kBxSymbologyCode128;
            code.payload = "BRIX-" + std::to_string(static_cast<long long>(seconds / 2));
            if (sceneRect(map, left, top, run, block, code)) {
                sceneCorners(map, left, top, run, block, code);
                records.push_back(std::move(code));
            }
        }
    }
    publish(metadata, records, nowNanos());
}

static std::shared_ptr<BxCameraState>
ownerOf(void* session) {
    return session ? bxCameraOwner(session) : std::shared_ptr<BxCameraState>();
}

extern "C" void
brixCameraSessionSetDetections(void* session, uint32_t kinds) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner || bxCameraIsClosing(*owner)) {
        return;
    }
    BxCameraMetadata& metadata = bxCameraMetadataOf(*owner);
    if (metadata.kinds.exchange(kinds, std::memory_order_acq_rel) == kinds) {
        return;
    }
    if (!kinds) {
        clearSnapshot(metadata);
    }
    dispatch_async(bxCameraSessionQueue(*owner), ^{
        if (bxCameraIsClosing(*owner) || bxCameraIsSynthetic(*owner)) {
            return;
        }
        AVCaptureSession* capture = bxCameraMetadataOf(*owner).session;
        if (!capture) {
            return;
        }
        [capture beginConfiguration];
        attach(owner);
        [capture commitConfiguration];
        applyTypes(owner);
    });
}

extern "C" int32_t
brixCameraSessionTakeDetectionDescriptor(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? bxCameraMetadataOf(*owner).changes.takeDescriptor() : -1;
}

extern "C" uint32_t
brixCameraSessionTakeDetectionChanges(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? bxCameraMetadataOf(*owner).changes.takeChanges() : 0;
}

extern "C" uint32_t
brixCameraSessionGetSupportedDetections(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return 0;
    }
    if (bxCameraIsSynthetic(*owner)) {
        return kBxSyntheticDetections;
    }
    return bxCameraMetadataOf(*owner).supported.load(std::memory_order_acquire);
}

extern "C" uint64_t
brixCameraSessionCopyDetections(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return 0;
    }
    BxCameraMetadata& metadata = bxCameraMetadataOf(*owner);
    std::lock_guard<std::mutex> guard(metadata.lock);
    metadata.readable = metadata.snapshot;
    return metadata.serial;
}

static const BxDetectionRecord*
readableAt(void* session, int32_t index) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return nullptr;
    }
    BxCameraMetadata& metadata = bxCameraMetadataOf(*owner);
    if (index < 0 || static_cast<size_t>(index) >= metadata.readable.size()) {
        return nullptr;
    }
    return &metadata.readable[static_cast<size_t>(index)];
}

extern "C" int32_t
brixCameraSessionGetDetectionCount(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? static_cast<int32_t>(bxCameraMetadataOf(*owner).readable.size()) : 0;
}

extern "C" int32_t
brixCameraSessionGetDetectionKind(void* session, int32_t index) {
    const BxDetectionRecord* record = readableAt(session, index);
    return record ? record->kind : 0;
}

extern "C" int64_t
brixCameraSessionGetDetectionId(void* session, int32_t index) {
    const BxDetectionRecord* record = readableAt(session, index);
    return record ? record->id : 0;
}

extern "C" double
brixCameraSessionGetDetectionValue(void* session, int32_t index, int32_t key) {
    const BxDetectionRecord* record = readableAt(session, index);
    if (!record || key < 0 || key >= kBxDetectionValueCount) {
        return 0;
    }
    return record->values[key];
}

extern "C" const char*
brixCameraSessionGetDetectionPayload(void* session, int32_t index) {
    const BxDetectionRecord* record = readableAt(session, index);
    return record ? record->payload.c_str() : "";
}

extern "C" bool
brixCameraSessionNextCodeScan(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return false;
    }
    BxCameraMetadata& metadata = bxCameraMetadataOf(*owner);
    std::lock_guard<std::mutex> guard(metadata.lock);
    if (metadata.codes.empty()) {
        return false;
    }
    metadata.current = std::move(metadata.codes.front());
    metadata.codes.pop_front();
    return true;
}

extern "C" double
brixCameraSessionGetCodeScanValue(void* session, int32_t key) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner || key < 0 || key >= kBxDetectionValueCount) {
        return 0;
    }
    return bxCameraMetadataOf(*owner).current.values[key];
}

extern "C" int32_t
brixCameraSessionGetCodeScanCornerCount(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? static_cast<int32_t>(bxCameraMetadataOf(*owner).current.corners.size() / 2) : 0;
}

extern "C" double
brixCameraSessionGetCodeScanCorner(void* session, int32_t index, bool vertical) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    if (!owner) {
        return 0;
    }
    const std::vector<double>& corners = bxCameraMetadataOf(*owner).current.corners;
    size_t at = static_cast<size_t>(index) * 2 + (vertical ? 1 : 0);
    return index >= 0 && at < corners.size() ? corners[at] : 0;
}

extern "C" const char*
brixCameraSessionGetCodeScanPayload(void* session) {
    std::shared_ptr<BxCameraState> owner = ownerOf(session);
    return owner ? bxCameraMetadataOf(*owner).current.payload.c_str() : "";
}
