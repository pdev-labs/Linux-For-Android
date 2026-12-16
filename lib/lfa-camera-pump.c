/*
 * lfa-camera-pump: read raw YUV420P frames from stdin and publish them in the
 * shared ring consumed by liblfa-camera-v4l2.so.
 *
 * Termux's scrcpy is built without --v4l2-sink.  The supported live path is:
 *
 *   scrcpy --record=FIFO  ->  ffmpeg -f rawvideo -  ->  this pump
 *
 * The ring layout must stay in sync with lib/lfa-camera-v4l2.c.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#define LFA_CAM_SHM_MAGIC 0x4c464156u
#define LFA_CAM_SHM_VERSION 1u
#define LFA_CAM_SLOTS 3u
#define LFA_CAM_DEFAULT_SHM "/tmp/lfa-camera/v4l2.shm"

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

static volatile sig_atomic_t g_stop;

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static size_t align_up(size_t v, size_t a) {
    return (v + a - 1) / a * a;
}

static void usage(void) {
    fprintf(stderr,
            "usage: lfa-camera-pump [--width N] [--height N] [--fps N] "
            "[--shm PATH]\n");
}

int main(int argc, char **argv) {
    long width = 1280, height = 720, fps = 30;
    const char *shm = LFA_CAM_DEFAULT_SHM;
    size_t frame_size, slot_size, total;
    int fd;
    struct lfa_cam_header *h;
    uint8_t *buf;
    uint32_t seq = 0;
    uint8_t *p;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--width") == 0 && i + 1 < argc) {
            width = strtol(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "--height") == 0 && i + 1 < argc) {
            height = strtol(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "--fps") == 0 && i + 1 < argc) {
            fps = strtol(argv[++i], NULL, 10);
        } else if (strcmp(argv[i], "--shm") == 0 && i + 1 < argc) {
            shm = argv[++i];
        } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            usage();
            return 0;
        } else {
            usage();
            return 2;
        }
    }
    if (width <= 0 || height <= 0 || width > 4096 || height > 4096 || fps <= 0 || fps > 240) {
        fprintf(stderr, "lfa-camera-pump: invalid size or fps\n");
        return 2;
    }
    if ((width & 1) || (height & 1)) {
        fprintf(stderr, "lfa-camera-pump: width and height must be even\n");
        return 2;
    }

    frame_size = (size_t)width * (size_t)height * 3 / 2;
    long page = sysconf(_SC_PAGESIZE);
    if (page <= 0)
        page = 4096;
    slot_size = align_up(frame_size, (size_t)page);
    total = align_up(sizeof(*h), (size_t)page) + slot_size * LFA_CAM_SLOTS;

    fd = open(shm, O_RDWR | O_CREAT | O_TRUNC, 0666);
    if (fd < 0) {
        fprintf(stderr, "lfa-camera-pump: open %s: %s\n", shm, strerror(errno));
        return 1;
    }
    if (ftruncate(fd, (off_t)total) != 0) {
        fprintf(stderr, "lfa-camera-pump: ftruncate: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    p = mmap(NULL, total, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (p == MAP_FAILED) {
        fprintf(stderr, "lfa-camera-pump: mmap: %s\n", strerror(errno));
        close(fd);
        return 1;
    }
    h = (struct lfa_cam_header *)p;
    memset(h, 0, sizeof(*h) + sizeof(struct lfa_cam_slot) * LFA_CAM_SLOTS);
    h->version = LFA_CAM_SHM_VERSION;
    h->width = (uint32_t)width;
    h->height = (uint32_t)height;
    h->pixfmt = 0x32315559u; /* V4L2_PIX_FMT_YUV420, 'YU12' */
    h->bytesperline = (uint32_t)width;
    h->frame_size = (uint32_t)frame_size;
    h->slot_count = LFA_CAM_SLOTS;
    h->slot_size = (uint32_t)slot_size;
    h->data_offset = (uint32_t)align_up(sizeof(*h), (size_t)page);
    h->fps_num = (uint32_t)fps;
    h->fps_den = 1;
    h->producer = (uint32_t)getpid();
    h->active = 1;
    __atomic_store_n(&h->magic, LFA_CAM_SHM_MAGIC, __ATOMIC_RELEASE);

    buf = malloc(frame_size);
    if (!buf) {
        fprintf(stderr, "lfa-camera-pump: out of memory\n");
        __atomic_store_n(&h->active, 0u, __ATOMIC_RELEASE);
        munmap(p, total);
        close(fd);
        return 1;
    }

    signal(SIGTERM, on_signal);
    signal(SIGINT, on_signal);
    signal(SIGPIPE, SIG_IGN);

    while (!g_stop) {
        struct pollfd pfd;
        size_t got = 0;
        uint32_t idx;
        struct lfa_cam_slot *slot;
        uint8_t *dst;
        int pr;

        pfd.fd = 0;
        pfd.events = POLLIN;
        pfd.revents = 0;
        pr = poll(&pfd, 1, 200);
        if (pr < 0) {
            if (errno == EINTR)
                continue;
            break;
        }
        if (pr == 0)
            continue;
        while (got < frame_size) {
            ssize_t n = read(0, buf + got, frame_size - got);
            if (n < 0) {
                if (errno == EINTR) {
                    if (g_stop)
                        break;
                    continue;
                }
                goto done;
            }
            if (n == 0)
                goto done;
            got += (size_t)n;
        }
        if (got != frame_size)
            break;
        seq++;
        idx = seq % h->slot_count;
        slot = (struct lfa_cam_slot *)((uint8_t *)h + sizeof(*h) +
                                       (size_t)idx * sizeof(*slot));
        dst = (uint8_t *)h + h->data_offset + (size_t)idx * h->slot_size;
        __atomic_store_n(&slot->seq, 0u, __ATOMIC_RELEASE);
        memcpy(dst, buf, frame_size);
        slot->size = (uint32_t)frame_size;
        slot->timestamp_ns = 0;
        __atomic_store_n(&slot->seq, seq, __ATOMIC_RELEASE);
        __atomic_store_n(&h->seq, seq, __ATOMIC_RELEASE);
    }
done:

    __atomic_store_n(&h->active, 0u, __ATOMIC_RELEASE);
    free(buf);
    munmap(p, total);
    close(fd);
    return 0;
}
