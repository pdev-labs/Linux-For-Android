/* Experimental copy-up shim for `lfa scratch --fast`.
 *
 * The fast scratch clone hardlinks the rootfs, so a write to a file would
 * change the original rootfs inode.  This library is installed into the
 * scratch clone at /usr/local/lib/liblfa-copyup.so and added to the clone's
 * /etc/ld.so.preload.  Before a modifying operation on a regular file with
 * st_nlink > 1, it copies the file to a new inode in the same directory and
 * renames it over the clone path.  The original rootfs path keeps its own
 * inode and stays untouched.
 *
 * This is interposition, not a filesystem.  Static binaries, raw syscalls,
 * io_uring, setuid/AT_SECURE programs, and anything that bypasses
 * LD_PRELOAD are not covered.  Extended attributes and ACLs are not copied.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/xattr.h>
#include <time.h>
#include <unistd.h>
#include <utime.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

static unsigned long long copyup_seq;

/* Real libc entry points (resolved in the constructor). */
static int (*real_open)(const char *, int, ...);
static int (*real_open64)(const char *, int, ...);
static int (*real_openat)(int, const char *, int, ...);
static int (*real_openat64)(int, const char *, int, ...);
static int (*real___open_2)(const char *, int);
static int (*real___open64_2)(const char *, int);
static int (*real___openat_2)(int, const char *, int);
static int (*real___openat64_2)(int, const char *, int);
static int (*real_creat)(const char *, mode_t);
static int (*real_creat64)(const char *, mode_t);
static FILE *(*real_fopen)(const char *, const char *);
static FILE *(*real_fopen64)(const char *, const char *);
static FILE *(*real_freopen)(const char *, const char *, FILE *);
static FILE *(*real_freopen64)(const char *, const char *, FILE *);
static int (*real_truncate)(const char *, off_t);
static int (*real_truncate64)(const char *, off64_t);
static int (*real_ftruncate)(int, off_t);
static int (*real_ftruncate64)(int, off64_t);
static int (*real_chmod)(const char *, mode_t);
static int (*real_fchmod)(int, mode_t);
static int (*real_fchmodat)(int, const char *, mode_t, int);
static int (*real_chown)(const char *, uid_t, gid_t);
static int (*real_lchown)(const char *, uid_t, gid_t);
static int (*real_fchown)(int, uid_t, gid_t);
static int (*real_fchownat)(int, const char *, uid_t, gid_t, int);
static int (*real_utime)(const char *, const struct utimbuf *);
static int (*real_utimes)(const char *, const struct timeval [2]);
static int (*real_lutimes)(const char *, const struct timeval [2]);
static int (*real_futimes)(int, const struct timeval [2]);
static int (*real_futimesat)(int, const char *, const struct timeval [2]);
static int (*real_futimens)(int, const struct timespec [2]);
static int (*real_utimensat)(int, const char *, const struct timespec [2], int);
static int (*real_setxattr)(const char *, const char *, const void *, size_t, int);
static int (*real_lsetxattr)(const char *, const char *, const void *, size_t, int);
static int (*real_fsetxattr)(int, const char *, const void *, size_t, int);
static int (*real_removexattr)(const char *, const char *);
static int (*real_lremovexattr)(const char *, const char *);
static int (*real_fremovexattr)(int, const char *);
static int (*real_link)(const char *, const char *);
static int (*real_linkat)(int, const char *, int, const char *, int);

/* Resolve with the baseline symbol version so the shim also loads on older
 * glibc guests (2.34 moved dlsym to a new symbol version). */
#if defined(__aarch64__)
#define LFA_DLSYM_VERSION "GLIBC_2.17"
#elif defined(__x86_64__)
#define LFA_DLSYM_VERSION "GLIBC_2.2.5"
#elif defined(__arm__)
#define LFA_DLSYM_VERSION "GLIBC_2.4"
#else
#define LFA_DLSYM_VERSION "GLIBC_2.17"
#endif
extern void *lfa_dlsym_compat(void *, const char *);
__asm__(".symver lfa_dlsym_compat,dlsym@" LFA_DLSYM_VERSION);

static void *next_sym(const char *name) {
    return lfa_dlsym_compat(RTLD_NEXT, name);
}

__attribute__((constructor))
static void lfa_copyup_init(void) {
    real_open = next_sym("open");
    real_open64 = next_sym("open64");
    real_openat = next_sym("openat");
    real_openat64 = next_sym("openat64");
    real___open_2 = next_sym("__open_2");
    real___open64_2 = next_sym("__open64_2");
    real___openat_2 = next_sym("__openat_2");
    real___openat64_2 = next_sym("__openat64_2");
    real_creat = next_sym("creat");
    real_creat64 = next_sym("creat64");
    real_fopen = next_sym("fopen");
    real_fopen64 = next_sym("fopen64");
    real_freopen = next_sym("freopen");
    real_freopen64 = next_sym("freopen64");
    real_truncate = next_sym("truncate");
    real_truncate64 = next_sym("truncate64");
    real_ftruncate = next_sym("ftruncate");
    real_ftruncate64 = next_sym("ftruncate64");
    real_chmod = next_sym("chmod");
    real_fchmod = next_sym("fchmod");
    real_fchmodat = next_sym("fchmodat");
    real_chown = next_sym("chown");
    real_lchown = next_sym("lchown");
    real_fchown = next_sym("fchown");
    real_fchownat = next_sym("fchownat");
    real_utime = next_sym("utime");
    real_utimes = next_sym("utimes");
    real_lutimes = next_sym("lutimes");
    real_futimes = next_sym("futimes");
    real_futimesat = next_sym("futimesat");
    real_futimens = next_sym("futimens");
    real_utimensat = next_sym("utimensat");
    real_setxattr = next_sym("setxattr");
    real_lsetxattr = next_sym("lsetxattr");
    real_fsetxattr = next_sym("fsetxattr");
    real_removexattr = next_sym("removexattr");
    real_lremovexattr = next_sym("lremovexattr");
    real_fremovexattr = next_sym("fremovexattr");
    real_link = next_sym("link");
    real_linkat = next_sym("linkat");
}

/* ---- internal path handling and copy-up (raw syscalls only) ---- */

static int dirfd_path(int dirfd, char *out, size_t outsz) {
    if (dirfd == AT_FDCWD) {
        if (!getcwd(out, outsz)) return -1;
        return 0;
    }
    char link[64];
    snprintf(link, sizeof(link), "/proc/self/fd/%d", dirfd);
    long n = syscall(SYS_readlinkat, AT_FDCWD, link, out, outsz - 1);
    if (n <= 0 || (size_t)n >= outsz) return -1;
    out[n] = '\0';
    return 0;
}

static int resolve_path(int dirfd, const char *path, int follow,
                        char *out, size_t outsz) {
    char joined[PATH_MAX * 2];
    char base[PATH_MAX];
    if (!path || !*path) return -1;
    if (path[0] == '/') {
        if (snprintf(joined, sizeof(joined), "%s", path) >= (int)sizeof(joined))
            return -1;
    } else {
        if (dirfd_path(dirfd, base, sizeof(base)) != 0) return -1;
        if (snprintf(joined, sizeof(joined), "%s/%s", base, path) >= (int)sizeof(joined))
            return -1;
    }
    if (follow) {
        if (!realpath(joined, out)) return -1;
        return 0;
    }
    char *slash = strrchr(joined, '/');
    if (!slash) return -1;
    char *name = slash + 1;
    if (!*name) return -1;
    if (slash == joined) {
        strcpy(joined, "/");
    } else {
        *slash = '\0';
    }
    if (!realpath(joined, base)) return -1;
    int n;
    if (strcmp(base, "/") == 0)
        n = snprintf(out, outsz, "/%s", name);
    else
        n = snprintf(out, outsz, "%s/%s", base, name);
    if (n < 0 || (size_t)n >= outsz) return -1;
    return 0;
}

static int copy_up_resolved(const char *path) {
    struct stat st;
    if (syscall(SYS_newfstatat, AT_FDCWD, path, &st, AT_SYMLINK_NOFOLLOW) != 0) {
        if (errno == ENOENT || errno == ENOTDIR) return 0;
        return -1;
    }
    if (!S_ISREG(st.st_mode) || st.st_nlink <= 1) return 0;

    char dir[PATH_MAX];
    const char *slash = strrchr(path, '/');
    if (!slash || slash[1] == '\0') {
        errno = EINVAL;
        return -1;
    }
    if (slash == path) {
        strcpy(dir, "/");
    } else {
        size_t len = (size_t)(slash - path);
        if (len >= sizeof(dir)) {
            errno = ENAMETOOLONG;
            return -1;
        }
        memcpy(dir, path, len);
        dir[len] = '\0';
    }

    int sfd = (int)syscall(SYS_openat, AT_FDCWD, path,
                           O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0);
    if (sfd < 0) return -1;

    char tmp[PATH_MAX];
    int tfd = -1;
    for (int i = 0; i < 100; i++) {
        unsigned long long seq = __sync_fetch_and_add(&copyup_seq, 1);
        int n = snprintf(tmp, sizeof(tmp), "%s/.lfa-copyup.%ld.%llu",
                         dir, (long)getpid(), seq);
        if (n < 0 || (size_t)n >= sizeof(tmp)) {
            errno = ENAMETOOLONG;
            syscall(SYS_close, sfd);
            return -1;
        }
        tfd = (int)syscall(SYS_openat, AT_FDCWD, tmp,
                           O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if (tfd >= 0) break;
        if (errno != EEXIST) {
            int e = errno;
            syscall(SYS_close, sfd);
            errno = e;
            return -1;
        }
    }
    if (tfd < 0) {
        int e = errno;
        syscall(SYS_close, sfd);
        errno = e;
        return -1;
    }

    char buf[32768];
    int rc = 0;
    for (;;) {
        long n = syscall(SYS_read, sfd, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR) continue;
            rc = -1;
            break;
        }
        if (n == 0) break;
        char *p = buf;
        while (n > 0) {
            long w = syscall(SYS_write, tfd, p, (size_t)n);
            if (w < 0) {
                if (errno == EINTR) continue;
                rc = -1;
                break;
            }
            p += w;
            n -= w;
        }
        if (rc != 0) break;
    }

    if (rc == 0) {
        if (syscall(SYS_fchmod, tfd, st.st_mode & 07777) != 0) rc = -1;
    }
    if (rc == 0) {
        /* Ignore ownership failure (fake root / unprivileged guest). */
        syscall(SYS_fchown, tfd, st.st_uid, st.st_gid);
    }
    if (rc == 0) {
        struct timespec ts[2];
        ts[0] = st.st_atim;
        ts[1] = st.st_mtim;
        syscall(SYS_utimensat, tfd, NULL, ts, 0);
    }
    int saved = errno;
    syscall(SYS_close, sfd);
    syscall(SYS_close, tfd);
    if (rc != 0) {
        syscall(SYS_unlinkat, AT_FDCWD, tmp, 0);
        errno = saved ? saved : EIO;
        return -1;
    }
    if (syscall(SYS_renameat, AT_FDCWD, tmp, AT_FDCWD, path) != 0) {
        saved = errno;
        syscall(SYS_unlinkat, AT_FDCWD, tmp, 0);
        errno = saved;
        return -1;
    }
    return 0;
}

/* Returns 0 when safe (no copy-up needed or copied), -1 on failure. */
static int maybe_copyup(int dirfd, const char *path, int follow) {
    char resolved[PATH_MAX];
    if (resolve_path(dirfd, path, follow, resolved, sizeof(resolved)) != 0)
        return 0;
    return copy_up_resolved(resolved);
}

static int replace_fd_with_path(int fd, const char *path) {
    long fl = syscall(SYS_fcntl, fd, F_GETFL, 0);
    long fdfl = syscall(SYS_fcntl, fd, F_GETFD, 0);
    if (fl < 0 || fdfl < 0) return -1;
    if ((fl & O_PATH) != 0) return -1;
    int oflags = (int)(fl & O_ACCMODE);
    oflags |= (int)(fl & (O_APPEND | O_NONBLOCK | O_DSYNC | O_SYNC | O_DIRECT
#ifdef O_NOATIME
                          | O_NOATIME
#endif
                          ));
    oflags |= O_CLOEXEC;
    int nfd = (int)syscall(SYS_openat, AT_FDCWD, path, oflags, 0);
    if (nfd < 0) return -1;
    long off = syscall(SYS_lseek, fd, 0, SEEK_CUR);
    if (off >= 0) syscall(SYS_lseek, nfd, off, SEEK_SET);
    int clo = (fdfl & FD_CLOEXEC) ? O_CLOEXEC : 0;
    long rc = syscall(SYS_dup3, nfd, fd, clo);
    int saved = errno;
    syscall(SYS_close, nfd);
    if (rc < 0) {
        errno = saved;
        return -1;
    }
    return 0;
}

static int maybe_copyup_fd_fix(int fd) {
    struct stat st;
    if (syscall(SYS_fstat, fd, &st) != 0) return 0;
    if (!S_ISREG(st.st_mode) || st.st_nlink <= 1) return 0;
    char link[64];
    char path[PATH_MAX];
    snprintf(link, sizeof(link), "/proc/self/fd/%d", fd);
    long n = syscall(SYS_readlinkat, AT_FDCWD, link, path, sizeof(path) - 1);
    if (n <= 0 || (size_t)n >= sizeof(path)) {
        errno = EIO;
        return -1;
    }
    path[n] = '\0';
    const char *deleted = " (deleted)";
    size_t plen = (size_t)n, dlen = strlen(deleted);
    if (plen >= dlen && strcmp(path + plen - dlen, deleted) == 0) {
        errno = EIO; /* cannot reopen a deleted shared inode safely */
        return -1;
    }
    if (copy_up_resolved(path) != 0) return -1;
    if (replace_fd_with_path(fd, path) != 0) return -1;
    return 0;
}

static int open_modifies(int flags) {
    if (flags & O_PATH) return 0;
#ifdef O_TMPFILE
    if ((flags & O_TMPFILE) == O_TMPFILE) return 0;
#endif
    if ((flags & O_CREAT) && (flags & O_EXCL)) return 0;
    if ((flags & O_ACCMODE) != O_RDONLY) return 1;
    if (flags & O_TRUNC) return 1;
    return 0;
}

static int mode_modifies(const char *mode) {
    if (!mode) return 0;
    for (const char *p = mode; *p; p++) {
        if (*p == 'w' || *p == 'a' || *p == '+') return 1;
    }
    return 0;
}

/* ---- interposed libc symbols ---- */

#define RESOLVE_OR_FAIL(ptr, sym) do { \
    if (!(ptr)) (ptr) = next_sym(sym); \
    if (!(ptr)) { errno = ENOSYS; return -1; } \
} while (0)

#define RESOLVE_OR_NULL(ptr, sym) do { \
    if (!(ptr)) (ptr) = next_sym(sym); \
    if (!(ptr)) { errno = ENOSYS; return NULL; } \
} while (0)

int open(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & (O_CREAT
#ifdef O_TMPFILE
                 | O_TMPFILE
#endif
                 )) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    RESOLVE_OR_FAIL(real_open, "open");
    if (open_modifies(flags) && maybe_copyup(AT_FDCWD, path, !(flags & O_NOFOLLOW)) < 0)
        return -1;
    return real_open(path, flags, mode);
}

int open64(const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & (O_CREAT
#ifdef O_TMPFILE
                 | O_TMPFILE
#endif
                 )) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    RESOLVE_OR_FAIL(real_open64, "open64");
    if (open_modifies(flags) && maybe_copyup(AT_FDCWD, path, !(flags & O_NOFOLLOW)) < 0)
        return -1;
    return real_open64(path, flags, mode);
}

int openat(int dirfd, const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & (O_CREAT
#ifdef O_TMPFILE
                 | O_TMPFILE
#endif
                 )) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    RESOLVE_OR_FAIL(real_openat, "openat");
    if (open_modifies(flags) && maybe_copyup(dirfd, path, !(flags & O_NOFOLLOW)) < 0)
        return -1;
    return real_openat(dirfd, path, flags, mode);
}

int openat64(int dirfd, const char *path, int flags, ...) {
    mode_t mode = 0;
    if (flags & (O_CREAT
#ifdef O_TMPFILE
                 | O_TMPFILE
#endif
                 )) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    RESOLVE_OR_FAIL(real_openat64, "openat64");
    if (open_modifies(flags) && maybe_copyup(dirfd, path, !(flags & O_NOFOLLOW)) < 0)
        return -1;
    return real_openat64(dirfd, path, flags, mode);
}

int __open_2(const char *path, int flags) {
    RESOLVE_OR_FAIL(real___open_2, "__open_2");
    if (open_modifies(flags) && maybe_copyup(AT_FDCWD, path, !(flags & O_NOFOLLOW)) < 0)
        return -1;
    return real___open_2(path, flags);
}

int __open64_2(const char *path, int flags) {
    RESOLVE_OR_FAIL(real___open64_2, "__open64_2");
    if (open_modifies(flags) && maybe_copyup(AT_FDCWD, path, !(flags & O_NOFOLLOW)) < 0)
        return -1;
    return real___open64_2(path, flags);
}

int __openat_2(int dirfd, const char *path, int flags) {
    RESOLVE_OR_FAIL(real___openat_2, "__openat_2");
    if (open_modifies(flags) && maybe_copyup(dirfd, path, !(flags & O_NOFOLLOW)) < 0)
        return -1;
    return real___openat_2(dirfd, path, flags);
}

int __openat64_2(int dirfd, const char *path, int flags) {
    RESOLVE_OR_FAIL(real___openat64_2, "__openat64_2");
    if (open_modifies(flags) && maybe_copyup(dirfd, path, !(flags & O_NOFOLLOW)) < 0)
        return -1;
    return real___openat64_2(dirfd, path, flags);
}

int creat(const char *path, mode_t mode) {
    RESOLVE_OR_FAIL(real_creat, "creat");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_creat(path, mode);
}

int creat64(const char *path, mode_t mode) {
    RESOLVE_OR_FAIL(real_creat64, "creat64");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_creat64(path, mode);
}

FILE *fopen(const char *path, const char *mode) {
    RESOLVE_OR_NULL(real_fopen, "fopen");
    if (mode_modifies(mode) && maybe_copyup(AT_FDCWD, path, 1) < 0) return NULL;
    return real_fopen(path, mode);
}

FILE *fopen64(const char *path, const char *mode) {
    RESOLVE_OR_NULL(real_fopen64, "fopen64");
    if (mode_modifies(mode) && maybe_copyup(AT_FDCWD, path, 1) < 0) return NULL;
    return real_fopen64(path, mode);
}

FILE *freopen(const char *path, const char *mode, FILE *stream) {
    RESOLVE_OR_NULL(real_freopen, "freopen");
    if (path && mode_modifies(mode) && maybe_copyup(AT_FDCWD, path, 1) < 0)
        return NULL;
    return real_freopen(path, mode, stream);
}

FILE *freopen64(const char *path, const char *mode, FILE *stream) {
    RESOLVE_OR_NULL(real_freopen64, "freopen64");
    if (path && mode_modifies(mode) && maybe_copyup(AT_FDCWD, path, 1) < 0)
        return NULL;
    return real_freopen64(path, mode, stream);
}

int truncate(const char *path, off_t length) {
    RESOLVE_OR_FAIL(real_truncate, "truncate");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_truncate(path, length);
}

int truncate64(const char *path, off64_t length) {
    RESOLVE_OR_FAIL(real_truncate64, "truncate64");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_truncate64(path, length);
}

int ftruncate(int fd, off_t length) {
    RESOLVE_OR_FAIL(real_ftruncate, "ftruncate");
    if (maybe_copyup_fd_fix(fd) < 0) return -1;
    return real_ftruncate(fd, length);
}

int ftruncate64(int fd, off64_t length) {
    RESOLVE_OR_FAIL(real_ftruncate64, "ftruncate64");
    if (maybe_copyup_fd_fix(fd) < 0) return -1;
    return real_ftruncate64(fd, length);
}

int chmod(const char *path, mode_t mode) {
    RESOLVE_OR_FAIL(real_chmod, "chmod");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_chmod(path, mode);
}

int fchmod(int fd, mode_t mode) {
    RESOLVE_OR_FAIL(real_fchmod, "fchmod");
    if (maybe_copyup_fd_fix(fd) < 0) return -1;
    return real_fchmod(fd, mode);
}

int fchmodat(int dirfd, const char *path, mode_t mode, int flags) {
    RESOLVE_OR_FAIL(real_fchmodat, "fchmodat");
    if (maybe_copyup(dirfd, path, !(flags & AT_SYMLINK_NOFOLLOW)) < 0) return -1;
    return real_fchmodat(dirfd, path, mode, flags);
}

int chown(const char *path, uid_t owner, gid_t group) {
    RESOLVE_OR_FAIL(real_chown, "chown");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_chown(path, owner, group);
}

int lchown(const char *path, uid_t owner, gid_t group) {
    RESOLVE_OR_FAIL(real_lchown, "lchown");
    if (maybe_copyup(AT_FDCWD, path, 0) < 0) return -1;
    return real_lchown(path, owner, group);
}

int fchown(int fd, uid_t owner, gid_t group) {
    RESOLVE_OR_FAIL(real_fchown, "fchown");
    if (maybe_copyup_fd_fix(fd) < 0) return -1;
    return real_fchown(fd, owner, group);
}

int fchownat(int dirfd, const char *path, uid_t owner, gid_t group, int flags) {
    RESOLVE_OR_FAIL(real_fchownat, "fchownat");
    if (maybe_copyup(dirfd, path, !(flags & AT_SYMLINK_NOFOLLOW)) < 0) return -1;
    return real_fchownat(dirfd, path, owner, group, flags);
}

int utime(const char *path, const struct utimbuf *times) {
    RESOLVE_OR_FAIL(real_utime, "utime");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_utime(path, times);
}

int utimes(const char *path, const struct timeval times[2]) {
    RESOLVE_OR_FAIL(real_utimes, "utimes");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_utimes(path, times);
}

int lutimes(const char *path, const struct timeval times[2]) {
    RESOLVE_OR_FAIL(real_lutimes, "lutimes");
    if (maybe_copyup(AT_FDCWD, path, 0) < 0) return -1;
    return real_lutimes(path, times);
}

int futimes(int fd, const struct timeval times[2]) {
    RESOLVE_OR_FAIL(real_futimes, "futimes");
    if (maybe_copyup_fd_fix(fd) < 0) return -1;
    return real_futimes(fd, times);
}

int futimesat(int dirfd, const char *path, const struct timeval times[2]) {
    RESOLVE_OR_FAIL(real_futimesat, "futimesat");
    if (path && maybe_copyup(dirfd, path, 1) < 0) return -1;
    if (!path && maybe_copyup_fd_fix(dirfd) < 0) return -1;
    return real_futimesat(dirfd, path, times);
}

int futimens(int fd, const struct timespec times[2]) {
    RESOLVE_OR_FAIL(real_futimens, "futimens");
    if (maybe_copyup_fd_fix(fd) < 0) return -1;
    return real_futimens(fd, times);
}

int utimensat(int dirfd, const char *path, const struct timespec times[2], int flags) {
    RESOLVE_OR_FAIL(real_utimensat, "utimensat");
    if ((uintptr_t)path != 0) {
        if (maybe_copyup(dirfd, path, !(flags & AT_SYMLINK_NOFOLLOW)) < 0) return -1;
    } else {
        if (maybe_copyup_fd_fix(dirfd) < 0) return -1;
    }
    return real_utimensat(dirfd, path, times, flags);
}

int setxattr(const char *path, const char *name, const void *value, size_t size, int flags) {
    RESOLVE_OR_FAIL(real_setxattr, "setxattr");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_setxattr(path, name, value, size, flags);
}

int lsetxattr(const char *path, const char *name, const void *value, size_t size, int flags) {
    RESOLVE_OR_FAIL(real_lsetxattr, "lsetxattr");
    if (maybe_copyup(AT_FDCWD, path, 0) < 0) return -1;
    return real_lsetxattr(path, name, value, size, flags);
}

int fsetxattr(int fd, const char *name, const void *value, size_t size, int flags) {
    RESOLVE_OR_FAIL(real_fsetxattr, "fsetxattr");
    if (maybe_copyup_fd_fix(fd) < 0) return -1;
    return real_fsetxattr(fd, name, value, size, flags);
}

int removexattr(const char *path, const char *name) {
    RESOLVE_OR_FAIL(real_removexattr, "removexattr");
    if (maybe_copyup(AT_FDCWD, path, 1) < 0) return -1;
    return real_removexattr(path, name);
}

int lremovexattr(const char *path, const char *name) {
    RESOLVE_OR_FAIL(real_lremovexattr, "lremovexattr");
    if (maybe_copyup(AT_FDCWD, path, 0) < 0) return -1;
    return real_lremovexattr(path, name);
}

int fremovexattr(int fd, const char *name) {
    RESOLVE_OR_FAIL(real_fremovexattr, "fremovexattr");
    if (maybe_copyup_fd_fix(fd) < 0) return -1;
    return real_fremovexattr(fd, name);
}

int link(const char *oldpath, const char *newpath) {
    RESOLVE_OR_FAIL(real_link, "link");
    if (maybe_copyup(AT_FDCWD, oldpath, 0) < 0) return -1;
    return real_link(oldpath, newpath);
}

int linkat(int olddirfd, const char *oldpath, int newdirfd, const char *newpath, int flags) {
    RESOLVE_OR_FAIL(real_linkat, "linkat");
    if (maybe_copyup(olddirfd, oldpath, !!(flags & AT_SYMLINK_FOLLOW)) < 0) return -1;
    return real_linkat(olddirfd, oldpath, newdirfd, newpath, flags);
}
