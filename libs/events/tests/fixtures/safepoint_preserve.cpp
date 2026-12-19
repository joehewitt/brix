#include <BxCore/BxCore.h>
#include <BxEvents/BxContext.h>
#include <BxEvents/BxEvents.h>
#include <BxEvents/BxGCHandshake.h>
#include <BxEvents/BxTaskMonitor.h>
#include <BxGC/BxGCStackMap.h>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

extern "C" uint64_t brixGCPublicControlWord = 0;
extern "C" unsigned char brixInterruptRequestedFlags = 0;

BxThread* brixGetActiveThread() {
    return nullptr;
}

extern "C" BxTaskRuntimeContext* brixGetActiveTaskRuntimeContext() {
    return nullptr;
}

void brixContextGet(BxContext*) {
}

extern "C" void brixGCScanContextRoots(
    const BrixGCContextSnapshot*, void*, size_t, BxGCStackRootVisitor, void*) {
}

extern "C" void brixGCScanConservativeContextRoots(
    const BrixGCContextSnapshot*, void*, size_t, BxGCStackRootVisitor, void*) {
}

extern "C" size_t brixGCStorageRootRecordCapacity(size_t, size_t) {
    return 0;
}

extern "C" void brixGCVisitStorageRootRecords(BrixGCStorageRootRecordVisitor, void*) {
}

#if defined(__aarch64__)

#if defined(__APPLE__)
#define BX_TEST_SYM(name) "_" #name
#define BX_TEST_FN_TYPE(name) ""
#else
#define BX_TEST_SYM(name) #name
#define BX_TEST_FN_TYPE(name) ".type " #name ", %function\n"
#endif

extern "C" void testClobberQRegisters(const uint64_t* poison);
extern "C" void testCallGCSafepointPreserve(
    const uint64_t* input, uint64_t* output, uintptr_t* expectedFP, uintptr_t* expectedPC);
extern "C" void testCallTaskSafepointPreserve(
    const uint64_t* input, uint64_t* output, uintptr_t* expectedFP, uintptr_t* expectedPC);

#define BX_DEFINE_SAFEPOINT_CALLER(name, target) \
    ".p2align 2\n" \
    ".globl " BX_TEST_SYM(name) "\n" \
    BX_TEST_FN_TYPE(name) \
    BX_TEST_SYM(name) ":\n" \
    "stp x29, x30, [sp, #-16]!\n" \
    "mov x29, sp\n" \
    "sub sp, sp, #80\n" \
    "stp x19, x20, [sp, #0]\n" \
    "stp d8, d9, [sp, #16]\n" \
    "stp d10, d11, [sp, #32]\n" \
    "stp d12, d13, [sp, #48]\n" \
    "stp d14, d15, [sp, #64]\n" \
    "mov x19, x1\n" \
    "str x29, [x2]\n" \
    "adr x9, 1f\n" \
    "str x9, [x3]\n" \
    "ldp q0, q1, [x0, #0]\n" \
    "ldp q2, q3, [x0, #32]\n" \
    "ldp q4, q5, [x0, #64]\n" \
    "ldp q6, q7, [x0, #96]\n" \
    "ldp q8, q9, [x0, #128]\n" \
    "ldp q10, q11, [x0, #160]\n" \
    "ldp q12, q13, [x0, #192]\n" \
    "ldp q14, q15, [x0, #224]\n" \
    "ldp q16, q17, [x0, #256]\n" \
    "ldp q18, q19, [x0, #288]\n" \
    "ldp q20, q21, [x0, #320]\n" \
    "ldp q22, q23, [x0, #352]\n" \
    "ldp q24, q25, [x0, #384]\n" \
    "ldp q26, q27, [x0, #416]\n" \
    "ldp q28, q29, [x0, #448]\n" \
    "ldp q30, q31, [x0, #480]\n" \
    "1:\n" \
    "bl " BX_TEST_SYM(target) "\n" \
    "stp q0, q1, [x19, #0]\n" \
    "stp q2, q3, [x19, #32]\n" \
    "stp q4, q5, [x19, #64]\n" \
    "stp q6, q7, [x19, #96]\n" \
    "stp q8, q9, [x19, #128]\n" \
    "stp q10, q11, [x19, #160]\n" \
    "stp q12, q13, [x19, #192]\n" \
    "stp q14, q15, [x19, #224]\n" \
    "stp q16, q17, [x19, #256]\n" \
    "stp q18, q19, [x19, #288]\n" \
    "stp q20, q21, [x19, #320]\n" \
    "stp q22, q23, [x19, #352]\n" \
    "stp q24, q25, [x19, #384]\n" \
    "stp q26, q27, [x19, #416]\n" \
    "stp q28, q29, [x19, #448]\n" \
    "stp q30, q31, [x19, #480]\n" \
    "ldp d14, d15, [sp, #64]\n" \
    "ldp d12, d13, [sp, #48]\n" \
    "ldp d10, d11, [sp, #32]\n" \
    "ldp d8, d9, [sp, #16]\n" \
    "ldp x19, x20, [sp, #0]\n" \
    "add sp, sp, #80\n" \
    "ldp x29, x30, [sp], #16\n" \
    "ret\n"

asm(
    ".text\n"
    ".p2align 2\n"
    ".globl " BX_TEST_SYM(testClobberQRegisters) "\n"
    BX_TEST_FN_TYPE(testClobberQRegisters)
    BX_TEST_SYM(testClobberQRegisters) ":\n"
    "sub sp, sp, #64\n"
    "stp d8, d9, [sp, #0]\n"
    "stp d10, d11, [sp, #16]\n"
    "stp d12, d13, [sp, #32]\n"
    "stp d14, d15, [sp, #48]\n"
    "ldp q0, q1, [x0, #0]\n"
    "ldp q2, q3, [x0, #0]\n"
    "ldp q4, q5, [x0, #0]\n"
    "ldp q6, q7, [x0, #0]\n"
    "ldp q8, q9, [x0, #0]\n"
    "ldp q10, q11, [x0, #0]\n"
    "ldp q12, q13, [x0, #0]\n"
    "ldp q14, q15, [x0, #0]\n"
    "ldp q16, q17, [x0, #0]\n"
    "ldp q18, q19, [x0, #0]\n"
    "ldp q20, q21, [x0, #0]\n"
    "ldp q22, q23, [x0, #0]\n"
    "ldp q24, q25, [x0, #0]\n"
    "ldp q26, q27, [x0, #0]\n"
    "ldp q28, q29, [x0, #0]\n"
    "ldp q30, q31, [x0, #0]\n"
    "ldp d8, d9, [sp, #0]\n"
    "ldp d10, d11, [sp, #16]\n"
    "ldp d12, d13, [sp, #32]\n"
    "ldp d14, d15, [sp, #48]\n"
    "add sp, sp, #64\n"
    "ret\n"
    BX_DEFINE_SAFEPOINT_CALLER(testCallGCSafepointPreserve, brixGCSafepointPreserve)
    BX_DEFINE_SAFEPOINT_CALLER(testCallTaskSafepointPreserve, brixTaskSafepointPreserve));

static int gInterruptCalls = 0;
static bool gLastCanYield = false;
static uintptr_t gLastFP = 0;
static uintptr_t gLastPC = 0;

alignas(16) static const uint64_t gPoison[4] = {
    0xdeadbeefcafebabeULL,
    0xfeedfacebaadf00dULL,
    0x0badc0de12345678ULL,
    0x87654321a5a55a5aULL,
};

void brixServiceTaskInterrupts(bool canYield, uintptr_t fp, uintptr_t pc) {
    ++gInterruptCalls;
    gLastCanYield = canYield;
    gLastFP = fp;
    gLastPC = pc;
    testClobberQRegisters(gPoison);
}

static void require(bool ok, const char* message) {
    if (!ok) {
        std::fprintf(stderr, "%s\n", message);
        std::exit(1);
    }
}

static void verifyStub(
    const char* label,
    void (*caller)(const uint64_t*, uint64_t*, uintptr_t*, uintptr_t*),
    bool expectCanYield,
    int expectCalls) {
    alignas(16) uint64_t input[64];
    alignas(16) uint64_t output[64];
    std::memset(output, 0, sizeof(output));
    for (int i = 0; i < 32; ++i) {
        input[i * 2] = 0x1000000000000001ULL + static_cast<uint64_t>(i) * 0x0102030405060708ULL;
        input[i * 2 + 1] = 0x9000000000000001ULL + static_cast<uint64_t>(i) * 0x1112131415161718ULL;
    }
    uintptr_t expectedFP = 0;
    uintptr_t expectedPC = 0;
    caller(input, output, &expectedFP, &expectedPC);
    require(gInterruptCalls == expectCalls, "safepoint slow path did not run");
    require(gLastCanYield == expectCanYield, "safepoint canYield mismatch");
    require(gLastFP == expectedFP, "safepoint caller FP mismatch");
    require(gLastPC == expectedPC, "safepoint caller PC mismatch");
    for (int i = 0; i < 32; ++i) {
        if (output[i * 2] != input[i * 2] || output[i * 2 + 1] != input[i * 2 + 1]) {
            std::fprintf(
                stderr,
                "%s corrupted q%d: expected (%016llx, %016llx), got (%016llx, %016llx)\n",
                label,
                i,
                static_cast<unsigned long long>(input[i * 2]),
                static_cast<unsigned long long>(input[i * 2 + 1]),
                static_cast<unsigned long long>(output[i * 2]),
                static_cast<unsigned long long>(output[i * 2 + 1]));
            std::exit(1);
        }
    }
}

int main() {
    brixInterruptRequestedFlags = BrixInterruptSchedulerRequested;
    verifyStub("brixGCSafepointPreserve", testCallGCSafepointPreserve, false, 1);
    verifyStub("brixTaskSafepointPreserve", testCallTaskSafepointPreserve, true, 2);
    return 0;
}

#else

void brixServiceTaskInterrupts(bool, uintptr_t, uintptr_t) {
}

int main() {
    return 0;
}

#endif
