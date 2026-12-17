/* Hardlink-clone a proot-distro rootfs for experimental fast scratch sessions.
 *
 * Regular files are hardlinked to the source rootfs; directories and symlinks
 * are newly created, and unreadable empty placeholder entries are recreated as
 * new empty inodes.  The copy-up shim breaks hardlinks before modifications.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

static void set_times_path(const char *path, const struct stat *st, int flags) {
    struct timespec ts[2];
    ts[0] = st->st_atim;
    ts[1] = st->st_mtim;
    utimensat(AT_FDCWD, path, ts, flags);
}

static void set_times_fd(int fd, const struct stat *st) {
    struct timespec ts[2];
    ts[0] = st->st_atim;
    ts[1] = st->st_mtim;
    futimens(fd, ts);
}

static int make_placeholder_file(const char *dst, const struct stat *st) {
    int fd = open(dst, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) return -1;
    if (fchmod(fd, st->st_mode & 07777) != 0) {
        int e = errno; close(fd); unlink(dst); errno = e; return -1;
    }
    if (fchown(fd, st->st_uid, st->st_gid) != 0) { /* best effort */ }
    set_times_fd(fd, st);
    if (close(fd) != 0) return -1;
    return 0;
}

static int probe_hardlinks(const char *dir) {
    char a[PATH_MAX], b[PATH_MAX];
    int base = (int)getpid();
    int attempt;
    for (attempt = 0; attempt < 100; attempt++) {
        int n1 = snprintf(a, sizeof(a), "%s/.lfa-hl-probe-%d-%d-a", dir, base, attempt);
        int n2 = snprintf(b, sizeof(b), "%s/.lfa-hl-probe-%d-%d-b", dir, base, attempt);
        if (n1 < 0 || n2 < 0 || (size_t)n1 >= sizeof(a) || (size_t)n2 >= sizeof(b)) {
            errno = ENAMETOOLONG;
            return -1;
        }
        int fd = open(a, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if (fd < 0) {
            if (errno == EEXIST) continue;
            return -1;
        }
        close(fd);
        int rc = link(a, b);
        int saved = errno;
        if (rc == 0) unlink(b);
        unlink(a);
        if (rc == 0) return 0;
        errno = saved;
        return -1;
    }
    errno = EEXIST;
    return -1;
}

static int parent_dir(const char *path, char *out, size_t outsz) {
    const char *slash = strrchr(path, '/');
    size_t len;
    if (!slash) {
        if (outsz < 2) { errno = ENAMETOOLONG; return -1; }
        out[0] = '.'; out[1] = '\0';
        return 0;
    }
    len = (slash == path) ? 1 : (size_t)(slash - path);
    if (len + 1 > outsz) { errno = ENAMETOOLONG; return -1; }
    memcpy(out, path, len);
    out[len] = '\0';
    return 0;
}

static int clone_entry(const char *src, const char *dst, const struct stat *st);

static int clone_dir(const char *src, const char *dst, const struct stat *st) {
    DIR *d = opendir(src);
    if (!d) {
        if (errno == EACCES || errno == EPERM) {
            if (mkdir(dst, 0700) != 0) return -1;
            if (chmod(dst, st->st_mode & 07777) != 0) return -1;
            if (chown(dst, st->st_uid, st->st_gid) != 0) { /* best effort */ }
            set_times_path(dst, st, 0);
            return 0;
        }
        return -1;
    }
    if (mkdir(dst, 0700) != 0) {
        int e = errno; closedir(d); errno = e; return -1;
    }
    int rc = 0;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;
        char sp[PATH_MAX], dp[PATH_MAX];
        int n1 = snprintf(sp, sizeof(sp), "%s/%s", src, de->d_name);
        int n2 = snprintf(dp, sizeof(dp), "%s/%s", dst, de->d_name);
        if (n1 < 0 || n2 < 0 || (size_t)n1 >= sizeof(sp) || (size_t)n2 >= sizeof(dp)) {
            errno = ENAMETOOLONG;
            rc = -1; break;
        }
        struct stat est;
        if (lstat(sp, &est) != 0) { rc = -1; break; }
        if (clone_entry(sp, dp, &est) != 0) { rc = -1; break; }
    }
    int saved = errno;
    closedir(d);
    if (rc == 0) {
        if (chmod(dst, st->st_mode & 07777) != 0) rc = -1;
        if (rc == 0) {
            if (chown(dst, st->st_uid, st->st_gid) != 0) { /* best effort */ }
            set_times_path(dst, st, 0);
        }
    }
    if (rc != 0) errno = saved ? saved : EIO;
    return rc;
}

static int clone_entry(const char *src, const char *dst, const struct stat *st) {
    mode_t mode = st->st_mode;
    if (S_ISDIR(mode)) return clone_dir(src, dst, st);
    if (S_ISREG(mode)) {
        if (!(mode & S_IRUSR)) return make_placeholder_file(dst, st);
        if (link(src, dst) != 0) {
            int e = errno;
            fprintf(stderr, "lfa-scratch-clone: hardlink %s -> %s: %s\n",
                    src, dst, strerror(e));
            errno = e;
            return -1;
        }
        return 0;
    }
    if (S_ISLNK(mode)) {
        char target[PATH_MAX];
        ssize_t n = readlink(src, target, sizeof(target) - 1);
        if (n < 0) return -1;
        target[n] = '\0';
        if (symlink(target, dst) != 0) return -1;
        if (lchown(dst, st->st_uid, st->st_gid) != 0) { /* best effort */ }
        set_times_path(dst, st, AT_SYMLINK_NOFOLLOW);
        return 0;
    }
    if (S_ISFIFO(mode)) {
        if (mkfifo(dst, mode & 07777) != 0) return -1;
        if (lchown(dst, st->st_uid, st->st_gid) != 0) { /* best effort */ }
        set_times_path(dst, st, AT_SYMLINK_NOFOLLOW);
        return 0;
    }
    errno = EOPNOTSUPP;
    return -1;
}

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "--probe")) {
        struct stat pst;
        if (lstat(argv[2], &pst) != 0 || !S_ISDIR(pst.st_mode)) {
            fprintf(stderr, "lfa-scratch-clone: probe path is not a directory: %s\n", argv[2]);
            return 2;
        }
        if (probe_hardlinks(argv[2]) != 0) {
            fprintf(stderr, "lfa-scratch-clone: hardlinks are not supported in %s: %s\n",
                    argv[2], strerror(errno));
            return 3;
        }
        return 0;
    }
    if (argc != 3) {
        fprintf(stderr, "usage: %s SRC DST | --probe DIR\n", argv[0]);
        return 2;
    }
    const char *src = argv[1], *dst = argv[2];
    struct stat st;
    char parent[PATH_MAX];
    if (lstat(src, &st) != 0 || !S_ISDIR(st.st_mode)) {
        fprintf(stderr, "lfa-scratch-clone: source is not a directory: %s\n", src);
        return 1;
    }
    if (lstat(dst, &st) == 0) {
        fprintf(stderr, "lfa-scratch-clone: destination exists: %s\n", dst);
        return 1;
    }
    if (parent_dir(dst, parent, sizeof(parent)) != 0 ||
        lstat(parent, &st) != 0 || !S_ISDIR(st.st_mode)) {
        fprintf(stderr, "lfa-scratch-clone: destination directory is not usable: %s\n", dst);
        return 1;
    }
    if (probe_hardlinks(parent) != 0) {
        fprintf(stderr,
                "lfa-scratch-clone: hardlinks are not supported in %s: %s "
                "(fast scratch needs working hardlinks; use --scratch=system)\n",
                parent, strerror(errno));
        return 3;
    }
    if (lstat(src, &st) != 0 || clone_dir(src, dst, &st) != 0) {
        fprintf(stderr, "lfa-scratch-clone: %s: %s\n", src, strerror(errno));
        return 1;
    }
    return 0;
}
