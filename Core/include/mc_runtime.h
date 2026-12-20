#ifndef MC_RUNTIME_H
#define MC_RUNTIME_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "mc_macho.h"
#include "mc_vfs.h"

#ifdef __cplusplus
extern "C" {
#endif

#define MC_CS_DEBUGGED 0x10000000u

typedef struct {
    char     name[32];
    uint64_t address;
    uint64_t size;
    uint32_t prot;     /* bitmask: 1=R, 2=W, 4=X */
    bool     is_jit;
} mc_mem_region_t;

typedef struct {
    int      exit_code;
    bool     exited_via_trap;
    uint32_t region_count;
    mc_mem_region_t regions[MC_MAX_SEGMENTS];
} mc_exec_result_t;

/* Live StikJIT CS_DEBUGGED check via csops(getpid(), CS_OPS_STATUS, ...) on Darwin; returns false on non-Darwin unless overridden for host tests. */
bool mc_runtime_is_jit_enabled(void);

/* Capture live memory region snapshot of a loaded guest image (used by Metal telemetry & Process Inspector). */
uint32_t mc_runtime_snapshot_regions(
    const mc_loaded_image_t *image,
    mc_mem_region_t *out_regions,
    uint32_t max_regions
);

/* Execute a loaded guest entry function on an isolated thread with siglongjmp exit trapping. */
mc_status_t mc_runtime_run_guest_main(
    const mc_loaded_image_t *image,
    int argc,
    char *const argv[],
    mc_exec_result_t *out_result
);

#ifdef __cplusplus
}
#endif

#endif /* MC_RUNTIME_H */
