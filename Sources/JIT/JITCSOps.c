#include "JITCSOps.h"

#include <errno.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <pthread.h>
#include <sys/types.h>

// Private Darwin syscall wrapper exported by libSystem.B.dylib
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);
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
    status.wx_write_protect_supported = pthread_jit_write_protect_supported_np() != 0;
#endif
#else
    status.supported = false;
    status.last_errno = ENOTSUP;
#endif

    return status;
}

void mc_jit_set_write_protect(bool enable_exec) {
#if defined(__APPLE__) && defined(__arm64__)
    if (pthread_jit_write_protect_supported_np()) {
        pthread_jit_write_protect_np(enable_exec ? 1 : 0);
    }
#else
    (void)enable_exec;
#endif
}
