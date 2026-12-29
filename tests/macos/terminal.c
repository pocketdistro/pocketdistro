/* Time input to the native shell's output callback, before SwiftTerm rendering.
 * Run on a disposable, writable Alpine or Debian test root using measure.sh. */
#include "lxios/LxTerm/engine.h"
#include <dispatch/dispatch.h>
#include <limits.h>
#include <mach/mach.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static dispatch_semaphore_t ready;
static char output[1600000], stream[PATH_MAX];
static size_t used;
static int calls;
static const char *mark;
static uint64_t arrived;

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static void receive(void *ctx, const char *s, size_t n)
{
    (void)ctx;
    pthread_mutex_lock(&lock);
    size_t from = used;
    if (used + n >= sizeof output) abort();
    memcpy(output + used, s, n);
    used += n;
    output[used] = 0;
    calls++;
    /* A prompt can straddle two callbacks. */
    if (mark && strstr(output + (from > 8 ? from - 8 : 0), mark)) {
        arrived = now();
        mark = NULL;
        dispatch_semaphore_signal(ready);
    }
    pthread_mutex_unlock(&lock);
}

static void reset(const char *target)
{
    pthread_mutex_lock(&lock);
    mark = target;
    calls = 0;
    used = 0;
    output[0] = 0;
    pthread_mutex_unlock(&lock);
}

static void make_line(char *line, int i)
{
    snprintf(line, 8, "L%05d:", i);
    memset(line + 7, 'x', 56);
    line[63] = '\n';
}

/* Validate all lines after recording the arrival time. A byte count alone
 * would miss a dropped chunk followed by a duplicate of the same size. */
static int valid_stream(void)
{
    char line[65];
    const char *data = strstr(output, "L00000:");
    if (!data || output + used - data < 65 * 16384) return 0;
    for (int i = 0; i < 16384; i++) {
        make_line(line, i);
        line[63] = '\r';
        line[64] = '\n';
        if (memcmp(data + i * 65, line, 65)) return 0;
    }
    return 1;
}

static void result(const char *name, int rep, uint64_t start, const char *expect, size_t bytes)
{
    int timeout = dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    pthread_mutex_lock(&lock);
    if (timeout || !strstr(output, expect) || used < bytes || arrived < start ||
        (!strcmp(name, "cat_1MiB") && !valid_stream())) {
        fprintf(stderr, "bad %s (timeout %d, size %zu): %.280s\n", name, timeout, used, output);
        exit(3);
    }
    printf("%s,%d,%.6f,%zu,%d\n", name, rep, (arrived - start) / 1.e6, used, calls);
    pthread_mutex_unlock(&lock);
}

static void command(lx_session *s, const char *name, int rep, const char *input, size_t bytes)
{
    int key = !strcmp(name, "key");
    reset(key ? "p" : "# ");
    uint64_t start = now();
    lx_session_input(s, input, strlen(input));
    result(name, rep, start, key ? "p" : "ok42\r\n", bytes);
}

static void remove_stream(void) { unlink(stream); }

static uint64_t interrupts(void)
{
    task_power_info_data_t info;
    mach_msg_type_number_t count = TASK_POWER_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_POWER_INFO, (task_info_t)&info, &count) != KERN_SUCCESS)
        exit(4);
    return info.task_interrupt_wakeups;
}

static void idle(void)
{
    struct timespec second = {1, 0};
    usleep(200000);  /* let the shell finish setting up the prompt */
    for (int i = -1; i < 5; i++) {
        uint64_t start = now(), cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
        uint64_t wake = interrupts();
        if (nanosleep(&second, NULL)) exit(4);
        wake = interrupts() - wake;
        cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu;
        printf("idle,%d,%.6f,%.6f,%llu\n", i, (now() - start) / 1.e6,
               cpu / 1.e6, (unsigned long long)wake);
    }
}

int main(int argc, char **argv)
{
    char line[64], cat[128];
    const char *rounds = getenv("PD_CAT_ROUNDS");
    int copies = rounds ? atoi(rounds) : 7;
    int watch = argc == 3 && !strcmp(argv[2], "idle");
    if (copies < 1 || copies > 1000) return 1;
    if ((!watch && argc != 2) || snprintf(stream, sizeof stream, "%s/root/termXXXXXX", argv[1]) >= (int)sizeof stream)
        return 1;
    int fd = mkstemp(stream);
    if (fd < 0) return 1;
    atexit(remove_stream);
    FILE *file = fdopen(fd, "wb");
    if (!file) return 1;
    for (int i = 0; i < 16384; i++) {
        make_line(line, i);
        if (fwrite(line, sizeof line, 1, file) != 1) return 1;
    }
    if (fclose(file)) return 1;
    snprintf(cat, sizeof cat, "/bin/cat /root/%s && printf 'ok%%s\\n' 42\r", strrchr(stream, '/') + 1);

    setbuf(stdout, NULL);
    lx_engine_init(argv[1]);
    ready = dispatch_semaphore_create(0);
    int resumed = 0;
    reset("# ");
    uint64_t start = now();
    lx_session *s = lx_session_start(argv[1], NULL, 100, 32, receive, NULL, NULL, 0, &resumed);
    if (!s) return 2;
    result("first_prompt", 0, start, "# ", 2);
    if (watch) {
        idle();
        goto done;
    }
    /* The expected value never occurs in the command being echoed.
     * Trial -1 warms the shell. Vary idle periods to sample different polling phases. */
    for (int i = -1; i < 40; i++) {
        usleep(15000 + ((i + 1) * 1361) % 10000);
        command(s, "key", i, "p", 1);
        command(s, "builtin", i, "rintf 'ok%s\\n' 42\r", 6);
        usleep(15000 + ((i + 1) * 1947) % 10000);
        command(s, "external", i, "/bin/echo ok$((6*7))\r", 6);
    }
    for (int i = -1; i < copies; i++) command(s, "cat_1MiB", i, cat, 1048576 + 16384);
done:
    lx_session_close(s);
#ifndef LEGACY
    lx_session_release(s);
#endif
    return 0;
}
