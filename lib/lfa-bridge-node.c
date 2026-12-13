/*
 * lfa-bridge-node.c - /proc compatibility bridge for Linux-for-Android guests.
 *
 * A proot guest inherits Android's /proc.  Most paths look fine, but the
 * magic links and a few files describe the host:
 *
 *   /proc/thread-self/exe      -> the host proot binary
 *   /proc/thread-self/cwd      -> /
 *   /proc/self/root            -> /data/.../containers/<name>/rootfs
 *   /proc/self/mounts          -> host mount table
 *   /proc/self/mountinfo       -> host mount table
 *   /proc/self/cgroup          -> /apps/uid_.../pid_...
 *
 * This preload normalizes the links and returns synthetic files prepared by
 * lib/lfa-bridge.sh.  It is inert unless LFA_BRIDGE_ENABLE=1.
 *
 * Built with -nostdlib, like lfa-usb-node.c: no DT_NEEDED entries and only
 * symbols exported by glibc, musl, and bionic.  One build per architecture.
 *
 * Environment:
 *   LFA_BRIDGE_ENABLE=1
 *   LFA_BRIDGE_DIR=/tmp/lfa-bridge/<instance>
 *   LFA_BRIDGE_ROOTFS=/data/.../containers/<instance>/rootfs
 */

typedef unsigned long lfa_size_t;
typedef long lfa_ssize_t;

extern char **environ;
extern long syscall(long number, ...);
extern int *__errno_location(void);
extern void *dlsym(void *handle, const char *symbol);
extern void *fdopen(int fd, const char *mode);

#define LFA_RTLD_NEXT ((void *)-1L)
#define LFA_AT_FDCWD (-100)
#define LFA_O_RDONLY 0
#define LFA_O_RDWR 2
#define LFA_O_CREAT 0100
#define LFA_O_EXCL 0200
#define LFA_O_CLOEXEC 02000000
#define LFA_SEEK_SET 0
#define LFA_F_SETFD 2
#define LFA_FD_CLOEXEC 1
#define LFA_MFD_CLOEXEC 1
#define LFA_PATH_MAX 512
#define LFA_BUF_MAX 65536
#define LFA_EBADF 9

#if defined(__x86_64__)
# define LFA_NR_read 0
# define LFA_NR_write 1
# define LFA_NR_close 3
# define LFA_NR_lseek 8
# define LFA_NR_fcntl 72
# define LFA_NR_getpid 39
# define LFA_NR_openat 257
# define LFA_NR_readlinkat 267
# define LFA_NR_unlinkat 263
# define LFA_NR_memfd_create 319
#else
# if defined(__aarch64__)
#  define LFA_NR_read 63
#  define LFA_NR_write 64
#  define LFA_NR_close 57
#  define LFA_NR_lseek 62
#  define LFA_NR_fcntl 25
#  define LFA_NR_getpid 172
#  define LFA_NR_openat 56
#  define LFA_NR_readlinkat 78
#  define LFA_NR_unlinkat 35
#  define LFA_NR_memfd_create 279
# else
#  if defined(__arm__)
#   define LFA_NR_read 3
#   define LFA_NR_write 4
#   define LFA_NR_close 6
#   define LFA_NR_lseek 19
#   define LFA_NR_fcntl 55
#   define LFA_NR_getpid 20
#   define LFA_NR_openat 322
#   define LFA_NR_readlinkat 332
#   define LFA_NR_unlinkat 328
#   define LFA_NR_memfd_create 385
#  else
#   if defined(__i386__)
#    define LFA_NR_read 3
#    define LFA_NR_write 4
#    define LFA_NR_close 6
#    define LFA_NR_lseek 19
#    define LFA_NR_fcntl 55
#    define LFA_NR_getpid 20
#    define LFA_NR_openat 295
#    define LFA_NR_readlinkat 305
#    define LFA_NR_unlinkat 301
#    define LFA_NR_memfd_create 356
#   else
#    error "lfa-bridge-node: unsupported architecture"
#   endif
#  endif
# endif
#endif

static int lfa_counter = 0;

static lfa_size_t lfa_strlen(const char *s)
{
    lfa_size_t n = 0;
    if (!s) return 0;
    while (s[n]) n++;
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

static int lfa_starts(const char *s, const char *prefix)
{
    lfa_size_t i = 0;
    if (!s || !prefix) return 0;
    while (prefix[i]) {
        if (s[i] != prefix[i]) return 0;
        i++;
    }
    return 1;
}

static int lfa_strncmp(const char *a, const char *b, lfa_size_t n)
{
    lfa_size_t i;
    for (i = 0; i < n; i++) {
        if (a[i] != b[i]) return (unsigned char)a[i] - (unsigned char)b[i];
        if (!a[i]) return 0;
    }
    return 0;
}

static void lfa_copy(char *dst, const char *src, lfa_size_t max)
{
    lfa_size_t i = 0;
    if (!max) return;
    while (src && src[i] && i + 1 < max) {
        dst[i] = src[i];
        i++;
    }
    dst[i] = 0;
}

static void lfa_append(char *dst, const char *src, lfa_size_t max)
{
    lfa_size_t n = lfa_strlen(dst);
    if (n >= max) return;
    lfa_copy(dst + n, src, max - n);
}

static void lfa_append_uint(char *dst, unsigned long value, lfa_size_t max)
{
    char tmp[24];
    int i = 0;
    lfa_size_t n;
    if (value == 0) {
        lfa_append(dst, "0", max);
        return;
    }
    while (value > 0 && i < (int)sizeof(tmp)) {
        tmp[i++] = (char)('0' + (value % 10));
        value /= 10;
    }
    n = lfa_strlen(dst);
    while (i > 0 && n + 1 < max) dst[n++] = tmp[--i];
    dst[n] = 0;
}

static void lfa_memmove(char *dst, const char *src, lfa_size_t n)
{
    lfa_size_t i;
    if (dst <= src) {
        for (i = 0; i < n; i++) dst[i] = src[i];
    } else {
        for (i = n; i > 0; i--) dst[i - 1] = src[i - 1];
    }
}

static char *lfa_getenv(const char *name)
{
    char **ep = environ;
    lfa_size_t n = lfa_strlen(name);
    if (!ep || !n) return 0;
    for (; *ep; ep++) {
        if (lfa_strncmp(*ep, name, n) == 0 && (*ep)[n] == '=')
            return *ep + n + 1;
    }
    return 0;
}

static int lfa_enabled(void)
{
    char *v = lfa_getenv("LFA_BRIDGE_ENABLE");
    return v && v[0] == '1' && v[1] == 0;
}

static long lfa_raw_readlink(int dirfd, const char *path, char *buf, lfa_size_t size)
{
    return syscall(LFA_NR_readlinkat, dirfd, path, buf, size);
}

/* Strip the host rootfs prefix so a guest path never leaks the Android path. */
static void lfa_strip_rootfs(char *buf, lfa_size_t *len, const char *rootfs)
{
    lfa_size_t rl, rest;
    if (!buf || !len || !rootfs) return;
    rl = lfa_strlen(rootfs);
    if (!rl || *len < rl) return;
    if (lfa_strncmp(buf, rootfs, rl) != 0) return;
    rest = *len - rl;
    if (rest == 0) {
        buf[0] = '/';
        *len = 1;
        return;
    }
    if (buf[rl] != '/') return;
    if (rest == 1) {
        buf[0] = '/';
        *len = 1;
        return;
    }
    lfa_memmove(buf, buf + rl, rest);
    *len = rest;
}

/* Return -2 when the path should fall through to the real syscall. */
static long lfa_map_readlink(const char *path, char *buf, lfa_size_t size)
{
    char target[LFA_PATH_MAX];
    char *rootfs;
    long n;

    if (!lfa_enabled() || !path || path[0] != '/') return -2;
    rootfs = lfa_getenv("LFA_BRIDGE_ROOTFS");

    if (lfa_streq(path, "/proc/thread-self/exe"))
        return lfa_raw_readlink(LFA_AT_FDCWD, "/proc/self/exe", buf, size);
    if (lfa_streq(path, "/proc/thread-self/cwd"))
        return lfa_raw_readlink(LFA_AT_FDCWD, "/proc/self/cwd", buf, size);
    if (lfa_starts(path, "/proc/thread-self/fd/")) {
        lfa_copy(target, "/proc/self/fd/", sizeof(target));
        lfa_append(target, path + lfa_strlen("/proc/thread-self/fd/"), sizeof(target));
        n = lfa_raw_readlink(LFA_AT_FDCWD, target, buf, size);
        if (n > 0 && rootfs) {
            lfa_size_t l = (lfa_size_t)n;
            lfa_strip_rootfs(buf, &l, rootfs);
            n = (long)l;
        }
        return n;
    }

    n = lfa_raw_readlink(LFA_AT_FDCWD, path, buf, size);
    if (n > 0 && rootfs) {
        lfa_size_t l = (lfa_size_t)n;
        lfa_strip_rootfs(buf, &l, rootfs);
        n = (long)l;
    }
    return n;
}

static const char *lfa_virtual_name(const char *path)
{
    if (!path) return 0;
    if (lfa_streq(path, "/proc/self/mounts") || lfa_streq(path, "/proc/mounts") ||
        lfa_streq(path, "/etc/mtab"))
        return "mounts";
    if (lfa_streq(path, "/proc/self/mountinfo"))
        return "mountinfo";
    if (lfa_streq(path, "/proc/self/cgroup") || lfa_streq(path, "/proc/thread-self/cgroup") ||
        lfa_streq(path, "/proc/1/cgroup"))
        return "cgroup";
    return 0;
}

static int lfa_write_all(int fd, const char *buf, long len)
{
    long off = 0;
    while (off < len) {
        long n = syscall(LFA_NR_write, fd, buf + off, (unsigned long)(len - off));
        if (n <= 0) return -1;
        off += n;
    }
    return 0;
}

static int lfa_synth_file(const char *name)
{
    char path[LFA_PATH_MAX];
    char data[LFA_BUF_MAX];
    char *dir = lfa_getenv("LFA_BRIDGE_DIR");
    long total = 0, n;
    int sfd, fd;

    if (!dir || !name) return -1;
    lfa_copy(path, dir, sizeof(path));
    lfa_append(path, "/", sizeof(path));
    lfa_append(path, name, sizeof(path));
    sfd = (int)syscall(LFA_NR_openat, LFA_AT_FDCWD, path, LFA_O_RDONLY | LFA_O_CLOEXEC, 0);
    if (sfd < 0) return -1;
    while (total < LFA_BUF_MAX) {
        n = syscall(LFA_NR_read, sfd, data + total, (unsigned long)(LFA_BUF_MAX - total));
        if (n <= 0) break;
        total += n;
    }
    syscall(LFA_NR_close, sfd);
    if (total <= 0) return -1;

    fd = (int)syscall(LFA_NR_memfd_create, "lfa-bridge", LFA_MFD_CLOEXEC);
    if (fd < 0) {
        char tmp[64];
        lfa_copy(tmp, "/tmp/.lfa-bridge-", sizeof(tmp));
        lfa_append_uint(tmp, (unsigned long)syscall(LFA_NR_getpid), sizeof(tmp));
        lfa_append(tmp, "-", sizeof(tmp));
        lfa_append_uint(tmp, (unsigned long)(++lfa_counter), sizeof(tmp));
        fd = (int)syscall(LFA_NR_openat, LFA_AT_FDCWD, tmp,
                          LFA_O_CREAT | LFA_O_EXCL | LFA_O_RDWR | LFA_O_CLOEXEC, 0600);
        if (fd < 0) return -1;
        syscall(LFA_NR_unlinkat, LFA_AT_FDCWD, tmp, 0);
    }
    if (lfa_write_all(fd, data, total) != 0) {
        syscall(LFA_NR_close, fd);
        return -1;
    }
    syscall(LFA_NR_lseek, fd, 0, LFA_SEEK_SET);
    return fd;
}

/* Defined by liblfa-usb-node.so when the USB preload is also loaded. Weak
 * so this shim still works alone. Returns -2 for paths it does not own. */
extern int lfa_usb_open(int dirfd, const char *path, int flags, int mode)
    __attribute__((weak));

static int lfa_open_common(int dirfd, const char *path, int flags, int mode)
{
    const char *virt;
    int fd;
    if (lfa_usb_open) {
        fd = lfa_usb_open(dirfd, path, flags, mode);
        if (fd != -2) return fd;
    }
    if (lfa_enabled()) {
        virt = lfa_virtual_name(path);
        if (virt) {
            fd = lfa_synth_file(virt);
            if (fd >= 0) return fd;
        }
    }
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

lfa_ssize_t readlink(const char *path, char *buf, lfa_size_t size)
{
    long n = lfa_map_readlink(path, buf, size);
    if (n == -2) n = lfa_raw_readlink(LFA_AT_FDCWD, path, buf, size);
    return (lfa_ssize_t)n;
}

lfa_ssize_t readlinkat(int dirfd, const char *path, char *buf, lfa_size_t size)
{
    long n = -2;
    if (path && path[0] == '/') n = lfa_map_readlink(path, buf, size);
    if (n == -2) n = lfa_raw_readlink(dirfd, path, buf, size);
    return (lfa_ssize_t)n;
}

typedef void *(*lfa_fopen_fn)(const char *, const char *);
static lfa_fopen_fn lfa_real_fopen;
static lfa_fopen_fn lfa_real_fopen64;

static lfa_fopen_fn lfa_get_fopen(int is64)
{
    lfa_fopen_fn *slot = is64 ? &lfa_real_fopen64 : &lfa_real_fopen;
    if (!*slot) {
        *slot = (lfa_fopen_fn)dlsym(LFA_RTLD_NEXT, is64 ? "fopen64" : "fopen");
        if (!*slot && is64) *slot = (lfa_fopen_fn)dlsym(LFA_RTLD_NEXT, "fopen");
    }
    return *slot;
}

static void *lfa_fopen_common(const char *path, const char *mode, int is64)
{
    const char *virt;
    if (lfa_enabled()) {
        virt = lfa_virtual_name(path);
        if (virt) {
            int fd = lfa_synth_file(virt);
            if (fd >= 0) {
                void *fp = fdopen(fd, mode);
                if (fp) return fp;
                syscall(LFA_NR_close, fd);
            }
        }
    }
    {
        lfa_fopen_fn fn = lfa_get_fopen(is64);
        return fn ? fn(path, mode) : 0;
    }
}

void *fopen(const char *path, const char *mode)
{
    return lfa_fopen_common(path, mode, 0);
}

void *fopen64(const char *path, const char *mode)
{
    return lfa_fopen_common(path, mode, 1);
}
