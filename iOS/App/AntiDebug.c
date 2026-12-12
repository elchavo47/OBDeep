#include "AntiDebug.h"

#include <dlfcn.h>
#include <limits.h>
#include <mach/mach.h>
#include <mach/vm_map.h>
#include <string.h>
#include <unistd.h>

#ifndef PT_DENY_ATTACH
#define PT_DENY_ATTACH 31
#endif

typedef int (*obdeep_ptrace_fn)(int, pid_t, caddr_t, int);

int disable_attach(void) {
    void *handle = dlopen(NULL, RTLD_GLOBAL | RTLD_NOW);
    if (handle == NULL) return 0;
    obdeep_ptrace_fn ptrace_fn = (obdeep_ptrace_fn)dlsym(handle, "ptrace");
    if (ptrace_fn == NULL) {
        dlclose(handle);
        return 0;
    }
    ptrace_fn(PT_DENY_ATTACH, 0, NULL, 0);
    dlclose(handle);
    return 1;
}

int obdeep_vm_region_recurse(uint64_t *address,
                             uint64_t *size,
                             uint32_t *depth,
                             uint32_t *protection,
                             int *is_submap) {
    if (!address || !size || !depth || !protection || !is_submap) return KERN_INVALID_ARGUMENT;

    struct vm_region_submap_info_64 info = {0};
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    vm_address_t vm_address = (vm_address_t)*address;
    vm_size_t vm_size = (vm_size_t)*size;
    natural_t vm_depth = (natural_t)*depth;
    kern_return_t result = vm_region_recurse_64(mach_task_self(),
                                                 &vm_address,
                                                 &vm_size,
                                                 &vm_depth,
                                                 (vm_region_recurse_info_t)&info,
                                                 &count);
    if (result != KERN_SUCCESS) return result;

    *address = (uint64_t)vm_address;
    *size = (uint64_t)vm_size;
    *depth = (uint32_t)vm_depth;
    *protection = (uint32_t)info.protection;
    *is_submap = info.is_submap != 0;
    return result;
}

int obdeep_vm_region_recurse_metadata(uint64_t *address,
                                      uint64_t *size,
                                      uint32_t *depth,
                                      int32_t *protection,
                                      int32_t *max_protection,
                                      int32_t *inheritance,
                                      int32_t *behavior,
                                      int32_t *user_tag,
                                      int32_t *share_mode,
                                      int *is_submap) {
    if (!address || !size || !depth || !protection || !max_protection || !inheritance || !behavior ||
        !user_tag || !share_mode || !is_submap) return KERN_INVALID_ARGUMENT;

    struct vm_region_submap_info_64 info = {0};
    mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
    vm_address_t vm_address = (vm_address_t)*address;
    vm_size_t vm_size = (vm_size_t)*size;
    natural_t vm_depth = (natural_t)*depth;
    kern_return_t result = vm_region_recurse_64(mach_task_self(),
                                                 &vm_address,
                                                 &vm_size,
                                                 &vm_depth,
                                                 (vm_region_recurse_info_t)&info,
                                                 &count);
    if (result != KERN_SUCCESS) return result;

    *address = (uint64_t)vm_address;
    *size = (uint64_t)vm_size;
    *depth = (uint32_t)vm_depth;
    *protection = (int32_t)info.protection;
    *max_protection = (int32_t)info.max_protection;
    *inheritance = (int32_t)info.inheritance;
    *behavior = (int32_t)info.behavior;
    *user_tag = (int32_t)info.user_tag;
    *share_mode = (int32_t)info.share_mode;
    *is_submap = info.is_submap != 0;
    return result;
}

// proc_regionfilename is exported by libproc on iOS but is not declared in the
// public SDK headers. Keep the declaration at this C boundary.
extern int proc_regionfilename(int pid, uint64_t address, void *buffer, uint32_t buffersize) __attribute__((weak_import));

int obdeep_proc_regionfilename(pid_t pid,
                               uint64_t address,
                               char *buffer,
                               uint32_t buffer_size) {
    if (!buffer || buffer_size == 0 || proc_regionfilename == NULL) return 0;
    return proc_regionfilename(pid, address, buffer, buffer_size);
}

int obdeep_system_provenance(uint64_t address, char *buffer, uint32_t buffer_size) {
    char filename[PATH_MAX] = {0};
    const int length = obdeep_proc_regionfilename(getpid(), address, filename, (uint32_t)sizeof(filename));
    if (length <= 0) {
        if (buffer && buffer_size > 0) buffer[0] = '\0';
        return 0;
    }
    filename[sizeof(filename) - 1] = '\0';
    if (buffer && buffer_size > 0) {
        strncpy(buffer, filename, buffer_size - 1);
        buffer[buffer_size - 1] = '\0';
    }

    // This is provenance, not a claim that this shim cryptographically verifies an Apple certificate.
    // proc_regionfilename comes from the kernel VM map: shared-cache or exact Apple OS roots are trusted;
    // every other backing path is foreign. Unknown/unavailable is kept separate by returning 0.
    if (strstr(filename, "dyld_shared_cache") != NULL) return 1;
    if (strncmp(filename, "/System/Library/", 16) == 0) return 1;
    if (strncmp(filename, "/usr/lib/", 9) == 0) return 1;
    if (strncmp(filename, "/private/preboot/Cryptexes/OS/System/Library/", 45) == 0) return 1;
    if (strncmp(filename, "/private/preboot/Cryptexes/OS/usr/lib/", 38) == 0) return 1;
    return 2;
}
