#include "BxGCBitmap.h"

namespace BxGC {

GCBitmap::GCBitmap() = default;

GCBitmap::GCBitmap(size_t count)
    : bitCount(count),
      bytes((count + 7) / 8, 0) {}

bool
GCBitmap::get(size_t index) const {
    if (index >= bitCount) {
        return false;
    }
    return (bytes[index / 8] & (1u << (index % 8))) != 0;
}

void
GCBitmap::set(size_t index) {
    if (index < bitCount) {
        bytes[index / 8] |= static_cast<unsigned char>(1u << (index % 8));
    }
}

void
GCBitmap::clear(size_t index) {
    if (index < bitCount) {
        bytes[index / 8] &= static_cast<unsigned char>(~(1u << (index % 8)));
    }
}

void
GCBitmap::clearAll() {
    std::fill(bytes.begin(), bytes.end(), 0);
}

bool
GCBitmap::findFrom(bool value, size_t start, size_t& result) const {
    if (bitCount == 0) {
        return false;
    }
    if (start >= bitCount) {
        start = 0;
    }
    for (size_t index = start; index < bitCount; ++index) {
        if (get(index) == value) {
            result = index;
            return true;
        }
    }
    for (size_t index = 0; index < start; ++index) {
        if (get(index) == value) {
            result = index;
            return true;
        }
    }
    return false;
}

bool
GCBitmap::findFirstConsecutive(size_t count, bool value, size_t start, size_t& result) const {
    if (count == 0 || count > bitCount) {
        return false;
    }
    unsigned char matching = value ? 0xFF : 0x00;
    unsigned char missing = value ? 0x00 : 0xFF;
    size_t runStart = 0;
    size_t run = 0;
    size_t index = start;
    while (index < bitCount) {
        if (index % 8 == 0 && index + 8 <= bitCount) {
            unsigned char byte = bytes[index / 8];
            if (byte == missing) {
                run = 0;
                index += 8;
                continue;
            }
            if (byte == matching) {
                if (!run) {
                    runStart = index;
                }
                run += 8;
                if (run >= count) {
                    result = runStart;
                    return true;
                }
                index += 8;
                continue;
            }
        }
        if (get(index) == value) {
            if (!run) {
                runStart = index;
            }
            if (++run >= count) {
                result = runStart;
                return true;
            }
        } else {
            run = 0;
        }
        ++index;
    }
    return false;
}

bool
GCBitmap::findBestFitConsecutive(size_t count, bool value, size_t& result) const {
    if (count == 0 || count > bitCount) {
        return false;
    }
    size_t bestLength = bitCount + 1;
    size_t index = 0;
    while (index < bitCount) {
        if (get(index) != value) {
            ++index;
            continue;
        }
        size_t start = index;
        while (index < bitCount && get(index) == value) {
            ++index;
        }
        size_t length = index - start;
        if (length >= count && length < bestLength) {
            result = start;
            bestLength = length;
            if (length == count) {
                break;
            }
        }
    }
    return bestLength <= bitCount;
}

bool
GCBitmap::findFirstConsecutiveAligned(
    size_t count,
    size_t alignment,
    bool value,
    size_t start,
    size_t& result
) const {
    if (count == 0 || alignment == 0 || count > bitCount) {
        return false;
    }
    if (alignment == 1) {
        return findFirstConsecutive(count, value, start, result);
    }
    size_t index = start;
    while (index < bitCount) {
        if (get(index) != value) {
            ++index;
            continue;
        }
        size_t runStart = index;
        while (index < bitCount && get(index) == value) {
            ++index;
        }
        size_t alignedStart = alignUp(runStart, alignment);
        if (alignedStart < index && index - alignedStart >= count) {
            result = alignedStart;
            return true;
        }
    }
    return false;
}

bool
GCBitmap::findBestFitConsecutiveAligned(
    size_t count,
    size_t alignment,
    bool value,
    size_t& result
) const {
    if (count == 0 || alignment == 0 || count > bitCount) {
        return false;
    }
    if (alignment == 1) {
        return findBestFitConsecutive(count, value, result);
    }
    size_t bestLength = bitCount + 1;
    size_t bestWastedPrefix = bitCount + 1;
    size_t index = 0;
    while (index < bitCount) {
        if (get(index) != value) {
            ++index;
            continue;
        }
        size_t start = index;
        while (index < bitCount && get(index) == value) {
            ++index;
        }
        size_t alignedStart = alignUp(start, alignment);
        if (alignedStart >= index) {
            continue;
        }
        size_t usable = index - alignedStart;
        if (usable < count) {
            continue;
        }
        size_t wastedPrefix = alignedStart - start;
        if (usable < bestLength || (usable == bestLength && wastedPrefix < bestWastedPrefix)) {
            result = alignedStart;
            bestLength = usable;
            bestWastedPrefix = wastedPrefix;
            if (usable == count && wastedPrefix == 0) {
                break;
            }
        }
    }
    return bestLength <= bitCount;
}

} // namespace BxGC
