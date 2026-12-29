/* Guest-side timers for bench_compare.py. Build for Linux/aarch64. */
#define _POSIX_C_SOURCE 200809L
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static double now_ms(void)
{
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) return -1;
    return t.tv_sec * 1000.0 + t.tv_nsec / 1.e6;
}

int main(void)
{
    static char names[1000][48];
    char buf[256];
    uint32_t x = 17;
    double start = now_ms();
    for (int i = 0; i < 10000000; i++) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
    }
    double cpu = now_ms() - start;
    if (x != 2428837049u) return 1;

    for (int i = 0; i < 1000; i++)
        snprintf(names[i], sizeof names[i], "repo/group%02d/file%04d.txt", i / 50, i);
    start = now_ms();
    for (int r = 0; r < 5; r++) {
        for (int i = 0; i < 1000; i++) {
            struct stat st;
            if (stat(names[i], &st) || st.st_size != 256) return 2;
        }
    }
    double metadata = now_ms() - start;

    start = now_ms();
    for (int i = 0; i < 1000; i++) {
        int fd = open(names[i], O_RDONLY);
        if (fd < 0 || read(fd, buf, sizeof buf) != sizeof buf || close(fd)) return 3;
        if (buf[0] != 'a' + i % 26 || buf[255] != buf[0]) return 4;
    }
    double files = now_ms() - start;
    printf("%.6f %.6f %.6f\n", cpu, metadata, files);
    return 0;
}
