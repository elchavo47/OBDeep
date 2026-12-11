#ifndef OBDEEP_ANTI_DEBUG_H
#define OBDEEP_ANTI_DEBUG_H

#include <stdint.h>
#include <sys/types.h>

// Returns non-zero when the ptrace entry point could be resolved. This is an
// initialization result only; an unavailable API is not itself a compromise.
int disable_attach(void);

// Small C boundary for APIs that are not imported consistently by Swift on iOS.
int obdeep_vm_region_recurse(uint64_t *address,
                             uint64_t *size,
                             uint32_t *depth,
                             uint32_t *protection,
                             int *is_submap);

// Debug-only metadata boundary. Keeping the Mach VM structure in C avoids exposing
// SDK-version-specific layout details to Swift. All values are outputs for one region.
int obdeep_vm_region_recurse_metadata(uint64_t *address,
                                      uint64_t *size,
                                      uint32_t *depth,
                                      int32_t *protection,
                                      int32_t *max_protection,
                                      int32_t *inheritance,
                                      int32_t *behavior,
                                      int32_t *user_tag,
                                      int32_t *share_mode,
                                      int *is_submap);

int obdeep_proc_regionfilename(pid_t pid,
                               uint64_t address,
                               char *buffer,
                               uint32_t buffer_size);

// Independent system provenance check for an executable image header.
// Returns 0=unknown, 1=Apple system/shared-cache backing, 2=other backing.
// The optional buffer receives the kernel-reported backing path.
int obdeep_system_provenance(uint64_t address, char *buffer, uint32_t buffer_size);

#endif
