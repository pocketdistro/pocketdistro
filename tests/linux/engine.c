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
#include <signal.h>
#include <spawn.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdint.h>
#include <sys/eventfd.h>
#include <sys/ioctl.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <sys/mman.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/syscall.h>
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

/* A bound name is a socket for stat, also after a chmod; one left by build 140 on an iPhone (an
 * empty plain file) gives way, anything else does not. The name stays for run_mount.sh. */
static int bound(const char *path)
{
    struct sockaddr_un un = { .sun_family = AF_UNIX };
    int fd = socket(AF_UNIX, SOCK_STREAM, 0), rc;
    snprintf(un.sun_path, sizeof un.sun_path, "%s", path);
    rc = bind(fd, (struct sockaddr *)&un, sizeof un);
    if (!rc) rc = listen(fd, 4);
    if (rc) { close(fd); return -1; }
    return fd;
}
static void names(void)
{
    struct timespec old[2] = { { 1000000000, 0 }, { 1000000000, 0 } };
    struct stat st;
    int fd, n;
    unlink("/root/name"); fd = bound("/root/name");
    ok("a bound name is a socket", fd >= 0 && !stat("/root/name", &st) && S_ISSOCK(st.st_mode));
    ok("and stays one after a chmod", !chmod("/root/name", 0777) && !stat("/root/name", &st) && S_ISSOCK(st.st_mode));
    ok("taken while it is there", bound("/root/name") < 0 && errno == EADDRINUSE);
    close(open("/root/left", O_CREAT | O_TRUNC | O_WRONLY, 0600)); utimensat(AT_FDCWD, "/root/left", old, 0);
    ok("one an earlier build left gives way", (n = bound("/root/left")) >= 0);
    close(n); unlink("/root/left");
    n = open("/root/left", O_CREAT | O_TRUNC | O_WRONLY, 0600); if (write(n, "x", 1) != 1) bad = 1; close(n); utimensat(AT_FDCWD, "/root/left", old, 0);
    ok("a file with something in it does not", bound("/root/left") < 0 && errno == EADDRINUSE);
    unlink("/root/left");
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
static int read_ready(int fd)
{
    fd_set r;
    struct timeval zero = {0, 0};
    FD_ZERO(&r);
    FD_SET(fd, &r);
    int n = select(fd + 1, &r, NULL, NULL, &zero);
    return n < 0 || n != !!FD_ISSET(fd, &r) ? -1 : n;
}

static void pipe_readiness(void)
{
    int fds[2];
    char buf;
    if (pipe(fds)) { ok("open pipe for select", 0); return; }
    ok("select ignores an empty pipe", read_ready(fds[0]) == 0);
    ok("select sees data and resets after read", write(fds[1], "x", 1) == 1 &&
       read_ready(fds[0]) == 1 && read(fds[0], &buf, 1) == 1 && buf == 'x' && read_ready(fds[0]) == 0);
    close(fds[1]);
    ok("select reports EOF", read_ready(fds[0]) == 1 && read(fds[0], &buf, 1) == 0);
    struct pollfd pf = {fds[0], POLLIN, 0};
    ok("poll still distinguishes hangup", poll(&pf, 1, 0) == 1 && (pf.revents & POLLHUP));
    close(fds[0]);
    ok("select rejects a closed descriptor", read_ready(fds[0]) == -1 && errno == EBADF);
}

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

static long now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000 + t.tv_nsec / 1000000; }

static volatile int got;
static void on_sig(int s) { got = s; }

/* What programs do that the engine got wrong once (the second review, December 2026). */
static void second_review(void)
{
    int fd, p[2], q[2], i, st, good, sv[2];
    char *a, *big, b[64];
    long t0, n;
    pid_t c;
    struct sigaction sa;
    sigset_t set, none;
    struct timespec ts, rem;

    /* locks between processes: two of them add to one word */
    a = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    c = fork();
    for (i = 0; i < 300000; i++) {
        unsigned f, v;
        unsigned long l, h, w = 1;
        __asm__ volatile("1: ldaxr %w0, [%2]\n add %w0, %w0, #1\n stlxr %w1, %w0, [%2]\n cbnz %w1, 1b" : "=&r"(v), "=&r"(f) : "r"(a) : "memory");
        __asm__ volatile(".arch_extension lse\n ldaddal %0, %0, [%1]" : "+r"(w) : "r"(a + 64) : "memory");
        __asm__ volatile("1: ldaxp %0, %1, [%3]\n add %0, %0, #1\n add %1, %1, #2\n stlxp %w2, %0, %1, [%3]\n cbnz %w2, 1b"
                         : "=&r"(l), "=&r"(h), "=&r"(f) : "r"(a + 128) : "memory");
    }
    if (!c) _exit(0);
    waitpid(c, &st, 0);
    printf("     two processes, 300000 each: %u %lu %lu %lu\n", *(unsigned *)a, *(unsigned long *)(a + 64), *(unsigned long *)(a + 128), *(unsigned long *)(a + 136));
    ok("atomics between processes", *(unsigned *)a == 600000 && *(unsigned long *)(a + 64) == 600000 &&
       *(unsigned long *)(a + 128) == 600000 && *(unsigned long *)(a + 136) == 1200000);

    ok("F_DUPFD with a negative minimum", fcntl(1, F_DUPFD, -1) == -1 && errno == EINVAL);
    ok("mmap of a negative size", mmap(NULL, (size_t)-2147483648LL, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0) == MAP_FAILED && errno == ENOMEM);

    /* a blocking write takes everything */
    big = malloc(400000); memset(big, 'w', 400000);
    if (pipe(p)) return;
    if (!(c = fork())) {
        close(p[1]); n = 0;
        usleep(100000);
        while ((i = (int)read(p[0], b, sizeof b)) > 0) n += i;
        _exit(n == 400000 ? 0 : 1);
    }
    close(p[0]); n = write(p[1], big, 400000); close(p[1]); waitpid(c, &st, 0);
    ok("a blocking write to a pipe writes all of it", n == 400000 && st == 0);
    socketpair(AF_UNIX, SOCK_STREAM, 0, sv);
    if (!(c = fork())) { close(sv[0]); n = write(sv[1], big, 400000); _exit(n == 400000 ? 0 : 1); }
    close(sv[1]);
    ok("MSG_PEEK leaves the bytes", recv(sv[0], b, 4, MSG_PEEK) == 4 && !memcmp(b, "wwww", 4));
    n = recv(sv[0], big, 400000, MSG_WAITALL);
    ok("MSG_WAITALL waits for all", n == 400000);
    waitpid(c, &st, 0); ok("and the write that fed it was whole", st == 0);
    close(sv[0]);

    /* two processes talk through pipes: each answer as soon as it is there */
    if (pipe(p) || pipe(q)) return;
    if (!(c = fork())) { close(p[1]); close(q[0]); while (read(p[0], b, 1) == 1) if (write(q[1], b, 1) != 1) break; _exit(0); }
    close(p[0]); close(q[1]);
    t0 = now_ms();
    for (i = 0; i < 2000; i++) if (write(p[1], "x", 1) != 1 || read(q[0], b, 1) != 1) break;
    n = now_ms() - t0; close(p[1]); close(q[0]); waitpid(c, &st, 0);
    printf("     2000 questions to another process: %ld ms\n", n);
    ok("another process is heard at once", i == 2000 && n < 1000);

    /* a FIFO's reader first, its writer later */
    unlink("/root/ff"); mkfifo("/root/ff", 0600);
    if (!(c = fork())) { usleep(200000); fd = open("/root/ff", O_WRONLY); if (write(fd, "hello", 5) < 5) _exit(1); _exit(0); }
    fd = open("/root/ff", O_RDONLY); n = read(fd, b, 5); good = n == 5 && read(fd, b + 5, 1) == 0; close(fd); waitpid(c, &st, 0);
    ok("a FIFO's reader waits for a writer", good && st == 0);
    if (!(c = fork())) { usleep(200000); fd = open("/root/ff", O_RDONLY); _exit(read(fd, b, 5) == 5 ? 0 : 1); }
    fd = open("/root/ff", O_WRONLY); n = fd < 0 ? -1 : write(fd, "hello", 5); close(fd); waitpid(c, &st, 0);
    ok("a FIFO's writer waits for a reader", n == 5 && st == 0);
    unlink("/root/ff");

    /* a shared mapping that grows is still the file's */
    fd = open("/root/grow", O_RDWR | O_CREAT | O_TRUNC, 0644);
    if (ftruncate(fd, 65536)) return;
    a = mmap(NULL, 16384, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    a[1] = 'a';
    a = mremap(a, 16384, 65536, MREMAP_MAYMOVE);
    good = a != MAP_FAILED && a[1] == 'a';
    if (good) { a[2] = 'b'; a[50000] = 'c'; msync(a, 65536, MS_SYNC); munmap(a, 65536); }
    pread(fd, b, 3, 0); good = good && b[1] == 'a' && b[2] == 'b'; pread(fd, b, 1, 50000);
    ok("mremap of a shared file mapping", good && b[0] == 'c');

    /* a mapped file that becomes shorter must not end everything */
    a = mmap(NULL, 65536, PROT_READ, MAP_PRIVATE, fd, 0);
    if (!(c = fork())) {
        char *m = mmap(NULL, 65536, PROT_READ, MAP_SHARED, fd, 0);
        if (ftruncate(fd, 10)) _exit(3);
        for (i = 0, n = 0; i < 65536; i += 4096) n += ((volatile char *)a)[i] + ((volatile char *)m)[i];
        _exit(n == 12345 ? 1 : 0);
    }
    waitpid(c, &st, 0);
    ok("a mapped file cut short", (WIFEXITED(st) && !WEXITSTATUS(st)) || (WIFSIGNALED(st) && WTERMSIG(st) == SIGBUS));
    munmap(a, 65536); close(fd);

    /* names: a symbolic link itself gets the second name, truncate follows it */
    fd = open("/root/file", O_RDWR | O_CREAT | O_TRUNC, 0644); i = (int)write(fd, "123456", 6); close(fd);
    unlink("/root/sl"); unlink("/root/hl"); good = !symlink("file", "/root/sl") && !link("/root/sl", "/root/hl");
    ok("link of a symbolic link", good && readlink("/root/hl", b, sizeof b) == 4);
    { struct stat s1; ok("truncate through a symbolic link", !truncate("/root/sl", 3) && !stat("/root/file", &s1) && s1.st_size == 3); }
    unlink("/root/sl"); unlink("/root/hl");

    /* waiting with a signal mask, as make and sshd do */
    memset(&sa, 0, sizeof sa); sa.sa_handler = on_sig; sa.sa_flags = SA_RESTART; sigaction(SIGCHLD, &sa, NULL);
    sigemptyset(&set); sigaddset(&set, SIGCHLD); sigprocmask(SIG_BLOCK, &set, NULL); sigemptyset(&none);
    if (pipe(p)) return;
    for (i = 0; i < 4; i++) {
        struct pollfd pf = { p[0], POLLIN, 0 };
        struct epoll_event ev;
        fd_set r;
        got = 0; errno = 0;
        if (!(c = fork())) { usleep(100000); _exit(0); }
        ts.tv_sec = 5; ts.tv_nsec = 0; t0 = now_ms();
        FD_ZERO(&r); FD_SET(p[0], &r);
        if (i == 0) n = pselect(p[0] + 1, &r, NULL, NULL, &ts, &none);
        else if (i == 1) n = ppoll(&pf, 1, &ts, &none);
        else if (i == 2) { fd = epoll_create1(0); ev.events = EPOLLIN; ev.data.fd = 1; epoll_ctl(fd, EPOLL_CTL_ADD, p[0], &ev); n = epoll_pwait(fd, &ev, 1, 5000, &none); close(fd); }
        else n = sigsuspend(&none);
        good = n == -1 && errno == EINTR && got == SIGCHLD && now_ms() - t0 < 2000;
        sigprocmask(SIG_BLOCK, NULL, &set);
        ok(i == 0 ? "pselect with a signal mask" : i == 1 ? "ppoll with a signal mask" : i == 2 ? "epoll_pwait with a signal mask" : "sigsuspend",
           good && sigismember(&set, SIGCHLD));
        waitpid(c, &st, 0);
    }
    signal(SIGCHLD, SIG_DFL); sigprocmask(SIG_SETMASK, &none, NULL);

    /* an epoll set inside another; EPOLLONESHOT tells once */
    {
        int in = epoll_create1(0), out = epoll_create1(0);
        struct epoll_event ev = { EPOLLIN, { 0 } };
        epoll_ctl(in, EPOLL_CTL_ADD, p[0], &ev); epoll_ctl(out, EPOLL_CTL_ADD, in, &ev);
        good = epoll_wait(out, &ev, 1, 0) == 0;
        i = (int)write(p[1], "x", 1);
        ok("an epoll set inside another", good && epoll_wait(out, &ev, 1, 1000) == 1);
        close(in);
        in = epoll_create1(0); ev.events = EPOLLIN | EPOLLET; fd = open("/proc/self/mountinfo", O_RDONLY);
        epoll_ctl(in, EPOLL_CTL_ADD, fd, &ev); epoll_ctl(out, EPOLL_CTL_ADD, in, &ev);
        for (i = 0; i < 20 && epoll_wait(in, &ev, 1, 0) == 1; i++) access("/run/mount/utab", F_OK);   /* (as libmount) */
        ok("the mounts are news once", i <= 1 && epoll_wait(out, &ev, 1, 50) == 0);
        close(in); close(fd);
        in = epoll_create1(0); ev.events = EPOLLIN | EPOLLONESHOT; epoll_ctl(in, EPOLL_CTL_ADD, p[0], &ev); close(p[1]);
        ok("EPOLLONESHOT tells once", epoll_wait(in, &ev, 1, 1000) == 1 && epoll_wait(in, &ev, 1, 50) == 0);
        close(in); close(out); close(p[0]);
    }

    /* an interrupted sleep says what is left */
    sa.sa_handler = on_sig; sa.sa_flags = 0; sigaction(SIGALRM, &sa, NULL);
    ts.tv_sec = 3; ts.tv_nsec = 0; rem.tv_sec = -1; alarm(1);
    ok("nanosleep says what was left", nanosleep(&ts, &rem) == -1 && errno == EINTR && rem.tv_sec >= 1 && rem.tv_sec <= 2);

    fd = socket(AF_INET, SOCK_DGRAM, 0);
    { struct timeval tv = { 0, 200000 }; struct sockaddr_in in = { AF_INET, 0, { 0 }, { 0 } };
      bind(fd, (struct sockaddr *)&in, sizeof in); setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); }
    t0 = now_ms(); n = recv(fd, b, 1, 0); i = errno; t0 = now_ms() - t0; close(fd);
    ok("SO_RCVTIMEO ends a wait", n == -1 && i == EAGAIN && t0 >= 150 && t0 < 1500);

    if (!(c = fork())) { __builtin_trap(); _exit(0); }
    waitpid(c, &st, 0); ok("brk is SIGTRAP", WIFSIGNALED(st) && WTERMSIG(st) == SIGTRAP);

    /* a long command line; a script whose interpreter is missing */
    if (!(c = fork())) {
        char **v = calloc(20002, sizeof *v);
        for (i = 0; i < 20000; i++) v[i] = i ? "some-file-name.txt" : "true";
        execv("/bin/true", v); _exit(99);
    }
    waitpid(c, &st, 0); ok("20000 arguments", st == 0);
    fd = open("/root/scr", O_RDWR | O_CREAT | O_TRUNC, 0755); i = (int)write(fd, "#!/no/such/thing\n", 17); close(fd);
    execl("/root/scr", "scr", (char *)NULL); ok("a script without its interpreter", errno == ENOENT);
    unlink("/root/scr"); unlink("/root/file"); unlink("/root/grow");

    {   /* vector instructions codecs use */
        static const int x[4] = { 5, -5, 0x7fffffff, 100 }, sh[4] = { -1, -1, 1, 3 };
        static const short h1[4] = { -32768, 100, -200, 3 }, h2[4] = { -32768, 200, 50, 4 };
        int r1[4], r2[4], r3[4];
        __asm__ volatile("ldr q0, [%0]\n ldr q1, [%1]\n srshl v2.4s, v0.4s, v1.4s\n str q2, [%2]\n sqrshl v2.4s, v0.4s, v1.4s\n str q2, [%3]"
                         : : "r"(x), "r"(sh), "r"(r1), "r"(r2) : "v0", "v1", "v2", "memory");
        __asm__ volatile("ldr d0, [%0]\n ldr d1, [%1]\n sqdmull v2.4s, v0.4h, v1.4h\n str q2, [%2]" : : "r"(h1), "r"(h2), "r"(r3) : "v0", "v1", "v2", "memory");
        ok("srshl, sqrshl, sqdmull", r1[0] == 3 && r1[1] == -2 && r1[2] == -2 && r1[3] == 800 && r2[0] == 3 && r2[2] == 0x7fffffff &&
           r2[3] == 800 && r3[0] == 0x7fffffff && r3[1] == 40000 && r3[2] == -20000 && r3[3] == 24);
    }
}

static volatile int got_hup;
static void on_hup(int s) { (void)s; got_hup = 1; }
static long since(const struct timespec *t)
{
    struct timespec n;
    clock_gettime(CLOCK_MONOTONIC, &n);
    return (n.tv_sec - t->tv_sec) * 1000 + (n.tv_nsec - t->tv_nsec) / 1000000;
}

/* What the third reading of the engine found: terminals of programs like tmux. */
/* posix_spawn (a vfork child) with a session and terminal of its own: the terminal is the child's, not its parent's */
static void child_wait(void)
{
    sigset_t set, old;
    int good, status = 0;
    sigemptyset(&set); sigaddset(&set, SIGCHLD);
    sigprocmask(SIG_BLOCK, &set, &old);
    int pipefd[2];
    if (pipe(pipefd)) { ok("pipe for wait test", 0); sigprocmask(SIG_SETMASK, &old, NULL); return; }
    pid_t child = fork();
    if (!child) {
        char ch;
        close(pipefd[1]);
        _exit(read(pipefd[0], &ch, 1) == 1 ? 23 : 1);
    }
    good = child > 0 && waitpid(child, NULL, WNOHANG) == 0;
    close(pipefd[0]);
    if (child > 0) good &= write(pipefd[1], "x", 1) == 1;
    close(pipefd[1]);
    siginfo_t info = {0};
    ok("waitid with SIGCHLD blocked, WNOHANG and WNOWAIT",
       good && !waitid(P_PID, child, &info, WEXITED | WNOWAIT) &&
       info.si_pid == child && info.si_status == 23 && info.si_code == CLD_EXITED);
    ok("waitpid reaps exactly once",
       child > 0 && waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 23 &&
       waitpid(child, NULL, WNOHANG) < 0 && errno == ECHILD);
    sigprocmask(SIG_SETMASK, &old, NULL);
}

static void spawned_session(void)
{
    extern char **environ;
    char *av[] = { "/bin/sh", "-c", "echo hello > /dev/tty && sleep 1", NULL }, name[64], b[32];
    posix_spawn_file_actions_t fa; posix_spawnattr_t at; pid_t c = 0; int m = posix_openpt(O_RDWR | O_NOCTTY), st = -1, fg = 0, n = 0;
    struct pollfd pf = { m, POLLIN, 0 };
    grantpt(m); unlockpt(m); ptsname_r(m, name, sizeof name);
    posix_spawn_file_actions_init(&fa); posix_spawn_file_actions_addopen(&fa, 0, name, O_RDWR, 0);
    posix_spawnattr_init(&at); posix_spawnattr_setflags(&at, POSIX_SPAWN_SETSID);
    if (!posix_spawn(&c, av[0], &fa, &at, av, environ)) {
        if (poll(&pf, 1, 10000) == 1) n = (int)read(m, b, sizeof b);
        ioctl(m, TIOCGPGRP, &fg);
        waitpid(c, &st, 0);
    }
    ok("a spawned session's terminal is its own", n > 0 && !st && fg == c && c > 0);
    close(m);
}

static void third_review(void)
{
    int m, s, i, st, good, c, p[2];
    char b[4096];
    struct termios t;
    struct timespec t0;
    struct iovec v[2];
    static char big[1024], in[200000], want[200000];
    size_t n = 0, w = 0;

    /* writev to a terminal whose reader is slow: nothing lost, nothing twice */
    if (pty(&m, &s)) { ok("a terminal", 0); return; }
    tcgetattr(s, &t); cfmakeraw(&t); tcsetattr(s, TCSANOW, &t);
    fflush(stdout);
    if (!(c = fork())) {
        close(m);
        for (i = 0; i < 150; i++) {
            size_t left = 1000;
            char *q = big;
            int k;
            for (k = 0; k < 1000; k++) big[k] = (char)('a' + (i + k) % 26);
            while (left) {
                size_t h = left / 2;
                ssize_t r;
                v[0].iov_base = q; v[0].iov_len = h; v[1].iov_base = q + h; v[1].iov_len = left - h;
                if ((r = writev(s, v, 2)) < 0) _exit(1);
                q += r; left -= (size_t)r;
            }
        }
        _exit(0);
    }
    for (i = 0; i < 150000; i++) want[i] = (char)('a' + (i / 1000 + i % 1000) % 26);
    usleep(300000);
    fcntl(m, F_SETFL, O_NONBLOCK);
    clock_gettime(CLOCK_MONOTONIC, &t0);
    while (n < 150000 && since(&t0) < 15000) {
        ssize_t r = read(m, in + n, 3000 < sizeof in - n ? 3000 : sizeof in - n);
        if (r > 0) n += (size_t)r; else usleep(1000);
    }
    waitpid(c, &st, 0);
    ok("writev to a full terminal", n == 150000 && !memcmp(in, want, n) && !st);

    /* VMIN 0 with VTIME: back after that time without a key */
    t.c_cc[VMIN] = 0; t.c_cc[VTIME] = 3; tcsetattr(s, TCSANOW, &t);
    clock_gettime(CLOCK_MONOTONIC, &t0);
    i = (int)read(s, b, 1);
    ok("VTIME", !i && since(&t0) >= 250 && since(&t0) < 2000);

    /* letters typed before a password prompt are not part of the password */
    tcgetattr(s, &t); t.c_lflag |= ICANON | ISIG; t.c_iflag |= ICRNL; t.c_cc[VMIN] = 1; t.c_cc[VTIME] = 0; tcsetattr(s, TCSANOW, &t);
    if (write(m, "early", 5) != 5) ok("typed", 0);
    tcsetattr(s, TCSAFLUSH, &t);
    if (write(m, "pw\r", 3) != 3) ok("typed", 0);
    i = (int)read(s, b, sizeof b);
    ok("TCSAFLUSH drops half a line", i == 3 && !memcmp(b, "pw\n", 3));
    close(m); close(s);

    /* the master closes: the group in front is told, and a reader sees the end */
    if (pty(&m, &s) || pipe(p)) { ok("a terminal", 0); return; }
    fflush(stdout);
    if (!(c = fork())) {
        close(m); close(p[0]);
        setsid();
        ioctl(s, TIOCSCTTY, 0);
        signal(SIGHUP, on_hup);
        tcsetpgrp(s, getpid());
        if (write(p[1], "r", 1) != 1) _exit(9);
        i = (int)read(s, b, 1);
        if (i < 0 && errno == EINTR) i = (int)read(s, b, 1);
        for (st = 0; st < 100 && !got_hup; st++) usleep(10000);
        _exit((i <= 0 ? 0 : 1) + (got_hup ? 0 : 2) + (write(s, "x", 1) < 0 ? 0 : 4));
    }
    close(s); close(p[1]);
    if (read(p[0], b, 1) != 1) ok("the child", 0);
    usleep(50000);
    close(m);
    for (i = 0; i < 500 && !waitpid(c, &st, WNOHANG); i++) usleep(10000);
    if (i == 500) { kill(c, 9); waitpid(c, &st, 0); }
    if (!WIFEXITED(st) || WEXITSTATUS(st)) printf("     closed master: status %x\n", st);
    ok("a closed master hangs up", WIFEXITED(st) && !WEXITSTATUS(st));
    close(p[0]);

    /* a session of its own has no terminal; the caller keeps its own */
    fflush(stdout);
    if (!(c = fork())) { setsid(); i = open("/dev/tty", O_RDWR); _exit(i < 0 && errno == ENXIO ? 0 : 1); }
    waitpid(c, &st, 0);
    ok("setsid leaves the terminal", !st);
    ok("no /dev/binder", open("/dev/binder", O_RDWR) < 0 && errno == ENOENT);

    /* an edge-triggered entry that stays ready, in a set another thread's reads go on beside */
    {   int in2 = epoll_create1(0), fd = eventfd(1, EFD_NONBLOCK), turns = 0;
        struct epoll_event e = { EPOLLIN | EPOLLET, { 0 } };
        struct pollfd pf = { in2, POLLIN, 0 };
        struct timespec tw = { 0, 100000000 };
        epoll_ctl(in2, EPOLL_CTL_ADD, fd, &e);
        good = epoll_wait(in2, &e, 1, 1000) == 1;
        clock_gettime(CLOCK_MONOTONIC, &t0);
        while (since(&t0) < 500) { ppoll(&pf, 1, &tw, NULL); turns++; }
        printf("     half a second of ppoll on such a set: %d turns\n", turns);
        ok("ppoll on a set with an old edge sleeps", good && turns < 50);
        close(in2); close(fd);
    }
    (void)w;
}

/* timer_create with a signal: timeout(1) uses it; once and repeating, against the clock, stopped, not in a child. */
static volatile sig_atomic_t rang;
static void ring(int s) { rang += s == SIGUSR1 ? 1 : 100; }
static void timers(void)
{
    struct sigevent ev = { .sigev_notify = SIGEV_SIGNAL, .sigev_signo = SIGUSR1 };
    struct itimerspec v = { { 0, 0 }, { 0, 200000000 } }, o;
    struct timespec nap = { 1, 0 }, a, b;
    timer_t t, u;
    int st, pid;
    signal(SIGUSR1, ring); signal(SIGALRM, ring);
    ok("a timer is made", !timer_create(CLOCK_REALTIME, &ev, &t) && !timer_settime(t, 0, &v, NULL));
    clock_gettime(CLOCK_MONOTONIC, &a); st = nanosleep(&nap, NULL); clock_gettime(CLOCK_MONOTONIC, &b);
    ok("it rings in time and ends a sleep", rang == 1 && st == -1 && errno == EINTR && (b.tv_sec - a.tv_sec) * 1000 + (b.tv_nsec - a.tv_nsec) / 1000000 < 700);
    rang = 0; v.it_interval.tv_nsec = v.it_value.tv_nsec = 50000000; timer_settime(t, 0, &v, NULL);
    for (st = 0; st < 5; st++) { struct timespec s = { 0, 300000000 }; nanosleep(&s, NULL); }
    ok("again and again", rang >= 4);
    memset(&v, 0, sizeof v); timer_settime(t, 0, &v, &o); rang = 0; nap.tv_sec = 0; nap.tv_nsec = 200000000; nanosleep(&nap, NULL);
    ok("until it is stopped", !rang && o.it_interval.tv_nsec == 50000000);
    clock_gettime(CLOCK_MONOTONIC, &v.it_value); v.it_value.tv_sec += 1;
    timer_create(CLOCK_MONOTONIC, NULL, &u); timer_settime(u, TIMER_ABSTIME, &v, NULL); timer_gettime(u, &o);
    ok("against the clock", !o.it_value.tv_sec && o.it_value.tv_nsec > 500000000);
    if (!(pid = fork())) { struct timespec s = { 1, 300000000 }; rang = 0; _exit(nanosleep(&s, NULL) || rang); }
    waitpid(pid, &st, 0); ok("a child has none of them", !st && rang == 100);
    timer_delete(t); timer_delete(u); signal(SIGUSR1, SIG_DFL); signal(SIGALRM, SIG_DFL);
}

/* A program that wants an X display waits until it is there (LXRUN_DISPLAY=41); no other number does. */
static void displays(void)
{
    struct sockaddr_un un = { .sun_family = AF_UNIX };
    struct timespec half = { 0, 500000000 }, a, b;
    char c = 0;
    int fd, s, pid;
    mkdir("/tmp/.X11-unix", 0777); unlink("/tmp/.X11-unix/X41");
    if (!(pid = fork())) {
        nanosleep(&half, NULL);
        if ((s = bound("/tmp/.X11-unix/X41")) < 0 || (fd = accept(s, NULL, NULL)) < 0) _exit(1);
        write(fd, "x", 1); _exit(0);
    }
    clock_gettime(CLOCK_MONOTONIC, &a);
    strcpy(un.sun_path, "/tmp/.X11-unix/X41"); fd = socket(AF_UNIX, SOCK_STREAM, 0);
    ok("a display is waited for", !connect(fd, (struct sockaddr *)&un, sizeof un) && read(fd, &c, 1) == 1 && c == 'x');
    clock_gettime(CLOCK_MONOTONIC, &b); close(fd); waitpid(pid, NULL, 0);
    ok("no longer than it takes", b.tv_sec - a.tv_sec < 3);
    /* one that is there is found by its abstract name too (other distributions' programs) */
    unlink("/tmp/.X11-unix/X41"); s = bound("/tmp/.X11-unix/X41"); memset(un.sun_path, 0, sizeof un.sun_path);
    strcpy(un.sun_path + 1, "/tmp/.X11-unix/X41"); fd = socket(AF_UNIX, SOCK_STREAM, 0);
    ok("by its abstract name too", s >= 0 && !connect(fd, (struct sockaddr *)&un, 2 + 1 + strlen("/tmp/.X11-unix/X41")));
    close(fd); close(s); unlink("/tmp/.X11-unix/X41");
    strcpy(un.sun_path, "/tmp/.X11-unix/X42"); fd = socket(AF_UNIX, SOCK_STREAM, 0);
    ok("another number: none", connect(fd, (struct sockaddr *)&un, sizeof un) && errno == ENOENT); close(fd);
}

static int reads_at(int dir, const char *name, const char *expected)
{
    char bytes[16];
    int fd = openat(dir, name, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    ssize_t n = read(fd, bytes, sizeof bytes);
    close(fd);
    return n == (ssize_t)strlen(expected) && !memcmp(bytes, expected, (size_t)n);
}

static void path_checks(void)
{
    struct stat st;
    char dir[] = "/tmp/path-test-XXXXXX", absolute[128];
    int d, fd, good;
    if (!mkdtemp(dir) || (d = open(dir, O_RDONLY | O_DIRECTORY)) < 0) {
        ok("create a directory for stat tests", 0);
        return;
    }
    fd = openat(d, "file", O_CREAT | O_WRONLY, 0644);
    good = fd >= 0 && write(fd, "abc", 3) == 3;
    if (fd >= 0) close(fd);
    snprintf(absolute, sizeof absolute, "%s/file", dir);
    ok("stat absolute path, dirfd, dots and root", good &&
       !stat(absolute, &st) && st.st_size == 3 &&
       !fstatat(d, "file", &st, 0) && st.st_size == 3 &&
       !fstatat(d, "./file", &st, 0) && st.st_size == 3 &&
       !stat("/", &st) && S_ISDIR(st.st_mode));
    ok("stat follows guest links and lstat keeps the final link",
       !symlinkat("file", d, "link") && !symlinkat(dir, d, "parent") &&
       !fstatat(d, "link", &st, AT_SYMLINK_NOFOLLOW) && S_ISLNK(st.st_mode) &&
       !fstatat(d, "parent/link", &st, 0) && st.st_size == 3 &&
       !fstatat(d, "parent/file", &st, AT_SYMLINK_NOFOLLOW) && st.st_size == 3);
    ok("read-only openat with dirfd, guest links, dots and a mount",
       reads_at(d, "file", "abc") && reads_at(d, "parent/link", "abc") &&
       reads_at(d, "./file", "abc") && reads_at(d, "/mnt/ro/k.md", "keep\n"));
    fd = openat(d, "link", O_RDONLY | O_NOFOLLOW);
    ok("read-only openat respects O_NOFOLLOW", fd < 0 && errno == ELOOP);
    if (fd >= 0) close(fd);
#ifdef SYS_statx
    uint64_t sx[32] = {0};
    ok("statx on a regular file and a mounted file",
       !syscall(SYS_statx, d, "file", 0, 0x7ff, sx) && sx[5] == 3 &&
       !syscall(SYS_statx, AT_FDCWD, "/mnt/ro/k.md", 0, 0x7ff, sx) && sx[5] == 5);
#endif
    ok("stat sees a rename and a dangling link",
       !renameat(d, "file", d, "moved") && stat(absolute, &st) < 0 && errno == ENOENT &&
       fstatat(d, "link", &st, 0) < 0 && errno == ENOENT &&
       !fstatat(d, "link", &st, AT_SYMLINK_NOFOLLOW) && S_ISLNK(st.st_mode) &&
       !fstatat(d, "moved", &st, 0) && st.st_size == 3);
    fd = openat(d, "link", O_RDONLY);
    ok("read-only openat sees a dangling link", fd < 0 && errno == ENOENT);
    if (fd >= 0) close(fd);
    fd = openat(d, "file", O_CREAT | O_EXCL | O_WRONLY, 0644);
    good = fd >= 0 && write(fd, "new", 3) == 3;
    if (fd >= 0) close(fd);
    ok("read-only openat sees the replacement", good && reads_at(d, "link", "new") && reads_at(d, "moved", "abc"));
    unlinkat(d, "moved", 0); unlinkat(d, "file", 0);
    unlinkat(d, "link", 0); unlinkat(d, "parent", 0);
    close(d); rmdir(dir);
}

int main(void)
{
    long ms;
    int m0, s0, m, s, i, good = 1, fd, p[2];
    struct timespec ts[2] = { { 1, 0 }, { 1, 0 } };
    char *a, b[16];
    pid_t c;

    setvbuf(stdout, NULL, _IONBF, 0);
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

    pipe_readiness();
    ms = pipe(p) ? -1 : asks(p[0], p[1], 0); printf("     500 answers through a pipe: %ld ms\n", ms);
    ok("a waiting thread hears at once (pipe, select)", ms >= 0 && ms < 400);
    fd = eventfd(0, 0); ms = asks(fd, fd, 1); printf("     500 answers through an eventfd: %ld ms\n", ms);
    ok("a waiting thread hears at once (eventfd, poll)", ms >= 0 && ms < 400);
    fflush(stdout);
    second_review();
    fflush(stdout);
    third_review();
    fflush(stdout);
    child_wait();
    spawned_session();
    fflush(stdout);
    path_checks();
    names();
    fflush(stdout);
    displays();
    fflush(stdout);
    timers();
    return bad;
}
