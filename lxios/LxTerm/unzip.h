#ifndef LX_UNZIP_H
#define LX_UNZIP_H
/* Unpacks a .zip into dest (Programs.swift). NULL, or what went wrong; *nfiles: files written. */
const char *lx_unzip(const char *archive, const char *dest, unsigned long *nfiles);
#endif
