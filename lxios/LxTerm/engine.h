/* The bridge between the SwiftUI app and the core: Debian sessions, each a shell on a
 * terminal (core/tty.c) running in a host thread of its own, saved to and resumed from
 * snapshots (core/snap.c). Plain C so Swift can call it through the bridging header. */
#ifndef LX_ENGINE_H
#define LX_ENGINE_H

#include <stddef.h>

typedef struct lx_session lx_session;

/* Debugging: every syscall of every process to this file (call before any session). */
void lx_engine_trace(const char *path);

/* Once per launch: the root (unpacked), DNS servers for it, the fd limit. */
void lx_engine_init(const char *root);
/* The guest's /root/Files is `host` (the folder shared with the Files app). */
void lx_engine_bind_files(const char *host);
/* A folder the user linked (Settings > Linked Folders): `host` at `guest` in every distribution,
 * now and for the shells already running; ro: read only. host NULL: no longer. 0, or -1. */
int lx_engine_link(const char *guest, const char *host, int ro);
/* Another distribution's root, before its first session: DNS servers, /root/Files. */
void lx_engine_prepare_root(const char *root);
/* The TCP ports listened on in this app (servers in any shell, either engine): up to max
 * ports, each with the program that listens in names (40 bytes each, "" if unknown). Returns how many. */
int lx_engine_listening(int *ports, char *names, int max);
/* Windows for programs started in a tab: each tab's DISPLAY is one of LX_DISPLAYS numbers from
 * LX_DISPLAY0 on, served by nobody until a program connects. Then wanted is called, once (any
 * thread; program: its name), and the program waits until the display is there or
 * lx_engine_no_display says that it will not come (the program is told so, as if there were none). */
#define LX_DISPLAY0 40
#define LX_DISPLAYS 20
void lx_engine_displays(void (*wanted)(int display, const char *program));
void lx_engine_no_display(int display);

/* Unpacks a .tar.gz root into dir. NULL, or what went wrong; *files counts regular files,
 * progress (0..1, from the archive's bytes read) is called now and then. */
const char *lx_unpack(const char *archive, const char *dir, unsigned long *files,
                      void (*progress)(void *ctx, double f), void *ctx);

/* Starts a session in root (NULL: the one of lx_engine_init): resumes the shell from snap (if it exists and is from this build),
 * else starts /bin/bash -l (/bin/sh -l where there is no bash). out gets the terminal's output (any thread); exited is called
 * when the shell ends. *resumed tells which happened. NULL on failure. */
lx_session *lx_session_start(const char *root, const char *snap, int cols, int rows,
                             void (*out)(void *ctx, const char *s, size_t n),
                             void (*exited)(void *ctx), void *ctx, int service, int *resumed);
/* Runs one command (bash -lc, or sh -lc where there is no bash) in root (NULL: the one of
 * lx_engine_init) on a terminal of its own; out gets what it prints, exited is called when
 * it ends (Shortcuts: Run Command and Get Output). */
lx_session *lx_session_run(const char *root, const char *command,
                           void (*out)(void *ctx, const char *s, size_t n), void (*exited)(void *ctx), void *ctx);
/* The caller owns one reference from start/run. Drop it once, even on
 * natural exit. close requests termination, it does not release the handle.
 * Optionally register a destructor for ctx before releasing: it runs once,
 * after the worker, the caller and all in-flight output callbacks finish. */
void lx_session_set_cleanup(lx_session *s, void (*cleanup)(void *ctx));
void lx_session_release(lx_session *s);
void lx_session_input(lx_session *s, const char *b, size_t n);
/* Bytes given to it that its program has not read yet (it takes 64 KB; more is lost). */
size_t lx_session_pending(lx_session *s);
void lx_session_resize(lx_session *s, int cols, int rows);
/* Saves the shell to its snapshot file (waits up to ~4 s): 0 saved, 1 not now (a program
 * is running in it, or it is busy), -1 failed. */
int lx_session_save(lx_session *s);
/* The session's foreground program name ("bash", "python3"...) for its tab. */
void lx_session_title(lx_session *s, char *out, size_t n);
/* The folder its foreground program is in: 0, or -1. */
int lx_session_cwd(lx_session *s, char *out, size_t n);
/* Ends the session (its processes are killed). */
void lx_session_close(lx_session *s);
/* It serves one window: whatever it starts, in sessions of their own too, ends with it. */
void lx_session_whole(lx_session *s);

#endif
