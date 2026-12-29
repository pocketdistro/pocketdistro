/* The app's bridge to the core: see engine.h. */
#define _DARWIN_C_SOURCE
#include "engine.h"
#include "../../core/proc.h"
#include "../../core/tty.h"
#include "untar.h"

#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <resolv.h>
#include <stdio.h>
#include <stdlib.h>
#include <limits.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

struct lx_session {
    int tag;                                                       /* (lx_session_whole) */
    struct aoi_proc *p;
    struct aoi_tty *tty;
    char snap[1024];
    void (*cleanup)(void *ctx);
    void (*exited)(void *ctx);
    void *ctx;
    unsigned refs;
    int closing;
    pthread_mutex_t mu;                                            /* p: its thread frees it when the shell ends, */
};                                                                 /* while the app may be asking about it */

static char g_root[1024];
static FILE *g_trace;

void lx_engine_trace(const char *path)
{
    char child[1100];
    if (!(g_trace = fopen(path, "w"))) return;
    setvbuf(g_trace, NULL, _IOLBF, 0);
    snprintf(child, sizeof child, "%s.children", path);
    setenv("AOI_CHILD_TRACE", child, 1);                           /* (vfork + execve children: core/proc.c) */
}

static void write_resolv(const char *root)
{
    char path[1100];
    FILE *f;
    struct __res_state rs;
    int n = 0;
    snprintf(path, sizeof path, "%s/etc/resolv.conf", root);
    unlink(path);
    if (!(f = fopen(path, "w"))) return;
    memset(&rs, 0, sizeof rs);
    if (res_ninit(&rs) == 0) {
        union res_sockaddr_union sv[4];
        int i, k = res_getservers(&rs, sv, 4);
        for (i = 0; i < k; i++) {
            char a[64];
            if (sv[i].sin.sin_family == AF_INET && inet_ntop(AF_INET, &sv[i].sin.sin_addr, a, sizeof a)) {
                fprintf(f, "nameserver %s\n", a);
                n++;
            }
        }
        res_ndestroy(&rs);
    }
    /* a public server after the phone's own, and short timeouts: glibc waited 5 s on each
     * server that did not answer (a root kept the file of the network it was written on).
     * single-request-reopen: the A and AAAA questions one after the other, each on its own
     * socket - sent together (sendmmsg), one answer got lost on some networks (an ISP's
     * resolver here) and every lookup waited out the timeout: 6.4 s instead of 0.03 */
    if (n < 3) fprintf(f, "nameserver 1.1.1.1\n");
    if (!n) fprintf(f, "nameserver 8.8.8.8\n");
    fprintf(f, "options single-request-reopen timeout:1 attempts:2\n");
    fclose(f);
}

void lx_engine_init(const char *root)
{
    snprintf(g_root, sizeof g_root, "%s", root);
    aoi_proc_raise_nofile();                                      /* every guest process's fds are this app's */
    write_resolv(root);
    aoi_proc_zygote("/usr/bin/dnf-3", "/usr/bin/python3", "/usr/lib/lxzygote/zygote-dnf.py",   /* dnf's fast start */
                    "/usr/lib/python3.12/site-packages,/usr/lib64/python3.12/site-packages,"     /* (Distros.swift installFastStart; */
                    "/usr/lib/python3.12/site-packages/dnf,/usr/lib64/python3.12/site-packages/libdnf,"   /* a new snapshot when */
                    "/usr/lib64/python3.12/site-packages/hawkey,/usr/lib64/python3.12/site-packages/rpm," /* these or what it maps */
                    "/usr/lib64/python3.12");                                                  /* change) */
}

void lx_engine_bind_files(const char *host)
{
    char d[1100];
    snprintf(d, sizeof d, "%s/root/Files", g_root);              /* (so that ls /root shows it) */
    mkdir(d, 0755);
    aoi_proc_bind("/root/Files", host);
}

int lx_engine_link(const char *guest, const char *host, int ro)
{
    int rc = aoi_proc_mount(guest, host, ro);
    if (!rc && host && g_root[0]) aoi_proc_mount_points(g_root);
    return rc;
}

void lx_engine_prepare_root(const char *root)
{
    char d[1100];
    aoi_proc_mount_points(root);
    write_resolv(root);
    snprintf(d, sizeof d, "%s/root", root);
    mkdir(d, 0700);
    snprintf(d, sizeof d, "%s/root/Files", root);
    mkdir(d, 0755);
}

static int add_listener(int fd, int *ports, char *names, int n)
{
    int acc = 0, type = 0, port = 0;
    socklen_t l = sizeof type;
    struct sockaddr_storage sa;
    socklen_t sl = sizeof sa;
    if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &l) || type != SOCK_STREAM) return n;
    l = sizeof acc;
    int known = !getsockopt(fd, SOL_SOCKET, SO_ACCEPTCONN, &acc, &l);
    if (known && !acc) return n;
    if (getsockname(fd, (struct sockaddr *)&sa, &sl)) return n;
    if (sa.ss_family == AF_INET) port = ntohs(((struct sockaddr_in *)&sa)->sin_port);
    else if (sa.ss_family == AF_INET6) port = ntohs(((struct sockaddr_in6 *)&sa)->sin6_port);
    if (!port) return n;
#if defined(__APPLE__) && defined(TCP_CONNECTION_INFO)
    /* Darwin can return ENOPROTOOPT for SO_ACCEPTCONN. Check the TCP
     * state instead of guessing from the port (including bind to port 0).
     * TCPS_LISTEN is 1 in Darwin's tcp_fsm.h, not shipped in the iOS SDK. */
    if (!known) {
        struct tcp_connection_info tcp;
        l = sizeof tcp;
        if (!getsockopt(fd, IPPROTO_TCP, TCP_CONNECTION_INFO, &tcp, &l) && l) {
            if (tcp.tcpi_state != 1) return n;
            known = 1;
        }
    }
#endif
    if (!known) {                                               /* neither query available */
        struct sockaddr_storage peer;
        socklen_t pl = sizeof peer;
        if (!getpeername(fd, (struct sockaddr *)&peer, &pl) || errno != ENOTCONN || port >= 49152) return n;
    }
    for (int i = 0; i < n; i++) if (ports[i] == port) return n;
    ports[n] = port;
    if (aoi_proc_listener_name(port, names + 40 * n, 40)) names[40 * n] = 0;
    return n + 1;
}

int lx_engine_listening(int *ports, char *names, int max)
{
    int n = 0;
    /* The live descriptor list also includes WebKit bridge and proxy sockets.
     * Recheck each socket's current state: a remembered fd can be reused. */
    DIR *dir = opendir("/dev/fd");
    if (dir) {
        int visible = 0, complete = 0;
        while (n < max) {
            errno = 0;
            struct dirent *entry = readdir(dir);
            if (!entry) { complete = !errno; break; }
            if (entry->d_name[0] < '0' || entry->d_name[0] > '9') continue;
            int fd = atoi(entry->d_name);
            if (fd == dirfd(dir)) { visible = 1; continue; }
            n = add_listener(fd, ports, names, n);
        }
        closedir(dir);
        if (n == max || (complete && visible)) return n;
    }
    /* Some sandboxes hide /dev/fd. Retain the bounded fallback there. */
    struct rlimit rl;
    int top = 16384;
    if (!getrlimit(RLIMIT_NOFILE, &rl) && rl.rlim_cur < (rlim_t)top) top = (int)rl.rlim_cur;
    for (int fd = 0; fd < top && n < max; fd++) n = add_listener(fd, ports, names, n);
    return n;
}

/* ---------- displays for the programs of a tab ---------- */

static struct { int asked, no; time_t at; } g_disp[LX_DISPLAYS];
static pthread_mutex_t g_disp_mu = PTHREAD_MUTEX_INITIALIZER;
static void (*g_disp_wanted)(int display, const char *program);

/* Programs that only look for a display in passing (a clipboard, a setting, a bus): none for them. */
static int only_looks(const char *name)
{
    static const char *const l[] = { "xclip", "xsel", "xset", "xdpyinfo", "xprop", "xhost", "xrdb", "xrandr", "xwininfo", "xlsclients", "xauth",
        "vi", "vim", "vim.basic", "vim.gtk3", "vimdiff", "nvim", "dbus-launch", "at-spi-bus-launcher", "dbus-daemon", NULL };
    int k;
    for (k = 0; l[k]; k++) if (!strcmp(l[k], name)) return 1;
    return 0;
}

static int display_wanted(int display, const char *program)
{
    int k = display - LX_DISPLAY0, call = 0, wait;
    time_t now = time(NULL);
    if (k < 0 || k >= LX_DISPLAYS || !g_disp_wanted || only_looks(program)) return 0;
    pthread_mutex_lock(&g_disp_mu);
    if (g_disp[k].no && now - g_disp[k].at > 1) g_disp[k].no = 0;  /* (all that waited have heard it) */
    wait = !g_disp[k].no;
    if (wait && !g_disp[k].asked) { g_disp[k].asked = 1; call = 1; }
    pthread_mutex_unlock(&g_disp_mu);
    if (call) g_disp_wanted(display, program);
    return wait;
}

void lx_engine_displays(void (*wanted)(int display, const char *program))
{
    g_disp_wanted = wanted;
    aoi_display_wanted = display_wanted;
}

void lx_engine_no_display(int display)
{
    int k = display - LX_DISPLAY0;
    if (k < 0 || k >= LX_DISPLAYS) return;
    pthread_mutex_lock(&g_disp_mu);
    g_disp[k].asked = 0; g_disp[k].no = 1; g_disp[k].at = time(NULL);
    pthread_mutex_unlock(&g_disp_mu);
}

const char *lx_unpack(const char *archive, const char *dir, unsigned long *files,
                      void (*progress)(void *ctx, double f), void *ctx)
{
    return aoi_untar_gz_progress(archive, dir, files, progress, ctx);
}

/* Resolve host aliases (such as iOS /var) once per shell. Darwin can then
 * check the common no-symlinks stat path in one lookup. Guest links still
 * go through the guest resolver, relative to this root. */
static const char *session_root(const char *root, char canonical[PATH_MAX])
{
    if (!root || !*root) root = g_root;
    return realpath(root, canonical) && strlen(canonical) < AOI_PATH ? canonical : root;
}

static const char *const shell_env[] = {
    "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games", "HOME=/root", "USER=root", "LOGNAME=root",
    "SHELL=/bin/bash", "TERM=xterm-256color", "COLORTERM=truecolor", "LANG=C.UTF-8",
    "PROMPT_COMMAND=history -a",                                   /* the history survives the app being closed */
    "DEBCONF_NOWARNINGS=yes", NULL };

static lx_session *session_new(void (*exited)(void *), void *ctx)
{
    lx_session *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->p = calloc(1, sizeof *s->p);
    if (!s->p || pthread_mutex_init(&s->mu, NULL)) { free(s->p); free(s); return NULL; }
    s->exited = exited;
    s->ctx = ctx;
    s->refs = 1;
    return s;
}

void lx_session_set_cleanup(lx_session *s, void (*cleanup)(void *))
{
    s->cleanup = cleanup;                                          /* caller still owns a reference */
}

void lx_session_release(lx_session *s)
{
    if (!s || __atomic_sub_fetch(&s->refs, 1, __ATOMIC_ACQ_REL)) return;
    aoi_tty_release(s->tty);
    if (s->cleanup) s->cleanup(s->ctx);
    pthread_mutex_destroy(&s->mu);
    free(s);
}

static void session_free_proc(struct aoi_proc *p)
{
    for (int i = 0; i < 3; i++)                                    /* (aoi_proc_free keeps fds 0-2: its terminal) */
        if (p->fd[i].used && p->fd[i].host > 2) { close(p->fd[i].host); p->fd[i].used = 0; }
    aoi_proc_free(p);
    free(p);
}

static lx_session *session_failed(lx_session *s)
{
    session_free_proc(s->p);
    aoi_tty_retire(s->tty);
    lx_session_release(s);
    return NULL;
}

static void *sess_main(void *arg)
{
    lx_session *s = arg;
    struct aoi_proc *p;
    int notify;
    for (;;) {
        enum aoi_stop st = aoi_proc_run(s->p, 0);
        if (st == AOI_RUN && !s->p->stop_request) continue;
        break;
    }
    pthread_mutex_lock(&s->mu);
    p = s->p;
    s->p = NULL;
    notify = !s->closing;
    pthread_mutex_unlock(&s->mu);
    if (notify && s->exited) s->exited(s->ctx);
    session_free_proc(p);
    aoi_tty_retire(s->tty);
    lx_session_release(s);                                         /* worker */
    return NULL;
}

static lx_session *session_launch(lx_session *s)
{
    pthread_t th;
    pthread_attr_t at;
    if (pthread_attr_init(&at)) return session_failed(s);
    s->refs = 2;                                                  /* caller and detached worker */
    int failed = pthread_attr_setstacksize(&at, 8u << 20) ||
                 pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED) ||
                 pthread_create(&th, &at, sess_main, s);
    pthread_attr_destroy(&at);
    if (failed) { s->refs = 1; return session_failed(s); }
    return s;
}

lx_session *lx_session_start(const char *root, const char *snap, int cols, int rows,
                             void (*out)(void *ctx, const char *s, size_t n),
                             void (*exited)(void *ctx), void *ctx, int service, int *resumed)
{
    lx_session *s;
    const char *argv[] = { "/bin/bash", "-l", NULL };
    char display[24];
    const char *env[sizeof shell_env / sizeof *shell_env + 1];
    char bash[1100], canonical[PATH_MAX];
    struct stat bs;
    size_t k;
    root = session_root(root, canonical);
    for (k = 0; k < sizeof shell_env / sizeof *shell_env; k++) env[k] = shell_env[k];
    if (service) env[k - 1] = "LXTERM_SERVICE=1";                  /* (a program's window: it starts no systemctl services, they would end with it) */
    else {                                                         /* a tab: a program with windows finds a display (lx_engine_displays) */
        static int tabs;
        snprintf(display, sizeof display, "DISPLAY=:%d", LX_DISPLAY0 + __atomic_fetch_add(&tabs, 1, __ATOMIC_RELAXED) % LX_DISPLAYS);
        env[k - 1] = display;
    }
    env[k] = NULL;
    snprintf(bash, sizeof bash, "%s/bin/bash", root);
    if (lstat(bash, &bs)) {                                        /* no bash (Alpine): its own shell */
        argv[0] = "/bin/sh";
        for (k = 0; env[k]; k++) if (!strncmp(env[k], "SHELL=", 6)) env[k] = "SHELL=/bin/sh";
    }
    if (!(s = session_new(exited, ctx))) return NULL;
    snprintf(s->snap, sizeof s->snap, "%s", snap ? snap : "");
    if (!(s->tty = aoi_tty_retain(aoi_tty_new(out, ctx, cols, rows)))) return session_failed(s);
    *resumed = 0;
    if (snap && *snap && aoi_snap_this_build(snap) && !aoi_snap_load(s->p, snap, root, NULL)) {
        aoi_proc_attach_tty_to(s->p, s->tty);                     /* its terminal is this session's now */
        {   /* a shell is saved only while it waits at its prompt, in readline, which had the
             * terminal in character mode; the new terminal starts in line mode, so keys showed
             * as ^[[D until Enter made bash set it again */
            uint8_t tio[44];
            uint32_t lflag;
            aoi_tty_get(s->tty, tio);
            memcpy(&lflag, tio + 12, 4);
            lflag &= ~(uint32_t)(0x2 | 0x8 | 0x40);                /* ICANON, ECHO, ECHONL */
            memcpy(tio + 12, &lflag, 4);
            tio[17 + 6] = 1; tio[17 + 5] = 0;                      /* VMIN 1, VTIME 0 */
            aoi_tty_set(s->tty, tio, 36, 0);
        }
        *resumed = 1;
    } else {
        memset(s->p, 0, sizeof *s->p);
        if (aoi_proc_exec(s->p, root, argv[0], 2, argv, env)) return session_failed(s);
        aoi_proc_linux(s->p, "/root");
        aoi_proc_attach_tty_to(s->p, s->tty);
    }
    if (g_trace) { s->p->trace = g_trace; s->p->log = g_trace; s->p->trace_shared = 1; }
    return session_launch(s);
}

lx_session *lx_session_run(const char *root, const char *command,
                           void (*out)(void *ctx, const char *s, size_t n), void (*exited)(void *ctx), void *ctx)
{
    lx_session *s;
    const char *argv[] = { "/bin/bash", "-lc", command, NULL };
    const char *env[sizeof shell_env / sizeof *shell_env + 1];
    char bash[1100], canonical[PATH_MAX];
    struct stat bs;
    size_t k;
    root = session_root(root, canonical);
    for (k = 0; k < sizeof shell_env / sizeof *shell_env; k++) env[k] = shell_env[k];
    env[k - 1] = "LXTERM_QUIET=1";                                 /* (no welcome text in a command's output) */
    env[k] = NULL;
    snprintf(bash, sizeof bash, "%s/bin/bash", root);
    if (lstat(bash, &bs)) {
        argv[0] = "/bin/sh";
        for (k = 0; env[k]; k++) if (!strncmp(env[k], "SHELL=", 6)) env[k] = "SHELL=/bin/sh";
    }
    if (!(s = session_new(exited, ctx))) return NULL;
    if (!(s->tty = aoi_tty_retain(aoi_tty_new(out, ctx, 120, 40)))) return session_failed(s);
    {   /* plain text out: no \r added before \n (OPOST off) */
        uint8_t tio[44];
        uint32_t of;
        aoi_tty_get(s->tty, tio);
        memcpy(&of, tio + 4, 4); of &= ~(uint32_t)1; memcpy(tio + 4, &of, 4);
        aoi_tty_set(s->tty, tio, 36, 0);
    }
    if (aoi_proc_exec(s->p, root, argv[0], 3, argv, env)) return session_failed(s);
    aoi_proc_linux(s->p, "/root");
    aoi_proc_attach_tty_to(s->p, s->tty);
    return session_launch(s);
}

void lx_session_input(lx_session *s, const char *b, size_t n) { if (s && s->tty) { aoi_tty_input(s->tty, b, n); aoi_wake_seq++; } }   /* (a reader waiting on it looks again now, first) */
size_t lx_session_pending(lx_session *s) { return s && s->tty ? aoi_tty_pending(s->tty) : 0; }
void lx_session_resize(lx_session *s, int cols, int rows) { if (s && s->tty && cols > 0 && rows > 0) aoi_tty_resize(s->tty, cols, rows); }

int lx_session_save(lx_session *s)
{
    struct stat st;
    time_t before = time(NULL);
    int i;
    if (!s || !s->snap[0]) return -1;
    pthread_mutex_lock(&s->mu);
    if (!s->p) { pthread_mutex_unlock(&s->mu); return -1; }
    if (aoi_proc_children(s->p) || s->p->stopped) { pthread_mutex_unlock(&s->mu); return 1; }   /* a program runs in it: not now */
    snprintf(s->p->snap_path, sizeof s->p->snap_path, "%s", s->snap);
    s->p->snap_request = 1;
    pthread_mutex_unlock(&s->mu);
    for (i = 0; i < 400; i++) {
        int wait;
        pthread_mutex_lock(&s->mu);
        if (!s->p) { pthread_mutex_unlock(&s->mu); return -1; }
        wait = s->p->snap_path[0] != 0;
        pthread_mutex_unlock(&s->mu);
        if (!wait) break;
        usleep(10000);
    }
    if (i == 400) return 1;
    return !stat(s->snap, &st) && st.st_mtime >= before - 1 ? 0 : -1;
}

void lx_session_title(lx_session *s, char *out, size_t n)
{
    if (!s || !s->tty || aoi_proc_name_of_pgrp(aoi_tty_fg(s->tty), out, n)) snprintf(out, n, "bash");
}

int lx_session_cwd(lx_session *s, char *out, size_t n)
{
    int r;
    if (!s || !s->tty) return -1;
    if (!aoi_proc_cwd_of_pgrp(aoi_tty_fg(s->tty), out, n)) return 0;
    pthread_mutex_lock(&s->mu);
    r = s->p ? aoi_proc_cwd_of_pgrp(s->p->pgid, out, n) : -1;      /* (its leader is gone: the shell's) */
    pthread_mutex_unlock(&s->mu);
    return r;
}

void lx_session_whole(lx_session *s)
{
    if (!s) return;
    pthread_mutex_lock(&s->mu);
    if (s->p && !s->tag) s->tag = aoi_proc_tag(s->p);
    pthread_mutex_unlock(&s->mu);
}

void lx_session_close(lx_session *s)
{
    int sid = 0, tag;
    if (!s) return;
    pthread_mutex_lock(&s->mu);
    s->closing = 1;
    tag = s->tag;
    if (s->p) { s->p->stop_request = 1; sid = s->p->sid; }
    pthread_mutex_unlock(&s->mu);
    if (sid) aoi_proc_kill_session(sid, 9);
    aoi_proc_kill_tag(tag, 9);                                  /* (also when the program ended by itself: its helpers) */
}
