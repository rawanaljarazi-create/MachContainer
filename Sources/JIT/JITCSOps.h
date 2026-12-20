#ifndef MACHCONTAINER_JIT_CSOPS_H
#define MACHCONTAINER_JIT_CSOPS_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Darwin csops constants (<sys/codesign.h>)
#define MC_CS_OPS_STATUS     0
#define MC_CS_VALID          0x00000001u
#define MC_CS_ADHOC          0x00000002u
#define MC_CS_GET_TASK_ALLOW 0x00000004u
#define MC_CS_HARD           0x00000100u
#define MC_CS_KILL           0x00000200u
#define MC_CS_DEBUGGED       0x10000000u

typedef struct {
    bool supported;
    uint32_t raw_flags;
    bool is_debugged;
    bool has_get_task_allow;
    bool is_adhoc;
    bool wx_write_protect_supported;
    int last_errno;
} mc_jit_status_t;

/// Query current process code-signing flags via Darwin csops(CS_OPS_STATUS).
mc_jit_status_t mc_jit_query_status(void);

/// Toggle per-thread W^X JIT write protection on arm64e/Apple Silicon when supported.
/// Pass true to make JIT pages executable (read+exec), false to make them writable (read+write).
void mc_jit_set_write_protect(bool enable_exec);

#ifdef __cplusplus
}
#endif

#endif /* MACHCONTAINER_JIT_CSOPS_H */
