/* A .tar.gz extractor for the root file systems the app bundles (ustar, GNU long
 * names, pax path/linkpath/mtime): regular files, directories, symlinks, hard links, with
 * their modes and files' modification times (Python checks its .pyc against the .py's
 * mtime: with the time of unpacking, the first python3 program recompiled every module). Device nodes and FIFOs are skipped (the core serves /dev itself).
 * Written for this project. */
#define _DARWIN_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#include "untar.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <zlib.h>
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif

static unsigned long long oct(const char *s, size_t n)
{
    unsigned long long v = 0;
    size_t i = 0;
    if ((unsigned char)s[0] & 0x80) {                              /* base-256 (GNU, big files) */
        for (i = 1; i < n; i++) v = v << 8 | (unsigned char)s[i];
        return v;
    }
    while (i < n && (s[i] == ' ' || s[i] == 0)) i++;
    for (; i < n && s[i] >= '0' && s[i] <= '7'; i++) v = v * 8 + (unsigned)(s[i] - '0');
    return v;
}

static int readn(gzFile g, void *b, size_t n) { return gzread(g, b, (unsigned)n) == (int)n; }

static void set_mtime(int fd, long long t)
{
    struct timespec ts[2];
    if (fd < 0 || t <= 0) return;
    ts[0].tv_sec = ts[1].tv_sec = (time_t)t;
    ts[0].tv_nsec = ts[1].tv_nsec = 0;
    futimens(fd, ts);
}

/* Names are relative to the root fd, including hard link sources. Never descend
 * through a link left by an earlier layer when removing or creating an entry. */
static int clean(char *path)
{
    char *s = path, *d = path;
    while (*s) {
        size_t n;
        while (*s == '/') s++;
        n = strcspn(s, "/");
        if (n == 2 && !memcmp(s, "..", n)) return 0;
        if (n && !(n == 1 && *s == '.')) {
            if (d != path) *d++ = '/';
            memmove(d, s, n);
            d += n;
        }
        s += n;
    }
    *d = 0;
    return 1;
}

#define TAR_PATH 4096
#define DIR_FLAGS (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)

/* FOUND: what is there already, also through a link that stays inside the root. */
enum parents { EXISTING, FOUND, CREATE, MERGE };

/* Folds "." and ".." of a path below the root; ".." of the root is the root, as in Linux. */
static void fold(char *path)
{
    char *s = path, *d = path;
    while (*s) {
        size_t n;
        while (*s == '/') s++;
        n = strcspn(s, "/");
        if (n == 2 && !memcmp(s, "..", n)) {
            while (d > path && *--d != '/') {}
        } else if (n && !(n == 1 && *s == '.')) {
            if (d != path) *d++ = '/';
            memmove(d, s, n);
            d += n;
        }
        s += n;
    }
    *d = 0;
}

/* The directory that `at` names inside the root, where links are the guest's: "/x" is x of the
 * root, never of the host. Every part must be there. A program's archive goes over a person's own
 * Debian, where a folder may be a link (moved to a larger place, or by an update of a package). */
static int linked_dir(int root, const char *at)
{
    char path[TAR_PATH], link[TAR_PATH], next[TAR_PATH];
    int links = 0;
    if ((size_t)snprintf(path, sizeof path, "%s", at) >= sizeof path) { errno = ENAMETOOLONG; return -1; }
again:
    {
        char *p = path;
        int fd = dup(root);
        while (fd >= 0 && *p) {
            char *s = strchr(p, '/');
            int sub, e;
            ssize_t k;
            if (s) *s = 0;
            sub = openat(fd, p, DIR_FLAGS);
            e = errno;
            if (sub < 0 && (k = readlinkat(fd, p, link, sizeof link - 1)) > 0) {
                int n;
                link[k] = 0;
                close(fd);
                if (++links > 40) { errno = ELOOP; return -1; }
                *p = 0;                                            /* path: the folder the link is in */
                n = snprintf(next, sizeof next, "%s%s/%s", link[0] == '/' ? "" : path, link, s ? s + 1 : "");
                if (n < 0 || (size_t)n >= sizeof next) { errno = ENAMETOOLONG; return -1; }
                fold(next);
                strcpy(path, next);
                goto again;
            }
            close(fd);
            fd = sub;
            errno = e;
            if (!s) break;
            *s = '/';
            p = s + 1;
        }
        return fd;
    }
}

/* A new directory, opened. The iOS simulator looks names up by case on a Mac's volume that does not
 * keep them apart: Debian's perl has Sys/ and sys/, and there the second is neither found nor made.
 * It is then the first one; an iPhone's volume keeps both. */
static int new_dir(int dir, const char *name)
{
    if (!mkdirat(dir, name, 0755)) return openat(dir, name, DIR_FLAGS);
#if defined(TARGET_OS_SIMULATOR) && TARGET_OS_SIMULATOR
    if (errno == EEXIST) {
        int fd = openat(dir, ".", DIR_FLAGS), sub = -1;
        DIR *dp = fd < 0 ? NULL : fdopendir(fd);
        struct dirent *de;
        if (!dp && fd >= 0) close(fd);
        while (dp && sub < 0 && (de = readdir(dp)))
            if (!strcasecmp(de->d_name, name)) sub = openat(dir, de->d_name, DIR_FLAGS);
        if (dp) closedir(dp);
        if (sub < 0) errno = EEXIST;
        return sub;
    }
#endif
    return -1;
}

/* Returns the open parent and the basename in path. */
static int parent_fd(int root, char *path, const char **base, enum parents mode)
{
    char *s, *p = path;
    int fd = dup(root);
    while (fd >= 0 && (s = strchr(p, '/'))) {
        int next, e;
        *s = 0;
        next = openat(fd, p, DIR_FLAGS);
        if (next < 0 && errno == ENOTDIR && mode != CREATE) {
            /* A layer can replace a lower file with a directory implicitly,
             * even when the archive lists a descendant before its directory. */
            struct stat st;
            errno = ENOTDIR;
            if (!fstatat(fd, p, &st, AT_SYMLINK_NOFOLLOW) && S_ISREG(st.st_mode)) {
                if (mode != MERGE || !unlinkat(fd, p, 0)) errno = ENOENT;
            }
        }
        if (next < 0 && (mode == CREATE || mode == MERGE) && errno == ENOENT)
            next = new_dir(fd, p);
        if (next < 0 && mode != EXISTING && errno != ENOENT) next = linked_dir(root, path);
        e = errno;
        *s = '/';
        close(fd);
        fd = next;
        errno = e;
        p = s + 1;
    }
    *base = p;
    return fd;
}

/* A tar stream often lists hundreds of siblings consecutively. Reuse
 * only their already-open parent, never an unchecked path. A change to any
 * ancestor necessarily has a different parent and drops the cached fd first.
 * Keep this local to one extraction: parallel installs can use the same names. */
struct parent_cache { int fd; size_t length; char prefix[TAR_PATH]; };

static int output_dir(struct parent_cache *last, int root, char *path, const char **base, enum parents mode)
{
    size_t n = (size_t)(*base - path);
    if (last->fd >= 0) {
        if (n == last->length && !memcmp(last->prefix, path, n)) return last->fd;
        close(last->fd);
    }
    last->fd = parent_fd(root, path, base, mode);
    last->length = n;
    memcpy(last->prefix, path, n);
    return last->fd;
}

static int remove_entry(int dir, const char *name);

static int empty_dir(int dir)
{
    struct dirent *de;
    int fd = openat(dir, ".", DIR_FLAGS);      /* independent cursor, even for an opaque root */
    DIR *dp;
    if (fd < 0) return -1;
    dp = fdopendir(fd);
    if (!dp) { close(fd); return -1; }
    for (;;) {
        errno = 0;
        de = readdir(dp);
        if (!de) {
            int e = errno;
            closedir(dp);
            return e ? -1 : 0;
        }
        if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..")) continue;
        if (remove_entry(dir, de->d_name)) { closedir(dp); return -1; }
    }
}

static int remove_entry(int dir, const char *name)
{
    int sub, rc;
    if (!unlinkat(dir, name, 0) || errno == ENOENT) return 0;
    if (errno != EISDIR && errno != EPERM) return -1;
    sub = openat(dir, name, DIR_FLAGS);
    if (sub < 0) return -1;
    rc = empty_dir(sub);
    close(sub);
    return rc ? -1 : unlinkat(dir, name, AT_REMOVEDIR);
}

/* What went wrong and where (the caller copies it before this thread unpacks again). */
static const char *io_error(const char *name)
{
    static _Thread_local char text[TAR_PATH + 160];
    int e = errno;
    if (e == ENOSPC || e == EDQUOT) return "out of space";
    snprintf(text, sizeof text, "%s: %s (%s)", e == EEXIST ? "conflicting archive names" : "cannot write archive entry", name, strerror(e));
    return text;
}

static int write_all(int fd, const char *p, size_t n)
{
    while (n) {
        ssize_t k = write(fd, p, n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return -1;
        p += k;
        n -= (size_t)k;
    }
    return 0;
}

static int hard_link(int root, char *source, int dir, const char *name, unsigned mode, long long mtime)
{
    const char *file;
    int src, in, out, rc;
    char buf[8192];
    ssize_t k;
    if (!clean(source) || !source[0]) return -1;
    src = parent_fd(root, source, &file, FOUND);
    if (src < 0) return -1;
    rc = linkat(src, file, dir, name, 0);
    if (!rc) { close(src); return 0; }
    /* A volume without hard links: copy the source. */
    in = openat(src, file, O_RDONLY | O_NOFOLLOW);
    close(src);
    if (in < 0) return -1;
    out = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (out >= 0) {
        while ((k = read(in, buf, sizeof buf)) > 0)
            if (write_all(out, buf, (size_t)k)) break;
        if (!k) {
            rc = fchmod(out, (mode ? mode : 0644) | 0600);
            set_mtime(out, mtime);
        }
        if (close(out)) rc = -1;
    }
    close(in);
    return rc;
}

static int pax(const char *b, size_t n, char *path, char *link, size_t cap, long long *mtime)
{
    size_t i = 0;
    while (i < n) {
        size_t len = 0, j = i;
        while (j < n && b[j] >= '0' && b[j] <= '9') {
            len = len * 10 + (size_t)(b[j++] - '0');
            if (len > n - i) return 0;
        }
        if (j + 1 >= i + len || b[j] != ' ' || b[i + len - 1] != '\n') return 0;
        j++;
        size_t rem = i + len - 1 - j;
        if (rem >= 5 && !memcmp(b + j, "path=", 5)) {
            if (rem - 5 >= cap) return 0;
            snprintf(path, cap, "%.*s", (int)(rem - 5), b + j + 5);
        } else if (rem >= 9 && !memcmp(b + j, "linkpath=", 9)) {
            if (rem - 9 >= cap) return 0;
            snprintf(link, cap, "%.*s", (int)(rem - 9), b + j + 9);
        } else if (rem >= 6 && !memcmp(b + j, "mtime=", 6)) *mtime = strtoll(b + j + 6, NULL, 10);
        i += len;
    }
    return 1;
}

enum pass { TAR, WHITEOUTS, LAYER };

/* Which entries are wanted (NULL: all of them). */
struct filter { int (*want)(void *, const char *); void *ctx; };

static const char *extract(gzFile g, int root, struct parent_cache *last, enum pass pass, const struct filter *only, unsigned long *nfiles,
                           void (*progress)(void *, double), void *ctx, double start, double scale)
{
    static const char zero[512];
    char h[512], longname[TAR_PATH] = "", longlink[TAR_PATH] = "", name[TAR_PATH], lnk[TAR_PATH], buf[1 << 16];
    unsigned long entries = 0, count = 0;
    long long paxtime = -1;
    for (;;) {
        unsigned long long size, left, pad;
        unsigned mode, sum = 0;
        int regular, mark, fd = -1;
        const char *base;
        char type;
        if (!readn(g, h, sizeof h)) return "truncated archive";
        if (!memcmp(h, zero, sizeof h)) {
            int n, err;
            if (!readn(g, h, sizeof h) || memcmp(h, zero, sizeof h)) return "missing archive end";
            /* Force zlib to read the trailer and check the CRC even with tar padding. */
            do { n = gzread(g, buf, sizeof buf); } while (n > 0);
            gzerror(g, &err);
            if (n < 0 || err != Z_OK || !gzeof(g)) return "damaged gzip stream";
            if (nfiles) *nfiles = count;
            return NULL;
        }
        for (int i = 0; i < 512; i++) sum += i >= 148 && i < 156 ? ' ' : (unsigned char)h[i];
        if (!h[0] || sum != oct(h + 148, 8)) return "invalid archive header";
        if (progress && !(++entries % 64)) progress(ctx, start + scale * (double)gzoffset(g));
        size = oct(h + 124, 12);
        pad = (512 - size % 512) % 512;
        mode = (unsigned)oct(h + 100, 8) & 07777;
        type = h[156];
        if (type == 'L' || type == 'K' || type == 'x' || type == 'g') {
            if (size > (16u << 20)) return "oversized archive metadata";
            char *b = malloc((size_t)size + 1);
            if (!b) return "out of memory";
            if (!readn(g, b, (size_t)size)) { free(b); return "truncated archive"; }
            b[size] = 0;
            int ok = 1;
            if (type == 'L' || type == 'K') {
                if (strlen(b) >= sizeof longname) ok = 0;
                else strcpy(type == 'L' ? longname : longlink, b);
            } else if (type == 'x') ok = pax(b, (size_t)size, longname, longlink, sizeof longname, &paxtime);
            free(b);
            if (!ok) return "invalid archive metadata";
            if (pad && !readn(g, buf, (size_t)pad)) return "truncated archive";
            continue;
        }
        if (longname[0]) strcpy(name, longname);
        else if (!memcmp(h + 257, "ustar", 6) && h[345]) snprintf(name, sizeof name, "%.155s/%.100s", h + 345, h);
        else snprintf(name, sizeof name, "%.100s", h);
        if (longlink[0]) strcpy(lnk, longlink);
        else snprintf(lnk, sizeof lnk, "%.100s", h + 157);
        longname[0] = longlink[0] = 0;
        long long mtime = paxtime >= 0 ? paxtime : (long long)oct(h + 136, 12);
        paxtime = -1;
        if (!clean(name)) return "invalid archive path";
        regular = type == '0' || !type || type == '7';
        base = strrchr(name, '/');
        base = base ? base + 1 : name;
        mark = pass != TAR && !strncmp(base, ".wh.", 4);
        if (mark) {
            const char *target = base + 4;
            if (!*target || !strcmp(target, ".") || !strcmp(target, "..")) return "invalid whiteout";
            if (pass == WHITEOUTS) {
                int dir = parent_fd(root, name, &base, EXISTING);
                if (dir < 0 && errno != ENOENT) return "cannot open whiteout directory";
                if (dir >= 0) {
                    int rc = !strcmp(base, ".wh..wh..opq") ? empty_dir(dir) : remove_entry(dir, target);
                    close(dir);
                    if (rc) return "cannot apply whiteout";
                }
            }
        } else if (pass != WHITEOUTS && name[0] && (regular || type == '5' || type == '2' || type == '1') && (!only || only->want(only->ctx, name))) {
            int dir = output_dir(last, root, name, &base, pass == LAYER ? MERGE : CREATE), rc = 0;
            if (dir < 0) return io_error(name);
            if (type == '5') {
                int sub = openat(dir, base, DIR_FLAGS);
                if (sub < 0 && pass == TAR && errno != ENOENT) sub = linked_dir(root, name);   /* (a link to a folder stays one) */
                if (sub < 0) {
                    int e = errno;
                    if (pass == LAYER && errno != ENOENT) rc = remove_entry(dir, base);
                    if (!rc) sub = new_dir(dir, base);
                    if (!rc && sub < 0 && errno == EEXIST && e != ENOTDIR && e != ELOOP) errno = e;   /* (it is there: why it could not be opened) */
                }
                if (sub < 0) rc = -1;
                else { rc = fchmod(sub, mode | 0700); close(sub); }
            } else {
                if (pass == LAYER) rc = remove_entry(dir, base);
                else if (unlinkat(dir, base, 0) && errno != ENOENT) {
                    struct stat st;
                    if (type == '2' && !fstatat(dir, base, &st, AT_SYMLINK_NOFOLLOW) && S_ISDIR(st.st_mode)) continue;   /* a folder stays, as with dpkg */
                    rc = -1;
                }
                if (!rc) {
                    if (type == '2') rc = symlinkat(lnk, dir, base);
                    else if (type == '1') {
                        rc = hard_link(root, lnk, dir, base, mode, mtime);
                        if (rc && only && errno == ENOENT) rc = 0;   /* (its source was not wanted) */
                    }
                    else if ((fd = openat(dir, base, O_WRONLY | O_CREAT | O_EXCL, 0600)) < 0) rc = -1;
                }
            }
            if (rc) return io_error(name);
        }
        for (left = size; left;) {
            size_t k = left < sizeof buf ? (size_t)left : sizeof buf;
            if (!readn(g, buf, k)) { if (fd >= 0) close(fd); return "truncated archive"; }
            if (fd >= 0 && write_all(fd, buf, k)) { close(fd); return io_error(name); }
            left -= k;
        }
        if (fd >= 0) {
            int rc = fchmod(fd, mode | 0600);
            set_mtime(fd, mtime);
            if (close(fd) || rc) return io_error(name);
            count++;
        }
        if (pad && !readn(g, buf, (size_t)pad)) return "truncated archive";
    }
}

static const char *unpack(const char *archive, const char *dest, enum pass first, const struct filter *only, unsigned long *nfiles,
                          void (*progress)(void *, double), void *ctx)
{
    struct stat st;
    double total = !stat(archive, &st) && st.st_size > 0 ? (double)st.st_size : 1.0;
    const char *err = NULL;
    if (nfiles) *nfiles = 0;
    gzFile g = gzopen(archive, "rb");
    if (!g) return "cannot open the archive";
    gzbuffer(g, 1 << 17);
    mkdir(dest, 0755);
    int root = open(dest, DIR_FLAGS);
    if (root < 0) err = "cannot open destination";
    /* Only a non-base OCI layer needs two passes. A marker may follow the
     * same layer's new files; apply all deletions before creating any of them. */
    struct parent_cache last = { .fd = -1 };
    if (!err && first == WHITEOUTS) {
        err = extract(g, root, &last, WHITEOUTS, only, NULL, progress, ctx, 0, 0.5 / total);
        if (!err && gzrewind(g)) err = "cannot rewind archive";
    }
    double start = first == WHITEOUTS ? 0.5 : 0;
    if (!err) err = extract(g, root, &last, first == TAR ? TAR : LAYER, only, nfiles, progress, ctx, start, (1 - start) / total);
    if (last.fd >= 0) close(last.fd);
    if (root >= 0) close(root);
    if (gzclose(g) != Z_OK && !err) err = "damaged gzip stream";
    return err;
}

const char *aoi_untar_gz(const char *archive, const char *dest, unsigned long *nfiles)
{
    return unpack(archive, dest, TAR, NULL, nfiles, NULL, NULL);
}

const char *aoi_untar_gz_progress(const char *archive, const char *dest, unsigned long *nfiles,
                                  void (*progress)(void *ctx, double f), void *ctx)
{
    return unpack(archive, dest, TAR, NULL, nfiles, progress, ctx);
}

const char *aoi_untar_gz_some(const char *archive, const char *dest, unsigned long *nfiles,
                              void (*progress)(void *ctx, double f), int (*want)(void *ctx, const char *name), void *ctx)
{
    struct filter only = { want, ctx };
    return unpack(archive, dest, TAR, &only, nfiles, progress, ctx);
}

const char *aoi_untar_layer(const char *archive, const char *dest, int has_lower, unsigned long *nfiles,
                            void (*progress)(void *ctx, double f), void *ctx)
{
    return unpack(archive, dest, has_lower ? WHITEOUTS : LAYER, NULL, nfiles, progress, ctx);
}
