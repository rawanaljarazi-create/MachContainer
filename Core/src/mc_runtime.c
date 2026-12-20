#define _POSIX_C_SOURCE 200809L

#include "mc_runtime.h"

#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#ifdef __APPLE__
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);
#define MC_CS_OPS_STATUS 0u
#endif

bool mc_runtime_is_jit_enabled(void) {
#ifdef __APPLE__
    uint32_t flags = 0;
    if (csops(getpid(), MC_CS_OPS_STATUS, &flags, sizeof(flags)) == 0) {
        return (flags & MC_CS_DEBUGGED) != 0;
    }
    return false;
#else
    return true;
#endif
}

uint32_t mc_runtime_snapshot_regions(
    const mc_loaded_image_t *image,
    mc_mem_region_t *out_regions,
    uint32_t max_regions
) {
    if (!image || !out_regions || max_regions == 0) return 0;
    uint32_t count = 0;
    for (uint32_t i = 0; i < image->info.segment_count && count < max_regions; i++) {
        const mc_segment_t *seg = &image->info.segments[i];
        if (strcmp(seg->segname, "__PAGEZERO") == 0 || seg->vmsize == 0) continue;
        mc_mem_region_t *reg = &out_regions[count++];
        memset(reg, 0, sizeof(*reg));
        snprintf(reg->name, sizeof(reg->name), "%s", seg->segname);
        reg->address = (uint64_t)(uintptr_t)image->base_addr + (seg->vmaddr - image->min_vmaddr);
        reg->size = seg->vmsize;
        reg->prot = seg->initprot & 7u;
        reg->is_jit = image->jit_rx_active && ((seg->initprot & 4u) != 0);
    }
    return count;
}

typedef int (*mc_guest_main_fn)(int argc, char *const argv[]);

typedef struct {
    mc_guest_main_fn fn;
    int argc;
    char *const *argv;
    int exit_code;
    bool trapped;
    int fault_signal;
} mc_thread_arg_t;

static _Thread_local sigjmp_buf g_guest_exit_env;
static _Thread_local int g_guest_exit_code = 0;
static _Thread_local int g_guest_fault_sig = 0;
static _Thread_local volatile sig_atomic_t g_guest_trap_active = 0;

static void guest_fault_handler(int sig) {
    if (g_guest_trap_active) {
        g_guest_fault_sig = sig;
        g_guest_exit_code = 128 + sig;
        siglongjmp(g_guest_exit_env, 1);
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void *guest_thread_entry(void *raw) {
    mc_thread_arg_t *arg = (mc_thread_arg_t *)raw;

    struct sigaction sa, old_segv, old_bus, old_ill, old_fpe;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = guest_fault_handler;
    sigemptyset(&sa.sa_mask);
    sigaction(SIGSEGV, &sa, &old_segv);
    sigaction(SIGBUS,  &sa, &old_bus);
    sigaction(SIGILL,  &sa, &old_ill);
    sigaction(SIGFPE,  &sa, &old_fpe);

    g_guest_fault_sig = 0;
    g_guest_trap_active = 1;
    if (sigsetjmp(g_guest_exit_env, 1) == 0) {
        arg->exit_code = arg->fn(arg->argc, arg->argv);
        arg->trapped = false;
        arg->fault_signal = 0;
    } else {
        arg->exit_code = g_guest_exit_code;
        arg->trapped = true;
        arg->fault_signal = g_guest_fault_sig;
    }
    g_guest_trap_active = 0;

    sigaction(SIGSEGV, &old_segv, NULL);
    sigaction(SIGBUS,  &old_bus,  NULL);
    sigaction(SIGILL,  &old_ill,  NULL);
    sigaction(SIGFPE,  &old_fpe,  NULL);
    return NULL;
}

mc_status_t mc_runtime_run_guest_main(
    const mc_loaded_image_t *image,
    int argc,
    char *const argv[],
    mc_exec_result_t *out_result
) {
    if (!image || !image->entry_point || !out_result) return MC_ERR_INVALID_ARG;
    memset(out_result, 0, sizeof(*out_result));

    out_result->region_count = mc_runtime_snapshot_regions(image, out_result->regions, MC_MAX_SEGMENTS);

    /* Never invoke a UIKit/SwiftUI guest app's UIApplicationMain on a background thread inside an
       already-running host UIApplication (libobjc classlist isn't registered for raw-mapped pages
       and nested UIApplicationMain aborts the host process). */
    if (image->info.is_uikit_app) {
        return MC_ERR_UIKIT_NESTED_MAIN;
    }

    mc_thread_arg_t arg;
    memset(&arg, 0, sizeof(arg));
    arg.fn = (mc_guest_main_fn)(uintptr_t)image->entry_point;
    arg.argc = argc;
    arg.argv = argv;

    pthread_t tid;
    if (pthread_create(&tid, NULL, guest_thread_entry, &arg) != 0) {
        return MC_ERR_EXEC_FAILED;
    }
    pthread_join(tid, NULL);

    out_result->exit_code = arg.exit_code;
    out_result->exited_via_trap = arg.trapped;
    return arg.fault_signal ? MC_ERR_EXEC_FAILED : MC_OK;
}
