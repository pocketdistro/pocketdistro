#ifndef AOI_MODES_H
#define AOI_MODES_H
/* A distribution that came with a backup, or from another iPhone, can have lost its files' execute
 * bits: Debian's sh then finds no program ("Permission denied"), and ssh refuses its keys. */
/* 1: the programs every distribution starts with cannot be executed any more. */
int aoi_modes_lost(const char *root);
/* Gives them back: programs and scripts can be executed, keys are their owner's alone, and files
 * that carry a guest mode have it again. The programs aoi_modes_lost looks at come last, so an
 * interrupted run is done again. The number of files changed. */
unsigned long aoi_modes_restore(const char *root);
#endif
