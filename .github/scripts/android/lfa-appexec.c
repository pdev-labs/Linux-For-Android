/*
 * Run a command as another uid with supplementary groups.
 *
 * Android 7/8 kernels enable CONFIG_ANDROID_PARANOID_NETWORK: creating an
 * AF_INET socket requires CAP_NET_RAW or membership in the `inet` group
 * (gid 3003). `run-as` drops every supplementary group, so a Termux process
 * started that way cannot open a socket at all ("socket (13: Permission
 * denied)"). Android 10 removed that kernel check, which is why only the
 * legacy CI images are affected.
 *
 * The CI runs this helper from `adb root` (userdebug images) to re-enter the
 * Termux app uid with its groups intact:
 *
 *   lfa-appexec UID GID GROUPS_CSV -- PROGRAM [ARGS...]
 *
 * It is a CI tool, not part of the app. No setuid bit: you must already be
 * root to use it.
 */
#define _GNU_SOURCE

#include <errno.h>
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define MAX_GROUPS 32

int main(int argc, char **argv) {
    char *csv, *save = NULL, *tok;
    gid_t groups[MAX_GROUPS];
    uid_t uid;
    gid_t gid;
    int n = 0;

    if (argc < 6 || strcmp(argv[4], "--") != 0) {
        fprintf(stderr,
                "usage: %s UID GID GROUPS_CSV -- PROGRAM [ARGS...]\n",
                argv[0]);
        return 2;
    }

    uid = (uid_t)strtoul(argv[1], NULL, 10);
    gid = (gid_t)strtoul(argv[2], NULL, 10);

    csv = strdup(argv[3]);
    if (csv == NULL) {
        perror("strdup");
        return 1;
    }
    for (tok = strtok_r(csv, ",", &save);
         tok != NULL && n < MAX_GROUPS;
         tok = strtok_r(NULL, ",", &save)) {
        groups[n++] = (gid_t)strtoul(tok, NULL, 10);
    }
    free(csv);

    if (setgroups((size_t)n, groups) != 0) {
        perror("setgroups");
        return 1;
    }
    if (setresgid(gid, gid, gid) != 0) {
        perror("setresgid");
        return 1;
    }
    if (setresuid(uid, uid, uid) != 0) {
        perror("setresuid");
        return 1;
    }

    execv(argv[5], &argv[5]);
    perror("execv");
    return 127;
}
