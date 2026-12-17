/*
 * lfa-camera-v4l2: userspace camera bridge for Linux for Android.
 *
 * Android exposes cameras through the framework, not as V4L2 device nodes.
 * proot guests cannot create /dev/video* either.  This preload turns the
 * frames produced by `scrcpy --video-source=camera --v4l2-sink` into a
 * normal-looking V4L2 capture device for unmodified Linux applications.
 *
 * Two roles share one source file:
 *
 *   LFA_CAMERA_ROLE=sink     loaded into the scrcpy process.  The ffmpeg
 *                            v4l2 muxer opens /dev/video0 and writes
 *                            YUV420P frames there; we write them into a
 *                            shared-memory ring instead.
 *
 *   LFA_CAMERA_ROLE=capture  loaded into guest applications via
 *                            /etc/ld.so.preload.  open("/dev/video0"),
 *                            the V4L2 ioctls, mmap buffers, read(), poll()
 *                            and the sysfs camera entries are served from
 *                            the same ring.
 *
 * This is deliberately a userspace device.  It is not a kernel driver and
 * it does not create a real character device, but the V4L2 surface is what
 * applications actually consume.  Only MMAP streaming is implemented;
 * formats are converted from the YUV420P source on demand.
 *
 * Build: see lib/build-camera-shim.sh
 * License: same as the rest of Linux for Android.
 */

#define _GNU_SOURCE

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/poll.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#include <linux/videodev2.h>
#include <linux/stat.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

#define LFA_CAM_SHM_MAGIC 0x4c464156u /* "LFAV" */
#define LFA_CAM_SHM_VERSION 1u
#define LFA_CAM_SLOTS 3u
#define LFA_CAM_MAX_HANDLES 8192
#define LFA_CAM_MAX_BUFS 8
#define LFA_CAM_DEFAULT_DEVICE "/dev/video0"
#define LFA_CAM_DEFAULT_SHM "/tmp/lfa-camera/v4l2.shm"
#define LFA_CAM_DEFAULT_SYSFS "/tmp/lfa-camera/sysfs"
#define LFA_CAM_DEFAULT_FAKEDEV "/tmp/lfa-camera/fake-dev"

struct lfa_cam_header {
    uint32_t magic;
    uint32_t version;
    uint32_t width;
    uint32_t height;
    uint32_t pixfmt;
    uint32_t bytesperline;
    uint32_t frame_size;
    uint32_t slot_count;
    uint32_t slot_size;
    uint32_t data_offset;
    uint32_t fps_num;
    uint32_t fps_den;
    volatile uint32_t seq;
    volatile uint32_t active;
    volatile uint32_t producer;
    uint32_t reserved[20];
};

struct lfa_cam_slot {
    volatile uint32_t seq;
    uint32_t size;
    uint64_t timestamp_ns;
    uint64_t pad;
};

struct lfa_cam_handle {
    int appfd;
    int memfd;
    int refs;
    int shm_fd;
    struct lfa_cam_header *shm;
    size_t shm_len;
    int width;
    int height;
    int pixfmt;
    int streaming;
    int nonblock;
    int buffer_count;
    int queued[LFA_CAM_MAX_BUFS];
    int queued_head;
    int queued_tail;
    uint32_t last_seq;
    uint8_t *src;
    size_t src_size;
    int fps_num;
    int fps_den;
};

#ifdef __BIONIC__
typedef int lfa_ioctl_req_t;
#else
typedef unsigned long lfa_ioctl_req_t;
#endif

static int g_role; /* 0 unknown, 1 sink, 2 capture */
static int g_ready;
static char g_device[PATH_MAX];
static char g_shm_path[PATH_MAX];
static char g_sysfs_path[PATH_MAX];
static char g_fakedev_path[PATH_MAX];
static char g_sysfs_devchar_path[PATH_MAX];
static char g_sysfs_devices_path[PATH_MAX];
static int g_lock;
static int g_init_lock;

static int g_sink_fds[64];
static int g_sink_shm_fd = -1;
static struct lfa_cam_header *g_sink_shm;
static size_t g_sink_shm_len;
static uint32_t g_sink_next_seq;
static int g_sink_slots = (int)LFA_CAM_SLOTS;
static long g_page_size;

static struct lfa_cam_handle *g_handles[LFA_CAM_MAX_HANDLES];

static long xsyscall(long n, long a, long b, long c, long d, long e, long f) {
    return syscall(n, a, b, c, d, e, f);
}

static int x_openat(int dirfd, const char *path, int flags, mode_t mode) {
    return (int)xsyscall(SYS_openat, dirfd, (long)path, flags, mode, 0, 0);
}

static int x_close(int fd) {
    return (int)xsyscall(SYS_close, fd, 0, 0, 0, 0, 0);
}

static ssize_t x_read(int fd, void *buf, size_t len) {
    return (ssize_t)xsyscall(SYS_read, fd, (long)buf, len, 0, 0, 0);
}

static ssize_t x_write(int fd, const void *buf, size_t len) {
    return (ssize_t)xsyscall(SYS_write, fd, (long)buf, len, 0, 0, 0);
}

static ssize_t x_pwrite(int fd, const void *buf, size_t len, off_t off) {
#ifdef SYS_pwrite64
    return (ssize_t)xsyscall(SYS_pwrite64, fd, (long)buf, len, (long)off, 0, 0);
#else
    return (ssize_t)xsyscall(SYS_pwrite, fd, (long)buf, len, (long)off, 0, 0);
#endif
}

static int x_ftruncate(int fd, off_t len) {
#ifdef SYS_ftruncate64
    return (int)xsyscall(SYS_ftruncate64, fd, (long)len, 0, 0, 0, 0);
#else
    return (int)xsyscall(SYS_ftruncate, fd, (long)len, 0, 0, 0, 0);
#endif
}

static void *x_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off) {
#ifdef SYS_mmap
    return (void *)xsyscall(SYS_mmap, (long)addr, len, prot, flags, fd, off);
#else
    /* 32-bit: mmap2 takes a page offset.  This shim targets 64-bit guests;
     * the fallback keeps the source buildable and is exact for aligned
     * offsets, which is all this file uses. */
    return (void *)xsyscall(SYS_mmap2, (long)addr, len, prot, flags, fd,
                            off / (g_page_size ? g_page_size : 4096));
#endif
}

static int x_munmap(void *addr, size_t len) {
    return (int)xsyscall(SYS_munmap, (long)addr, len, 0, 0, 0, 0);
}

static int x_poll_real(struct pollfd *fds, nfds_t nfds, int timeout_ms) {
#ifdef SYS_poll
    return (int)xsyscall(SYS_poll, (long)fds, nfds, timeout_ms, 0, 0, 0);
#else
    struct timespec ts, *tsp = NULL;
    if (timeout_ms >= 0) {
        ts.tv_sec = timeout_ms / 1000;
        ts.tv_nsec = (timeout_ms % 1000) * 1000000L;
        tsp = &ts;
    }
    return (int)xsyscall(SYS_ppoll, (long)fds, nfds, (long)tsp, 0, 0, 0);
#endif
}

static int x_nanosleep_ms(long ms) {
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (ms % 1000) * 1000000L;
    return (int)xsyscall(SYS_nanosleep, (long)&ts, 0, 0, 0, 0, 0);
}

static uint64_t x_now_ns(void) {
    struct timespec ts;
#ifdef SYS_clock_gettime
    if (xsyscall(SYS_clock_gettime, CLOCK_MONOTONIC, (long)&ts, 0, 0, 0, 0) != 0)
        return 0;
#else
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
        return 0;
#endif
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static void lock_table(void) {
    while (__atomic_test_and_set(&g_lock, __ATOMIC_ACQUIRE))
        ;
}

static void unlock_table(void) {
    __atomic_clear(&g_lock, __ATOMIC_RELEASE);
}

static int memfd_create_compat(const char *name, unsigned int flags) {
#ifdef SYS_memfd_create
    return (int)xsyscall(SYS_memfd_create, (long)name, flags, 0, 0, 0, 0);
#elif defined(__aarch64__)
    return (int)xsyscall(279, (long)name, flags, 0, 0, 0, 0);
#elif defined(__x86_64__)
    return (int)xsyscall(319, (long)name, flags, 0, 0, 0, 0);
#elif defined(__arm__)
    return (int)xsyscall(385, (long)name, flags, 0, 0, 0, 0);
#else
    (void)name;
    (void)flags;
    errno = ENOSYS;
    return -1;
#endif
}

static void copy_env(char *dst, size_t n, const char *name, const char *def) {
    const char *v = getenv(name);
    if (!v || !*v)
        v = def;
    snprintf(dst, n, "%s", v);
}

static int g_role_fixed;

static void load_config_env(void) {
    const char *role;
    g_page_size = sysconf(_SC_PAGESIZE);
    if (g_page_size <= 0)
        g_page_size = 4096;
    copy_env(g_device, sizeof(g_device), "LFA_CAMERA_DEVICE", LFA_CAM_DEFAULT_DEVICE);
    copy_env(g_shm_path, sizeof(g_shm_path), "LFA_CAMERA_SHM", LFA_CAM_DEFAULT_SHM);
    copy_env(g_sysfs_path, sizeof(g_sysfs_path), "LFA_CAMERA_FAKE_SYSFS", LFA_CAM_DEFAULT_SYSFS);
    copy_env(g_fakedev_path, sizeof(g_fakedev_path), "LFA_CAMERA_FAKE_DEV", LFA_CAM_DEFAULT_FAKEDEV);
    snprintf(g_sysfs_devchar_path, sizeof(g_sysfs_devchar_path), "%s/dev-char/81:0", g_sysfs_path);
    snprintf(g_sysfs_devices_path, sizeof(g_sysfs_devices_path), "%s/devices/lfa-camera", g_sysfs_path);

    role = getenv("LFA_CAMERA_ROLE");
    if (role && strcmp(role, "sink") == 0) {
        g_role = 1;
        g_role_fixed = 1;
    } else if (role && strcmp(role, "capture") == 0) {
        g_role = 2;
        g_role_fixed = 1;
    } else {
        const char *sink = getenv("LFA_CAMERA_SINK");
        if (sink) {
            g_role = (*sink == '1') ? 1 : 2;
            g_role_fixed = 1;
        } else {
            g_role = 2;
            g_role_fixed = 0;
        }
    }
    if (getenv("LFA_CAMERA_DEBUG"))
        fprintf(stderr, "lfa-camera: role=%d shm=%s\n", g_role, g_shm_path);
}

static void init_config(void) {
    if (__atomic_load_n(&g_ready, __ATOMIC_ACQUIRE)) {
        if (!g_role_fixed) {
            /* bionic libc opens /dev/__properties__ before it publishes the
             * process environment.  Re-read once the real environment is
             * visible; this is what makes LD_PRELOAD role selection work. */
            if (getenv("LFA_CAMERA_ROLE") || getenv("LFA_CAMERA_SINK")) {
                while (__atomic_test_and_set(&g_init_lock, __ATOMIC_ACQUIRE))
                    ;
                load_config_env();
                __atomic_clear(&g_init_lock, __ATOMIC_RELEASE);
            }
        }
        return;
    }
    while (__atomic_test_and_set(&g_init_lock, __ATOMIC_ACQUIRE))
        ;
    if (g_ready) {
        __atomic_clear(&g_init_lock, __ATOMIC_RELEASE);
        return;
    }
    load_config_env();
    __atomic_store_n(&g_ready, 1, __ATOMIC_RELEASE);
    __atomic_clear(&g_init_lock, __ATOMIC_RELEASE);
}

static size_t align_up(size_t v, size_t a) {
    return (v + a - 1) / a * a;
}

static int is_device_path(const char *path) {
    if (!path)
        return 0;
    init_config();
    if (strcmp(path, g_device) == 0)
        return 1;
    /* Apps sometimes try video0..video9 while probing. */
    if (strncmp(path, "/dev/video", 10) == 0) {
        const char *p = path + 10;
        if (!*p)
            return 0;
        while (*p) {
            if (*p < '0' || *p > '9')
                return 0;
            p++;
        }
        return 1;
    }
    return 0;
}

static int is_dev_dir(const char *path) {
    return path && (strcmp(path, "/dev") == 0 || strcmp(path, "/dev/") == 0);
}

static int has_prefix(const char *s, const char *p) {
    return strncmp(s, p, strlen(p)) == 0;
}

/* Map the sysfs paths that udev and camera libraries read.  The tree lives
 * in shared /tmp so it is also visible inside the guest as the same path. */
static int map_sysfs_path(const char *path, char *out, size_t outn) {
    const char *suffix = NULL;
    const char *base = NULL;

    if (!path || path[0] != '/')
        return 0;
    if (has_prefix(path, "/sys/class/video4linux")) {
        base = g_sysfs_path;
        suffix = path + strlen("/sys/class/video4linux");
    } else if (has_prefix(path, "/sys/devices/lfa-camera")) {
        base = g_sysfs_devices_path;
        suffix = path + strlen("/sys/devices/lfa-camera");
    } else if (has_prefix(path, "/sys/dev/char/81:0")) {
        base = g_sysfs_devchar_path;
        suffix = path + strlen("/sys/dev/char/81:0");
    } else {
        return 0;
    }
    if (!suffix[0])
        snprintf(out, outn, "%s", base);
    else
        snprintf(out, outn, "%s%s", base, suffix);
    return 1;
}

static int map_any_path(const char *path, char *out, size_t outn) {
    if (is_dev_dir(path)) {
        snprintf(out, outn, "%s", g_fakedev_path);
        return 2;
    }
    return map_sysfs_path(path, out, outn);
}

static struct lfa_cam_handle *handle_for_fd(int fd) {
    if (fd < 0 || fd >= LFA_CAM_MAX_HANDLES)
        return NULL;
    return g_handles[fd];
}

static void set_handle(int fd, struct lfa_cam_handle *h) {
    if (fd >= 0 && fd < LFA_CAM_MAX_HANDLES)
        g_handles[fd] = h;
}

static int is_sink_fd(int fd) {
    int i;
    for (i = 0; i < 64; i++)
        if (g_sink_fds[i] == fd + 1)
            return 1;
    return 0;
}

static void sink_add_fd(int fd) {
    int i;
    for (i = 0; i < 64; i++) {
        if (g_sink_fds[i] == 0) {
            g_sink_fds[i] = fd + 1; /* avoid confusing slot 0 with unset */
            return;
        }
        if (g_sink_fds[i] == fd + 1)
            return;
    }
}

static void sink_del_fd(int fd) {
    int i;
    for (i = 0; i < 64; i++)
        if (g_sink_fds[i] == fd + 1)
            g_sink_fds[i] = 0;
}

static int sink_any_fd(void) {
    int i;
    for (i = 0; i < 64; i++)
        if (g_sink_fds[i])
            return 1;
    return 0;
}

/* ------------------------------------------------------------------ */
/* Shared ring: producer side                                          */

static int sink_init_shm(uint32_t width, uint32_t height, uint32_t frame_size) {
    size_t slot, total;
    int fd;
    void *p;

    if (!width || !height)
        return -EINVAL;
    if (!frame_size)
        frame_size = width * height * 3 / 2;
    slot = align_up((size_t)frame_size, (size_t)g_page_size);
    total = align_up(sizeof(struct lfa_cam_header), (size_t)g_page_size) +
            slot * g_sink_slots;

    fd = x_openat(AT_FDCWD, g_shm_path, O_RDWR | O_CREAT | O_CLOEXEC, 0666);
    if (fd < 0)
        return -errno;
    if (x_ftruncate(fd, (off_t)total) != 0) {
        int e = errno;
        x_close(fd);
        return -e;
    }
    p = x_mmap(NULL, total, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (p == MAP_FAILED) {
        int e = errno;
        x_close(fd);
        return -e;
    }

    if (g_sink_shm && g_sink_shm_len)
        x_munmap(g_sink_shm, g_sink_shm_len);
    if (g_sink_shm_fd >= 0)
        x_close(g_sink_shm_fd);

    g_sink_shm_fd = fd;
    g_sink_shm = p;
    g_sink_shm_len = total;
    g_sink_next_seq = 0;

    struct lfa_cam_header *h = g_sink_shm;
    memset(h, 0, sizeof(*h));
    h->version = LFA_CAM_SHM_VERSION;
    h->width = width;
    h->height = height;
    h->pixfmt = V4L2_PIX_FMT_YUV420;
    h->bytesperline = width;
    h->frame_size = frame_size;
    h->slot_count = g_sink_slots;
    h->slot_size = (uint32_t)slot;
    h->data_offset = (uint32_t)align_up(sizeof(struct lfa_cam_header), (size_t)g_page_size);
    h->fps_num = 30;
    h->fps_den = 1;
    h->producer = (uint32_t)getpid();
    h->active = 1;
    /* Slot headers live immediately after the fixed header.  Clear them so
     * sequence numbers from a previous server run cannot alias new frames. */
    for (uint32_t i = 0; i < h->slot_count; i++) {
        struct lfa_cam_slot *sl = (struct lfa_cam_slot *)((uint8_t *)h + sizeof(*h) +
                                                         (size_t)i * sizeof(*sl));
        memset(sl, 0, sizeof(*sl));
    }
    __atomic_store_n(&h->magic, LFA_CAM_SHM_MAGIC, __ATOMIC_RELEASE);
    return 0;
}

static int sink_write_frame(const void *buf, size_t len) {
    struct lfa_cam_header *h = g_sink_shm;
    uint32_t seq, idx;
    struct lfa_cam_slot *slot;
    uint8_t *data;
    size_t n;

    if (!h || __atomic_load_n(&h->magic, __ATOMIC_ACQUIRE) != LFA_CAM_SHM_MAGIC)
        return -ENODEV;
    if (!h->frame_size)
        return -EINVAL;
    n = len < h->frame_size ? len : h->frame_size;
    seq = g_sink_next_seq + 1;
    idx = seq % h->slot_count;
    slot = (struct lfa_cam_slot *)((uint8_t *)h + sizeof(*h) + idx * sizeof(*slot));
    data = (uint8_t *)h + h->data_offset + (size_t)idx * h->slot_size;

    /* A reader validates slot->seq after copying.  Clearing it first means a
     * reader that loses the race detects the overwrite and retries once. */
    __atomic_store_n(&slot->seq, 0u, __ATOMIC_RELEASE);
    memcpy(data, buf, n);
    if (n < h->frame_size)
        memset(data + n, 0, h->frame_size - n);
    slot->size = (uint32_t)n;
    slot->timestamp_ns = x_now_ns();
    __atomic_store_n(&slot->seq, seq, __ATOMIC_RELEASE);
    __atomic_store_n(&h->seq, seq, __ATOMIC_RELEASE);
    g_sink_next_seq = seq;
    return (int)len;
}

static int sink_open_device(void) {
    int fd = memfd_create_compat("lfa-camera-sink", 0);
    if (fd < 0) {
        if (getenv("LFA_CAMERA_DEBUG"))
            fprintf(stderr, "lfa-camera: memfd sink failed errno=%d\n", errno);
        return -1;
    }
    sink_add_fd(fd);
    return fd;
}

static int sink_ioctl(int fd, unsigned long req, void *arg) {
    (void)fd;
    if (!arg && req != VIDIOC_STREAMON && req != VIDIOC_STREAMOFF)
        return -EINVAL;

    switch (req) {
    case VIDIOC_QUERYCAP: {
        struct v4l2_capability *cap = arg;
        memset(cap, 0, sizeof(*cap));
        snprintf((char *)cap->driver, sizeof(cap->driver), "lfa-camera");
        snprintf((char *)cap->card, sizeof(cap->card), "Android camera sink");
        snprintf((char *)cap->bus_info, sizeof(cap->bus_info), "platform:lfa-camera");
        cap->version = (6u << 16) | (0u << 8);
        cap->capabilities = V4L2_CAP_VIDEO_OUTPUT | V4L2_CAP_STREAMING;
        cap->device_caps = V4L2_CAP_VIDEO_OUTPUT | V4L2_CAP_STREAMING;
        return 0;
    }
    case VIDIOC_G_FMT: {
        struct v4l2_format *f = arg;
        if (f->type != V4L2_BUF_TYPE_VIDEO_OUTPUT)
            return -EINVAL;
        memset(&f->fmt.pix, 0, sizeof(f->fmt.pix));
        f->fmt.pix.width = g_sink_shm ? g_sink_shm->width : 0;
        f->fmt.pix.height = g_sink_shm ? g_sink_shm->height : 0;
        f->fmt.pix.pixelformat = V4L2_PIX_FMT_YUV420;
        f->fmt.pix.field = V4L2_FIELD_NONE;
        f->fmt.pix.bytesperline = f->fmt.pix.width;
        f->fmt.pix.sizeimage = f->fmt.pix.width * f->fmt.pix.height * 3 / 2;
        return 0;
    }
    case VIDIOC_S_FMT:
    case VIDIOC_TRY_FMT: {
        struct v4l2_format *f = arg;
        int rc;
        if (f->type != V4L2_BUF_TYPE_VIDEO_OUTPUT)
            return -EINVAL;
        if (f->fmt.pix.pixelformat == 0)
            f->fmt.pix.pixelformat = V4L2_PIX_FMT_YUV420;
        if (f->fmt.pix.sizeimage == 0)
            f->fmt.pix.sizeimage = f->fmt.pix.width * f->fmt.pix.height * 3 / 2;
        if (req == VIDIOC_TRY_FMT)
            return 0;
        rc = sink_init_shm(f->fmt.pix.width, f->fmt.pix.height, f->fmt.pix.sizeimage);
        if (rc < 0) {
            errno = -rc;
            return -1;
        }
        f->fmt.pix.bytesperline = f->fmt.pix.width;
        return 0;
    }
    case VIDIOC_STREAMON:
    case VIDIOC_STREAMOFF:
        return 0;
    case VIDIOC_REQBUFS: {
        struct v4l2_requestbuffers *rb = arg;
        if (rb->type != V4L2_BUF_TYPE_VIDEO_OUTPUT)
            return -EINVAL;
        if (rb->memory != V4L2_MEMORY_MMAP)
            return -EINVAL;
        rb->count = 0;
        return 0;
    }
    default:
        errno = ENOTTY;
        return -1;
    }
}

/* ------------------------------------------------------------------ */
/* Capture side: shared ring reader                                    */

static int ensure_shm(struct lfa_cam_handle *h) {
    int fd;
    struct stat st;
    void *p;

    if (h->shm && __atomic_load_n(&h->shm->magic, __ATOMIC_ACQUIRE) == LFA_CAM_SHM_MAGIC)
        return 0;
    if (h->shm) {
        x_munmap(h->shm, h->shm_len);
        h->shm = NULL;
        h->shm_len = 0;
    }
    if (h->shm_fd >= 0) {
        x_close(h->shm_fd);
        h->shm_fd = -1;
    }
    fd = x_openat(AT_FDCWD, g_shm_path, O_RDWR | O_CLOEXEC, 0);
    if (fd < 0)
        return -errno;
    if (fstat(fd, &st) != 0 || st.st_size < (off_t)sizeof(struct lfa_cam_header)) {
        x_close(fd);
        return -ENODEV;
    }
    p = x_mmap(NULL, (size_t)st.st_size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (p == MAP_FAILED) {
        int e = errno;
        x_close(fd);
        return -e;
    }
    h->shm_fd = fd;
    h->shm = p;
    h->shm_len = (size_t)st.st_size;
    if (__atomic_load_n(&h->shm->magic, __ATOMIC_ACQUIRE) != LFA_CAM_SHM_MAGIC) {
        x_munmap(h->shm, h->shm_len);
        x_close(h->shm_fd);
        h->shm = NULL;
        h->shm_len = 0;
        h->shm_fd = -1;
        return -ENODEV;
    }
    return 0;
}

static int source_format(struct lfa_cam_handle *h) {
    int rc = ensure_shm(h);
    if (rc < 0)
        return rc;
    if (!h->shm->width || !h->shm->height || !h->shm->frame_size || !h->shm->slot_count)
        return -EAGAIN;
    return 0;
}

static int producer_alive(struct lfa_cam_handle *h) {
    long pid;
    long rc;
    if (!h->shm)
        return 1;
    pid = (long)h->shm->producer;
    if (pid <= 0)
        return 1;
    rc = xsyscall(SYS_kill, pid, 0, 0, 0, 0, 0);
    if (rc == 0)
        return 1;
    /* EPERM means the PID exists but is not ours (common in proot); only
     * ESRCH is proof that the producer exited. */
    return errno != ESRCH;
}

static int frame_available(struct lfa_cam_handle *h) {
    struct lfa_cam_header *s;
    if (ensure_shm(h) < 0)
        return 0;
    s = h->shm;
    return __atomic_load_n(&s->seq, __ATOMIC_ACQUIRE) > h->last_seq;
}

/* Copy the newest complete frame into h->src.  Returns 1 when a frame was
 * copied, 0 on timeout/stop, negative errno on error. */
static int fetch_frame(struct lfa_cam_handle *h, long timeout_ms) {
    uint64_t deadline = 0;
    long waited = 0;
    int rc;

    if (timeout_ms > 0 && timeout_ms < 60000)
        deadline = x_now_ns() + (uint64_t)timeout_ms * 1000000ull;

    for (;;) {
        uint32_t seq;
        struct lfa_cam_slot *slot;
        uint8_t *data;

        rc = source_format(h);
        if (rc == 0) {
            struct lfa_cam_header *s = h->shm;
            seq = __atomic_load_n(&s->seq, __ATOMIC_ACQUIRE);
            if (seq > h->last_seq) {
                uint32_t idx = seq % s->slot_count;
                slot = (struct lfa_cam_slot *)((uint8_t *)s + sizeof(*s) +
                                               idx * sizeof(*slot));
                if (__atomic_load_n(&slot->seq, __ATOMIC_ACQUIRE) == seq) {
                    size_t need = s->frame_size;
                    if (need > h->src_size) {
                        uint8_t *np = realloc(h->src, need);
                        if (!np)
                            return -ENOMEM;
                        h->src = np;
                        h->src_size = need;
                    }
                    data = (uint8_t *)s + s->data_offset + (size_t)idx * s->slot_size;
                    memcpy(h->src, data, need);
                    if (__atomic_load_n(&slot->seq, __ATOMIC_ACQUIRE) == seq) {
                        h->last_seq = seq;
                        return 1;
                    }
                    /* Producer reused this slot while we copied; retry. */
                    continue;
                }
            }
            if (!__atomic_load_n(&s->active, __ATOMIC_ACQUIRE)) {
                /* Server stopped.  Keep the last frame usable if the caller
                 * has not seen it yet; otherwise tell the app the device is
                 * gone instead of spinning forever. */
                if (seq <= h->last_seq)
                    return -ENODEV;
            } else if (seq <= h->last_seq && !producer_alive(h)) {
                /* SIGKILL does not run the sink's close path. */
                return -ENODEV;
            }
        } else if (rc != -EAGAIN) {
            if (!h->nonblock)
                x_nanosleep_ms(10);
            else
                return rc;
        }

        if (timeout_ms == 0)
            return 0;
        if (h->nonblock && timeout_ms != 0)
            return 0;
        if (deadline && x_now_ns() >= deadline)
            return 0;
        x_nanosleep_ms(5);
        waited += 5;
        (void)waited;
    }
}

static int pixfmt_bpp(uint32_t fmt) {
    switch (fmt) {
    case V4L2_PIX_FMT_YUYV:
    case V4L2_PIX_FMT_UYVY:
        return 16;
    case V4L2_PIX_FMT_RGB24:
    case V4L2_PIX_FMT_BGR24:
        return 24;
    case V4L2_PIX_FMT_YUV420:
    case V4L2_PIX_FMT_NV12:
        return 12;
    default:
        return 0;
    }
}

static int fmt_supported(uint32_t fmt) {
    return pixfmt_bpp(fmt) != 0;
}

static size_t fmt_size(int w, int h, uint32_t fmt) {
    switch (fmt) {
    case V4L2_PIX_FMT_YUYV:
    case V4L2_PIX_FMT_UYVY:
        return (size_t)w * h * 2;
    case V4L2_PIX_FMT_RGB24:
    case V4L2_PIX_FMT_BGR24:
        return (size_t)w * h * 3;
    default:
        return (size_t)w * h * 3 / 2;
    }
}

static inline const uint8_t *yuv_y(const uint8_t *src, int w, int h) {
    (void)h;
    return src;
}

static inline const uint8_t *yuv_u(const uint8_t *src, int w, int h) {
    return src + (size_t)w * h;
}

static inline const uint8_t *yuv_v(const uint8_t *src, int w, int h) {
    return src + (size_t)w * h + ((size_t)w * h) / 4;
}

/* Nearest-neighbour scaling is enough for a camera surface: the source is
 * already decoded and the output is usually the same size. */
static void scale_plane(const uint8_t *src, int sw, int sh,
                        uint8_t *dst, int dw, int dh, int step) {
    int y, x;
    for (y = 0; y < dh; y++) {
        int sy = sh > 1 ? (int)((int64_t)y * (sh - 1) / (dh - 1 ? dh - 1 : 1)) : 0;
        for (x = 0; x < dw; x += step) {
            int sx = sw > 1 ? (int)((int64_t)x * (sw - 1) / (dw - 1 ? dw - 1 : 1)) : 0;
            dst[(size_t)y * dw + x] = src[(size_t)sy * sw + sx];
        }
    }
}

static void convert_frame(struct lfa_cam_handle *h, uint8_t *dst, uint32_t pixfmt) {
    const uint8_t *src = h->src;
    int sw = h->shm->width, sh = h->shm->height;
    int dw = h->width, dh = h->height;
    const uint8_t *sy = yuv_y(src, sw, sh);
    const uint8_t *su = yuv_u(src, sw, sh);
    const uint8_t *sv = yuv_v(src, sw, sh);

    if (pixfmt == V4L2_PIX_FMT_YUV420) {
        uint8_t *dy = dst, *du = dst + (size_t)dw * dh;
        uint8_t *dv = du + ((size_t)dw * dh) / 4;
        scale_plane(sy, sw, sh, dy, dw, dh, 1);
        scale_plane(su, sw / 2, sh / 2, du, dw / 2, dh / 2, 1);
        scale_plane(sv, sw / 2, sh / 2, dv, dw / 2, dh / 2, 1);
        return;
    }
    if (pixfmt == V4L2_PIX_FMT_NV12) {
        uint8_t *dy = dst, *duv = dst + (size_t)dw * dh;
        int y, x;
        scale_plane(sy, sw, sh, dy, dw, dh, 1);
        for (y = 0; y < dh / 2; y++) {
            int syy = sh > 2 ? (int)((int64_t)y * ((sh / 2) - 1) / ((dh / 2) - 1 ? (dh / 2) - 1 : 1)) : 0;
            for (x = 0; x < dw / 2; x++) {
                int sxx = sw > 2 ? (int)((int64_t)x * ((sw / 2) - 1) / ((dw / 2) - 1 ? (dw / 2) - 1 : 1)) : 0;
                duv[(size_t)y * dw + x * 2] = su[(size_t)syy * (sw / 2) + sxx];
                duv[(size_t)y * dw + x * 2 + 1] = sv[(size_t)syy * (sw / 2) + sxx];
            }
        }
        return;
    }
    if (pixfmt == V4L2_PIX_FMT_YUYV || pixfmt == V4L2_PIX_FMT_UYVY) {
        int y, x;
        for (y = 0; y < dh; y++) {
            int syy = sh > 1 ? (int)((int64_t)y * (sh - 1) / (dh - 1 ? dh - 1 : 1)) : 0;
            for (x = 0; x < dw; x += 2) {
                int sx0 = sw > 1 ? (int)((int64_t)x * (sw - 1) / (dw - 1 ? dw - 1 : 1)) : 0;
                int sx1 = sw > 1 ? (int)((int64_t)(x + 1) * (sw - 1) / (dw - 1 ? dw - 1 : 1)) : 0;
                int sux = (sx0 / 2) < (sw / 2) ? sx0 / 2 : (sw / 2) - 1;
                int svx = (sx1 / 2) < (sw / 2) ? sx1 / 2 : (sw / 2) - 1;
                int suy = (syy / 2) < (sh / 2) ? syy / 2 : (sh / 2) - 1;
                uint8_t u = su[(size_t)suy * (sw / 2) + sux];
                uint8_t v = sv[(size_t)suy * (sw / 2) + svx];
                uint8_t y0 = sy[(size_t)syy * sw + sx0];
                uint8_t y1 = sy[(size_t)syy * sw + sx1];
                uint8_t *p = dst + (size_t)y * dw * 2 + x * 2;
                if (pixfmt == V4L2_PIX_FMT_YUYV) {
                    p[0] = y0; p[1] = u; p[2] = y1; p[3] = v;
                } else {
                    p[0] = u; p[1] = y0; p[2] = v; p[3] = y1;
                }
            }
        }
        return;
    }
    if (pixfmt == V4L2_PIX_FMT_RGB24 || pixfmt == V4L2_PIX_FMT_BGR24) {
        int y, x;
        for (y = 0; y < dh; y++) {
            int syy = sh > 1 ? (int)((int64_t)y * (sh - 1) / (dh - 1 ? dh - 1 : 1)) : 0;
            for (x = 0; x < dw; x++) {
                int sx = sw > 1 ? (int)((int64_t)x * (sw - 1) / (dw - 1 ? dw - 1 : 1)) : 0;
                int ux = sx / 2, uy = syy / 2;
                int yy = (int)sy[(size_t)syy * sw + sx] - 16;
                int uu = (int)su[(size_t)uy * (sw / 2) + ux] - 128;
                int vv = (int)sv[(size_t)uy * (sw / 2) + ux] - 128;
                int r, g, b;
                if (yy < 0) yy = 0;
                r = (298 * yy + 409 * vv + 128) >> 8;
                g = (298 * yy - 100 * uu - 208 * vv + 128) >> 8;
                b = (298 * yy + 516 * uu + 128) >> 8;
                if (r < 0) r = 0;
                if (r > 255) r = 255;
                if (g < 0) g = 0;
                if (g > 255) g = 255;
                if (b < 0) b = 0;
                if (b > 255) b = 255;
                uint8_t *p = dst + ((size_t)y * dw + x) * 3;
                if (pixfmt == V4L2_PIX_FMT_RGB24) {
                    p[0] = (uint8_t)r; p[1] = (uint8_t)g; p[2] = (uint8_t)b;
                } else {
                    p[0] = (uint8_t)b; p[1] = (uint8_t)g; p[2] = (uint8_t)r;
                }
            }
        }
    }
}

/* ------------------------------------------------------------------ */
/* Capture handle and V4L2 ioctls                                      */

static void release_handle(struct lfa_cam_handle *h) {
    if (!h)
        return;
    if (h->shm)
        x_munmap(h->shm, h->shm_len);
    if (h->shm_fd >= 0)
        x_close(h->shm_fd);
    if (h->memfd >= 0)
        x_close(h->memfd);
    free(h->src);
    free(h);
}

static struct lfa_cam_handle *new_handle(int appfd) {
    struct lfa_cam_handle *h = calloc(1, sizeof(*h));
    if (!h) {
        x_close(appfd);
        errno = ENOMEM;
        return NULL;
    }
    h->appfd = appfd;
    /* Keep a private descriptor to the same memfd so the application can
     * close or duplicate its descriptor without invalidating DQBUF writes. */
    h->memfd = (int)xsyscall(SYS_dup, appfd, 0, 0, 0, 0, 0);
    if (h->memfd < 0) {
        x_close(appfd);
        free(h);
        return NULL;
    }
    h->shm_fd = -1;
    h->pixfmt = V4L2_PIX_FMT_YUYV;
    h->width = 1280;
    h->height = 720;
    h->fps_num = 30;
    h->fps_den = 1;
    h->refs = 1;
    return h;
}

static int capture_open_device(void) {
    int fd = memfd_create_compat("lfa-camera-device", 0);
    struct lfa_cam_handle *h;
    if (fd < 0)
        return -1;
    h = new_handle(fd);
    if (!h)
        return -1;
    lock_table();
    set_handle(fd, h);
    unlock_table();
    return fd;
}

static void fill_pix(struct lfa_cam_handle *h, struct v4l2_pix_format *pix) {
    int w = h->width, ht = h->height;
    memset(pix, 0, sizeof(*pix));
    pix->width = (uint32_t)w;
    pix->height = (uint32_t)ht;
    pix->pixelformat = (uint32_t)h->pixfmt;
    pix->field = V4L2_FIELD_NONE;
    pix->bytesperline = (uint32_t)(w * pixfmt_bpp((uint32_t)h->pixfmt) / 8);
    pix->sizeimage = (uint32_t)fmt_size(w, ht, (uint32_t)h->pixfmt);
    pix->colorspace = V4L2_COLORSPACE_SRGB;
    pix->ycbcr_enc = V4L2_YCBCR_ENC_DEFAULT;
    pix->quantization = V4L2_QUANTIZATION_DEFAULT;
    pix->xfer_func = V4L2_XFER_FUNC_DEFAULT;
}

static int capture_src_size(struct lfa_cam_handle *h, int *w, int *ht) {
    int rc = source_format(h);
    if (rc < 0)
        return rc;
    *w = (int)h->shm->width;
    *ht = (int)h->shm->height;
    return 0;
}

static int capture_ioctl(int fd, unsigned long req, void *arg) {
    struct lfa_cam_handle *h;
    int rc;

    lock_table();
    h = handle_for_fd(fd);
    unlock_table();
    if (!h) {
        errno = EBADF;
        return -1;
    }
    if (!arg && req != VIDIOC_STREAMON && req != VIDIOC_STREAMOFF) {
        errno = EINVAL;
        return -1;
    }

    switch (req) {
    case VIDIOC_QUERYCAP: {
        struct v4l2_capability *cap = arg;
        memset(cap, 0, sizeof(*cap));
        snprintf((char *)cap->driver, sizeof(cap->driver), "lfa-camera");
        snprintf((char *)cap->card, sizeof(cap->card), "Android Camera (LFA)");
        snprintf((char *)cap->bus_info, sizeof(cap->bus_info), "platform:lfa-camera");
        cap->version = (6u << 16) | (0u << 8);
        cap->capabilities = V4L2_CAP_VIDEO_CAPTURE | V4L2_CAP_STREAMING |
                            V4L2_CAP_DEVICE_CAPS | V4L2_CAP_READWRITE;
        cap->device_caps = V4L2_CAP_VIDEO_CAPTURE | V4L2_CAP_STREAMING |
                           V4L2_CAP_READWRITE;
        return 0;
    }
    case VIDIOC_ENUM_FMT: {
        struct v4l2_fmtdesc *f = arg;
        static const struct { uint32_t fmt; const char *desc; } fmts[] = {
            { V4L2_PIX_FMT_YUYV, "YUYV 4:2:2" },
            { V4L2_PIX_FMT_UYVY, "UYVY 4:2:2" },
            { V4L2_PIX_FMT_NV12, "NV12 4:2:0" },
            { V4L2_PIX_FMT_YUV420, "YUV420 planar" },
            { V4L2_PIX_FMT_RGB24, "RGB24" },
            { V4L2_PIX_FMT_BGR24, "BGR24" },
        };
        if (f->type != V4L2_BUF_TYPE_VIDEO_CAPTURE)
            return -EINVAL;
        if (f->index >= sizeof(fmts) / sizeof(fmts[0]))
            return -EINVAL;
        memset(f->description, 0, sizeof(f->description));
        snprintf((char *)f->description, sizeof(f->description), "%s", fmts[f->index].desc);
        f->pixelformat = fmts[f->index].fmt;
        f->flags = 0;
        return 0;
    }
    case VIDIOC_G_FMT:
    case VIDIOC_TRY_FMT:
    case VIDIOC_S_FMT: {
        struct v4l2_format *f = arg;
        int sw, sh;
        if (f->type != V4L2_BUF_TYPE_VIDEO_CAPTURE)
            return -EINVAL;
        rc = capture_src_size(h, &sw, &sh);
        if (rc < 0)
            return -ENODEV;
        if (!f->fmt.pix.pixelformat)
            f->fmt.pix.pixelformat = V4L2_PIX_FMT_YUYV;
        if (!fmt_supported(f->fmt.pix.pixelformat))
            f->fmt.pix.pixelformat = V4L2_PIX_FMT_YUYV;
        if (req != VIDIOC_G_FMT) {
            if (!f->fmt.pix.width || !f->fmt.pix.height) {
                f->fmt.pix.width = (uint32_t)sw;
                f->fmt.pix.height = (uint32_t)sh;
            }
            if (f->fmt.pix.width > 4096 || f->fmt.pix.height > 4096) {
                f->fmt.pix.width = (uint32_t)sw;
                f->fmt.pix.height = (uint32_t)sh;
            }
            if (req == VIDIOC_S_FMT) {
                h->width = (int)f->fmt.pix.width;
                h->height = (int)f->fmt.pix.height;
                h->pixfmt = (int)f->fmt.pix.pixelformat;
            }
        }
        fill_pix(h, &f->fmt.pix);
        if (req == VIDIOC_TRY_FMT)
            fill_pix(h, &f->fmt.pix);
        return 0;
    }
    case VIDIOC_ENUM_FRAMESIZES: {
        struct v4l2_frmsizeenum *fs = arg;
        int sw, sh;
        int sizes[4][2];
        int n = 0, i, found = 0;
        rc = capture_src_size(h, &sw, &sh);
        if (rc < 0)
            return -ENODEV;
        sizes[n][0] = sw; sizes[n][1] = sh; n++;
        if (sw != 640 || sh != 480) { sizes[n][0] = 640; sizes[n][1] = 480; n++; }
        if (sw != 1280 || sh != 720) { sizes[n][0] = 1280; sizes[n][1] = 720; n++; }
        if (sw != 1920 || sh != 1080) { sizes[n][0] = 1920; sizes[n][1] = 1080; n++; }
        if (fs->index >= (uint32_t)n)
            return -EINVAL;
        memset(&fs->discrete, 0, sizeof(fs->discrete));
        fs->type = V4L2_FRMIVAL_TYPE_DISCRETE;
        fs->discrete.width = (uint32_t)sizes[fs->index][0];
        fs->discrete.height = (uint32_t)sizes[fs->index][1];
        (void)found;
        (void)i;
        return 0;
    }
    case VIDIOC_ENUM_FRAMEINTERVALS: {
        struct v4l2_frmivalenum *fi = arg;
        static const struct v4l2_fract iv[] = { {1, 30}, {1, 15}, {1, 10} };
        if (fi->index >= sizeof(iv) / sizeof(iv[0]))
            return -EINVAL;
        fi->type = V4L2_FRMIVAL_TYPE_DISCRETE;
        fi->discrete = iv[fi->index];
        return 0;
    }
    case VIDIOC_G_PARM: {
        struct v4l2_streamparm *sp = arg;
        if (sp->type != V4L2_BUF_TYPE_VIDEO_CAPTURE)
            return -EINVAL;
        memset(&sp->parm.capture, 0, sizeof(sp->parm.capture));
        sp->parm.capture.capability = V4L2_CAP_TIMEPERFRAME;
        sp->parm.capture.capturemode = V4L2_MODE_HIGHQUALITY;
        sp->parm.capture.timeperframe.numerator = (uint32_t)h->fps_den;
        sp->parm.capture.timeperframe.denominator = (uint32_t)h->fps_num;
        sp->parm.capture.readbuffers = 1;
        return 0;
    }
    case VIDIOC_S_PARM: {
        struct v4l2_streamparm *sp = arg;
        if (sp->type != V4L2_BUF_TYPE_VIDEO_CAPTURE)
            return -EINVAL;
        if (sp->parm.capture.timeperframe.numerator &&
            sp->parm.capture.timeperframe.denominator) {
            h->fps_num = (int)sp->parm.capture.timeperframe.denominator;
            h->fps_den = (int)sp->parm.capture.timeperframe.numerator;
        }
        return 0;
    }
    case VIDIOC_ENUMINPUT: {
        struct v4l2_input *in = arg;
        if (in->index != 0)
            return -EINVAL;
        memset(in, 0, sizeof(*in));
        in->index = 0;
        snprintf((char *)in->name, sizeof(in->name), "Android camera");
        in->type = V4L2_INPUT_TYPE_CAMERA;
        return 0;
    }
    case VIDIOC_G_INPUT: {
        *(int *)arg = 0;
        return 0;
    }
    case VIDIOC_S_INPUT:
        return 0;
    case VIDIOC_REQBUFS: {
        struct v4l2_requestbuffers *rb = arg;
        int count;
        if (rb->type != V4L2_BUF_TYPE_VIDEO_CAPTURE)
            return -EINVAL;
        if (rb->memory != V4L2_MEMORY_MMAP)
            return -EINVAL;
        count = (int)rb->count;
        if (count == 0) {
            h->buffer_count = 0;
            h->queued_head = h->queued_tail = 0;
            rb->count = 0;
            return 0;
        }
        if (count < 2) count = 2;
        if (count > LFA_CAM_MAX_BUFS) count = LFA_CAM_MAX_BUFS;
        rb->count = (uint32_t)count;
        h->buffer_count = count;
        h->queued_head = h->queued_tail = 0;
        if (x_ftruncate(h->memfd, (off_t)count * (off_t)align_up(fmt_size(h->width, h->height, (uint32_t)h->pixfmt), (size_t)g_page_size)) != 0)
            return -errno;
        return 0;
    }
    case VIDIOC_QUERYBUF: {
        struct v4l2_buffer *b = arg;
        size_t slot = align_up(fmt_size(h->width, h->height, (uint32_t)h->pixfmt), (size_t)g_page_size);
        if (b->type != V4L2_BUF_TYPE_VIDEO_CAPTURE || b->memory != V4L2_MEMORY_MMAP)
            return -EINVAL;
        if ((int)b->index >= h->buffer_count)
            return -EINVAL;
        uint32_t qidx = b->index;
        memset(b, 0, sizeof(*b));
        b->type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b->memory = V4L2_MEMORY_MMAP;
        b->index = qidx;
        b->m.offset = (uint32_t)(qidx * slot);
        b->length = (uint32_t)fmt_size(h->width, h->height, (uint32_t)h->pixfmt);
        b->field = V4L2_FIELD_NONE;
        return 0;
    }
    case VIDIOC_QBUF: {
        struct v4l2_buffer *b = arg;
        int i;
        if (b->type != V4L2_BUF_TYPE_VIDEO_CAPTURE || b->memory != V4L2_MEMORY_MMAP)
            return -EINVAL;
        if ((int)b->index >= h->buffer_count)
            return -EINVAL;
        for (i = h->queued_head; i < h->queued_tail; i++)
            if (h->queued[i % LFA_CAM_MAX_BUFS] == (int)b->index + 1) {
                errno = EINVAL;
                return -1;
            }
        if (h->queued_tail - h->queued_head >= LFA_CAM_MAX_BUFS)
            return -EINVAL;
        h->queued[h->queued_tail % LFA_CAM_MAX_BUFS] = (int)b->index + 1;
        h->queued_tail++;
        return 0;
    }
    case VIDIOC_DQBUF: {
        struct v4l2_buffer *b = arg;
        int idx, rc2;
        size_t slot;
        uint8_t *tmp;
        if (b->type != V4L2_BUF_TYPE_VIDEO_CAPTURE || b->memory != V4L2_MEMORY_MMAP)
            return -EINVAL;
        if (h->queued_head == h->queued_tail) {
            if (h->nonblock) {
                errno = EAGAIN;
                return -1;
            }
            /* A caller may dequeue without queueing in read-style probes. */
            rc2 = fetch_frame(h, 2000);
            if (rc2 <= 0) {
                errno = rc2 == 0 ? EAGAIN : -rc2;
                return -1;
            }
            h->queued[h->queued_tail % LFA_CAM_MAX_BUFS] = 1;
            h->queued_tail++;
        }
        idx = h->queued[h->queued_head % LFA_CAM_MAX_BUFS] - 1;
        h->queued_head++;
        rc2 = fetch_frame(h, h->nonblock ? 0 : 2000);
        if (rc2 <= 0) {
            errno = rc2 == 0 ? EAGAIN : -rc2;
            return -1;
        }
        slot = align_up(fmt_size(h->width, h->height, (uint32_t)h->pixfmt), (size_t)g_page_size);
        tmp = malloc(fmt_size(h->width, h->height, (uint32_t)h->pixfmt));
        if (!tmp)
            return -ENOMEM;
        convert_frame(h, tmp, (uint32_t)h->pixfmt);
        if (x_pwrite(h->memfd, tmp, fmt_size(h->width, h->height, (uint32_t)h->pixfmt), (off_t)idx * (off_t)slot) < 0) {
            int e = errno;
            free(tmp);
            errno = e;
            return -1;
        }
        free(tmp);
        memset(b, 0, sizeof(*b));
        b->type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b->memory = V4L2_MEMORY_MMAP;
        b->index = (uint32_t)idx;
        b->bytesused = (uint32_t)fmt_size(h->width, h->height, (uint32_t)h->pixfmt);
        b->length = b->bytesused;
        b->field = V4L2_FIELD_NONE;
        b->sequence = h->last_seq;
        b->timestamp.tv_sec = (time_t)(x_now_ns() / 1000000000ull);
        b->timestamp.tv_usec = (suseconds_t)((x_now_ns() / 1000ull) % 1000000ull);
        b->flags = 0;
        return 0;
    }
    case VIDIOC_STREAMON:
        h->streaming = 1;
        return 0;
    case VIDIOC_STREAMOFF:
        h->streaming = 0;
        h->queued_head = h->queued_tail = 0;
        return 0;
    case VIDIOC_G_CROP:
    case VIDIOC_S_CROP: {
        struct v4l2_crop *c = arg;
        int sw, sh;
        if (c->type != V4L2_BUF_TYPE_VIDEO_CAPTURE)
            return -EINVAL;
        rc = capture_src_size(h, &sw, &sh);
        if (rc < 0)
            return -ENODEV;
        c->c.left = 0; c->c.top = 0;
        c->c.width = (uint32_t)sw; c->c.height = (uint32_t)sh;
        return 0;
    }
    case VIDIOC_QUERYCTRL:
        /* No tunable controls.  Returning EINVAL is how a driver reports the
         * end of the control list. */
        errno = EINVAL;
        return -1;
    case VIDIOC_G_CTRL:
    case VIDIOC_S_CTRL:
        errno = EINVAL;
        return -1;
    default:
        errno = ENOTTY;
        return -1;
    }
}

static int capture_read(struct lfa_cam_handle *h, void *buf, size_t len) {
    size_t need;
    uint8_t *tmp;
    int rc;
    if (h->width <= 0 || h->height <= 0) {
        errno = EINVAL;
        return -1;
    }
    need = fmt_size(h->width, h->height, (uint32_t)h->pixfmt);
    if (len < need) {
        errno = EINVAL;
        return -1;
    }
    rc = fetch_frame(h, h->nonblock ? 0 : 5000);
    if (rc <= 0) {
        errno = rc == 0 ? EAGAIN : -rc;
        return -1;
    }
    tmp = malloc(need);
    if (!tmp) {
        errno = ENOMEM;
        return -1;
    }
    convert_frame(h, tmp, (uint32_t)h->pixfmt);
    memcpy(buf, tmp, need);
    free(tmp);
    return (int)need;
}

/* ------------------------------------------------------------------ */
/* Interposed entry points                                             */

static int open_source(int dirfd, const char *path, int flags, mode_t mode) {
    char mapped[PATH_MAX];
    init_config();
    if (getenv("LFA_CAMERA_DEBUG"))
        fprintf(stderr, "lfa-camera: open %s role=%d dev=%d\n", path, g_role, is_device_path(path));
    if (g_role == 1 && is_device_path(path))
        return sink_open_device();
    if (g_role == 2 && is_device_path(path))
        return capture_open_device();
    if (map_any_path(path, mapped, sizeof(mapped))) {
        if (is_dev_dir(path))
            flags |= O_DIRECTORY;
        return x_openat(AT_FDCWD, mapped, flags, mode);
    }
    return x_openat(dirfd, path, flags, mode);
}

int open(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & (O_CREAT | O_TMPFILE)) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    return open_source(AT_FDCWD, path, flags, mode);
}

int open64(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & (O_CREAT | O_TMPFILE)) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    return open_source(AT_FDCWD, path, flags, mode);
}

int openat(int dirfd, const char *path, int flags, ...) {
    mode_t mode = 0;
    char mapped[PATH_MAX];
    if (flags & (O_CREAT | O_TMPFILE)) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    init_config();
    if (dirfd == AT_FDCWD && map_sysfs_path(path, mapped, sizeof(mapped)))
        return x_openat(AT_FDCWD, mapped, flags, mode);
    if (dirfd == AT_FDCWD && g_role == 2) {
        if (is_dev_dir(path)) {
            snprintf(mapped, sizeof(mapped), "%s", g_fakedev_path);
            return x_openat(AT_FDCWD, mapped, flags, mode);
        }
        if (is_device_path(path))
            return capture_open_device();
    } else if (dirfd == AT_FDCWD && g_role == 1 && is_device_path(path)) {
        return sink_open_device();
    }
    return x_openat(dirfd, path, flags, mode);
}

int openat64(int dirfd, const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & (O_CREAT | O_TMPFILE)) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    return openat(dirfd, path, flags, mode);
}

int __open_2(const char *path, int flags) {
    return open(path, flags);
}

int __open64_2(const char *path, int flags) {
    return open64(path, flags);
}

int __openat_2(int dirfd, const char *path, int flags) {
    return openat(dirfd, path, flags);
}

int __openat64_2(int dirfd, const char *path, int flags) {
    return openat64(dirfd, path, flags);
}

FILE *fopen(const char *path, const char *mode) {
    return fopen64(path, mode);
}

FILE *fopen64(const char *path, const char *mode) {
    int flags, fd;
    mode_t perms = 0666;
    char mapped[PATH_MAX];
    const char *p = mode;

    if (!p)
        return NULL;
    if (*p == 'r') flags = O_RDONLY;
    else if (*p == 'w') flags = O_WRONLY | O_CREAT | O_TRUNC;
    else if (*p == 'a') flags = O_WRONLY | O_CREAT | O_APPEND;
    else { errno = EINVAL; return NULL; }
    if (strchr(p, '+')) flags = (flags & ~(O_RDONLY | O_WRONLY)) | O_RDWR;
    if (strchr(p, 'x')) flags |= O_EXCL;
    if (strchr(p, 'e')) flags |= O_CLOEXEC;
    if (strchr(p, 'm')) { /* glibc extension, ignored */ }

    init_config();
    if (map_any_path(path, mapped, sizeof(mapped))) {
        if (is_dev_dir(path))
            flags |= O_DIRECTORY;
        fd = openat(AT_FDCWD, mapped, flags, perms);
    } else {
        fd = openat(AT_FDCWD, path, flags, perms);
    }
    if (fd < 0)
        return NULL;
    FILE *f = fdopen(fd, mode);
    if (!f) {
        int e = errno;
        x_close(fd);
        errno = e;
    }
    return f;
}

DIR *opendir(const char *path) {
    char mapped[PATH_MAX];
    int fd;
    DIR *d;
    init_config();
    if (map_any_path(path, mapped, sizeof(mapped))) {
        fd = x_openat(AT_FDCWD, mapped, O_RDONLY | O_DIRECTORY | O_CLOEXEC, 0);
    } else {
        fd = x_openat(AT_FDCWD, path, O_RDONLY | O_DIRECTORY | O_CLOEXEC, 0);
    }
    if (fd < 0)
        return NULL;
    d = fdopendir(fd);
    if (!d) {
        int e = errno;
        x_close(fd);
        errno = e;
    }
    return d;
}

static int stat_common(const char *path, struct stat *st, int flags) {
    char mapped[PATH_MAX];
    init_config();
    if (g_role == 2 && is_device_path(path)) {
        memset(st, 0, sizeof(*st));
        st->st_mode = S_IFCHR | 0666;
        st->st_rdev = makedev(81, 0);
        st->st_nlink = 1;
        return 0;
    }
    if (map_any_path(path, mapped, sizeof(mapped))) {
        if (is_dev_dir(path))
            return (int)xsyscall(SYS_newfstatat, AT_FDCWD, (long)mapped, (long)st, flags, 0, 0);
        return (int)xsyscall(SYS_newfstatat, AT_FDCWD, (long)mapped, (long)st, flags, 0, 0);
    }
    return (int)xsyscall(SYS_newfstatat, AT_FDCWD, (long)path, (long)st, flags, 0, 0);
}

int stat(const char *path, struct stat *st) {
    return stat_common(path, st, 0);
}

int stat64(const char *path, struct stat64 *st) {
    return (int)stat_common(path, (struct stat *)st, 0);
}

int lstat(const char *path, struct stat *st) {
    return stat_common(path, st, AT_SYMLINK_NOFOLLOW);
}

int lstat64(const char *path, struct stat64 *st) {
    return (int)stat_common(path, (struct stat *)st, AT_SYMLINK_NOFOLLOW);
}

int fstatat(int dirfd, const char *path, struct stat *st, int flags) {
    char mapped[PATH_MAX];
    init_config();
    if (dirfd == AT_FDCWD && g_role == 2 && is_device_path(path)) {
        memset(st, 0, sizeof(*st));
        st->st_mode = S_IFCHR | 0666;
        st->st_rdev = makedev(81, 0);
        st->st_nlink = 1;
        return 0;
    }
    if (dirfd == AT_FDCWD && map_any_path(path, mapped, sizeof(mapped)))
        return (int)xsyscall(SYS_newfstatat, AT_FDCWD, (long)mapped, (long)st, flags, 0, 0);
    return (int)xsyscall(SYS_newfstatat, dirfd, (long)path, (long)st, flags, 0, 0);
}

#ifdef __GLIBC__
int statx(int dirfd, const char *path, int flags, unsigned int mask,
          struct statx *stx) {
    char mapped[PATH_MAX];
    init_config();
    if (dirfd == AT_FDCWD && g_role == 2 && is_device_path(path)) {
        memset(stx, 0, sizeof(*stx));
        stx->stx_mask = STATX_TYPE | STATX_MODE | STATX_NLINK |
                        STATX_INO | STATX_SIZE;
        stx->stx_mode = S_IFCHR | 0666;
        stx->stx_nlink = 1;
        stx->stx_rdev_major = 81;
        stx->stx_rdev_minor = 0;
        return 0;
    }
    if (dirfd == AT_FDCWD && map_any_path(path, mapped, sizeof(mapped))) {
        if (is_dev_dir(path))
            return (int)xsyscall(SYS_statx, AT_FDCWD, (long)mapped, flags, mask, (long)stx, 0);
        return (int)xsyscall(SYS_statx, AT_FDCWD, (long)mapped, flags, mask, (long)stx, 0);
    }
    return (int)xsyscall(SYS_statx, dirfd, (long)path, flags, mask, (long)stx, 0);
}
#endif

int fstat(int fd, struct stat *st) {
    struct lfa_cam_handle *h;
    init_config();
    lock_table();
    h = handle_for_fd(fd);
    unlock_table();
    if (h) {
        memset(st, 0, sizeof(*st));
        st->st_mode = S_IFCHR | 0666;
        st->st_rdev = makedev(81, 0);
        st->st_nlink = 1;
        return 0;
    }
    return (int)xsyscall(SYS_fstat, fd, (long)st, 0, 0, 0, 0);
}

int fstat64(int fd, struct stat64 *st) {
    return fstat(fd, (struct stat *)st);
}

int access(const char *path, int mode) {
    char mapped[PATH_MAX];
    init_config();
    if (g_role == 2 && is_device_path(path))
        return 0;
    if (map_any_path(path, mapped, sizeof(mapped))) {
        if (is_dev_dir(path))
            return 0;
        return (int)xsyscall(SYS_faccessat, AT_FDCWD, (long)mapped, mode, 0, 0, 0);
    }
    return (int)xsyscall(SYS_faccessat, AT_FDCWD, (long)path, mode, 0, 0, 0);
}

ssize_t readlink(const char *path, char *buf, size_t n) {
    char mapped[PATH_MAX];
    init_config();
    if (map_any_path(path, mapped, sizeof(mapped)))
        return (ssize_t)xsyscall(SYS_readlinkat, AT_FDCWD, (long)mapped, (long)buf, n, 0, 0);
    return (ssize_t)xsyscall(SYS_readlinkat, AT_FDCWD, (long)path, (long)buf, n, 0, 0);
}

int close(int fd) {
    struct lfa_cam_handle *h;
    init_config();
    if (g_role == 1 && is_sink_fd(fd)) {
        sink_del_fd(fd);
        x_close(fd);
        if (!sink_any_fd() && g_sink_shm) {
            __atomic_store_n(&g_sink_shm->active, 0u, __ATOMIC_RELEASE);
        }
        return 0;
    }
    lock_table();
    h = handle_for_fd(fd);
    if (h)
        set_handle(fd, NULL);
    unlock_table();
    if (h) {
        x_close(fd);
        if (--h->refs == 0)
            release_handle(h);
        return 0;
    }
    return x_close(fd);
}

ssize_t read(int fd, void *buf, size_t len) {
    struct lfa_cam_handle *h;
    init_config();
    lock_table();
    h = handle_for_fd(fd);
    unlock_table();
    if (h)
        return capture_read(h, buf, len);
    return x_read(fd, buf, len);
}

ssize_t write(int fd, const void *buf, size_t len) {
    init_config();
    if (g_role == 1 && is_sink_fd(fd)) {
        int rc = sink_write_frame(buf, len);
        if (rc < 0) {
            errno = -rc;
            return -1;
        }
        return (ssize_t)len;
    }
    return x_write(fd, buf, len);
}

ssize_t pread(int fd, void *buf, size_t len, off_t off) {
    struct lfa_cam_handle *h;
    init_config();
    lock_table();
    h = handle_for_fd(fd);
    unlock_table();
    if (h) {
        (void)h;
        errno = ESPIPE;
        return -1;
    }
#ifdef SYS_pread64
    return (ssize_t)xsyscall(SYS_pread64, fd, (long)buf, len, (long)off, 0, 0);
#else
    return (ssize_t)xsyscall(SYS_pread, fd, (long)buf, len, (long)off, 0, 0);
#endif
}

ssize_t pwrite(int fd, const void *buf, size_t len, off_t off) {
    init_config();
    return (ssize_t)xsyscall(SYS_pwrite64, fd, (long)buf, len, (long)off, 0, 0);
}

int ioctl(int fd, lfa_ioctl_req_t req, ...) {
    void *arg = NULL;
    va_list ap;
    unsigned long r = (unsigned long)(unsigned int)req;
    init_config();
    va_start(ap, req);
    arg = va_arg(ap, void *);
    va_end(ap);
    if (getenv("LFA_CAMERA_DEBUG"))
        fprintf(stderr, "lfa-camera: ioctl fd=%d req=%lx role=%d sinkfd=%d\n", fd, r, g_role, is_sink_fd(fd));
    if (g_role == 1 && is_sink_fd(fd))
        return sink_ioctl(fd, r, arg);
    struct lfa_cam_handle *h;
    lock_table();
    h = handle_for_fd(fd);
    unlock_table();
    if (h)
        return capture_ioctl(fd, r, arg);
    return (int)xsyscall(SYS_ioctl, fd, r, (long)arg, 0, 0, 0);
}

int dup(int fd) {
    int nfd = (int)xsyscall(SYS_dup, fd, 0, 0, 0, 0, 0);
    struct lfa_cam_handle *h;
    if (nfd < 0)
        return nfd;
    init_config();
    lock_table();
    h = handle_for_fd(fd);
    if (h) {
        set_handle(nfd, h);
        h->refs++;
    }
    unlock_table();
    return nfd;
}

int dup2(int oldfd, int newfd) {
    struct lfa_cam_handle *h, *old;
    int rc;
    init_config();
    if (oldfd == newfd)
        return newfd;
#ifdef SYS_dup2
    rc = (int)xsyscall(SYS_dup2, oldfd, newfd, 0, 0, 0, 0);
#else
    rc = (int)xsyscall(SYS_dup3, oldfd, newfd, 0, 0, 0, 0);
#endif
    if (rc < 0)
        return rc;
    lock_table();
    old = handle_for_fd(newfd);
    h = handle_for_fd(oldfd);
    if (old) {
        set_handle(newfd, NULL);
        if (--old->refs == 0) {
            unlock_table();
            release_handle(old);
            lock_table();
        }
    }
    if (h) {
        set_handle(newfd, h);
        h->refs++;
    }
    unlock_table();
    return newfd;
}

int dup3(int oldfd, int newfd, int flags) {
    struct lfa_cam_handle *h, *old;
    int rc;
    init_config();
    if (oldfd == newfd) {
        errno = EINVAL;
        return -1;
    }
    rc = (int)xsyscall(SYS_dup3, oldfd, newfd, flags, 0, 0, 0);
    if (rc < 0)
        return rc;
    lock_table();
    old = handle_for_fd(newfd);
    h = handle_for_fd(oldfd);
    if (old) {
        set_handle(newfd, NULL);
        if (--old->refs == 0) {
            unlock_table();
            release_handle(old);
            lock_table();
        }
    }
    if (h) {
        set_handle(newfd, h);
        h->refs++;
    }
    unlock_table();
    return newfd;
}

int fcntl(int fd, int cmd, ...) {
    va_list ap;
    long arg = 0;
    struct lfa_cam_handle *h;
    init_config();
    va_start(ap, cmd);
    arg = va_arg(ap, long);
    va_end(ap);

    lock_table();
    h = handle_for_fd(fd);
    unlock_table();
    if (h) {
        if (cmd == F_GETFL) {
            int fl = (int)xsyscall(SYS_fcntl, fd, F_GETFL, 0, 0, 0, 0);
            if (fl < 0)
                fl = O_RDWR;
            return h->nonblock ? (fl | O_NONBLOCK) : (fl & ~O_NONBLOCK);
        }
        if (cmd == F_SETFL) {
            h->nonblock = (arg & O_NONBLOCK) ? 1 : 0;
            return 0;
        }
        if (cmd == F_DUPFD || cmd == F_DUPFD_CLOEXEC) {
            int nfd = (int)xsyscall(SYS_fcntl, fd, cmd, arg, 0, 0, 0);
            if (nfd < 0)
                return nfd;
            lock_table();
            set_handle(nfd, h);
            h->refs++;
            unlock_table();
            return nfd;
        }
    }
    return (int)xsyscall(SYS_fcntl, fd, cmd, arg, 0, 0, 0);
}

/* Poll/select readiness: look for a frame newer than the handle's last
 * dequeued sequence, and sleep in small steps otherwise. */
static short handle_revents(struct lfa_cam_handle *h) {
    if (frame_available(h))
        return POLLIN | POLLRDNORM;
    return 0;
}

int poll(struct pollfd *fds, nfds_t nfds, int timeout) {
    uint64_t deadline = timeout >= 0 ? x_now_ns() + (uint64_t)timeout * 1000000ull : 0;
    nfds_t i;
    int has_fake = 0;
    struct pollfd *real = NULL;
    nfds_t nreal = 0;
    init_config();

    for (i = 0; i < nfds; i++) {
        struct lfa_cam_handle *h;
        lock_table();
        h = handle_for_fd(fds[i].fd);
        unlock_table();
        if (h) {
            has_fake = 1;
            fds[i].revents = handle_revents(h) & fds[i].events;
        }
    }
    if (has_fake) {
        /* First return ready fake descriptors immediately. */
        for (i = 0; i < nfds; i++) {
            if (fds[i].revents) {
                /* Still poll real fds with zero timeout so mixed arrays do
                 * not lose their events. */
                break;
            }
        }
        int any = 0;
        for (i = 0; i < nfds; i++)
            if (fds[i].revents) any = 1;
        if (any)
            return 1;
    }

    real = calloc(nfds ? nfds : 1, sizeof(*real));
    if (!real) {
        errno = ENOMEM;
        return -1;
    }
    for (i = 0; i < nfds; i++) {
        struct lfa_cam_handle *h;
        lock_table();
        h = handle_for_fd(fds[i].fd);
        unlock_table();
        if (!h) {
            real[nreal] = fds[i];
            real[nreal].revents = 0;
            nreal++;
        }
    }

    for (;;) {
        int wait = 5;
        int rc;
        uint64_t now;
        if (timeout >= 0) {
            now = x_now_ns();
            if (timeout == 0) {
                wait = 0;
            } else {
                if (now >= deadline) {
                    free(real);
                    for (i = 0; i < nfds; i++)
                        if (handle_for_fd(fds[i].fd))
                            fds[i].revents = 0;
                    return 0;
                }
                if ((deadline - now) / 1000000ull < (uint64_t)wait)
                    wait = (int)((deadline - now) / 1000000ull) + 1;
            }
        }
        if (nreal) {
            rc = x_poll_real(real, nreal, wait);
            if (rc < 0) {
                int e = errno;
                free(real);
                errno = e;
                return -1;
            }
        } else {
            x_nanosleep_ms(wait);
            rc = 0;
        }
        int any = 0;
        nfds_t ri = 0;
        for (i = 0; i < nfds; i++) {
            struct lfa_cam_handle *h;
            lock_table();
            h = handle_for_fd(fds[i].fd);
            unlock_table();
            if (h) {
                fds[i].revents = handle_revents(h) & fds[i].events;
                if (fds[i].revents)
                    any = 1;
            } else {
                fds[i].revents = real[ri].revents;
                if (fds[i].revents)
                    any = 1;
                ri++;
            }
        }
        if (any) {
            free(real);
            return 1;
        }
        if (timeout == 0) {
            free(real);
            return 0;
        }
    }
}

int ppoll(struct pollfd *fds, nfds_t nfds, const struct timespec *tmo,
          const sigset_t *sigmask) {
    int ms = -1;
    if (tmo)
        ms = (int)(tmo->tv_sec * 1000 + tmo->tv_nsec / 1000000);
    (void)sigmask;
    return poll(fds, nfds, ms);
}

int select(int nfds, fd_set *rd, fd_set *wr, fd_set *ex, struct timeval *tv) {
    struct pollfd *pfds;
    int i, rc, maxfd = nfds;
    int timeout = -1;
    if (tv)
        timeout = (int)(tv->tv_sec * 1000 + tv->tv_usec / 1000);
    pfds = calloc((size_t)(nfds > 0 ? nfds : 1), sizeof(*pfds));
    if (!pfds) {
        errno = ENOMEM;
        return -1;
    }
    for (i = 0; i < maxfd; i++) {
        pfds[i].fd = i;
        pfds[i].events = 0;
        if (rd && FD_ISSET(i, rd)) pfds[i].events |= POLLIN;
        if (wr && FD_ISSET(i, wr)) pfds[i].events |= POLLOUT;
        if (ex && FD_ISSET(i, ex)) pfds[i].events |= POLLPRI;
    }
    rc = poll(pfds, (nfds_t)maxfd, timeout);
    if (rc > 0) {
        if (rd) FD_ZERO(rd);
        if (wr) FD_ZERO(wr);
        if (ex) FD_ZERO(ex);
        for (i = 0; i < maxfd; i++) {
            if (rd && (pfds[i].revents & (POLLIN | POLLHUP | POLLERR)))
                FD_SET(i, rd);
            if (wr && (pfds[i].revents & (POLLOUT | POLLHUP | POLLERR)))
                FD_SET(i, wr);
            if (ex && (pfds[i].revents & POLLPRI))
                FD_SET(i, ex);
        }
    }
    free(pfds);
    return rc;
}
