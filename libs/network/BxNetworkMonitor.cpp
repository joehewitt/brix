#include "include/BxNetwork.h"
#include "BxEvents/BxEventPipe.h"

#if defined(__APPLE__)
#include <Network/Network.h>
#include <dispatch/dispatch.h>
#endif

#include <atomic>
#include <memory>

struct BxNetworkState {
    std::atomic<int32_t> path{0};
    int eventWrite = -1;

    ~BxNetworkState() {
        if (eventWrite >= 0) {
            close(eventWrite);
        }
    }
};

struct BxNetworkHandle {
    std::shared_ptr<BxNetworkState> state;
    int eventRead = -1;
#if defined(__APPLE__)
    nw_path_monitor_t monitor = nullptr;
#endif
};

static BxNetworkHandle*
handleOf(void* pointer) {
    return static_cast<BxNetworkHandle*>(pointer);
}

static void
postPath(BxNetworkState& state, int32_t path) {
    state.path.store(path);
    uint8_t signal = 1;
    ssize_t written = write(state.eventWrite, &signal, 1);
    (void)written;
}

#if defined(__APPLE__)
static int32_t
flagsOf(nw_path_t path) {
    bool wifi = nw_path_uses_interface_type(path, nw_interface_type_wifi)
        || nw_path_uses_interface_type(path, nw_interface_type_wired);
    int32_t flags = 0;
    flags |= nw_path_get_status(path) == nw_path_status_satisfied ? kBxNetworkPathOnline : 0;
    flags |= wifi ? kBxNetworkPathWiFi : 0;
    flags |= nw_path_uses_interface_type(path, nw_interface_type_cellular) ? kBxNetworkPathCellular : 0;
    flags |= nw_path_is_expensive(path) ? kBxNetworkPathExpensive : 0;
    flags |= nw_path_is_constrained(path) ? kBxNetworkPathConstrained : 0;
    return flags;
}

static void
startMonitor(BxNetworkHandle& handle) {
    std::shared_ptr<BxNetworkState> state = handle.state;
    dispatch_queue_t queue = dispatch_queue_create("brix.network", DISPATCH_QUEUE_SERIAL);
    handle.monitor = nw_path_monitor_create();
    nw_path_monitor_set_queue(handle.monitor, queue);
    nw_path_monitor_set_update_handler(handle.monitor, ^(nw_path_t path) {
        postPath(*state, flagsOf(path));
    });
    nw_path_monitor_start(handle.monitor);
    dispatch_release(queue);
}

static void
stopMonitor(BxNetworkHandle& handle) {
    if (handle.monitor) {
        nw_path_monitor_cancel(handle.monitor);
        nw_release(handle.monitor);
    }
}
#else
static void
startMonitor(BxNetworkHandle& handle) {
    postPath(*handle.state, kBxNetworkPathOnline | kBxNetworkPathWiFi);
}

static void
stopMonitor(BxNetworkHandle&) {
}
#endif

extern "C" void*
brixNetworkMonitorCreate(void) {
    BxNetworkHandle* handle = new BxNetworkHandle();
    handle->state = std::make_shared<BxNetworkState>();
    int ends[2];
    if (bxOpenEventPipe(ends)) {
        handle->eventRead = ends[0];
        handle->state->eventWrite = ends[1];
        startMonitor(*handle);
    }
    return handle;
}

extern "C" void
brixNetworkMonitorRelease(void* pointer) {
    BxNetworkHandle* handle = handleOf(pointer);
    if (!handle) {
        return;
    }
    stopMonitor(*handle);
    delete handle;
}

extern "C" int32_t
brixNetworkMonitorGetEventDescriptor(void* pointer) {
    BxNetworkHandle* handle = handleOf(pointer);
    return handle ? handle->eventRead : -1;
}

extern "C" int32_t
brixNetworkMonitorDrainEvents(int32_t descriptor) {
    return bxDrainEventCount(descriptor);
}

extern "C" int32_t
brixNetworkMonitorGetPath(void* pointer) {
    BxNetworkHandle* handle = handleOf(pointer);
    return handle ? handle->state->path.load() : 0;
}
