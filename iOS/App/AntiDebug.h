#ifndef OBDEEP_ANTI_DEBUG_H
#define OBDEEP_ANTI_DEBUG_H

#include <stdint.h>
#include <sys/types.h>

void disable_attach(void);

// Small C boundary for APIs that are not imported consistently by Swift on iOS.
int obdeep_vm_region_recurse(uint64_t *address,
                             uint64_t *size,
                             uint32_t *depth,
                             uint32_t *protection,
                             int *is_submap);

int obdeep_proc_regionfilename(pid_t pid,
                               uint64_t address,
                               char *buffer,
                               uint32_t buffer_size);

// Independent AMFI/dyld provenance check for an executable image header.
// The result is based on the kernel-reported backing file, not a Swift path string.
int obdeep_is_apple_signed_system_image(uint64_t address);

#endif
