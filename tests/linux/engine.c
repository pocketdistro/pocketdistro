/* Parts of the engine a program relies on without knowing: terminals that are given back,
 * read only folders, shared file mappings. Built statically on an arm64 machine, run in lxrun
 * (run_mount.sh). */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <sys/eventfd.h>
#include <sys/mman.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

static int bad;
static void ok(const char *what, int good) { printf("%s engine: %s%s%s\n", good ? "OK  " : "FAIL", what, good ? "" : ": ", good ? "" : strerror(errno)); if (!good) bad = 1; }

static int pty(int *m, int *s)
{
    char *n;
    if ((*m = posix_openpt(O_RDWR | O_NOCTTY)) < 0) return -1;
    if (grantpt(*m) || unlockpt(*m) || !(n = ptsname(*m)) || (*s = open(n, O_RDWR | O_NOCTTY)) < 0) { close(*m); return -1; }
    return 0;
}

static int says(int m, int s, char c)
{
    char b[8] = { 0 };
    int i;
    if (write(s, &c, 1) != 1) return 0;
    for (i = 0; i < 200; i++) { fcntl(m, F_SETFL, O_NONBLOCK); if (read(m, b, 1) == 1) return b[0] == c; usleep(10000); }
    return 0;
}

/* A thread that waits for word on a descriptor and answers through a condition variable, as
 * Tcl's notifier (Thonny). Milliseconds for 500 questions. */
static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t cv = PTHREAD_COND_INITIALIZER;
static int ask, answers, by_poll;
static void *notifier(void *a)
{
    uint64_t v;
    int i;
    (void)a;
    for (i = 0; i < 500; i++) {
        if (by_poll) { struct pollfd pf = { ask, POLLIN, 0 }; poll(&pf, 1, -1); }
        else { fd_set r; FD_ZERO(&r); FD_SET(ask, &r); select(ask + 1, &r, NULL, NULL, NULL); }
        if (read(ask, &v, by_poll ? 8 : 1) < 1) return NULL;
        pthread_mutex_lock(&mu); answers++; pthread_cond_signal(&cv); pthread_mutex_unlock(&mu);
    }
    return NULL;
}
static long asks(int rd, int wr, int poll_it)
{
    struct timespec a, b;
    pthread_t t;
    uint64_t one = 1;
    int i;
    ask = rd; by_poll = poll_it; answers = 0;
    if (pthread_create(&t, NULL, notifier, NULL)) return -1;
    clock_gettime(CLOCK_MONOTONIC, &a);
    for (i = 0; i < 500; i++) {
        if (write(wr, &one, poll_it ? 8 : 1) < 1) return -1;
        pthread_mutex_lock(&mu); while (answers <= i) pthread_cond_wait(&cv, &mu); pthread_mutex_unlock(&mu);
    }
    clock_gettime(CLOCK_MONOTONIC, &b);
    pthread_join(t, NULL);
    return (b.tv_sec - a.tv_sec) * 1000 + (b.tv_nsec - a.tv_nsec) / 1000000;
}

int main(void)
{
    long ms;
    int m0, s0, m, s, i, good = 1, fd, p[2];
    struct timespec ts[2] = { { 1, 0 }, { 1, 0 } };
    char *a, b[16];
    pid_t c;

    ok("a terminal", !pty(&m0, &s0) && says(m0, s0, 'a'));
    for (i = 0; i < 300 && good; i++) { if (pty(&m, &s)) { good = 0; break; } if (i % 50 == 49) good = says(m, s, 'b'); close(s); close(m); }
    ok("300 terminals, one after the other", good);
    ok("the first one is still itself", says(m0, s0, 'c'));
    {   /* all at once: as many as there are, then an error, then again */
        int ms[200], ss[200], n = 0;
        while (n < 200 && !pty(&ms[n], &ss[n])) n++;
        ok("many at once", n > 40 && n < 200);
        good = says(ms[n - 1], ss[n - 1], 'd') && says(ms[0], ss[0], 'e');
        while (n) { n--; close(ms[n]); close(ss[n]); }
        ok("each its own", good);
        good = !pty(&m, &s) && says(m, s, 'f');
        ok("and one after them", good);
        close(m); close(s);
    }

    fd = open("/mnt/ro/k.md", O_RDONLY);
    ok("read only: fchmod", fd >= 0 && fchmod(fd, 0600) && errno == EROFS);
    ok("read only: fchown", fchown(fd, 1, 1) && errno == EROFS);
    ok("read only: futimens", futimens(fd, ts) && errno == EROFS);
    close(fd);

    /* other memory put over a part of a shared mapping is not the file's */
    fd = open("/root/shared", O_RDWR | O_CREAT | O_TRUNC, 0644);
    if (ftruncate(fd, 196608)) return 1;
    a = mmap(NULL, 196608, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    memset(a, 'A', 196608);
    mmap(a + 65536, 65536, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    memset(a + 65536, 'x', 65536);
    a[0] = 'B'; a[131072] = 'C';
    msync(a, 196608, MS_SYNC);
    pread(fd, b, 1, 0); good = b[0] == 'B';
    pread(fd, b, 1, 65536); good = good && b[0] == 'A';
    pread(fd, b, 1, 131072); good = good && b[0] == 'C';
    ok("memory put over a shared file stays out of it", good);
    pwrite(fd, "Z", 1, 70000);
    ok("and does not see the file change", a[70000] == 'x');
    munmap(a, 196608);
    pread(fd, b, 1, 65537);
    ok("also when it is unmapped", b[0] == 'A');
    munmap(mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), 65536);

    /* one process writes the shared pages while another syncs them again and again */
    a = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    memset(a, 0, 65536);
    if (pipe(p)) return 1;
    if (!(c = fork())) {
        for (i = 1; i <= 2000; i++) ((volatile int *)a)[i % 1000] = i;
        _exit(0);
    }
    for (i = 0; i < 300; i++) msync(a, 65536, MS_SYNC);
    waitpid(c, NULL, 0);
    good = 1;
    for (i = 1; i <= 1000; i++) if (((int *)a)[i % 1000] != i + 1000) good = 0;
    ok("syncing does not undo another process's writes", good);

    ms = pipe(p) ? -1 : asks(p[0], p[1], 0); printf("     500 answers through a pipe: %ld ms\n", ms);
    ok("a waiting thread hears at once (pipe, select)", ms >= 0 && ms < 400);
    fd = eventfd(0, 0); ms = asks(fd, fd, 1); printf("     500 answers through an eventfd: %ld ms\n", ms);
    ok("a waiting thread hears at once (eventfd, poll)", ms >= 0 && ms < 400);
    return bad;
}
