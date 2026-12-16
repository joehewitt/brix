#include <BxEvents/BxTaskMutex.h>

#include <BxEvents/BxEvents.h>
#include <BxEvents/BxTask.h>
#include <BxEvents/BxTaskQueue.h>
#include <BxEvents/BxThread.h>

#include <sched.h>

static const uint32_t kBxTaskMutexUnlocked = 0;
static const uint32_t kBxTaskMutexLocked = 1;
static const uint32_t kBxTaskMutexHasWaiters = 2;
static const int kBxTaskMutexSpinCount = 128;

static const uint8_t kBxTaskMutexWaiterQueued = 0;
static const uint8_t kBxTaskMutexWaiterWaking = 1;
static const uint8_t kBxTaskMutexWaiterWoken = 2;

struct BxTaskMutexWaiter {
    BxTask* task;
    BxTaskMutexWaiter* next;
    std::atomic<uint8_t> waitState;
};

static inline void
bxTaskMutexCpuRelax() {
#if defined(__aarch64__)
    __asm__ volatile("isb" ::: "memory");
#elif defined(__x86_64__) || defined(__i386__)
    __asm__ volatile("pause" ::: "memory");
#else
    __asm__ volatile("" ::: "memory");
#endif
}

BxTaskMutex::BxTaskMutex() :
    state(kBxTaskMutexUnlocked),
    firstWaiter(NULL),
    lastWaiter(NULL)
{
}

bool
BxTaskMutex::tryLock() {
    uint32_t expected = kBxTaskMutexUnlocked;
    return state.compare_exchange_strong(
        expected,
        kBxTaskMutexLocked,
        std::memory_order_acquire,
        std::memory_order_relaxed);
}

void
BxTaskMutex::lock() {
    if (!tryLock()) {
        lockContended();
    }
}

void
BxTaskMutex::unlock() {
    uint32_t expected = kBxTaskMutexLocked;
    if (state.compare_exchange_strong(
            expected,
            kBxTaskMutexUnlocked,
            std::memory_order_release,
            std::memory_order_relaxed)) {
        return;
    }
    unlockContended();
}

void
BxTaskMutex::unlockContended() {
    waitersLock.lock();
    BxTaskMutexWaiter* waiter = firstWaiter;
    if (waiter) {
        firstWaiter = waiter->next;
        if (!firstWaiter) {
            lastWaiter = NULL;
        }
        waiter->next = NULL;
        waiter->waitState.store(kBxTaskMutexWaiterWaking, std::memory_order_release);
    }
    uint32_t clearMask = firstWaiter
        ? kBxTaskMutexLocked
        : (kBxTaskMutexLocked | kBxTaskMutexHasWaiters);
    state.fetch_and(~clearMask, std::memory_order_release);
    waitersLock.unlock();

    if (waiter) {
        waiter->task->getTaskQueue()->scheduleTask(waiter->task, true);
        waiter->waitState.store(kBxTaskMutexWaiterWoken, std::memory_order_release);
    }
}

void
BxTaskMutex::lockContended() {
    BxThread* thread = brixGetActiveThread();
    BxTask* task = thread ? thread->getActiveTask() : NULL;
    bool canSpin = !task || task->getTaskQueue()->getThreadCount() > 1;

    if (canSpin) {
        for (int spin = 0; spin < kBxTaskMutexSpinCount; ++spin) {
            uint32_t current = state.load(std::memory_order_relaxed);
            if ((current & kBxTaskMutexLocked) == 0) {
                if (state.compare_exchange_weak(
                        current,
                        current | kBxTaskMutexLocked,
                        std::memory_order_acquire,
                        std::memory_order_relaxed)) {
                    return;
                }
                continue;
            }
            bxTaskMutexCpuRelax();
        }
    }

    if (!task) {
        while (true) {
            uint32_t current = state.load(std::memory_order_relaxed);
            if ((current & kBxTaskMutexLocked) == 0) {
                if (state.compare_exchange_weak(
                        current,
                        current | kBxTaskMutexLocked,
                        std::memory_order_acquire,
                        std::memory_order_relaxed)) {
                    return;
                }
                continue;
            }
            sched_yield();
        }
    }

    BxTaskMutexWaiter waiter;
    waiter.task = task;
    waiter.next = NULL;
    waiter.waitState.store(kBxTaskMutexWaiterWoken, std::memory_order_relaxed);

    while (true) {
        thread->flushThreadLocalCallback();
        thread = brixGetActiveThread();

        waitersLock.lock();
        uint32_t current = state.load(std::memory_order_relaxed);
        bool acquired = false;
        while (true) {
            if ((current & kBxTaskMutexLocked) == 0) {
                uint32_t desired = kBxTaskMutexLocked | (firstWaiter ? kBxTaskMutexHasWaiters : 0);
                if (state.compare_exchange_weak(
                        current,
                        desired,
                        std::memory_order_acquire,
                        std::memory_order_relaxed)) {
                    acquired = true;
                    break;
                }
            } else if ((current & kBxTaskMutexHasWaiters) == 0) {
                if (state.compare_exchange_weak(
                        current,
                        current | kBxTaskMutexHasWaiters,
                        std::memory_order_relaxed,
                        std::memory_order_relaxed)) {
                    break;
                }
            } else {
                break;
            }
        }
        if (acquired) {
            waitersLock.unlock();
            return;
        }

        waiter.next = NULL;
        waiter.waitState.store(kBxTaskMutexWaiterQueued, std::memory_order_relaxed);
        if (lastWaiter) {
            lastWaiter->next = &waiter;
        } else {
            firstWaiter = &waiter;
        }
        lastWaiter = &waiter;
        waitersLock.unlock();

        thread->suspendTask(task, NULL, BxTaskGCStateBlocked, false, false);
        thread = brixGetActiveThread();

        uint8_t ws = waiter.waitState.load(std::memory_order_acquire);
        if (ws == kBxTaskMutexWaiterQueued) {
            waitersLock.lock();
            ws = waiter.waitState.load(std::memory_order_acquire);
            if (ws == kBxTaskMutexWaiterQueued) {
                removeWaiterLocked(&waiter);
                if (!firstWaiter) {
                    state.fetch_and(~kBxTaskMutexHasWaiters, std::memory_order_relaxed);
                }
                waiter.waitState.store(kBxTaskMutexWaiterWoken, std::memory_order_relaxed);
                ws = kBxTaskMutexWaiterWoken;
            }
            waitersLock.unlock();
        }
        if (ws == kBxTaskMutexWaiterWaking) {
            while (waiter.waitState.load(std::memory_order_acquire) != kBxTaskMutexWaiterWoken) {
                bxTaskMutexCpuRelax();
            }
        }

        if (canSpin) {
            for (int spin = 0; spin < kBxTaskMutexSpinCount; ++spin) {
                uint32_t now = state.load(std::memory_order_relaxed);
                if ((now & kBxTaskMutexLocked) == 0) {
                    if (state.compare_exchange_weak(
                            now,
                            now | kBxTaskMutexLocked,
                            std::memory_order_acquire,
                            std::memory_order_relaxed)) {
                        return;
                    }
                    continue;
                }
                bxTaskMutexCpuRelax();
            }
        } else {
            uint32_t now = state.load(std::memory_order_relaxed);
            while ((now & kBxTaskMutexLocked) == 0) {
                if (state.compare_exchange_weak(
                        now,
                        now | kBxTaskMutexLocked,
                        std::memory_order_acquire,
                        std::memory_order_relaxed)) {
                    return;
                }
            }
        }
    }
}

void
BxTaskMutex::removeWaiterLocked(BxTaskMutexWaiter* waiter) {
    BxTaskMutexWaiter* previous = NULL;
    for (BxTaskMutexWaiter* current = firstWaiter; current; current = current->next) {
        if (current == waiter) {
            if (previous) {
                previous->next = waiter->next;
            } else {
                firstWaiter = waiter->next;
            }
            if (lastWaiter == waiter) {
                lastWaiter = previous;
            }
            waiter->next = NULL;
            return;
        }
        previous = current;
    }
}
