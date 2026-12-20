#include "JITCSOps.h"

#include <errno.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <dlfcn.h>
#include <sys/types.h>

// Private Darwin syscall wrapper exported by libSystem.B.dylib
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);

typedef int (*mc_jit_supported_fn)(void);
typedef void (*mc_jit_protect_fn)(int);

static mc_jit_supported_fn mc_resolve_jit_supported(void) {
    static mc_jit_supported_fn fn = NULL;
    static bool resolved = false;
    if (!resolved) {
        fn = (mc_jit_supported_fn)dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_supported_np");
        resolved = true;
    }
    return fn;
}

static mc_jit_protect_fn mc_resolve_jit_protect(void) {
    static mc_jit_protect_fn fn = NULL;
    static bool resolved = false;
    if (!resolved) {
        fn = (mc_jit_protect_fn)dlsym(RTLD_DEFAULT, "pthread_jit_write_protect_np");
        resolved = true;
    }
    return fn;
}
#endif

mc_jit_status_t mc_jit_query_status(void) {
    mc_jit_status_t status = {0};

#if defined(__APPLE__)
    status.supported = true;
    uint32_t flags = 0;
    errno = 0;
    int rc = csops(getpid(), MC_CS_OPS_STATUS, &flags, sizeof(flags));
    if (rc == 0) {
        status.raw_flags = flags;
        status.is_debugged = (flags & MC_CS_DEBUGGED) != 0;
        status.has_get_task_allow = (flags & MC_CS_GET_TASK_ALLOW) != 0;
        status.is_adhoc = (flags & MC_CS_ADHOC) != 0;
    } else {
        status.last_errno = errno;
    }

#if defined(__arm64__)
    mc_jit_supported_fn sup = mc_resolve_jit_supported();
    status.wx_write_protect_supported = (sup != NULL) && (sup() != 0);
#endif
#else
    status.supported = false;
    status.last_errno = ENOTSUP;
#endif

    return status;
}

void mc_jit_set_write_protect(bool enable_exec) {
#if defined(__APPLE__) && defined(__arm64__)
    mc_jit_supported_fn sup = mc_resolve_jit_supported();
    mc_jit_protect_fn prot = mc_resolve_jit_protect();
    if (sup != NULL && prot != NULL && sup() != 0) {
        prot(enable_exec ? 1 : 0);
    }
#else
    (void)enable_exec;
#endif
}
