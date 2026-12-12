#include "AntiDebug.h"

#include <dlfcn.h>
#include <sys/types.h>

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
