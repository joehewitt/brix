#ifndef BX_NETWORK_H
#define BX_NETWORK_H

#include <stdbool.h>
#include <stdint.h>

#include <BxGC/BxGCAnnotations.h>

enum {
    kBxNetworkPathOnline = 1,
    kBxNetworkPathWiFi = 2,
    kBxNetworkPathCellular = 4,
    kBxNetworkPathExpensive = 8,
    kBxNetworkPathConstrained = 16,
};

extern "C" void* brixNetworkMonitorCreate(void);
extern "C" void brixNetworkMonitorRelease(void* monitor);

extern "C" BRIX_WITHOUT_GC int32_t brixNetworkMonitorGetEventDescriptor(void* monitor);
extern "C" int32_t brixNetworkMonitorDrainEvents(int32_t descriptor);
extern "C" BRIX_WITHOUT_GC int32_t brixNetworkMonitorGetPath(void* monitor);

#endif
