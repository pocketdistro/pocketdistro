/* Heap and process footprint are separate metrics. Both are sampled only
 * after the worker has had time to finish tearing down a short command. */
#include "core/proc.h"
#include "core/tty.h"
#include "lxios/LxTerm/engine.h"

#include <assert.h>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static void sample(const char *name, int iteration)
{
    malloc_statistics_t heap;
    task_vm_info_data_t vm;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    assert(task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count) == KERN_SUCCESS);
    malloc_zone_statistics(NULL, &heap);
    printf("%s,%d,%zu,%llu,%llu\n", name, iteration, heap.size_in_use, vm.phys_footprint, vm.virtual_size);
}

static void finished(void *ctx)
{
    dispatch_semaphore_signal((dispatch_semaphore_t)ctx);
}

static _Atomic size_t received;
static void output(void *ctx, const char *bytes, size_t n)
{
    (void)ctx;
    assert(bytes);
    received += n;
}

static void ports(void)
{
    int values[64];
    char names[64 * 40];
    for (int i = 0; i < 101; i++) {
        uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        int count = lx_engine_listening(values, names, 64);
        uint64_t ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t;
        printf("ports,%d,%llu,%d\n", i, ns, count);
    }
}

/* Time the same shell image before its first instruction. Running the
 * restored pipeline checks that the copied mappings work after a fork. */
static void snapshot(const char *root, const char *path)
{
    const char *av[] = {"/bin/sh", "-c", "/bin/echo snapshot-ok | /bin/cat", NULL};
    const char *ev[] = {"PATH=/usr/bin:/bin", "HOME=/root", NULL};
    struct aoi_proc *p = calloc(1, sizeof *p);
    struct stat st;
    assert(p && !aoi_proc_exec(p, root, av[0], 3, av, ev));
    aoi_proc_linux(p, "/root");
    uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    assert(!aoi_snap_save(p, path));
    uint64_t saved = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
    aoi_proc_free(p);
    memset(p, 0, sizeof *p);
    assert(!stat(path, &st) && st.st_size > 0);
    start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    assert(!aoi_snap_load(p, path, root, NULL));
    uint64_t restored = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
    assert(aoi_proc_run(p, 0) == AOI_STOP_EXIT && !p->cpu.exit_code);
    aoi_proc_free(p);
    free(p);
    printf("snapshot,%llu,%llu,%lld\n", (unsigned long long)saved, (unsigned long long)restored, (long long)st.st_size);
}

int main(int argc, char **argv)
{
    aoi_proc_raise_nofile();
    setbuf(stdout, NULL);
    if (argc == 4 && !strcmp(argv[2], "snapshot")) {
        snapshot(argv[1], argv[3]);
        return 0;
    }
    if (argc == 1) {
        ports();
        for (int i = 1; i <= 1072; i++) {
            struct aoi_tty *t = aoi_tty_new(output, NULL, 80, 24);
            assert(t);
            aoi_tty_retire(t);
            if (i % 250 == 72) sample("tty", i);
        }
        return 0;
    }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    int n = argc == 3 ? atoi(argv[2]) : 272;
    assert(n >= 16);
    for (int i = 1; i <= n; i++) {
        received = 0;
        lx_session *s = lx_session_run(argv[1], "echo ok", output, finished, done);
        assert(s);
#ifndef LEGACY
        lx_session_release(s);
#endif
        assert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)));
        assert(received >= 3);
        if (i % 64 == 16 || i == n) {
            usleep(200000);
            sample("shell", i);
        }
    }
    dispatch_release(done);
    return 0;
}
