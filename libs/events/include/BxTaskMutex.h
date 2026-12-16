#ifndef BX_TASK_MUTEX_H
#define BX_TASK_MUTEX_H

#include <BxEvents/BxLock.h>

#include <atomic>
#include <stdint.h>

struct BxTaskMutexWaiter;

class BxTaskMutex {
public:
    BxTaskMutex();

    bool tryLock();
    void lock();
    void unlock();

private:
    void lockContended();
    void unlockContended();
    void removeWaiterLocked(BxTaskMutexWaiter* waiter);

    std::atomic<uint32_t> state;
    BxLock waitersLock;
    BxTaskMutexWaiter* firstWaiter;
    BxTaskMutexWaiter* lastWaiter;
};

#endif
