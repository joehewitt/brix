#ifndef BX_EVENTPIPE_H
#define BX_EVENTPIPE_H

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <unistd.h>

inline bool
bxOpenEventPipe(int ends[2]) {
    if (pipe(ends) != 0) {
        return false;
    }
    for (int index = 0; index < 2; ++index) {
        fcntl(ends[index], F_SETFD, FD_CLOEXEC);
        fcntl(ends[index], F_SETFL, fcntl(ends[index], F_GETFL) | O_NONBLOCK);
    }
#ifdef F_SETNOSIGPIPE
    fcntl(ends[1], F_SETNOSIGPIPE, 1);
#endif
    return true;
}

inline int32_t
bxDrainEventCount(int descriptor) {
    uint8_t bytes[64];
    int32_t total = 0;
    while (true) {
        ssize_t count = read(descriptor, bytes, sizeof(bytes));
        if (count > 0) {
            total += static_cast<int32_t>(count);
        } else if (count == 0) {
            return total > 0 ? total : -1;
        } else if (errno != EINTR) {
            return total;
        }
    }
}

#endif
