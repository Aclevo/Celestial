/* Emit a deterministic tree manifest: path, type, mode, numeric uid:gid,
 * size/nlink for regular files, link target for symlinks. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#include <errno.h>
#include <limits.h>

static void emit(const char *rel, const struct stat *st, const char *rootpath) {
    char mode[8];
    snprintf(mode, sizeof(mode), "%04o", (unsigned)(st->st_mode & 07777));
    if (S_ISDIR(st->st_mode)) {
        printf("D\t%s\t%s\t%u:%u\n", rel, mode, (unsigned)st->st_uid, (unsigned)st->st_gid);
    } else if (S_ISREG(st->st_mode)) {
        printf("F\t%s\t%s\t%u:%u\t%lld\t%lu\n", rel, mode,
               (unsigned)st->st_uid, (unsigned)st->st_gid,
               (long long)st->st_size, (unsigned long)st->st_nlink);
    } else if (S_ISLNK(st->st_mode)) {
        char target[PATH_MAX + 1];
        ssize_t n = readlink(rootpath, target, PATH_MAX);
        if (n < 0) n = 0;
        target[n] = 0;
        printf("L\t%s\t%s\t%u:%u\t%s\n", rel, mode,
               (unsigned)st->st_uid, (unsigned)st->st_gid, target);
    } else {
        printf("O\t%s\t%s\t%u:%u\n", rel, mode, (unsigned)st->st_uid, (unsigned)st->st_gid);
    }
}

static void walk(const char *root, const char *rel) {
    char dirpath[PATH_MAX];
    if (rel[0] == 0)
        snprintf(dirpath, sizeof(dirpath), "%s", root);
    else
        snprintf(dirpath, sizeof(dirpath), "%s/%s", root, rel);
    DIR *d = opendir(dirpath);
    if (!d) {
        fprintf(stderr, "opendir %s: %s\n", dirpath, strerror(errno));
        return;
    }
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;
        char childrel[PATH_MAX];
        char full[PATH_MAX];
        if (rel[0] == 0)
            snprintf(childrel, sizeof(childrel), "%s", de->d_name);
        else
            snprintf(childrel, sizeof(childrel), "%s/%s", rel, de->d_name);
        snprintf(full, sizeof(full), "%s/%s", root, childrel);
        struct stat st;
        if (lstat(full, &st) != 0) {
            fprintf(stderr, "lstat %s: %s\n", full, strerror(errno));
            continue;
        }
        emit(childrel, &st, full);
        if (S_ISDIR(st.st_mode)) walk(root, childrel);
    }
    closedir(d);
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s ROOT\n", argv[0]);
        return 2;
    }
    struct stat st;
    if (lstat(argv[1], &st) != 0) { perror("lstat root"); return 1; }
    emit(".", &st, argv[1]);
    walk(argv[1], "");
    return 0;
}
