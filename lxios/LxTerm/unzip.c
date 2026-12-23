/* A .zip extractor for the Programs screen (Programs.swift): stored and deflated entries,
 * directories, Unix modes from the central directory (programs keep their x bit), no
 * names that climb out of dest. Reads the central directory, so data descriptors and
 * ZIP64 sizes up to 4 GB are fine. Written for this project. */
#define _DARWIN_C_SOURCE
#include "unzip.h"

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

static unsigned u16(const unsigned char *p) { return p[0] | p[1] << 8; }
static unsigned long u32(const unsigned char *p) { return (unsigned long)u16(p) | (unsigned long)u16(p + 2) << 16; }

static int safe(const char *n)
{
    const char *p = n;
    if (!*n || *n == '/' || strstr(n, "\\")) return 0;
    while (*p) {
        if (p[0] == '.' && p[1] == '.' && (p[2] == '/' || !p[2]) && (p == n || p[-1] == '/')) return 0;
        p++;
    }
    return 1;
}

static void mkparents(char *path)
{
    char *s;
    for (s = path + 1; *s; s++)
        if (*s == '/') { *s = 0; mkdir(path, 0755); *s = '/'; }
}

const char *lx_unzip(const char *archive, const char *dest, unsigned long *nfiles,
                     void (*progress)(void *ctx, double f), void *ctx)
{
    FILE *f = fopen(archive, "rb");
    unsigned char eocd[22], h[46], lh[30];
    long size, pos, cd_off;
    unsigned entries, i;
    double did = 0;                                                        /* (packed bytes behind us) */
    static _Thread_local char err[160];
    *nfiles = 0;
    if (!f) return "cannot open the archive";
    fseek(f, 0, SEEK_END); size = ftell(f);
    for (pos = size - 22; pos >= 0 && pos >= size - 22 - 65535; pos--) {    /* end of central directory */
        fseek(f, pos, SEEK_SET);
        if (fread(eocd, 1, 22, f) == 22 && u32(eocd) == 0x06054b50) break;
    }
    if (pos < 0 || pos < size - 22 - 65535) { fclose(f); return "not a zip archive"; }
    entries = u16(eocd + 10); cd_off = (long)u32(eocd + 16);
    for (i = 0; i < entries; i++) {
        char name[1024], out[4096];
        unsigned method, nlen, xlen, clen_c;
        unsigned long csize, usize, loff, ext;
        long next;
        fseek(f, cd_off, SEEK_SET);
        if (fread(h, 1, 46, f) != 46 || u32(h) != 0x02014b50) { fclose(f); return "bad central directory"; }
        method = u16(h + 10); csize = u32(h + 20); usize = u32(h + 24);
        nlen = u16(h + 28); xlen = u16(h + 30); clen_c = u16(h + 32);
        ext = u32(h + 38); loff = u32(h + 42);
        next = cd_off + 46 + nlen + xlen + clen_c;
        if (nlen >= sizeof name || fread(name, 1, nlen, f) != nlen) { fclose(f); return "bad entry name"; }
        name[nlen] = 0;
        cd_off = next;
        did += (double)csize;
        if (progress && size > 0) progress(ctx, did < size ? did / size : 1);
        if (!safe(name)) continue;
        snprintf(out, sizeof out, "%s/%s", dest, name);
        if (name[nlen - 1] == '/') { mkparents(out); mkdir(out, 0755); continue; }
        mkparents(out);
        fseek(f, (long)loff, SEEK_SET);
        if (fread(lh, 1, 30, f) != 30 || u32(lh) != 0x04034b50) { fclose(f); return "bad local header"; }
        fseek(f, (long)loff + 30 + u16(lh + 26) + u16(lh + 28), SEEK_SET);
        {
            unsigned mode = (unsigned)(ext >> 16) & 07777;
            int fd = open(out, O_WRONLY | O_CREAT | O_TRUNC, mode ? mode : 0644);
            unsigned char in[65536], buf[65536];
            unsigned long left = csize;
            if (fd < 0) { fclose(f); snprintf(err, sizeof err, "cannot write %s", name); return err; }
            if (method == 0) {
                while (left) {
                    size_t n = fread(in, 1, left < sizeof in ? left : sizeof in, f);
                    if (!n || write(fd, in, n) != (ssize_t)n) { close(fd); fclose(f); return "short stored entry"; }
                    left -= n;
                }
            } else if (method == 8) {
                z_stream z;
                int r = Z_OK;
                memset(&z, 0, sizeof z);
                if (inflateInit2(&z, -MAX_WBITS) != Z_OK) { close(fd); fclose(f); return "zlib"; }
                while (r != Z_STREAM_END) {
                    size_t n = fread(in, 1, left < sizeof in ? left : sizeof in, f);
                    if (!n && left) { inflateEnd(&z); close(fd); fclose(f); return "short deflated entry"; }
                    left -= n;
                    z.next_in = in; z.avail_in = (uInt)n;
                    do {
                        z.next_out = buf; z.avail_out = sizeof buf;
                        r = inflate(&z, Z_NO_FLUSH);
                        if (r != Z_OK && r != Z_STREAM_END && r != Z_BUF_ERROR) { inflateEnd(&z); close(fd); fclose(f); return "corrupt deflated entry"; }
                        if (write(fd, buf, sizeof buf - z.avail_out) != (ssize_t)(sizeof buf - z.avail_out)) { inflateEnd(&z); close(fd); fclose(f); return "write failed"; }
                    } while (z.avail_out == 0);
                    if (!n && r != Z_STREAM_END) break;
                }
                inflateEnd(&z);
            } else { close(fd); fclose(f); snprintf(err, sizeof err, "unsupported zip method %u", method); return err; }
            (void)usize;
            if (mode) fchmod(fd, mode);
            close(fd);
            (*nfiles)++;
        }
    }
    fclose(f);
    return NULL;
}
