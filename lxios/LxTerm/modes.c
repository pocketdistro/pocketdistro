/* File modes lost on the way to a new device (modes.h). */
#ifndef __APPLE__
#define _GNU_SOURCE
#endif
#include <fcntl.h>
#include <fts.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/xattr.h>
#include <unistd.h>
#include "modes.h"

/* What every root has one of, as a file and not a link: Debian's, the dnf ones', Arch's, Alpine's. */
static const char *const probes[] = { "usr/bin/dash", "usr/bin/bash", "usr/bin/env", "usr/bin/ls", "bin/bash", "bin/busybox" };
#define PROBES (sizeof probes / sizeof *probes)

/* (core/proc.c, meta_set: a file's guest mode where the host's cannot be it) */
struct meta { uint32_t magic, mode, uid, gid; };

static int is_lost(const char *path)
{
    struct stat st;
    return !lstat(path, &st) && S_ISREG(st.st_mode) && !(st.st_mode & 0111);
}

int aoi_modes_lost(const char *root)
{
    char path[4096];
    size_t i;
    for (i = 0; i < PROBES; i++) {
        snprintf(path, sizeof path, "%s/%s", root, probes[i]);
        if (is_lost(path)) return 1;
    }
    return 0;
}

/* The guest mode of a file that carries one, its mark set again; or -1. */
static int guest_mode(int fd, const struct stat *st)
{
    struct meta m;
#ifdef __APPLE__
    if (fgetxattr(fd, "user.lxmeta", &m, sizeof m, 0, 0) != (ssize_t)sizeof m || m.magic != 0x314d584c) return -1;
    if (!(st->st_flags & UF_NODUMP)) fchflags(fd, st->st_flags | UF_NODUMP);
    return (int)(m.mode & 0777) | (S_ISDIR(st->st_mode) ? 0700 | (int)(m.mode & 01000) : 0600);
#else
    if (fgetxattr(fd, "user.lxmeta", &m, sizeof m) != (ssize_t)sizeof m || m.magic != 0x314d584c) return -1;
    return (int)(m.mode & 0777) | 01000 | (S_ISDIR(st->st_mode) ? 0700 : 0600);
#endif
}

static int ends(const char *s, const char *with)
{
    size_t a = strlen(s), b = strlen(with);
    return a >= b && !strcmp(s + a - b, with);
}

/* A key, or the folder of keys: nobody else's. */
static int is_private(const FTSENT *e, const char *rel, int dir)
{
    if (dir) return !strcmp(e->fts_name, ".ssh") || !strcmp(e->fts_name, ".gnupg");
    if (!strncmp(rel, "etc/ssh/", 8)) return ends(rel, "_key");
    return strstr(rel, ".gnupg/") || (strstr(rel, ".ssh/") && !ends(rel, ".pub"));
}

unsigned long aoi_modes_restore(const char *root)
{
    static const char *const outside[] = { "proc", "sys", "dev", "mnt" };
    char *paths[] = { (char *)root, NULL };
    char path[4096];
    unsigned long changed = 0;
    size_t i, len = strlen(root);
    FTS *t = fts_open(paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, NULL);
    FTSENT *e;
    if (!t) return 0;
    while ((e = fts_read(t))) {
        const int dir = e->fts_info == FTS_D;
        const char *rel = e->fts_path + len;
        struct stat st;
        char head[4];
        int fd, mode;
        if ((!dir && e->fts_info != FTS_F) || e->fts_level == 0) continue;
        while (*rel == '/') rel++;
        if (dir && e->fts_level == 1) {
            for (i = 0; i < sizeof outside / sizeof *outside; i++) if (!strcmp(e->fts_name, outside[i])) break;
            if (i < sizeof outside / sizeof *outside) { fts_set(t, e, FTS_SKIP); continue; }
        }
        for (i = 0; i < PROBES; i++) if (!strcmp(rel, probes[i])) break;
        if (i < PROBES) continue;
        if ((fd = open(e->fts_path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)) < 0) continue;
        if (fstat(fd, &st)) { close(fd); continue; }
        if ((mode = guest_mode(fd, &st)) < 0) {
            mode = (int)(st.st_mode & 01777);
            if (is_private(e, rel, dir)) mode &= ~077;
            else if (!dir && !(mode & 0111) && read(fd, head, 4) == 4 && (!memcmp(head, "\177ELF", 4) || !memcmp(head, "#!", 2)))
                mode |= (mode & 0444) >> 2;                        /* (who may read it may run it) */
        }
        if (mode != (int)(st.st_mode & 01777) && !fchmod(fd, (mode_t)mode)) changed++;
        close(fd);
    }
    fts_close(t);
    for (i = 0; i < PROBES; i++) {
        snprintf(path, sizeof path, "%s/%s", root, probes[i]);
        if (is_lost(path) && !chmod(path, 0755)) changed++;
    }
    return changed;
}
