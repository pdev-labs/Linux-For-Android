/*
 * Small V4L2 exerciser used by tests/test-all.sh.
 *
 * Run it with the camera shim preloaded:
 *
 *   LFA_CAMERA_ROLE=sink    camera-v4l2-test sink
 *   LFA_CAMERA_ROLE=capture camera-v4l2-test capture
 *   LFA_CAMERA_ROLE=capture camera-v4l2-test pollzero
 *
 * The sink writes three 320x240 YUV420P frames.  The capture side opens
 * /dev/video0, uses MMAP streaming, and prints the frame it receives.
 * `pollzero` checks that a zero-timeout poll/ppoll still reports a ready
 * ordinary file descriptor; the camera preload must not swallow stdin.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/videodev2.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/poll.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static int pollzero(void) {
    int p[2];
    struct pollfd q;
    struct timespec ts = {0, 0};
    char c = 'x';
    char got = 0;
    int empty, ready, ready2;

    if (pipe(p) != 0) {
        perror("pipe");
        return 1;
    }
    q.fd = p[0];
    q.events = POLLIN;
    q.revents = 0;
    empty = poll(&q, 1, 0);
    if (empty != 0) {
        fprintf(stderr, "empty poll=%d revents=%x\n", empty, q.revents);
        close(p[0]);
        close(p[1]);
        return 1;
    }
    if (write(p[1], &c, 1) != 1) {
        perror("write");
        close(p[0]);
        close(p[1]);
        return 1;
    }
    q.revents = 0;
    ready = poll(&q, 1, 0);
    if (ready != 1 || !(q.revents & POLLIN)) {
        fprintf(stderr, "ready poll=%d revents=%x\n", ready, q.revents);
        close(p[0]);
        close(p[1]);
        return 1;
    }
    q.revents = 0;
    ready2 = ppoll(&q, 1, &ts, NULL);
    if (ready2 != 1 || !(q.revents & POLLIN)) {
        fprintf(stderr, "ready ppoll=%d revents=%x\n", ready2, q.revents);
        close(p[0]);
        close(p[1]);
        return 1;
    }
    if (read(p[0], &got, 1) != 1 || got != c) {
        fprintf(stderr, "read back failed\n");
        close(p[0]);
        close(p[1]);
        return 1;
    }
    printf("pollzero empty=%d ready=%d ppoll=%d revents=%x\n",
           empty, ready, ready2, q.revents);
    close(p[0]);
    close(p[1]);
    return 0;
}

static int sink(int fd) {
    struct v4l2_format f;
    memset(&f, 0, sizeof(f));
    f.type = V4L2_BUF_TYPE_VIDEO_OUTPUT;
    if (ioctl(fd, VIDIOC_G_FMT, &f) < 0) {
        perror("G_FMT");
        return 1;
    }
    f.fmt.pix.width = 320;
    f.fmt.pix.height = 240;
    f.fmt.pix.pixelformat = V4L2_PIX_FMT_YUV420;
    f.fmt.pix.sizeimage = 320 * 240 * 3 / 2;
    if (ioctl(fd, VIDIOC_S_FMT, &f) < 0) {
        perror("S_FMT");
        return 1;
    }
    size_t n = f.fmt.pix.sizeimage;
    unsigned char *buf = malloc(n);
    if (!buf)
        return 1;
    for (int k = 0; k < 3; k++) {
        memset(buf, 16 + k * 20, n);
        memset(buf, 80 + k, 320 * 240);
        if (write(fd, buf, n) != (ssize_t)n) {
            perror("write");
            free(buf);
            return 1;
        }
    }
    free(buf);
    return 0;
}

static int capture(int fd) {
    struct v4l2_capability cap;
    struct v4l2_fmtdesc fm;
    struct v4l2_format f;
    struct v4l2_requestbuffers rb;
    void *maps[2];
    struct pollfd p;

    if (ioctl(fd, VIDIOC_QUERYCAP, &cap) < 0) {
        perror("QUERYCAP");
        return 1;
    }
    printf("driver=%s card=%s caps=%x\n", cap.driver, cap.card, cap.capabilities);

    memset(&fm, 0, sizeof(fm));
    fm.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    for (int i = 0; ioctl(fd, VIDIOC_ENUM_FMT, &fm) == 0; i++, fm.index = i + 1)
        printf("fmt%d %.4s %s\n", i, (char *)&fm.pixelformat, fm.description);

    memset(&f, 0, sizeof(f));
    f.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    if (ioctl(fd, VIDIOC_G_FMT, &f) < 0) {
        perror("G_FMT");
        return 1;
    }
    f.fmt.pix.width = 320;
    f.fmt.pix.height = 240;
    f.fmt.pix.pixelformat = V4L2_PIX_FMT_YUYV;
    if (ioctl(fd, VIDIOC_S_FMT, &f) < 0) {
        perror("S_FMT");
        return 1;
    }
    printf("size=%ux%u fmt=%.4s bpl=%u sizeimage=%u\n",
           f.fmt.pix.width, f.fmt.pix.height, (char *)&f.fmt.pix.pixelformat,
           f.fmt.pix.bytesperline, f.fmt.pix.sizeimage);

    memset(&rb, 0, sizeof(rb));
    rb.count = 2;
    rb.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    rb.memory = V4L2_MEMORY_MMAP;
    if (ioctl(fd, VIDIOC_REQBUFS, &rb) < 0) {
        perror("REQBUFS");
        return 1;
    }
    for (int i = 0; i < 2; i++) {
        struct v4l2_buffer b;
        memset(&b, 0, sizeof(b));
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b.memory = V4L2_MEMORY_MMAP;
        b.index = i;
        if (ioctl(fd, VIDIOC_QUERYBUF, &b) < 0) {
            perror("QUERYBUF");
            return 1;
        }
        maps[i] = mmap(NULL, b.length, PROT_READ | PROT_WRITE, MAP_SHARED,
                       fd, b.m.offset);
        if (maps[i] == MAP_FAILED) {
            perror("mmap");
            return 1;
        }
        printf("buf%d off=%u len=%u\n", i, b.m.offset, b.length);
        if (ioctl(fd, VIDIOC_QBUF, &b) < 0) {
            perror("QBUF");
            return 1;
        }
    }

    enum v4l2_buf_type t = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    if (ioctl(fd, VIDIOC_STREAMON, &t) < 0) {
        perror("STREAMON");
        return 1;
    }
    p.fd = fd;
    p.events = POLLIN;
    p.revents = 0;
    int pr = poll(&p, 1, 3000);
    printf("poll=%d revents=%x\n", pr, p.revents);
    if (pr <= 0)
        return 1;

    struct v4l2_buffer b;
    memset(&b, 0, sizeof(b));
    b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    b.memory = V4L2_MEMORY_MMAP;
    if (ioctl(fd, VIDIOC_DQBUF, &b) < 0) {
        perror("DQBUF");
        return 1;
    }
    printf("dq idx=%u used=%u seq=%u\n", b.index, b.bytesused, b.sequence);
    unsigned char *m = maps[b.index];
    unsigned sum = 0;
    for (unsigned i = 0; i < b.bytesused; i++)
        sum += m[i];
    printf("sum=%u first=%u %u %u %u\n", sum, m[0], m[1], m[2], m[3]);
    if (ioctl(fd, VIDIOC_STREAMOFF, &t) < 0) {
        perror("STREAMOFF");
        return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    const char *role = argc > 1 ? argv[1] : "capture";
    if (strcmp(role, "pollzero") == 0)
        return pollzero();
    int fd = open("/dev/video0", O_RDWR);
    if (fd < 0) {
        perror("open");
        return 1;
    }
    struct stat st;
    if (fstat(fd, &st) == 0)
        printf("fstat mode=%o rdev=%lx\n", st.st_mode, (unsigned long)st.st_rdev);
    int rc = strcmp(role, "sink") == 0 ? sink(fd) : capture(fd);
    close(fd);
    return rc;
}
