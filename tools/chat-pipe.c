/* The app's own path for a chat (AgentPipe in CodexAgent.swift): one command on a terminal through
 * lx_session_run, standard input given to it as the terminal takes it, its output to standard output. */
#include "../lxios/LxTerm/engine.h"
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
static void out(void *c, const char *s, size_t n) { (void)c; while (n) { ssize_t k = write(1, s, n); if (k <= 0) return; s += k; n -= (size_t)k; } }
static void ended(void *c) { (void)c; _exit(0); }
int main(int argc, char **argv)
{
    static char b[1 << 16];
    ssize_t n;
    lx_session *s;
    if (argc < 3) return 2;
    lx_engine_init(argv[1]);
    if (!(s = lx_session_run(argv[1], argv[2], out, ended, NULL))) return 3;
    while ((n = read(0, b, sizeof b)) > 0) {
        size_t at = 0;
        while (at < (size_t)n) {
            size_t p = lx_session_pending(s), room = p < 32768 ? 32768 - p : 0;
            if (!room) { usleep(5000); continue; }
            if (room > (size_t)n - at) room = (size_t)n - at;
            lx_session_input(s, b + at, room);
            at += room;
        }
    }
    lx_session_close(s);
    sleep(1);
    return 0;
}
