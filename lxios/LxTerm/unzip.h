#ifndef LX_UNZIP_H
#define LX_UNZIP_H
/* Unpacks a .zip into dest (Programs.swift). NULL, or what went wrong; *nfiles: files written;
   progress (may be NULL): 0...1. */
const char *lx_unzip(const char *archive, const char *dest, unsigned long *nfiles,
                     void (*progress)(void *ctx, double f), void *ctx);
#endif
