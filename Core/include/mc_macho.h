#ifndef MC_MACHO_H
#define MC_MACHO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MC_MH_MAGIC_64      0xfeedfacfu
#define MC_FAT_MAGIC        0xcafebabeu
#define MC_FAT_CIGAM        0xbebafecau
#define MC_CPU_TYPE_ARM64   0x0100000cu
#define MC_CPU_SUBTYPE_ALL  0x00000000u
#define MC_CPU_SUBTYPE_ARM64E 0x00000002u

#define MC_LC_SEGMENT_64            0x19u
#define MC_LC_SYMTAB                0x02u
#define MC_LC_DYSYMTAB              0x0bu
#define MC_LC_LOAD_DYLIB            0x0cu
#define MC_LC_LOAD_WEAK_DYLIB       0x80000018u
#define MC_LC_REEXPORT_DYLIB        0x8000001fu
#define MC_LC_RPATH                 0x8000001cu
#define MC_LC_MAIN                  0x80000028u
#define MC_LC_DYLD_INFO             0x22u
#define MC_LC_DYLD_INFO_ONLY        0x80000022u
#define MC_LC_DYLD_CHAINED_FIXUPS   0x80000034u
#define MC_LC_CODE_SIGNATURE        0x1du
#define MC_LC_ENCRYPTION_INFO_64    0x2cu

#define MC_MAX_SEGMENTS 16
#define MC_MAX_DYLIBS   64
#define MC_MAX_RPATHS   16
#define MC_MAX_PATH     512

typedef enum {
    MC_OK = 0,
    MC_ERR_INVALID_ARG = -1,
    MC_ERR_IO = -2,
    MC_ERR_BAD_MAGIC = -3,
    MC_ERR_NO_ARM64_SLICE = -4,
    MC_ERR_ARM64E_UNSUPPORTED = -5,
    MC_ERR_TRUNCATED = -6,
    MC_ERR_ENCRYPTED_BINARY = -7,
    MC_ERR_JIT_REQUIRED = -8,
    MC_ERR_MMAP_FAILED = -9,
    MC_ERR_FIXUP_FAILED = -10,
    MC_ERR_SYMBOL_UNRESOLVED = -11,
    MC_ERR_EXEC_FAILED = -12,
    MC_ERR_UIKIT_NESTED_MAIN = -13
} mc_status_t;

typedef struct {
    char     segname[17];
    uint64_t vmaddr;
    uint64_t vmsize;
    uint64_t fileoff;
    uint64_t filesize;
    uint32_t maxprot;
    uint32_t initprot;
    uint32_t nsects;
} mc_segment_t;

typedef struct {
    uint32_t cputype;
    uint32_t cpusubtype;
    uint32_t filetype;
    uint32_t flags;
    uint64_t slice_offset;
    uint64_t slice_size;
    bool     is_fat;
    bool     is_arm64e;
    bool     is_encrypted;
    bool     has_chained_fixups;
    bool     has_dyld_info;
    bool     has_code_signature;
    bool     is_uikit_app;
    uint64_t entry_offset;      /* from LC_MAIN */
    uint64_t stack_size;
    uint32_t chained_fixups_off;
    uint32_t chained_fixups_size;
    uint32_t dyld_rebase_off;
    uint32_t dyld_rebase_size;
    uint32_t dyld_bind_off;
    uint32_t dyld_bind_size;
    uint32_t dyld_lazy_bind_off;
    uint32_t dyld_lazy_bind_size;
    uint32_t segment_count;
    mc_segment_t segments[MC_MAX_SEGMENTS];
    uint32_t dylib_count;
    char     dylibs[MC_MAX_DYLIBS][MC_MAX_PATH];
    uint32_t rpath_count;
    char     rpaths[MC_MAX_RPATHS][MC_MAX_PATH];
    uint32_t symtab_symoff;
    uint32_t symtab_nsyms;
    uint32_t symtab_stroff;
    uint32_t symtab_strsize;
} mc_macho_info_t;

typedef struct {
    void     *base_addr;
    size_t    mapped_size;
    uint64_t  min_vmaddr;
    uint64_t  slide;
    void     *entry_point;
    uint32_t  fixups_applied;
    uint32_t  symbols_bound;
    bool      jit_rx_active;
    mc_macho_info_t info;
} mc_loaded_image_t;

typedef void *(*mc_symbol_resolver_fn)(const char *symbol_name, const char *dylib_hint, void *ctx);

const char *mc_status_string(mc_status_t status);
const char *mc_macho_last_error_detail(void);
void mc_macho_set_search_context(const char *binary_path, const char *rootfs_host_path);

/* Parse a Mach-O 64-bit or FAT image from memory; selects arm64 and explicitly flags arm64e-only binaries. */
mc_status_t mc_macho_parse(const uint8_t *buf, size_t len, mc_macho_info_t *out_info);

/* Parse a Mach-O binary from disk. */
mc_status_t mc_macho_parse_file(const char *path, mc_macho_info_t *out_info);

/* Map segments into memory, apply LC_DYLD_CHAINED_FIXUPS / LC_DYLD_INFO_ONLY, and protect RX (requires StikJIT on iOS). */
mc_status_t mc_macho_load_image(
    const uint8_t *buf,
    size_t len,
    bool require_exec_prot,
    mc_symbol_resolver_fn resolver,
    void *resolver_ctx,
    mc_loaded_image_t *out_image
);

/* Unmap a loaded guest image and release all pages cleanly. */
void mc_macho_unload_image(mc_loaded_image_t *image);

/* Patch an arm64 MH_EXECUTE binary into a loadable MH_DYLIB copy (LiveContainer-style) for dlopen() guest UIKit launch. */
mc_status_t mc_macho_patch_to_dylib(const char *src_path, const char *dst_path);

#ifdef __cplusplus
}
#endif

#endif /* MC_MACHO_H */
