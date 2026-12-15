/*
 * lfa-usb-node.c - USB session preload for Linux-for-Android guests.
 *
 * Android hands Termux one real usbfs file descriptor per USB device, but a
 * proot guest cannot create /dev/bus/usb/BBB/DDD nodes (no mknod) and its
 * /sys belongs to Android.  This object, preloaded for a session, makes the
 * guest look like a normal Linux box:
 *
 *   open("/dev/bus/usb/001/002")   returns a duplicate of the real
 *                                  descriptor from LFA_USB_MAP
 *   open("/dev/ttyUSB0")           returns a duplicate of the pty slave
 *                                  from LFA_USB_TTY_FD
 *   statfs()/fstatfs() on /sys     reports SYSFS_MAGIC, so libudev accepts
 *                                  the synthetic /sys/bus/usb/devices tree
 *   udev_monitor_*()               returns an idle monitor: there is no
 *                                  udev daemon in an Android proot guest
 *   ioctl(TIOCMBIS/BIC/MSET)       forwards DTR/RTS changes on the pty to
 *                                  the tty bridge (for esptool reset)
 *
 * Built with -nostdlib: it has no DT_NEEDED entries and only uses symbols
 * that glibc, musl and bionic all export, so one build per CPU architecture
 * works in every distribution.  Everything is inert unless the LFA_USB_*
 * environment of a session is present.
 *
 * Environment:
 *   LFA_USB_MAP="001/002=7;001/003=8"   usbfs node -> inherited descriptor
 *   LFA_USB_TTY="/dev/ttyUSB0"          serial node name
 *   LFA_USB_TTY_FD=9                    inherited pty slave descriptor
 *   LFA_USB_TTY_CTL=10                  pipe for DTR/RTS reports
 *   LFA_USB_PTY="/dev/pts/7"            pty behind the node, for when a
 *                                       descendant lost fd 9 (subprocess
 *                                       closes every fd above 2)
 *   LFA_USB_LINES=<fifo>                DTR/RTS and baud reports used when
 *                                       the control pipe is gone
 */

typedef unsigned long lfa_size_t;

extern char **environ;
extern long syscall(long number, ...);
extern int *__errno_location(void);

#define LFA_AT_FDCWD (-100)
#define LFA_O_WRONLY 01
#define LFA_O_RDWR 02
#define LFA_O_CREAT 0100
#define LFA_O_NOCTTY 0400
#define LFA_O_APPEND 02000
#define LFA_O_NONBLOCK 04000
#define LFA_O_CLOEXEC 02000000
#define LFA_EBADF 9
#define LFA_SYSFS_MAGIC 0x62656572L
#define LFA_MAX_DEV 16
#define LFA_PATH_MAX 64

#define LFA_TCSETS 0x5402
#define LFA_TCSETSW 0x5403
#define LFA_TCSETSF 0x5404
#define LFA_TIOCMBIS 0x5416
#define LFA_TIOCMBIC 0x5417
#define LFA_TIOCMSET 0x5418
#define LFA_TIOCMGET 0x5415

#if defined(__x86_64__)
# define LFA_NR_openat 257
# define LFA_NR_dup 32
# define LFA_NR_dup3 292
# define LFA_NR_fcntl 72
# define LFA_NR_ioctl 16
# define LFA_NR_pipe2 293
# define LFA_NR_write 1
# define LFA_NR_close 3
# define LFA_NR_readlinkat 267
# define LFA_NR_fstatfs 138
# define LFA_NR_fstatfs64 138
# define LFA_NR_statfs 137
# define LFA_NR_statfs64 137
# define LFA_NR_execve 59
# define LFA_NR_flock 73
#else
# if defined(__aarch64__)
#  define LFA_NR_openat 56
#  define LFA_NR_dup 23
#  define LFA_NR_dup3 24
#  define LFA_NR_fcntl 25
#  define LFA_NR_ioctl 29
#  define LFA_NR_pipe2 59
#  define LFA_NR_write 64
#  define LFA_NR_close 57
#  define LFA_NR_readlinkat 78
#  define LFA_NR_fstatfs 44
#  define LFA_NR_fstatfs64 44
#  define LFA_NR_statfs 43
#  define LFA_NR_statfs64 43
#  define LFA_NR_execve 221
#  define LFA_NR_flock 32
# else
#  if defined(__arm__)
#   define LFA_NR_openat 322
#   define LFA_NR_dup 41
#   define LFA_NR_dup3 358
#   define LFA_NR_fcntl 55
#   define LFA_NR_ioctl 54
#   define LFA_NR_pipe2 359
#   define LFA_NR_write 4
#   define LFA_NR_close 6
#   define LFA_NR_readlinkat 332
#   define LFA_NR_fstatfs 100
#   define LFA_NR_fstatfs64 267
#   define LFA_NR_statfs 99
#   define LFA_NR_statfs64 266
#   define LFA_NR_execve 11
#   define LFA_NR_flock 143
#  else
#   if defined(__i386__)
#    define LFA_NR_openat 295
#    define LFA_NR_dup 41
#    define LFA_NR_dup3 330
#    define LFA_NR_fcntl 55
#    define LFA_NR_ioctl 54
#    define LFA_NR_pipe2 331
#    define LFA_NR_write 4
#    define LFA_NR_close 6
#    define LFA_NR_readlinkat 305
#    define LFA_NR_fstatfs 100
#    define LFA_NR_fstatfs64 269
#    define LFA_NR_statfs 99
#    define LFA_NR_statfs64 268
#    define LFA_NR_execve 11
#    define LFA_NR_flock 143
#   else
#    error "lfa-usb-node: unsupported architecture"
#   endif
#  endif
# endif
#endif

struct lfa_map {
    char path[LFA_PATH_MAX];
    int fd;
};

static struct lfa_map lfa_maps[LFA_MAX_DEV];
static int lfa_map_count = -1;
static int lfa_tty_fd = -1;
static int lfa_tty_ctl = -1;
static char lfa_tty_path[LFA_PATH_MAX];
static char lfa_pty_path[LFA_PATH_MAX];
static char lfa_lines_path[LFA_PATH_MAX];
static int lfa_tty_parsed;
static int lfa_tty_dups[64];
static int lfa_tty_dup_count;
static int lfa_lines = 0x6;   /* DTR | RTS, until the client changes it */

static lfa_size_t lfa_strlen(const char *s)
{
    lfa_size_t n = 0;
    while (s && s[n]) n++;
    return n;
}

static int lfa_streq(const char *a, const char *b)
{
    lfa_size_t i = 0;
    if (!a || !b) return 0;
    while (a[i] && b[i]) {
        if (a[i] != b[i]) return 0;
        i++;
    }
    return a[i] == b[i];
}

static char *lfa_getenv(const char *name)
{
    lfa_size_t n = lfa_strlen(name);
    char **e;
    if (!environ) return 0;
    for (e = environ; *e; e++) {
        lfa_size_t i = 0;
        while (i < n && (*e)[i] == name[i]) i++;
        if (i == n && (*e)[n] == '=') return *e + n + 1;
    }
    return 0;
}

static int lfa_atoi(const char *s, int *out)
{
    int value = 0, digits = 0;
    if (!s) return 0;
    while (*s >= '0' && *s <= '9') {
        value = value * 10 + (*s - '0');
        s++;
        digits = 1;
    }
    if (!digits || *s) return 0;
    *out = value;
    return 1;
}

static void lfa_parse_map(void)
{
    const char *p = lfa_getenv("LFA_USB_MAP");
    lfa_map_count = 0;
    if (!p) return;

    while (*p && lfa_map_count < LFA_MAX_DEV) {
        lfa_size_t plen = 0;
        int fd;
        const char *q;
        while (p[plen] && p[plen] != '=' && p[plen] != ';') plen++;
        if (plen < 5 || p[plen] != '=') break;

        q = p + plen + 1;
        if (!lfa_atoi(q, &fd)) {
            while (*q && *q != ';') q++;
            p = (*q == ';') ? q + 1 : q;
            continue;
        }

        {
            struct lfa_map *m = &lfa_maps[lfa_map_count];
            const char *pre = "/dev/bus/usb/";
            lfa_size_t i = 0, j = 0;
            while (pre[i] && i < LFA_PATH_MAX - 2) m->path[i] = pre[i], i++;
            while (j < plen && i < LFA_PATH_MAX - 1) m->path[i++] = p[j++];
            m->path[i] = 0;
            m->fd = fd;
            lfa_map_count++;
        }
        while (*q && *q != ';') q++;
        p = (*q == ';') ? q + 1 : q;
    }
}

static void lfa_copy_path(char *dst, const char *src)
{
    lfa_size_t i = 0;
    dst[0] = 0;
    if (!src || src[0] != '/') return;
    while (src[i] && i < LFA_PATH_MAX - 1) {
        dst[i] = src[i];
        i++;
    }
    dst[i] = 0;
}

static void lfa_parse_tty(void)
{
    lfa_tty_parsed = 1;
    lfa_tty_fd = -1;
    lfa_tty_ctl = -1;
    lfa_tty_path[0] = 0;
    lfa_pty_path[0] = 0;
    lfa_lines_path[0] = 0;

    lfa_copy_path(lfa_tty_path, lfa_getenv("LFA_USB_TTY"));
    if (!lfa_tty_path[0]) return;
    if (!lfa_atoi(lfa_getenv("LFA_USB_TTY_FD"), &lfa_tty_fd)) lfa_tty_fd = -1;
    if (!lfa_atoi(lfa_getenv("LFA_USB_TTY_CTL"), &lfa_tty_ctl)) lfa_tty_ctl = -1;
    lfa_copy_path(lfa_pty_path, lfa_getenv("LFA_USB_PTY"));
    lfa_copy_path(lfa_lines_path, lfa_getenv("LFA_USB_LINES"));
}

static void lfa_tty_remember(int fd);

/* Python's subprocess closes every descriptor above 2, so a tool that the
 * session shell shells out to (Lazy-ESP32 runs esptool that way) never sees
 * fd 9. The pty outlives the descriptor: open it again by path. */
static int lfa_reattach(void)
{
    long fd;
    if (!lfa_pty_path[0]) return -1;
    fd = syscall(LFA_NR_openat, LFA_AT_FDCWD, lfa_pty_path,
                 LFA_O_RDWR | LFA_O_NOCTTY | LFA_O_NONBLOCK, 0);
    if (fd < 0) return -1;
    lfa_tty_fd = (int)fd;
    lfa_tty_remember((int)fd);
    return (int)fd;
}

static int lfa_find(const char *path)
{
    int i;
    if (!path || path[0] != '/') return -1;
    if (!lfa_tty_parsed) lfa_parse_tty();
    if (lfa_tty_fd >= 0 && lfa_streq(path, lfa_tty_path)) {
        /* A session can outlive its bridge: env still names fd 9 but the
         * bridge closed it. Fall back to the pty path, then to the real
         * open (ENOENT) instead of dup()ing a closed descriptor (EBADF). */
        if (syscall(LFA_NR_fcntl, lfa_tty_fd, 1 /* F_GETFD */, 0) >= 0)
            return lfa_tty_fd;
        lfa_tty_fd = -1;
        return lfa_reattach();
    }
    if (lfa_pty_path[0] && lfa_streq(path, lfa_pty_path)) {
        int fd = lfa_reattach();
        return fd;
    }
    if (path[1] != 'd' || path[2] != 'e' || path[3] != 'v') return -1;
    if (lfa_map_count < 0) lfa_parse_map();
    for (i = 0; i < lfa_map_count; i++)
        if (lfa_streq(path, lfa_maps[i].path)) return lfa_maps[i].fd;
    return -1;
}

static void lfa_tty_remember(int fd)
{
    int i, keep = 0;
    if (lfa_tty_dup_count >= 64) {
        /* Drop descriptors the client has closed so long sessions do not
         * run out of tracking slots. */
        for (i = 0; i < lfa_tty_dup_count; i++) {
            int candidate = lfa_tty_dups[i];
            if (syscall(LFA_NR_fcntl, candidate, 1 /* F_GETFD */, 0) >= 0)
                lfa_tty_dups[keep++] = candidate;
        }
        lfa_tty_dup_count = keep;
        if (keep >= 64) return;
    }
    lfa_tty_dups[lfa_tty_dup_count++] = fd;
}

static int lfa_dup(int fd, int cloexec)
{
    long r;
    if (!lfa_tty_parsed) lfa_parse_tty();
    r = syscall(LFA_NR_dup, fd);
    if (r < 0) return -1;   /* errno from dup(): do not mask it */
    if (cloexec)
        syscall(LFA_NR_fcntl, r, 2 /* F_SETFD */, 1 /* FD_CLOEXEC */);
    if (fd >= 0 && fd == lfa_tty_fd)
        lfa_tty_remember((int)r);
    return (int)r;
}

/* Resolve /proc/self/fd/N and /dev/ttyUSB0-style symlinks so a client that
 * opens the node itself (esptool does) is still recognised. */
static void lfa_fd_link(int fd, char *out, lfa_size_t cap)
{
    char proc[32];
    long n;
    int i = 0, value = fd, digits = 0;
    const char *pre = "/proc/self/fd/";

    out[0] = 0;
    while (pre[i] && i < (int)sizeof(proc) - 1) { proc[i] = pre[i]; i++; }
    if (fd == 0) { proc[i++] = '0'; digits = 1; }
    else {
        char tmp[12];
        int j = 0;
        while (value > 0) { tmp[j++] = (char)('0' + value % 10); value /= 10; }
        while (j > 0) { proc[i++] = tmp[--j]; digits = 1; }
    }
    if (!digits || i >= (int)sizeof(proc) - 1) return;
    proc[i] = 0;
    n = syscall(LFA_NR_readlinkat, LFA_AT_FDCWD, proc, out, cap - 1);
    if (n <= 0) { out[0] = 0; return; }
    out[n] = 0;
}

static int lfa_is_tty_fd(int fd)
{
    int i;
    if (!lfa_tty_parsed) lfa_parse_tty();
    if (lfa_tty_fd >= 0 && fd == lfa_tty_fd) return 1;
    for (i = 0; i < lfa_tty_dup_count; i++)
        if (lfa_tty_dups[i] == fd) return 1;
    return 0;
}

/* The bridge creates the node as a symlink to a pty, so compare the opened
 * descriptor against both the node path and its target. */
static int lfa_is_tty_fd_path(int fd)
{
    char link[LFA_PATH_MAX];
    char target[LFA_PATH_MAX];
    long n;

    if (!lfa_tty_parsed) lfa_parse_tty();
    if (lfa_tty_path[0] == 0) return 0;
    lfa_fd_link(fd, link, sizeof(link));
    if (link[0] == 0) return 0;
    if (lfa_streq(link, lfa_tty_path)) {
        lfa_tty_remember(fd);
        return 1;
    }
    if (lfa_pty_path[0] && lfa_streq(link, lfa_pty_path)) {
        lfa_tty_remember(fd);
        return 1;
    }
    n = syscall(LFA_NR_readlinkat, LFA_AT_FDCWD, lfa_tty_path, target,
                sizeof(target) - 1);
    if (n <= 0) return 0;
    target[n] = 0;
    if (lfa_streq(link, target)) {
        lfa_tty_remember(fd);
        return 1;
    }
    return 0;
}

static int lfa_is_sys(const char *path)
{
    return path && path[0] == '/' && path[1] == 's' && path[2] == 'y' &&
           path[3] == 's';
}

static int lfa_is_sys_fd(int fd)
{
    char link[LFA_PATH_MAX];
    char proc[32];
    long n;
    int i = 0, value = fd, digits = 0;

    /* /proc/self/fd/N without snprintf. */
    {
        const char *pre = "/proc/self/fd/";
        while (pre[i]) { proc[i] = pre[i]; i++; }
    }
    if (fd == 0) { proc[i++] = '0'; digits = 1; }
    else {
        char tmp[12];
        int j = 0;
        while (value > 0) { tmp[j++] = (char)('0' + value % 10); value /= 10; }
        while (j > 0) { proc[i++] = tmp[--j]; digits = 1; }
    }
    if (!digits) return 0;
    proc[i] = 0;

    n = syscall(LFA_NR_readlinkat, LFA_AT_FDCWD, proc, link, sizeof(link) - 1);
    if (n <= 0) return 0;
    link[n] = 0;
    return lfa_is_sys(link);
}

/* ------------------------------------------------------------------ */
/* open() interception                                                 */
/* ------------------------------------------------------------------ */

/* The bridge preload may be first in LD_PRELOAD. It calls this helper so
 * both shims compose instead of the first one swallowing the path.
 * Returns -2 when this shim does not own the path. */
int lfa_usb_open(int dirfd, const char *path, int flags, int mode)
{
    int fd = lfa_find(path);
    if (fd >= 0) return lfa_dup(fd, flags & LFA_O_CLOEXEC);
    (void)dirfd;
    return -2;
}

static int lfa_open_common(int dirfd, const char *path, int flags, int mode)
{
    int fd = lfa_usb_open(dirfd, path, flags, mode);
    if (fd != -2) return fd;
    return (int)syscall(LFA_NR_openat, dirfd, path, flags, mode);
}

int open(const char *path, int flags, ...)
{
    int mode = 0;
    if (flags & LFA_O_CREAT) {
        __builtin_va_list ap;
        __builtin_va_start(ap, flags);
        mode = __builtin_va_arg(ap, int);
        __builtin_va_end(ap);
    }
    return lfa_open_common(LFA_AT_FDCWD, path, flags, mode);
}

int open64(const char *path, int flags, ...)
{
    int mode = 0;
    if (flags & LFA_O_CREAT) {
        __builtin_va_list ap;
        __builtin_va_start(ap, flags);
        mode = __builtin_va_arg(ap, int);
        __builtin_va_end(ap);
    }
    return lfa_open_common(LFA_AT_FDCWD, path, flags, mode);
}

int openat(int dirfd, const char *path, int flags, ...)
{
    int mode = 0;
    if (flags & LFA_O_CREAT) {
        __builtin_va_list ap;
        __builtin_va_start(ap, flags);
        mode = __builtin_va_arg(ap, int);
        __builtin_va_end(ap);
    }
    return lfa_open_common(dirfd, path, flags, mode);
}

int openat64(int dirfd, const char *path, int flags, ...)
{
    int mode = 0;
    if (flags & LFA_O_CREAT) {
        __builtin_va_list ap;
        __builtin_va_start(ap, flags);
        mode = __builtin_va_arg(ap, int);
        __builtin_va_end(ap);
    }
    return lfa_open_common(dirfd, path, flags, mode);
}

int __open_2(const char *path, int flags)
{
    return lfa_open_common(LFA_AT_FDCWD, path, flags, 0);
}

int __open64_2(const char *path, int flags)
{
    return lfa_open_common(LFA_AT_FDCWD, path, flags, 0);
}

int __openat_2(int dirfd, const char *path, int flags)
{
    return lfa_open_common(dirfd, path, flags, 0);
}

/* ------------------------------------------------------------------ */
/* execve: hand the descriptor to child processes                      */
/* ------------------------------------------------------------------ */

/* A login shell marks the descriptors it inherited close-on-exec (bash does
 * this when it starts as an interactive login shell), so the device fd dies
 * at the first exec even though the shell itself still has it: `lsusb` opens
 * the placeholder file and control transfers return ENOTTY while descriptors
 * still come from sysfs. Clear the flag on every execve instead. The child
 * inherits a plain fd, keeps it for its own children, and the flag is never
 * set again, so one hook is enough for the whole session. */
static void lfa_keep_fds(void)
{
    int i;
    if (lfa_map_count < 0) lfa_parse_map();
    if (!lfa_tty_parsed) lfa_parse_tty();
    for (i = 0; i < lfa_map_count; i++)
        if (lfa_maps[i].fd >= 0)
            syscall(LFA_NR_fcntl, lfa_maps[i].fd, 2 /* F_SETFD */, 0);
    if (lfa_tty_fd >= 0)
        syscall(LFA_NR_fcntl, lfa_tty_fd, 2 /* F_SETFD */, 0);
}

int execve(const char *path, char *const argv[], char *const envp[])
{
    lfa_keep_fds();
    return (int)syscall(LFA_NR_execve, path, argv, envp);
}

/* ------------------------------------------------------------------ */
/* sysfs magic: libudev refuses syspaths that are not on sysfs          */
/* ------------------------------------------------------------------ */

static int lfa_usb_session(void)
{
    if (lfa_map_count < 0) lfa_parse_map();
    if (!lfa_tty_parsed) lfa_parse_tty();
    return lfa_map_count > 0 || lfa_tty_fd >= 0;
}

int fstatfs64(int fd, void *buf)
{
    long r = syscall(LFA_NR_fstatfs64, fd, buf);
    if (r == 0 && buf && lfa_usb_session() && lfa_is_sys_fd(fd))
        *(long *)buf = LFA_SYSFS_MAGIC;
    return (int)r;
}

int fstatfs(int fd, void *buf)
{
    long r = syscall(LFA_NR_fstatfs, fd, buf);
    if (r == 0 && buf && lfa_usb_session() && lfa_is_sys_fd(fd))
        *(long *)buf = LFA_SYSFS_MAGIC;
    return (int)r;
}

int statfs64(const char *path, void *buf)
{
    long r = syscall(LFA_NR_statfs64, path, buf);
    if (r == 0 && buf && lfa_usb_session() && lfa_is_sys(path))
        *(long *)buf = LFA_SYSFS_MAGIC;
    return (int)r;
}

int statfs(const char *path, void *buf)
{
    long r = syscall(LFA_NR_statfs, path, buf);
    if (r == 0 && buf && lfa_usb_session() && lfa_is_sys(path))
        *(long *)buf = LFA_SYSFS_MAGIC;
    return (int)r;
}

/* ------------------------------------------------------------------ */
/* udev monitor: idle stand-in (no udev daemon inside an Android guest) */
/* ------------------------------------------------------------------ */

static int lfa_monitor_fd = -1;
static char lfa_monitor_dummy[8];

static void lfa_ensure_monitor_pipe(void)
{
    int fds[2];
    if (lfa_monitor_fd >= 0) return;
    if (syscall(LFA_NR_pipe2, fds, LFA_O_CLOEXEC) == 0)
        lfa_monitor_fd = fds[0];
}

void *udev_monitor_new_from_netlink(void *udev, const char *name)
{
    (void)udev; (void)name;
    lfa_ensure_monitor_pipe();
    return lfa_monitor_fd >= 0 ? (void *)lfa_monitor_dummy : 0;
}

int udev_monitor_filter_add_match_subsystem_devtype(void *mon,
        const char *subsystem, const char *devtype)
{
    (void)mon; (void)subsystem; (void)devtype;
    return 0;
}

int udev_monitor_enable_receiving(void *mon) { (void)mon; return 0; }

int udev_monitor_get_fd(void *mon)
{
    (void)mon;
    lfa_ensure_monitor_pipe();
    return lfa_monitor_fd;
}

void *udev_monitor_receive_device(void *mon) { (void)mon; return 0; }
void *udev_monitor_ref(void *mon) { return mon; }
void *udev_monitor_unref(void *mon) { (void)mon; return 0; }

/* ------------------------------------------------------------------ */
/* ioctl: forward everything, report DTR/RTS changes on the tty         */
/* ------------------------------------------------------------------ */

/* termios c_cflag speed bits (CBAUD) to a rate, so the bridge can move the
 * chip before the client starts talking at the new rate. */
static int lfa_baud_flag(unsigned int bits)
{
    switch (bits & 0x100F) {
    case 0x0001: return 50;
    case 0x0002: return 75;
    case 0x0003: return 110;
    case 0x0004: return 134;
    case 0x0005: return 150;
    case 0x0006: return 200;
    case 0x0007: return 300;
    case 0x0008: return 600;
    case 0x0009: return 1200;
    case 0x000A: return 1800;
    case 0x000B: return 2400;
    case 0x000C: return 4800;
    case 0x000D: return 9600;
    case 0x000E: return 19200;
    case 0x000F: return 38400;
    case 0x1001: return 57600;
    case 0x1002: return 115200;
    case 0x1003: return 230400;
    case 0x1004: return 460800;
    case 0x1005: return 500000;
    case 0x1006: return 576000;
    case 0x1007: return 921600;
    case 0x1008: return 1000000;
    case 0x1009: return 1152000;
    case 0x100A: return 1500000;
    case 0x100B: return 2000000;
    case 0x100C: return 2500000;
    case 0x100D: return 3000000;
    case 0x100E: return 3500000;
    case 0x100F: return 4000000;
    default: return 0;
    }
}

static void lfa_report_lines(int op, int bits);

/* Report the speed a termios structure asks for, if it names our tty. */
static void lfa_report_termios(int fd, const void *termios_p)
{
    int rate;
    if (!termios_p) return;
    if (!(lfa_is_tty_fd(fd) || lfa_is_tty_fd_path(fd))) return;
    rate = lfa_baud_flag(*(const unsigned int *)((const char *)termios_p + 8));
    if (rate > 0) lfa_report_lines('b', rate);
}

static void lfa_report_lines(int op, int bits)
{
    char msg[5];
    long fd;
    msg[0] = (char)op;
    msg[1] = (char)(bits & 0xFF);
    msg[2] = (char)((bits >> 8) & 0xFF);
    msg[3] = (char)((bits >> 16) & 0xFF);
    msg[4] = (char)((bits >> 24) & 0xFF);
    if (lfa_tty_ctl >= 0 &&
        syscall(LFA_NR_fcntl, lfa_tty_ctl, 1 /* F_GETFD */, 0) >= 0) {
        syscall(LFA_NR_write, lfa_tty_ctl, msg, sizeof(msg));
        return;
    }
    /* The bridge selects on this FIFO, so a process without the control
     * pipe still drives DTR/RTS and baud changes at once. O_RDWR keeps a
     * reader on our own end, so a dead bridge cannot raise SIGPIPE. */
    if (!lfa_lines_path[0]) return;
    fd = syscall(LFA_NR_openat, LFA_AT_FDCWD, lfa_lines_path,
                 LFA_O_RDWR | LFA_O_NONBLOCK, 0);
    if (fd < 0) return;
    syscall(LFA_NR_write, (int)fd, msg, sizeof(msg));
    syscall(LFA_NR_close, (int)fd);
}

/* esptool 5.x takes an exclusive flock() on the port. Real devices accept
 * it; proot refuses it on the bridged pty, which looks like "Permission
 * denied" and aborts the flash. The bridge already owns the device, so a
 * lock on our node is a no-op. */
int flock(int fd, int operation)
{
    if (lfa_is_tty_fd(fd) || lfa_is_tty_fd_path(fd))
        return 0;
    return (int)syscall(LFA_NR_flock, fd, operation);
}

/* pyserial/esptool 5.x may take a POSIX record lock (F_SETLK) instead of
 * flock(); proot reports EACCES on the bridged pty. Treat both as granted
 * for our node and forward everything else. */
int fcntl(int fd, int cmd, ...)
{
    __builtin_va_list ap;
    void *arg;

    __builtin_va_start(ap, cmd);
    arg = __builtin_va_arg(ap, void *);
    __builtin_va_end(ap);

    if ((cmd == 6 || cmd == 7) &&      /* F_SETLK / F_SETLKW */
        (lfa_is_tty_fd(fd) || lfa_is_tty_fd_path(fd)))
        return 0;
    return (int)syscall(LFA_NR_fcntl, fd, cmd, arg);
}

int tcsetattr(int fd, int optional_actions, const void *termios_p)
{
    unsigned long request;
    if (optional_actions == 0) request = LFA_TCSETS;        /* TCSANOW */
    else if (optional_actions == 1) request = LFA_TCSETSW;  /* TCSADRAIN */
    else if (optional_actions == 2) request = LFA_TCSETSF;  /* TCSAFLUSH */
    else {
        *__errno_location() = 22;                           /* EINVAL */
        return -1;
    }
    lfa_report_termios(fd, termios_p);
    return (int)syscall(LFA_NR_ioctl, fd, request, termios_p);
}

int ioctl(int fd, unsigned long request, ...)
{
    void *arg;
    __builtin_va_list ap;
    __builtin_va_start(ap, request);
    arg = __builtin_va_arg(ap, void *);
    __builtin_va_end(ap);

    /* Report a new rate before the termios change lands: the chip and the
     * bridge must both be at the new rate before esptool's next frame. The
     * poll in the bridge is only a fallback for odd clients. */
    if ((request == LFA_TCSETS || request == LFA_TCSETSW ||
         request == LFA_TCSETSF) && (lfa_size_t)arg > 0x10000)
        lfa_report_termios(fd, arg);

    if ((lfa_is_tty_fd(fd) || lfa_is_tty_fd_path(fd)) && arg) {
        /* Python's fcntl.ioctl(fd, TIOCMBIS, bits) passes the value, C
         * callers pass a pointer. Real pointers are never this small, so a
         * small "pointer" is the line mask itself; dereferencing it would
         * fault in the Python case. */
        int bits = ((lfa_size_t)arg > 0x10000) ? *(int *)arg
                                               : (int)(lfa_size_t)arg;
        if (request == LFA_TIOCMBIS) {
            lfa_lines |= bits;
            lfa_report_lines('s', bits);
            return 0;
        }
        if (request == LFA_TIOCMBIC) {
            lfa_lines &= ~bits;
            lfa_report_lines('c', bits);
            return 0;
        }
        if (request == LFA_TIOCMSET) {
            lfa_lines = bits & 0x6;   /* TIOCMSET sets the outputs */
            lfa_report_lines('m', bits);
            return 0;
        }
        if (request == LFA_TIOCMGET) {
            *(int *)arg = lfa_lines | 0x30;   /* CTS | DSR asserted */
            return 0;
        }
    }
    return (int)syscall(LFA_NR_ioctl, fd, request, arg);
}
