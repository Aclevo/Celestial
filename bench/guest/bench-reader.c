/* Read 1000 small files from a mounted filesystem and report wall time. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <errno.h>

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s ROOT LISTFILE\n", argv[0]);
        return 2;
    }
    const char *root = argv[1];
    FILE *lf = fopen(argv[2], "r");
    if (!lf) { perror("fopen list"); return 1; }
    char line[4096];
    char path[8192];
    char buf[131072];
    long files = 0;
    unsigned long long bytes = 0;
    int errors = 0;
    double t0 = now();
    while (fgets(line, sizeof(line), lf)) {
        size_t n = strlen(line);
        while (n && (line[n-1] == '\n' || line[n-1] == '\r')) line[--n] = 0;
        if (!n) continue;
        snprintf(path, sizeof(path), "%s/%s", root, line);
        int fd = open(path, O_RDONLY);
        if (fd < 0) { errors++; continue; }
        for (;;) {
            ssize_t r = read(fd, buf, sizeof(buf));
            if (r < 0) { if (errno == EINTR) continue; errors++; break; }
            if (r == 0) break;
            bytes += (unsigned long long)r;
        }
        close(fd);
        files++;
    }
    double t1 = now();
    fclose(lf);
    double dur = t1 - t0;
    printf("RANDOM_FILES=%ld\n", files);
    printf("RANDOM_BYTES=%llu\n", bytes);
    printf("RANDOM_ERRORS=%d\n", errors);
    printf("RANDOM_SECONDS=%.6f\n", dur);
    printf("RANDOM_AVG_MS=%.6f\n", files ? dur * 1000.0 / (double)files : 0.0);
    return 0;
}
