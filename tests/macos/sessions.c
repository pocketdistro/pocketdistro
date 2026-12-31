/* Keep handles alive across worker exit, and retire terminals during output.
 * Run under AddressSanitizer with tests/macos/run.sh. */
#include "core/proc.h"
#include "core/tty.h"
#include "lxios/LxTerm/engine.h"

#include <arpa/inet.h>
#include <assert.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

static void take(dispatch_semaphore_t sem)
{
    assert(!dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)));
}

struct blocked {
    struct aoi_tty *tty;
    dispatch_semaphore_t entered, resume, retired;
};

static void paused(void *ctx, const char *s, size_t n)
{
    struct blocked *b = ctx;
    assert(n == 3 && !memcmp(s, "a\r\n", n));
    dispatch_semaphore_signal(b->entered);
    take(b->resume);
}

static void *writer(void *ctx)
{
    struct blocked *b = ctx;
    assert(aoi_tty_write(b->tty, "a\n", 2) == 2);
    aoi_tty_release(b->tty);
    return NULL;
}

static void *retire(void *ctx)
{
    struct blocked *b = ctx;
    aoi_tty_retire(b->tty);
    dispatch_semaphore_signal(b->retired);
    return NULL;
}

static void terminal_lifetime(void)
{
    struct aoi_tty *console = aoi_tty_new(NULL, NULL, 80, 24);
    assert(console && console == aoi_console);
    aoi_tty_retire(console);
    struct blocked b = { .entered = dispatch_semaphore_create(0), .resume = dispatch_semaphore_create(0),
                         .retired = dispatch_semaphore_create(0) };
    b.tty = aoi_tty_retain(aoi_tty_new(paused, &b, 80, 24));
    assert(b.tty);
    int index = aoi_tty_index(b.tty);
    int fd = aoi_tty_host_fd(b.tty, 0);
    int copy = dup(fd);
    assert(fd >= 0 && copy >= 0);
    close(fd);
    pthread_t writing, closing;
    assert(!pthread_create(&writing, NULL, writer, &b));
    take(b.entered);
    assert(!pthread_create(&closing, NULL, retire, &b));
    assert(dispatch_semaphore_wait(b.retired, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC)));
    dispatch_semaphore_signal(b.resume);
    take(b.retired);
    assert(!pthread_join(writing, NULL) && !pthread_join(closing, NULL));
    int master = 1;
    struct aoi_tty *pinned = aoi_tty_of_host(copy, &master);
    assert(pinned == b.tty && !master);
    assert(aoi_tty_write(pinned, "no more callbacks", 17) == 17);
    close(copy);
    /* Force slot reuse while a syscall still holds a reference. */
    struct aoi_tty *pool[AOI_TTYS - 1];
    for (int i = 0; i < AOI_TTYS - 1; i++) assert((pool[i] = aoi_tty_new(NULL, NULL, 80, 24)));
    struct aoi_tty *next = aoi_tty_get_index(index);
    assert(next && next != pinned);
    assert(aoi_tty_host_fd(pinned, 0) < 0);
    aoi_tty_release(next);
    aoi_tty_release(pinned);
    for (int i = 0; i < AOI_TTYS - 1; i++) aoi_tty_retire(pool[i]);
    dispatch_release(b.entered);
    dispatch_release(b.resume);
    dispatch_release(b.retired);
    puts("PASS in-flight callback, dup, retirement and slot reuse");
}

static void *wait_for_input(void *ctx)
{
    struct blocked *b = ctx;
    dispatch_semaphore_signal(b->entered);
    assert(aoi_tty_wait_input(b->tty, 1000000000));
    return NULL;
}

static void terminal_input(void)
{
    struct blocked b = { .tty = aoi_tty_new(NULL, NULL, 80, 24), .entered = dispatch_semaphore_create(0) };
    struct aoi_tty *other = aoi_tty_new(NULL, NULL, 80, 24);
    char buf[8];
    assert(b.tty && other);
    aoi_tty_input(other, "two\n", 4);
    aoi_tty_input(b.tty, "one", 3);
    assert(!aoi_tty_wait_input(b.tty, 1000000));   /* incomplete canonical line */
    assert(aoi_tty_wait_input(other, 1000000));   /* data arrived before the wait */
    pthread_t thread;
    assert(!pthread_create(&thread, NULL, wait_for_input, &b));
    take(b.entered);
    aoi_tty_input(b.tty, "\n", 1);
    assert(!pthread_join(thread, NULL));
    assert(aoi_tty_read(b.tty, buf, sizeof buf) == 4 && !memcmp(buf, "one\n", 4));
    assert(aoi_tty_read(other, buf, sizeof buf) == 4 && !memcmp(buf, "two\n", 4));
    aoi_tty_input(b.tty, "\004", 1);
    assert(aoi_tty_wait_input(b.tty, 1000000));
    assert(aoi_tty_read(b.tty, buf, sizeof buf) == 0 && !aoi_tty_readable(b.tty));
    aoi_tty_retire(b.tty);
    aoi_tty_retire(other);
    dispatch_release(b.entered);
    puts("PASS terminal wait, independent readers, canonical input and EOF");
}

struct command {
    dispatch_semaphore_t done, cleaned;
    atomic_int exited, disposed, bytes;
};

static void output(void *ctx, const char *s, size_t n)
{
    struct command *c = ctx;
    assert(!atomic_load(&c->disposed) && s);
    atomic_fetch_add(&c->bytes, (int)n);
}

static void ended(void *ctx)
{
    struct command *c = ctx;
    assert(!atomic_load(&c->disposed) && !atomic_exchange(&c->exited, 1));
    dispatch_semaphore_signal(c->done);
}

static void cleanup(void *ctx)
{
    struct command *c = ctx;
    assert(!atomic_exchange(&c->disposed, 1));
    dispatch_semaphore_signal(c->cleaned);
}

static void commands(const char *root)
{
    for (int i = 0; i < 80; i++)
        assert(!lx_session_run("/nonexistent-lxrun-test-root", "true", NULL, NULL, NULL));
    for (int i = 0; i < 96; i++) {
        struct command c = { .done = dispatch_semaphore_create(0), .cleaned = dispatch_semaphore_create(0) };
        const char *cmd = i % 4 == 0 ? "while :; do echo printing; done" :
                          i % 4 == 1 ? "(sleep 0.05; echo late) & echo early" : "echo ok";
        lx_session *s = lx_session_run(root, cmd, output, ended, &c);
        assert(s);
        if (i % 4 == 2) take(c.done);   /* exit may precede cleanup registration */
        lx_session_set_cleanup(s, cleanup);
        if (i % 4 == 0) {
            usleep(15000);
            lx_session_close(s);
            lx_session_close(s);
        } else if (i % 4 == 2) {
            char title[64];
            lx_session_title(s, title, sizeof title);
            lx_session_resize(s, 90, 50);
            lx_session_pending(s);
            assert(lx_session_save(s) < 0);
        }
        lx_session_release(s);
        take(c.cleaned);
        if (i % 4) assert(atomic_load(&c.exited) && atomic_load(&c.bytes) > 0);
        dispatch_release(c.done);
        dispatch_release(c.cleaned);
    }
    puts("PASS 80 failed starts and 96 exits, early releases, closes and background writers");
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    setbuf(stdout, NULL);
    aoi_proc_raise_nofile();
    terminal_lifetime();
    terminal_input();
    commands(argv[1]);
    return 0;
}
