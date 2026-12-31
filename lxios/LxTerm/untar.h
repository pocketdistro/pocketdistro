#ifndef AOI_UNTAR_H
#define AOI_UNTAR_H
/* Unpacks archive (a .tar.gz) into dest. NULL, or what went wrong; *nfiles: regular files. */
const char *aoi_untar_gz(const char *archive, const char *dest, unsigned long *nfiles);
/* The same, calling progress(ctx, 0..1) now and then (compressed bytes read / size). */
const char *aoi_untar_gz_progress(const char *archive, const char *dest, unsigned long *nfiles,
                                  void (*progress)(void *ctx, double f), void *ctx);
/* The same for the entries want(ctx, name) says yes to; names are relative to dest ("usr/bin/x"). */
const char *aoi_untar_gz_some(const char *archive, const char *dest, unsigned long *nfiles,
                              void (*progress)(void *ctx, double f), int (*want)(void *ctx, const char *name), void *ctx);
/* Apply an OCI image layer to a temporary root. has_lower is zero only for an empty base. */
const char *aoi_untar_layer(const char *archive, const char *dest, int has_lower, unsigned long *nfiles,
                            void (*progress)(void *ctx, double f), void *ctx);
#endif
