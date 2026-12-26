#include "BxCore/BxSystem.h"

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <vector>

#include <dirent.h>
#include <fcntl.h>
#include <glob.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <netdb.h>
#include <signal.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <TargetConditionals.h>
#include <crt_externs.h>
#include <dispatch/dispatch.h>
#include <mach-o/dyld.h>
#include <sys/attr.h>
#include <sys/clonefile.h>
#include <sys/mount.h>
#if TARGET_OS_OSX
#include <libproc.h>
#endif
#else
#include <linux/fs.h>
#include <mntent.h>
#include <sys/ioctl.h>
#include <sys/statvfs.h>
#include <sys/sysmacros.h>
#endif

extern "C" int
brixGetAddressInfo(
    const char* host,
    const char* service,
    int flags,
    int family,
    int socktype,
    int protocol,
    BxAddressInfo* out) {
    struct addrinfo hints = {};
    hints.ai_flags = flags;
    hints.ai_family = family;
    hints.ai_socktype = socktype;
    hints.ai_protocol = protocol;
    struct addrinfo* found = NULL;
    int error = getaddrinfo(host, service, &hints, &found);
    if (error != 0) {
        return error;
    }
    struct sockaddr* address = (struct sockaddr*)malloc(found->ai_addrlen);
    if (!address) {
        freeaddrinfo(found);
        return EAI_MEMORY;
    }
    memcpy(address, found->ai_addr, found->ai_addrlen);
    out->family = found->ai_family;
    out->socktype = found->ai_socktype;
    out->protocol = found->ai_protocol;
    out->addressLength = (uint32_t)found->ai_addrlen;
    out->address = address;
    freeaddrinfo(found);
    return 0;
}

extern "C" int
brixGetNetworkInterfaces(BxNetworkInterfaces* out) {
    *out = {};
    struct ifaddrs* found = NULL;
    if (getifaddrs(&found) != 0) {
        return -1;
    }
    size_t count = 0;
    for (struct ifaddrs* each = found; each; each = each->ifa_next) {
        count += each->ifa_addr && each->ifa_addr->sa_family == AF_INET;
    }
    BxNetworkInterface* interfaces
        = (BxNetworkInterface*)calloc(count + 1, sizeof(BxNetworkInterface));
    if (!interfaces) {
        freeifaddrs(found);
        errno = ENOMEM;
        return -1;
    }
    for (struct ifaddrs* each = found; each; each = each->ifa_next) {
        if (!each->ifa_addr || each->ifa_addr->sa_family != AF_INET) {
            continue;
        }
        struct sockaddr_in address;
        memcpy(&address, each->ifa_addr, sizeof(address));
        BxNetworkInterface* interface = &interfaces[out->count++];
        interface->name = each->ifa_name;
        interface->address = address.sin_addr.s_addr;
        interface->isUp = (each->ifa_flags & IFF_UP) != 0;
        interface->isLoopback = (each->ifa_flags & IFF_LOOPBACK) != 0;
        interface->isPointToPoint = (each->ifa_flags & IFF_POINTOPOINT) != 0;
    }
    out->interfaces = interfaces;
    out->handle = found;
    return 0;
}

extern "C" void
brixNetworkInterfacesFree(BxNetworkInterfaces* list) {
    freeifaddrs((struct ifaddrs*)list->handle);
    free(list->interfaces);
    *list = {};
}

// *************************************************************************************************

#if defined(__APPLE__)

static BxFileTime
fileTime(struct timespec time) {
    return {(int64_t)time.tv_sec, (int64_t)time.tv_nsec};
}

static int
copyFileStat(const struct stat& info, BxFileStat* out) {
    out->device = (uint64_t)(uint32_t)info.st_dev;
    out->inode = info.st_ino;
    out->mode = info.st_mode;
    out->linkCount = info.st_nlink;
    out->user = info.st_uid;
    out->group = info.st_gid;
    out->size = info.st_size;
    out->blocks = info.st_blocks;
    out->blockSize = info.st_blksize;
    out->accessed = fileTime(info.st_atimespec);
    out->modified = fileTime(info.st_mtimespec);
    out->changed = fileTime(info.st_ctimespec);
    out->created = fileTime(info.st_birthtimespec);
    return 0;
}

static int
fileStat(const char* path, bool followsLinks, BxFileStat* out) {
    struct stat info;
    if ((followsLinks ? stat(path, &info) : lstat(path, &info)) != 0) {
        return -1;
    }
    return copyFileStat(info, out);
}

static int
openFileStat(int fd, BxFileStat* out) {
    struct stat info;
    if (fstat(fd, &info) != 0) {
        return -1;
    }
    return copyFileStat(info, out);
}

#else

static BxFileTime
fileTime(struct statx_timestamp time) {
    return {(int64_t)time.tv_sec, (int64_t)time.tv_nsec};
}

static int
fileStatAt(int fd, const char* path, int flags, BxFileStat* out) {
    struct statx info;
    if (statx(fd, path, flags, STATX_BASIC_STATS | STATX_BTIME, &info) != 0) {
        return -1;
    }
    out->device = makedev(info.stx_dev_major, info.stx_dev_minor);
    out->inode = info.stx_ino;
    out->mode = info.stx_mode;
    out->linkCount = info.stx_nlink;
    out->user = info.stx_uid;
    out->group = info.stx_gid;
    out->size = (int64_t)info.stx_size;
    out->blocks = (int64_t)info.stx_blocks;
    out->blockSize = info.stx_blksize;
    out->accessed = fileTime(info.stx_atime);
    out->modified = fileTime(info.stx_mtime);
    out->changed = fileTime(info.stx_ctime);
    out->created = (info.stx_mask & STATX_BTIME) ? fileTime(info.stx_btime) : BxFileTime{0, 0};
    return 0;
}

static int
fileStat(const char* path, bool followsLinks, BxFileStat* out) {
    return fileStatAt(AT_FDCWD, path, followsLinks ? 0 : AT_SYMLINK_NOFOLLOW, out);
}

static int
openFileStat(int fd, BxFileStat* out) {
    return fileStatAt(fd, "", AT_EMPTY_PATH, out);
}

#endif

extern "C" int
brixStat(const char* path, BxFileStat* out) {
    return fileStat(path, true, out);
}

extern "C" int
brixLinkStat(const char* path, BxFileStat* out) {
    return fileStat(path, false, out);
}

extern "C" int
brixStatFile(int fd, BxFileStat* out) {
    return openFileStat(fd, out);
}

extern "C" int
brixGlob(const char* pattern, BxGlob* out) {
    *out = {};
    glob_t* found = (glob_t*)calloc(1, sizeof(glob_t));
    if (!found) {
        return GLOB_NOSPACE;
    }
    int error = glob(pattern, GLOB_TILDE, NULL, found);
    if (error != 0) {
        globfree(found);
        free(found);
        return error;
    }
    out->count = found->gl_pathc;
    out->paths = found->gl_pathv;
    out->handle = found;
    return 0;
}

extern "C" void
brixGlobFree(BxGlob* glob) {
    glob_t* found = (glob_t*)glob->handle;
    if (found) {
        globfree(found);
        free(found);
    }
    *glob = {};
}

extern "C" int
brixRenameExclusive(const char* from, const char* to) {
#if defined(__APPLE__)
    return renamex_np(from, to, RENAME_EXCL);
#else
    return renameat2(AT_FDCWD, from, AT_FDCWD, to, RENAME_NOREPLACE);
#endif
}

extern "C" int
brixCloneFile(const char* from, const char* to) {
#if defined(__APPLE__)
    return clonefile(from, to, 0);
#else
    int source = open(from, O_RDONLY | O_CLOEXEC);
    if (source < 0) {
        return -1;
    }
    struct stat info;
    int target = fstat(source, &info) == 0
        ? open(to, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, info.st_mode & 07777)
        : -1;
    if (target < 0) {
        int error = errno;
        close(source);
        errno = error;
        return -1;
    }
    int status = ioctl(target, FICLONE, source);
    int error = errno;
    close(source);
    close(target);
    if (status != 0) {
        unlink(to);
        errno = error;
        return -1;
    }
    return 0;
#endif
}

extern "C" int
brixExecutablePath(char* buffer, uint32_t size) {
#if defined(__APPLE__)
    return _NSGetExecutablePath(buffer, &size);
#else
    ssize_t length = readlink("/proc/self/exe", buffer, size);
    if (length < 0 || (size_t)length >= size) {
        return -1;
    }
    buffer[length] = 0;
    return 0;
#endif
}

extern "C" int
brixSetFileModified(const char* path, int64_t seconds, int64_t nanoseconds) {
    struct timespec times[2] = {};
    times[0].tv_nsec = UTIME_OMIT;
    times[1].tv_sec = (time_t)seconds;
    times[1].tv_nsec = (long)nanoseconds;
    return utimensat(AT_FDCWD, path, times, 0);
}

extern "C" int
brixSyncFile(int fd) {
#if defined(__APPLE__)
    if (fcntl(fd, F_FULLFSYNC) == 0) {
        return 0;
    }
    if (errno != ENOTSUP && errno != ENOTTY && errno != EINVAL) {
        return -1;
    }
#endif
    return fsync(fd);
}

extern "C" int
brixDropFileCache(int fd) {
#if defined(__APPLE__)
    struct stat info;
    if (fstat(fd, &info) != 0) {
        return -1;
    }
    if (info.st_size == 0) {
        return 0;
    }
    void* mapped = mmap(NULL, (size_t)info.st_size, PROT_READ, MAP_SHARED, fd, 0);
    if (mapped == MAP_FAILED) {
        return -1;
    }
    int status = msync(mapped, (size_t)info.st_size, MS_INVALIDATE);
    int error = errno;
    munmap(mapped, (size_t)info.st_size);
    errno = error;
    return status;
#else
    int error = posix_fadvise(fd, 0, 0, POSIX_FADV_DONTNEED);
    if (error != 0) {
        errno = error;
        return -1;
    }
    return 0;
#endif
}

extern "C" int
brixTryLockFile(int fd) {
    return flock(fd, LOCK_EX | LOCK_NB);
}

struct VolumeText {
    char mount[1024];
    char device[1024];
    char format[64];
    char name[1024];
    char identifier[64];
};

static void
copyText(char* out, size_t size, const char* text) {
    snprintf(out, size, "%s", text);
}

static VolumeText*
prepareVolumeInfo(BxVolumeInfo* out) {
    VolumeText* text = (VolumeText*)calloc(1, sizeof(VolumeText));
    *out = {};
    if (!text) {
        errno = ENOMEM;
        return NULL;
    }
    out->mount = text->mount;
    out->device = text->device;
    out->format = text->format;
    out->name = text->name;
    out->identifier = text->identifier;
    out->handle = text;
    return text;
}

extern "C" void
brixVolumeInfoFree(BxVolumeInfo* info) {
    free(info->handle);
    *info = {};
}

#if defined(__APPLE__)

static void
copyVolumeAttributes(const char* mount, VolumeText* out) {
    struct attrlist wanted = {};
    wanted.bitmapcount = ATTR_BIT_MAP_COUNT;
    wanted.volattr = ATTR_VOL_INFO | ATTR_VOL_NAME;
    struct __attribute__((packed, aligned(4))) {
        uint32_t length;
        attrreference_t name;
        char text[1024];
    } named = {};
    if (getattrlist(mount, &wanted, &named, sizeof(named), 0) == 0 && named.name.attr_length > 0) {
        copyText(out->name, sizeof(out->name), (const char*)&named.name + named.name.attr_dataoffset);
    }
    wanted.volattr = ATTR_VOL_INFO | ATTR_VOL_UUID;
    struct __attribute__((packed, aligned(4))) {
        uint32_t length;
        uint8_t uuid[16];
    } identified = {};
    if (getattrlist(mount, &wanted, &identified, sizeof(identified), 0) != 0) {
        return;
    }
    if (identified.length < sizeof(identified)) {
        return;
    }
    char* cursor = out->identifier;
    for (int index = 0; index < 16; ++index) {
        if (index == 4 || index == 6 || index == 8 || index == 10) {
            *cursor++ = '-';
        }
        cursor += snprintf(cursor, 3, "%02X", identified.uuid[index]);
    }
}

extern "C" int
brixGetVolumeInfo(const char* path, BxVolumeInfo* out) {
    struct statfs info;
    if (statfs(path, &info) != 0) {
        return -1;
    }
    VolumeText* text = prepareVolumeInfo(out);
    if (!text) {
        return -1;
    }
    out->capacity = (int64_t)info.f_blocks * (int64_t)info.f_bsize;
    out->available = (int64_t)info.f_bavail * (int64_t)info.f_bsize;
    out->isReadOnly = (info.f_flags & MNT_RDONLY) != 0;
    out->isLocal = (info.f_flags & MNT_LOCAL) != 0;
    copyText(text->mount, sizeof(text->mount), info.f_mntonname);
    copyText(text->device, sizeof(text->device), info.f_mntfromname);
    copyText(text->format, sizeof(text->format), info.f_fstypename);
    copyVolumeAttributes(info.f_mntonname, text);
    return 0;
}

#else

static bool
isUnder(const char* path, const char* mount) {
    size_t length = strlen(mount);
    if (length == 1) {
        return true;
    }
    return strncmp(path, mount, length) == 0 && (path[length] == '/' || path[length] == 0);
}

extern "C" int
brixGetVolumeInfo(const char* path, BxVolumeInfo* out) {
    struct statvfs info;
    if (statvfs(path, &info) != 0) {
        return -1;
    }
    char* full = realpath(path, NULL);
    if (!full) {
        return -1;
    }
    VolumeText* text = prepareVolumeInfo(out);
    if (!text) {
        free(full);
        return -1;
    }
    FILE* mounts = setmntent("/proc/self/mounts", "r");
    if (mounts) {
        struct mntent entry;
        char scratch[4096];
        while (getmntent_r(mounts, &entry, scratch, sizeof(scratch))) {
            if (isUnder(full, entry.mnt_dir) && strlen(entry.mnt_dir) >= strlen(text->mount)) {
                copyText(text->mount, sizeof(text->mount), entry.mnt_dir);
                copyText(text->device, sizeof(text->device), entry.mnt_fsname);
                copyText(text->format, sizeof(text->format), entry.mnt_type);
            }
        }
        endmntent(mounts);
    }
    free(full);
    const char* slash = strrchr(text->mount, '/');
    copyText(text->name, sizeof(text->name), slash && slash[1] ? slash + 1 : text->mount);
    out->capacity = (int64_t)info.f_blocks * (int64_t)info.f_frsize;
    out->available = (int64_t)info.f_bavail * (int64_t)info.f_frsize;
    out->isReadOnly = (info.f_flag & ST_RDONLY) != 0;
    out->isLocal = strncmp(text->format, "nfs", 3) != 0 && strcmp(text->format, "cifs") != 0
        && strcmp(text->format, "smb3") != 0;
    return 0;
}

#endif

// *************************************************************************************************

extern "C" char**
brixEnvironment() {
#if defined(__APPLE__)
    return *_NSGetEnviron();
#else
    return environ;
#endif
}

static void
addStream(posix_spawn_file_actions_t* actions, int32_t source, int target, int flags) {
    if (source >= 0) {
        posix_spawn_file_actions_adddup2(actions, source, target);
    } else if (source == -2) {
        posix_spawn_file_actions_addopen(actions, target, "/dev/null", flags, 0);
    } else {
#if defined(__APPLE__)
        posix_spawn_file_actions_addinherit_np(actions, target);
#endif
    }
}

static int
addDirectory(posix_spawn_file_actions_t* actions, const char* directory) {
#if defined(__APPLE__) && !TARGET_OS_OSX
    (void)actions;
    (void)directory;
    return ENOTSUP;
#elif defined(__APPLE__)
    return posix_spawn_file_actions_addchdir(actions, directory);
#else
    return posix_spawn_file_actions_addchdir_np(actions, directory);
#endif
}

extern "C" int32_t
brixSpawn(
    const char* name,
    char* const* argv,
    char* const* envp,
    const char* directory,
    const int32_t* streams,
    const int32_t* passed,
    int32_t passedCount,
    int32_t leadsGroup) {
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    int error = directory && directory[0] ? addDirectory(&actions, directory) : 0;
    if (error != 0) {
        posix_spawn_file_actions_destroy(&actions);
        return -error;
    }
    addStream(&actions, streams[0], 0, O_RDONLY);
    addStream(&actions, streams[1], 1, O_WRONLY);
    addStream(&actions, streams[2], 2, O_WRONLY);
    for (int32_t index = 0; index < passedCount; index++) {
        posix_spawn_file_actions_adddup2(&actions, passed[index], 3 + index);
    }
#if !defined(__APPLE__)
    posix_spawn_file_actions_addclosefrom_np(&actions, 3 + passedCount);
#endif

    posix_spawnattr_t attributes;
    posix_spawnattr_init(&attributes);
    short flags = POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK;
#if defined(__APPLE__)
    flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
    if (leadsGroup) {
        flags |= POSIX_SPAWN_SETPGROUP;
        posix_spawnattr_setpgroup(&attributes, 0);
    }
    posix_spawnattr_setflags(&attributes, flags);
    sigset_t defaults;
    sigfillset(&defaults);
    posix_spawnattr_setsigdefault(&attributes, &defaults);
    sigset_t mask;
    sigemptyset(&mask);
    posix_spawnattr_setsigmask(&attributes, &mask);

    pid_t child = 0;
    error = posix_spawnp(&child, name, &actions, &attributes, argv, envp);
    posix_spawnattr_destroy(&attributes);
    posix_spawn_file_actions_destroy(&actions);
    return error != 0 ? -error : child;
}

#if defined(__APPLE__) && TARGET_OS_OSX

static int32_t
listProcesses(uint32_t kind, int32_t value, int32_t* pids, int32_t capacity) {
    int filled = proc_listpids(kind, (uint32_t)value, pids, capacity * (int)sizeof(int32_t));
    return filled <= 0 ? filled : filled / (int32_t)sizeof(int32_t);
}

extern "C" int32_t
brixChildProcesses(int32_t parent, int32_t* pids, int32_t capacity) {
    return listProcesses(PROC_PPID_ONLY, parent, pids, capacity);
}

extern "C" int32_t
brixProcessGroupMembers(int32_t group, int32_t* pids, int32_t capacity) {
    return listProcesses(PROC_PGRP_ONLY, group, pids, capacity);
}

extern "C" int32_t
brixProcessDirectory(int32_t pid, char* buffer, uint32_t size) {
    struct proc_vnodepathinfo info;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, sizeof(info)) != (int)sizeof(info)) {
        return -1;
    }
    size_t length = strlen(info.pvi_cdir.vip_path);
    if (length == 0 || length >= size) {
        return -1;
    }
    memcpy(buffer, info.pvi_cdir.vip_path, length + 1);
    return (int32_t)length;
}

extern "C" int64_t
brixProcessStarted(int32_t pid) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != (int)sizeof(info)) {
        return -1;
    }
    return (int64_t)info.pbi_start_tvsec * 1000000 + (int64_t)info.pbi_start_tvusec;
}

#elif defined(__APPLE__)

extern "C" int32_t
brixChildProcesses(int32_t, int32_t*, int32_t) {
    errno = ENOTSUP;
    return -1;
}

extern "C" int32_t
brixProcessGroupMembers(int32_t, int32_t*, int32_t) {
    errno = ENOTSUP;
    return -1;
}

extern "C" int32_t
brixProcessDirectory(int32_t, char*, uint32_t) {
    errno = ENOTSUP;
    return -1;
}

extern "C" int64_t
brixProcessStarted(int32_t) {
    errno = ENOTSUP;
    return -1;
}

#else

static int32_t
listProcesses(bool byGroup, int32_t value, int32_t* pids, int32_t capacity) {
    DIR* processes = opendir("/proc");
    if (!processes) {
        return -1;
    }
    int32_t count = 0;
    while (struct dirent* entry = readdir(processes)) {
        char* end = NULL;
        long pid = strtol(entry->d_name, &end, 10);
        if (pid <= 0 || *end) {
            continue;
        }
        char path[64];
        snprintf(path, sizeof(path), "/proc/%ld/stat", pid);
        int file = open(path, O_RDONLY | O_CLOEXEC);
        if (file < 0) {
            continue;
        }
        char line[512];
        ssize_t length = read(file, line, sizeof(line) - 1);
        close(file);
        if (length <= 0) {
            continue;
        }
        line[length] = 0;
        const char* name = strrchr(line, ')');
        char state = 0;
        int parent = 0;
        int group = 0;
        if (!name || sscanf(name + 1, " %c %d %d", &state, &parent, &group) != 3) {
            continue;
        }
        if ((byGroup ? group : parent) != value) {
            continue;
        }
        if (count == capacity) {
            break;
        }
        pids[count++] = (int32_t)pid;
    }
    closedir(processes);
    return count;
}

extern "C" int32_t
brixChildProcesses(int32_t parent, int32_t* pids, int32_t capacity) {
    return listProcesses(false, parent, pids, capacity);
}

extern "C" int32_t
brixProcessGroupMembers(int32_t group, int32_t* pids, int32_t capacity) {
    return listProcesses(true, group, pids, capacity);
}

extern "C" int32_t
brixProcessDirectory(int32_t pid, char* buffer, uint32_t size) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/cwd", pid);
    ssize_t length = readlink(path, buffer, size);
    if (length <= 0 || (size_t)length >= size) {
        return -1;
    }
    buffer[length] = 0;
    return (int32_t)length;
}

extern "C" int64_t
brixProcessStarted(int32_t pid) {
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/stat", pid);
    int file = open(path, O_RDONLY | O_CLOEXEC);
    if (file < 0) {
        return -1;
    }
    char line[1024];
    ssize_t length = read(file, line, sizeof(line) - 1);
    close(file);
    if (length <= 0) {
        return -1;
    }
    line[length] = 0;
    const char* name = strrchr(line, ')');
    char state = 0;
    long long started = 0;
    if (!name ||
        sscanf(
            name + 1,
            " %c %*d %*d %*d %*d %*d %*u %*u %*u %*u %*u %*u %*u %*d %*d %*d %*d %*d %*d %lld",
            &state,
            &started) != 2 ||
        state == 'Z') {
        return -1;
    }
    return started;
}

#endif

static int64_t
timeNanoseconds(const struct timeval& time) {
    return (int64_t)time.tv_sec * 1000000000 + (int64_t)time.tv_usec * 1000;
}

extern "C" int
brixReapProcess(int32_t pid, BxProcessUsage* out) {
    memset(out, 0, sizeof(*out));
#if defined(__APPLE__) && TARGET_OS_OSX
    struct rusage_info_v4 counters;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t*)&counters) == 0) {
        out->instructions = counters.ri_instructions;
        out->cycles = counters.ri_cycles;
    }
#endif
    int status = 0;
    struct rusage usage;
    pid_t reaped;
    do {
        reaped = wait4(pid, &status, 0, &usage);
    } while (reaped < 0 && errno == EINTR);
    if (reaped < 0) {
        return errno;
    }
    if (WIFSIGNALED(status)) {
        out->signal = WTERMSIG(status);
    } else {
        out->exitCode = WEXITSTATUS(status);
    }
    out->userNanoseconds = timeNanoseconds(usage.ru_utime);
    out->systemNanoseconds = timeNanoseconds(usage.ru_stime);
    out->involuntarySwitches = usage.ru_nivcsw;
    return 0;
}

extern "C" int
brixSetSignalIgnored(int number, int ignored) {
    struct sigaction action = {};
    action.sa_handler = ignored ? SIG_IGN : SIG_DFL;
    sigemptyset(&action.sa_mask);
    return sigaction(number, &action, NULL);
}

struct BxMemoryPressureWatcher {
    int readFd;
    int writeFd;
};

static std::mutex gMemoryPressureLock;
static std::vector<BxMemoryPressureWatcher> gMemoryPressureWatchers;

extern "C" void
brixNoteMemoryPressure(int32_t level) {
    uint8_t byte = static_cast<uint8_t>(level);
    std::lock_guard<std::mutex> guard(gMemoryPressureLock);
    for (const BxMemoryPressureWatcher& watcher : gMemoryPressureWatchers) {
        ssize_t written = write(watcher.writeFd, &byte, 1);
        (void)written;
    }
}

#if defined(__APPLE__)
static void
brixMemoryPressureEvent(void* context) {
    unsigned long flags = dispatch_source_get_data(static_cast<dispatch_source_t>(context));
    brixNoteMemoryPressure(flags & DISPATCH_MEMORYPRESSURE_CRITICAL ? 2 : 1);
}
#endif

static void
brixStartMemoryPressureSource() {
#if defined(__APPLE__)
    static std::once_flag once;
    std::call_once(once, []() {
        dispatch_source_t source = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_MEMORYPRESSURE,
            0,
            DISPATCH_MEMORYPRESSURE_WARN | DISPATCH_MEMORYPRESSURE_CRITICAL,
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        if (!source) {
            return;
        }
        dispatch_set_context(source, source);
        dispatch_source_set_event_handler_f(source, brixMemoryPressureEvent);
        dispatch_resume(source);
    });
#endif
}

extern "C" int32_t
brixWatchMemoryPressure() {
    int ends[2];
    if (pipe(ends) != 0) {
        return -1;
    }
    for (int end : ends) {
        fcntl(end, F_SETFD, FD_CLOEXEC);
        fcntl(end, F_SETFL, fcntl(end, F_GETFL) | O_NONBLOCK);
    }
    {
        std::lock_guard<std::mutex> guard(gMemoryPressureLock);
        gMemoryPressureWatchers.push_back({ends[0], ends[1]});
    }
    brixStartMemoryPressureSource();
    return ends[0];
}

extern "C" void
brixUnwatchMemoryPressure(int32_t fd) {
    std::lock_guard<std::mutex> guard(gMemoryPressureLock);
    for (auto watcher = gMemoryPressureWatchers.begin(); watcher != gMemoryPressureWatchers.end(); ++watcher) {
        if (watcher->readFd == fd) {
            close(watcher->writeFd);
            gMemoryPressureWatchers.erase(watcher);
            return;
        }
    }
}

extern "C" int32_t
brixTakeMemoryPressure(int32_t fd) {
    uint8_t bytes[64];
    int32_t level = 0;
    while (true) {
        ssize_t count = read(fd, bytes, sizeof(bytes));
        if (count > 0) {
            for (ssize_t index = 0; index < count; ++index) {
                level = bytes[index] > level ? bytes[index] : level;
            }
        } else if (count == 0) {
            return level ? level : -1;
        } else if (errno != EINTR) {
            return level;
        }
    }
}
