/* Direct-I/O sequential read of one image file; prints seconds and MB/s. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <errno.h>
#include <string.h>

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: %s IMAGE\n", argv[0]); return 2; }
    const size_t BS = 1024 * 1024;
    void *buf = NULL;
    if (posix_memalign(&buf, 4096, BS) != 0) { perror("posix_memalign"); return 1; }
    int fd = open(argv[1], O_RDONLY | O_DIRECT);
    int direct = 1;
    if (fd < 0) {
        direct = 0;
        fd = open(argv[1], O_RDONLY);
    }
    if (fd < 0) { perror("open"); return 1; }
    unsigned long long total = 0;
    double t0 = now();
    for (;;) {
        ssize_t r = read(fd, buf, BS);
        if (r < 0) {
            if (errno == EINTR) continue;
            fprintf(stderr, "read: %s\n", strerror(errno));
            break;
        }
        if (r == 0) break;
        total += (unsigned long long)r;
    }
    double t1 = now();
    close(fd);
    free(buf);
    double dur = t1 - t0;
    printf("SEQ_DIRECT=%d\n", direct);
    printf("SEQ_BYTES=%llu\n", total);
    printf("SEQ_SECONDS=%.6f\n", dur);
    printf("SEQ_MBPS=%.3f\n", dur > 0 ? (double)total / dur / 1e6 : 0.0);
    return 0;
}
