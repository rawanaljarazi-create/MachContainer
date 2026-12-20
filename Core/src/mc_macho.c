#define _POSIX_C_SOURCE 200809L

#include "mc_macho.h"
#include "mc_runtime.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#ifdef __APPLE__
#include <dlfcn.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <pthread.h>
#endif

static uint32_t read_u32_le(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint32_t read_u32_be(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint64_t read_u64_le(const uint8_t *p) {
    return (uint64_t)read_u32_le(p) | ((uint64_t)read_u32_le(p + 4) << 32);
}

static uint16_t read_u16_le(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static bool read_uleb128(const uint8_t **p, const uint8_t *end, uint64_t *out) {
    uint64_t result = 0;
    unsigned shift = 0;
    while (*p < end) {
        uint8_t byte = *(*p)++;
        result |= (uint64_t)(byte & 0x7Fu) << shift;
        if ((byte & 0x80u) == 0) {
            *out = result;
            return true;
        }
        shift += 7;
        if (shift >= 64) return false;
    }
    return false;
}

static bool read_sleb128(const uint8_t **p, const uint8_t *end, int64_t *out) {
    int64_t result = 0;
    unsigned shift = 0;
    uint8_t byte = 0;
    while (*p < end) {
        byte = *(*p)++;
        result |= (int64_t)(byte & 0x7Fu) << shift;
        shift += 7;
        if ((byte & 0x80u) == 0) {
            if (shift < 64 && (byte & 0x40u)) {
                result |= -((int64_t)1 << shift);
            }
            *out = result;
            return true;
        }
        if (shift >= 64) return false;
    }
    return false;
}

static _Thread_local char g_last_err_detail[256] = {0};

const char *mc_macho_last_error_detail(void) {
    return g_last_err_detail;
}

static char g_search_exe_dir[512];
static char g_search_rootfs_dir[512];

void mc_macho_set_search_context(const char *binary_path, const char *rootfs_host_path) {
    g_search_exe_dir[0] = '\0';
    g_search_rootfs_dir[0] = '\0';
    if (binary_path && binary_path[0] != '\0') {
        const char *slash = strrchr(binary_path, '/');
        if (slash && slash > binary_path) {
            size_t dlen = (size_t)(slash - binary_path);
            if (dlen >= sizeof(g_search_exe_dir)) dlen = sizeof(g_search_exe_dir) - 1;
            memcpy(g_search_exe_dir, binary_path, dlen);
            g_search_exe_dir[dlen] = '\0';
        }
        const char *jb = strstr(binary_path, "/var/jb/");
        if (jb && jb > binary_path) {
            size_t rlen = (size_t)(jb - binary_path);
            if (rlen >= sizeof(g_search_rootfs_dir)) rlen = sizeof(g_search_rootfs_dir) - 1;
            memcpy(g_search_rootfs_dir, binary_path, rlen);
            g_search_rootfs_dir[rlen] = '\0';
        }
    }
    if (rootfs_host_path && rootfs_host_path[0] != '\0') {
        snprintf(g_search_rootfs_dir, sizeof(g_search_rootfs_dir), "%s", rootfs_host_path);
    }
}


static void set_err_detail(const char *sym, const char *hint) {
    if (sym && hint && hint[0] != '\0') {
        snprintf(g_last_err_detail, sizeof(g_last_err_detail), "%s (from %s)", sym, hint);
    } else if (sym) {
        snprintf(g_last_err_detail, sizeof(g_last_err_detail), "%s", sym);
    } else {
        g_last_err_detail[0] = '\0';
    }
}

const char *mc_status_string(mc_status_t status) {
    switch (status) {
        case MC_OK: return "ok";
        case MC_ERR_INVALID_ARG: return "invalid argument";
        case MC_ERR_IO: return "I/O error";
        case MC_ERR_BAD_MAGIC: return "not a 64-bit Mach-O or FAT binary";
        case MC_ERR_NO_ARM64_SLICE: return "no arm64 slice found";
        case MC_ERR_ARM64E_UNSUPPORTED: return "arm64e-only binary rejected (PAC unavailable in sideloaded StikJIT process)";
        case MC_ERR_TRUNCATED: return "truncated Mach-O image";
        case MC_ERR_ENCRYPTED_BINARY: return "FairPlay-encrypted Mach-O binary cannot be loaded";
        case MC_ERR_JIT_REQUIRED: return "StikJIT (CS_DEBUGGED) is required before mapping executable pages";
        case MC_ERR_MMAP_FAILED: return "memory mapping failed";
        case MC_ERR_FIXUP_FAILED: return "dyld chained fixup / rebase failed";
        case MC_ERR_SYMBOL_UNRESOLVED: return "external symbol resolution failed";
        case MC_ERR_EXEC_FAILED: return "guest execution failed";
        case MC_ERR_UIKIT_NESTED_MAIN: return "UIKit GUI app mapped & bound cleanly, but cannot run nested UIApplicationMain in-process without LiveContainer-style dyld/libobjc relaunch (crash prevented)";
        default: return "unknown error";
    }
}

mc_status_t mc_macho_parse(const uint8_t *buf, size_t len, mc_macho_info_t *out_info) {
    if (!buf || !out_info || len < 32) {
        return MC_ERR_INVALID_ARG;
    }
    memset(out_info, 0, sizeof(*out_info));

    uint64_t slice_off = 0;
    uint64_t slice_size = (uint64_t)len;
    uint32_t magic_le = read_u32_le(buf);
    uint32_t magic_be = read_u32_be(buf);

    if (magic_be == MC_FAT_MAGIC || magic_le == MC_FAT_CIGAM) {
        out_info->is_fat = true;
        uint32_t nfat = read_u32_be(buf + 4);
        if (nfat == 0 || nfat > 32 || (size_t)(8 + nfat * 20) > len) {
            return MC_ERR_TRUNCATED;
        }
        bool found_arm64 = false;
        bool found_arm64e = false;
        for (uint32_t i = 0; i < nfat; i++) {
            const uint8_t *arch = buf + 8 + i * 20;
            uint32_t cputype = read_u32_be(arch + 0);
            uint32_t cpusub = read_u32_be(arch + 4) & 0x00ffffffu;
            uint32_t off = read_u32_be(arch + 8);
            uint32_t sz = read_u32_be(arch + 12);
            if (cputype == MC_CPU_TYPE_ARM64) {
                if (cpusub == MC_CPU_SUBTYPE_ARM64E) {
                    found_arm64e = true;
                } else {
                    slice_off = off;
                    slice_size = sz;
                    found_arm64 = true;
                    break;
                }
            }
        }
        if (!found_arm64) {
            return found_arm64e ? MC_ERR_ARM64E_UNSUPPORTED : MC_ERR_NO_ARM64_SLICE;
        }
    } else if (magic_le != MC_MH_MAGIC_64) {
        return MC_ERR_BAD_MAGIC;
    }

    if (slice_off > len || slice_size < 32 || slice_off + slice_size > len) {
        return MC_ERR_TRUNCATED;
    }

    const uint8_t *mh = buf + slice_off;
    if (read_u32_le(mh) != MC_MH_MAGIC_64) {
        return MC_ERR_BAD_MAGIC;
    }

    out_info->slice_offset = slice_off;
    out_info->slice_size = slice_size;
    out_info->cputype = read_u32_le(mh + 4);
    out_info->cpusubtype = read_u32_le(mh + 8);
    out_info->filetype = read_u32_le(mh + 12);
    uint32_t ncmds = read_u32_le(mh + 16);
    uint32_t sizeofcmds = read_u32_le(mh + 20);
    out_info->flags = read_u32_le(mh + 24);

    if (out_info->cputype != MC_CPU_TYPE_ARM64) {
        return MC_ERR_NO_ARM64_SLICE;
    }
    if ((out_info->cpusubtype & 0x00ffffffu) == MC_CPU_SUBTYPE_ARM64E) {
        out_info->is_arm64e = true;
        return MC_ERR_ARM64E_UNSUPPORTED;
    }
    if ((uint64_t)32 + sizeofcmds > slice_size) {
        return MC_ERR_TRUNCATED;
    }

    uint64_t cursor = 32;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (cursor + 8 > (uint64_t)32 + sizeofcmds) {
            return MC_ERR_TRUNCATED;
        }
        uint32_t cmd = read_u32_le(mh + cursor);
        uint32_t cmdsize = read_u32_le(mh + cursor + 4);
        if (cmdsize < 8 || cursor + cmdsize > (uint64_t)32 + sizeofcmds) {
            return MC_ERR_TRUNCATED;
        }
        const uint8_t *lc = mh + cursor;

        if (cmd == MC_LC_SEGMENT_64 && cmdsize >= 72) {
            if (out_info->segment_count < MC_MAX_SEGMENTS) {
                mc_segment_t *seg = &out_info->segments[out_info->segment_count++];
                memcpy(seg->segname, lc + 8, 16);
                seg->segname[16] = '\0';
                seg->vmaddr   = read_u64_le(lc + 24);
                seg->vmsize   = read_u64_le(lc + 32);
                seg->fileoff  = read_u64_le(lc + 40);
                seg->filesize = read_u64_le(lc + 48);
                seg->maxprot  = read_u32_le(lc + 56);
                seg->initprot = read_u32_le(lc + 60);
                seg->nsects   = read_u32_le(lc + 64);
            }
        } else if (cmd == MC_LC_SYMTAB && cmdsize >= 24) {
            out_info->symtab_symoff  = read_u32_le(lc + 8);
            out_info->symtab_nsyms   = read_u32_le(lc + 12);
            out_info->symtab_stroff  = read_u32_le(lc + 16);
            out_info->symtab_strsize = read_u32_le(lc + 20);
        } else if (cmd == MC_LC_MAIN && cmdsize >= 24) {
            out_info->entry_offset = read_u64_le(lc + 8);
            out_info->stack_size   = read_u64_le(lc + 16);
        } else if ((cmd == MC_LC_LOAD_DYLIB || cmd == MC_LC_LOAD_WEAK_DYLIB || cmd == MC_LC_REEXPORT_DYLIB) && cmdsize >= 24) {
            uint32_t str_off = read_u32_le(lc + 8);
            if (str_off < cmdsize && out_info->dylib_count < MC_MAX_DYLIBS) {
                size_t max_len = cmdsize - str_off;
                if (max_len >= MC_MAX_PATH) max_len = MC_MAX_PATH - 1;
                memcpy(out_info->dylibs[out_info->dylib_count], lc + str_off, max_len);
                out_info->dylibs[out_info->dylib_count][max_len] = '\0';
                if (strstr(out_info->dylibs[out_info->dylib_count], "UIKit.framework") != NULL ||
                    strstr(out_info->dylibs[out_info->dylib_count], "SwiftUI.framework") != NULL) {
                    out_info->is_uikit_app = true;
                }
                out_info->dylib_count++;
            }
        } else if (cmd == MC_LC_RPATH && cmdsize >= 12) {
            uint32_t str_off = read_u32_le(lc + 8);
            if (str_off < cmdsize && out_info->rpath_count < MC_MAX_RPATHS) {
                size_t max_len = cmdsize - str_off;
                if (max_len >= MC_MAX_PATH) max_len = MC_MAX_PATH - 1;
                memcpy(out_info->rpaths[out_info->rpath_count], lc + str_off, max_len);
                out_info->rpaths[out_info->rpath_count][max_len] = '\0';
                out_info->rpath_count++;
            }
        } else if (cmd == MC_LC_DYLD_CHAINED_FIXUPS && cmdsize >= 16) {
            out_info->has_chained_fixups = true;
            out_info->chained_fixups_off = read_u32_le(lc + 8);
            out_info->chained_fixups_size = read_u32_le(lc + 12);
        } else if ((cmd == MC_LC_DYLD_INFO || cmd == MC_LC_DYLD_INFO_ONLY) && cmdsize >= 48) {
            out_info->has_dyld_info = true;
            out_info->dyld_rebase_off = read_u32_le(lc + 8);
            out_info->dyld_rebase_size = read_u32_le(lc + 12);
            out_info->dyld_bind_off = read_u32_le(lc + 16);
            out_info->dyld_bind_size = read_u32_le(lc + 20);
            out_info->dyld_lazy_bind_off = read_u32_le(lc + 32);
            out_info->dyld_lazy_bind_size = read_u32_le(lc + 36);
        } else if (cmd == MC_LC_CODE_SIGNATURE && cmdsize >= 16) {
            out_info->has_code_signature = true;
        } else if (cmd == MC_LC_ENCRYPTION_INFO_64 && cmdsize >= 24) {
            uint32_t cryptid = read_u32_le(lc + 16);
            if (cryptid != 0) {
                out_info->is_encrypted = true;
                return MC_ERR_ENCRYPTED_BINARY;
            }
        }
        cursor += cmdsize;
    }

    return MC_OK;
}

mc_status_t mc_macho_parse_file(const char *path, mc_macho_info_t *out_info) {
    if (!path || !out_info) return MC_ERR_INVALID_ARG;
    FILE *f = fopen(path, "rb");
    if (!f) return MC_ERR_IO;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return MC_ERR_IO; }
    long sz = ftell(f);
    if (sz <= 0 || sz > 256L * 1024L * 1024L) { fclose(f); return MC_ERR_IO; }
    rewind(f);
    uint8_t *buf = (uint8_t *)malloc((size_t)sz);
    if (!buf) { fclose(f); return MC_ERR_MMAP_FAILED; }
    size_t n = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    if (n != (size_t)sz) { free(buf); return MC_ERR_IO; }
    mc_status_t st = mc_macho_parse(buf, n, out_info);
    free(buf);
    return st;
}

/* Apply LC_DYLD_CHAINED_FIXUPS supporting formats 1 (IMPORT), 2 (IMPORT_ADDEND), and 3 (IMPORT_ADDEND64); fail closed on unknown formats or un-terminated symbol strings. */
static mc_status_t apply_chained_fixups(
    const uint8_t *slice,
    size_t slice_len,
    mc_loaded_image_t *img,
    mc_symbol_resolver_fn resolver,
    void *resolver_ctx
) {
    uint32_t off = img->info.chained_fixups_off;
    uint32_t sz = img->info.chained_fixups_size;
    if (off == 0 || sz < 28 || (uint64_t)off + sz > slice_len) {
        return MC_ERR_FIXUP_FAILED;
    }
    const uint8_t *hdr = slice + off;
    uint32_t starts_off  = read_u32_le(hdr + 4);
    uint32_t imports_off = read_u32_le(hdr + 8);
    uint32_t symbols_off = read_u32_le(hdr + 12);
    uint32_t imports_cnt = read_u32_le(hdr + 16);
    uint32_t imports_fmt = read_u32_le(hdr + 20); /* 1=IMPORT, 2=ADDEND, 3=ADDEND64 */

    if (imports_fmt < 1 || imports_fmt > 3) return MC_ERR_FIXUP_FAILED;
    if (starts_off + 4 > sz || symbols_off > sz) return MC_ERR_FIXUP_FAILED;

    const uint8_t *starts = hdr + starts_off;
    uint32_t seg_count = read_u32_le(starts + 0);
    if (starts_off + 4 + seg_count * 4 > sz) return MC_ERR_FIXUP_FAILED;

    for (uint32_t s = 0; s < seg_count; s++) {
        uint32_t seg_info_off = read_u32_le(starts + 4 + s * 4);
        if (seg_info_off == 0) continue;
        if (starts_off + seg_info_off + 22 > sz) return MC_ERR_FIXUP_FAILED;
        const uint8_t *si = starts + seg_info_off;
        uint16_t page_size    = read_u16_le(si + 4);
        uint16_t pointer_fmt  = read_u16_le(si + 6); /* 2 = PTR_64, 6 = PTR_64_OFFSET */
        uint64_t seg_offset   = read_u64_le(si + 8);
        uint16_t page_count   = read_u16_le(si + 20);

        if (pointer_fmt != 2 && pointer_fmt != 6) return MC_ERR_FIXUP_FAILED;
        if (starts_off + seg_info_off + 22 + page_count * 2 > sz) return MC_ERR_FIXUP_FAILED;

        for (uint16_t p = 0; p < page_count; p++) {
            uint16_t page_start = read_u16_le(si + 22 + p * 2);
            if (page_start == 0xFFFFu) continue;

            uint64_t cursor = seg_offset + (uint64_t)p * page_size + page_start;
            for (uint32_t guard = 0; guard < 65536; guard++) {
                if (cursor + 8 > img->mapped_size) return MC_ERR_FIXUP_FAILED;
                uint64_t *slot = (uint64_t *)((uint8_t *)img->base_addr + cursor);
                uint64_t raw = *slot;
                uint64_t is_bind = (raw >> 63) & 1u;
                uint64_t next = (raw >> 51) & 0xFFFu;

                if (is_bind) {
                    uint32_t ordinal = (uint32_t)(raw & 0xFFFFFFu);
                    int64_t addend = (int64_t)((raw >> 24) & 0xFFu);
                    if (ordinal >= imports_cnt) return MC_ERR_FIXUP_FAILED;

                    uint32_t name_off = 0;
                    int32_t lib_ordinal = 0;
                    bool is_weak = false;
                    if (imports_fmt == 1) {
                        if ((uint64_t)imports_off + (uint64_t)(ordinal + 1) * 4u > sz) return MC_ERR_FIXUP_FAILED;
                        uint32_t imp = read_u32_le(hdr + imports_off + ordinal * 4u);
                        lib_ordinal = (int8_t)(imp & 0xFFu);
                        is_weak = ((imp >> 8) & 1u) != 0;
                        name_off = (imp >> 9) & 0x7FFFFFu;
                    } else if (imports_fmt == 2) {
                        if ((uint64_t)imports_off + (uint64_t)(ordinal + 1) * 8u > sz) return MC_ERR_FIXUP_FAILED;
                        uint32_t imp = read_u32_le(hdr + imports_off + ordinal * 8u);
                        int32_t imp_add = (int32_t)read_u32_le(hdr + imports_off + ordinal * 8u + 4u);
                        lib_ordinal = (int8_t)(imp & 0xFFu);
                        is_weak = ((imp >> 8) & 1u) != 0;
                        name_off = (imp >> 9) & 0x7FFFFFu;
                        addend += imp_add;
                    } else {
                        if ((uint64_t)imports_off + (uint64_t)(ordinal + 1) * 16u > sz) return MC_ERR_FIXUP_FAILED;
                        uint64_t imp = read_u64_le(hdr + imports_off + ordinal * 16u);
                        int64_t imp_add = (int64_t)read_u64_le(hdr + imports_off + ordinal * 16u + 8u);
                        lib_ordinal = (int16_t)(imp & 0xFFFFu);
                        is_weak = ((imp >> 16) & 1u) != 0;
                        name_off = (uint32_t)((imp >> 32) & 0xFFFFFFFFu);
                        addend += imp_add;
                    }

                    if ((uint64_t)symbols_off + name_off >= sz) return MC_ERR_FIXUP_FAILED;
                    const char *sym = (const char *)(hdr + symbols_off + name_off);
                    size_t avail = sz - (symbols_off + name_off);
                    if (memchr(sym, '\0', avail) == NULL) return MC_ERR_FIXUP_FAILED;

                    const char *dylib_hint = NULL;
                    if (lib_ordinal > 0 && (uint32_t)lib_ordinal <= img->info.dylib_count) {
                        dylib_hint = img->info.dylibs[lib_ordinal - 1];
                    }

                    void *addr = resolver ? resolver(sym, dylib_hint, resolver_ctx) : NULL;
                    if (!addr) {
                        if (is_weak || lib_ordinal == -3) {
                            *slot = 0;
                        } else {
                            set_err_detail(sym, dylib_hint);
                            return MC_ERR_SYMBOL_UNRESOLVED;
                        }
                    } else {
                        *slot = (uint64_t)(uintptr_t)addr + (uint64_t)addend;
                        img->symbols_bound++;
                    }
                } else {
                    uint64_t target = raw & 0xFFFFFFFFFull;
                    if (pointer_fmt == 6) {
                        *slot = (uint64_t)(uintptr_t)img->base_addr + target;
                    } else {
                        *slot = target + img->slide;
                    }
                }
                img->fixups_applied++;
                if (next == 0) break;
                cursor += next * 4u;
            }
        }
    }
    return MC_OK;
}

/* Apply legacy LC_DYLD_INFO / LC_DYLD_INFO_ONLY rebase + bind bytecodes for older Procursus binaries. */
static mc_status_t apply_dyld_info(
    const uint8_t *slice,
    size_t slice_len,
    mc_loaded_image_t *img,
    mc_symbol_resolver_fn resolver,
    void *resolver_ctx
) {
    /* 1. Rebase bytecode */
    if (img->info.dyld_rebase_size > 0) {
        if ((uint64_t)img->info.dyld_rebase_off + img->info.dyld_rebase_size > slice_len) {
            return MC_ERR_FIXUP_FAILED;
        }
        const uint8_t *p = slice + img->info.dyld_rebase_off;
        const uint8_t *end = p + img->info.dyld_rebase_size;
        uint32_t seg_idx = 0;
        uint64_t seg_off = 0;
        while (p < end) {
            uint8_t op = *p & 0xF0u;
            uint8_t imm = *p & 0x0Fu;
            p++;
            if (op == 0x00u) { /* REBASE_OPCODE_DONE */
                break;
            } else if (op == 0x10u) { /* SET_TYPE_IMM */
                continue;
            } else if (op == 0x20u) { /* SET_SEGMENT_AND_OFFSET_ULEB */
                seg_idx = imm;
                if (!read_uleb128(&p, end, &seg_off)) return MC_ERR_FIXUP_FAILED;
            } else if (op == 0x30u) { /* ADD_ADDR_ULEB */
                uint64_t delta = 0;
                if (!read_uleb128(&p, end, &delta)) return MC_ERR_FIXUP_FAILED;
                seg_off += delta;
            } else if (op == 0x40u) { /* ADD_ADDR_IMM_SCALED */
                seg_off += (uint64_t)imm * 8u;
            } else if (op == 0x50u || op == 0x60u) { /* DO_REBASE_IMM_TIMES / ULEB_TIMES */
                uint64_t cnt = (op == 0x50u) ? imm : 0;
                if (op == 0x60u && !read_uleb128(&p, end, &cnt)) return MC_ERR_FIXUP_FAILED;
                if (seg_idx >= img->info.segment_count) return MC_ERR_FIXUP_FAILED;
                uint64_t base_off = img->info.segments[seg_idx].vmaddr - img->min_vmaddr;
                for (uint64_t i = 0; i < cnt; i++) {
                    if (base_off + seg_off + 8 > img->mapped_size) return MC_ERR_FIXUP_FAILED;
                    uint64_t *slot = (uint64_t *)((uint8_t *)img->base_addr + base_off + seg_off);
                    *slot += img->slide;
                    img->fixups_applied++;
                    seg_off += 8u;
                }
            } else if (op == 0x70u) { /* DO_REBASE_ADD_ADDR_ULEB */
                uint64_t skip = 0;
                if (!read_uleb128(&p, end, &skip)) return MC_ERR_FIXUP_FAILED;
                if (seg_idx >= img->info.segment_count) return MC_ERR_FIXUP_FAILED;
                uint64_t base_off = img->info.segments[seg_idx].vmaddr - img->min_vmaddr;
                if (base_off + seg_off + 8 > img->mapped_size) return MC_ERR_FIXUP_FAILED;
                uint64_t *slot = (uint64_t *)((uint8_t *)img->base_addr + base_off + seg_off);
                *slot += img->slide;
                img->fixups_applied++;
                seg_off += 8u + skip;
            } else if (op == 0x80u) { /* DO_REBASE_ULEB_TIMES_SKIPPING_ULEB */
                uint64_t cnt = 0, skip = 0;
                if (!read_uleb128(&p, end, &cnt) || !read_uleb128(&p, end, &skip)) return MC_ERR_FIXUP_FAILED;
                if (seg_idx >= img->info.segment_count) return MC_ERR_FIXUP_FAILED;
                uint64_t base_off = img->info.segments[seg_idx].vmaddr - img->min_vmaddr;
                for (uint64_t i = 0; i < cnt; i++) {
                    if (base_off + seg_off + 8 > img->mapped_size) return MC_ERR_FIXUP_FAILED;
                    uint64_t *slot = (uint64_t *)((uint8_t *)img->base_addr + base_off + seg_off);
                    *slot += img->slide;
                    img->fixups_applied++;
                    seg_off += 8u + skip;
                }
            } else {
                return MC_ERR_FIXUP_FAILED;
            }
        }
    }

    /* 2. Bind + Lazy-Bind bytecodes */
    uint32_t bind_tables[2][2] = {
        { img->info.dyld_bind_off, img->info.dyld_bind_size },
        { img->info.dyld_lazy_bind_off, img->info.dyld_lazy_bind_size }
    };
    for (int t = 0; t < 2; t++) {
        uint32_t boff = bind_tables[t][0];
        uint32_t bsz = bind_tables[t][1];
        if (bsz == 0) continue;
        if ((uint64_t)boff + bsz > slice_len) return MC_ERR_FIXUP_FAILED;

        const uint8_t *p = slice + boff;
        const uint8_t *end = p + bsz;
        uint32_t seg_idx = 0;
        uint64_t seg_off = 0;
        int64_t addend = 0;
        const char *sym_name = NULL;
        bool sym_weak = false;

        while (p < end) {
            uint8_t op = *p & 0xF0u;
            uint8_t imm = *p & 0x0Fu;
            p++;
            if (op == 0x00u) { /* BIND_OPCODE_DONE */
                if (t == 0) break;
            } else if (op == 0x10u || op == 0x30u || op == 0x50u) { /* SET_DYLIB_ORDINAL_IMM / SPECIAL / SET_TYPE */
                continue;
            } else if (op == 0x20u) { /* SET_DYLIB_ORDINAL_ULEB */
                uint64_t dummy = 0;
                if (!read_uleb128(&p, end, &dummy)) return MC_ERR_FIXUP_FAILED;
            } else if (op == 0x40u) { /* SET_SYMBOL_TRAILING_FLAGS_IMM */
                sym_weak = (imm & 1u) != 0;
                sym_name = (const char *)p;
                const uint8_t *nul = memchr(p, '\0', (size_t)(end - p));
                if (!nul) return MC_ERR_FIXUP_FAILED;
                p = nul + 1;
            } else if (op == 0x60u) { /* SET_ADDEND_SLEB */
                if (!read_sleb128(&p, end, &addend)) return MC_ERR_FIXUP_FAILED;
            } else if (op == 0x70u) { /* SET_SEGMENT_AND_OFFSET_ULEB */
                seg_idx = imm;
                if (!read_uleb128(&p, end, &seg_off)) return MC_ERR_FIXUP_FAILED;
            } else if (op == 0x80u) { /* ADD_ADDR_ULEB */
                uint64_t delta = 0;
                if (!read_uleb128(&p, end, &delta)) return MC_ERR_FIXUP_FAILED;
                seg_off += delta;
            } else if (op == 0x90u || op == 0xA0u || op == 0xB0u || op == 0xC0u) { /* DO_BIND variants */
                uint64_t cnt = 1;
                uint64_t skip = 0;
                if (op == 0xA0u) {
                    if (!read_uleb128(&p, end, &skip)) return MC_ERR_FIXUP_FAILED;
                } else if (op == 0xB0u) {
                    skip = (uint64_t)imm * 8u;
                } else if (op == 0xC0u) {
                    if (!read_uleb128(&p, end, &cnt) || !read_uleb128(&p, end, &skip)) return MC_ERR_FIXUP_FAILED;
                }
                if (!sym_name || seg_idx >= img->info.segment_count) return MC_ERR_FIXUP_FAILED;
                void *addr = resolver ? resolver(sym_name, NULL, resolver_ctx) : NULL;
                if (!addr && !sym_weak) {
                    set_err_detail(sym_name, NULL);
                    return MC_ERR_SYMBOL_UNRESOLVED;
                }
                uint64_t base_off = img->info.segments[seg_idx].vmaddr - img->min_vmaddr;
                for (uint64_t i = 0; i < cnt; i++) {
                    if (base_off + seg_off + 8 > img->mapped_size) return MC_ERR_FIXUP_FAILED;
                    uint64_t *slot = (uint64_t *)((uint8_t *)img->base_addr + base_off + seg_off);
                    *slot = addr ? ((uint64_t)(uintptr_t)addr + (uint64_t)addend) : 0u;
                    if (addr) img->symbols_bound++;
                    img->fixups_applied++;
                    seg_off += 8u + skip;
                }
            } else {
                return MC_ERR_FIXUP_FAILED;
            }
        }
    }

    return MC_OK;
}

#ifdef __APPLE__
#define MC_MAX_GUEST_DYLIBS 16

typedef struct {
    char path[512];
    mc_loaded_image_t image;
    uint8_t *raw_buf;
    size_t raw_len;
    bool loaded;
} mc_guest_dylib_slot_t;

typedef struct {
    const mc_macho_info_t *info;
    bool dylibs_preloaded;
    int depth;
    void *(*objc_get_class_fn)(const char *);
    void *(*objc_get_metaclass_fn)(const char *);
    mc_guest_dylib_slot_t guest_dylibs[MC_MAX_GUEST_DYLIBS];
    uint32_t guest_dylib_count;
} mc_darwin_resolver_ctx_t;

static void *mc_find_symtab_export(const mc_guest_dylib_slot_t *slot, const char *symbol_name) {
    if (!slot || !slot->loaded || !slot->raw_buf || !symbol_name) return NULL;
    const mc_macho_info_t *info = &slot->image.info;
    if (info->symtab_nsyms == 0 || info->symtab_strsize == 0) return NULL;
    const uint8_t *slice = slot->raw_buf + info->slice_offset;
    uint64_t sym_end = (uint64_t)info->symtab_symoff + (uint64_t)info->symtab_nsyms * 16u;
    uint64_t str_end = (uint64_t)info->symtab_stroff + (uint64_t)info->symtab_strsize;
    if (sym_end > info->slice_size || str_end > info->slice_size) return NULL;

    const char *strtab = (const char *)(slice + info->symtab_stroff);
    for (uint32_t i = 0; i < info->symtab_nsyms; i++) {
        const uint8_t *nl = slice + info->symtab_symoff + (size_t)i * 16u;
        uint32_t strx = read_u32_le(nl);
        uint8_t n_type = nl[4];
        uint64_t n_value = read_u64_le(nl + 8);
        /* N_EXT (0x01) and N_SECT (0x0E) */
        if ((n_type & 0x01u) == 0 || (n_type & 0x0Eu) != 0x0Eu) continue;
        if (strx >= info->symtab_strsize) continue;
        if (strcmp(strtab + strx, symbol_name) == 0) {
            return (void *)(uintptr_t)(slot->image.slide + n_value);
        }
    }
    return NULL;
}

static bool mc_resolve_guest_dylib_host_path(const char *dylib_hint, char *out_path, size_t out_cap) {
    if (!dylib_hint || !out_path || out_cap == 0) return false;
    const char *sub = NULL;
    if (strncmp(dylib_hint, "@rpath/", 7) == 0) sub = dylib_hint + 7;
    else if (strncmp(dylib_hint, "@executable_path/", 17) == 0) sub = dylib_hint + 17;
    else if (strncmp(dylib_hint, "@loader_path/", 13) == 0) sub = dylib_hint + 13;

    char cand[512];
    if (sub && g_search_exe_dir[0] != '\0') {
        snprintf(cand, sizeof(cand), "%s/Frameworks/%s", g_search_exe_dir, sub);
        if (access(cand, R_OK) == 0) { snprintf(out_path, out_cap, "%s", cand); return true; }
        snprintf(cand, sizeof(cand), "%s/%s", g_search_exe_dir, sub);
        if (access(cand, R_OK) == 0) { snprintf(out_path, out_cap, "%s", cand); return true; }
        snprintf(cand, sizeof(cand), "%s/../lib/%s", g_search_exe_dir, sub);
        if (access(cand, R_OK) == 0) { snprintf(out_path, out_cap, "%s", cand); return true; }
    }
    if (strncmp(dylib_hint, "/var/jb/", 8) == 0 && g_search_rootfs_dir[0] != '\0') {
        snprintf(cand, sizeof(cand), "%s%s", g_search_rootfs_dir, dylib_hint);
        if (access(cand, R_OK) == 0) { snprintf(out_path, out_cap, "%s", cand); return true; }
    }
    if (sub && g_search_rootfs_dir[0] != '\0') {
        snprintf(cand, sizeof(cand), "%s/var/jb/usr/lib/%s", g_search_rootfs_dir, sub);
        if (access(cand, R_OK) == 0) { snprintf(out_path, out_cap, "%s", cand); return true; }
    }
    return false;
}

static void *mc_default_darwin_resolver(const char *symbol_name, const char *dylib_hint, void *ctx) {
    mc_darwin_resolver_ctx_t *rctx = (mc_darwin_resolver_ctx_t *)ctx;
    if (!symbol_name || symbol_name[0] == '\0') return NULL;
    const char *lookup = (symbol_name[0] == '_') ? (symbol_name + 1) : symbol_name;

    if (rctx && !rctx->dylibs_preloaded && rctx->info) {
        rctx->dylibs_preloaded = true;
        for (uint32_t i = 0; i < rctx->info->dylib_count; i++) {
            const char *path = rctx->info->dylibs[i];
            if (path[0] == '/' && strncmp(path, "/var/jb/", 8) != 0) {
                (void)dlopen(path, RTLD_LAZY | RTLD_GLOBAL);
            }
        }
        rctx->objc_get_class_fn = (void *(*)(const char *))dlsym(RTLD_DEFAULT, "objc_getClass");
        rctx->objc_get_metaclass_fn = (void *(*)(const char *))dlsym(RTLD_DEFAULT, "objc_getMetaClass");
    }

    if (dylib_hint && dylib_hint[0] == '/' && strncmp(dylib_hint, "/var/jb/", 8) != 0) {
        void *h = dlopen(dylib_hint, RTLD_LAZY | RTLD_GLOBAL);
        if (h) {
            void *a = dlsym(h, lookup);
            if (a) return a;
        }
    }

    void *addr = dlsym(RTLD_DEFAULT, lookup);
    if (addr) return addr;

    /* Try resolving @rpath/, @executable_path/, @loader_path/, or /var/jb/ guest dylibs */
    if (rctx && dylib_hint && rctx->depth < 3) {
        char host_dylib[512];
        if (mc_resolve_guest_dylib_host_path(dylib_hint, host_dylib, sizeof(host_dylib))) {
            void *h = dlopen(host_dylib, RTLD_LAZY | RTLD_GLOBAL);
            if (h) {
                void *a = dlsym(h, lookup);
                if (a) return a;
            }
            /* Fallback: map unsigned guest dylib in-memory and look up its LC_SYMTAB exports */
            for (uint32_t i = 0; i < rctx->guest_dylib_count; i++) {
                if (strcmp(rctx->guest_dylibs[i].path, host_dylib) == 0) {
                    return mc_find_symtab_export(&rctx->guest_dylibs[i], symbol_name);
                }
            }
            if (rctx->guest_dylib_count < MC_MAX_GUEST_DYLIBS) {
                FILE *f = fopen(host_dylib, "rb");
                if (f) {
                    fseek(f, 0, SEEK_END);
                    long sz = ftell(f);
                    rewind(f);
                    if (sz > 32 && sz <= 64L * 1024L * 1024L) {
                        uint8_t *dbuf = (uint8_t *)malloc((size_t)sz);
                        if (dbuf && fread(dbuf, 1, (size_t)sz, f) == (size_t)sz) {
                            mc_guest_dylib_slot_t *slot = &rctx->guest_dylibs[rctx->guest_dylib_count++];
                            memset(slot, 0, sizeof(*slot));
                            snprintf(slot->path, sizeof(slot->path), "%s", host_dylib);
                            slot->raw_buf = dbuf;
                            slot->raw_len = (size_t)sz;
                            rctx->depth++;
                            if (mc_macho_load_image(dbuf, (size_t)sz, true, mc_default_darwin_resolver, rctx, &slot->image) == MC_OK) {
                                slot->loaded = true;
                            }
                            rctx->depth--;
                            fclose(f);
                            if (slot->loaded) {
                                return mc_find_symtab_export(slot, symbol_name);
                            }
                        } else {
                            free(dbuf);
                            fclose(f);
                        }
                    } else {
                        fclose(f);
                    }
                }
            }
        }
    }

    /* Fallback for Objective-C class & metaclass references */
    if (rctx && strncmp(lookup, "OBJC_CLASS_$_", 13) == 0 && rctx->objc_get_class_fn) {
        return rctx->objc_get_class_fn(lookup + 13);
    }
    if (rctx && strncmp(lookup, "OBJC_METACLASS_$_", 17) == 0 && rctx->objc_get_metaclass_fn) {
        return rctx->objc_get_metaclass_fn(lookup + 17);
    }
    return NULL;
}

static bool mc_apple_protect_rx(void *addr, size_t size) {
    kern_return_t kr = vm_protect(
        mach_task_self(),
        (vm_address_t)(uintptr_t)addr,
        (vm_size_t)size,
        FALSE,
        VM_PROT_READ | VM_PROT_EXECUTE
    );
    if (kr == KERN_SUCCESS) {
        sys_icache_invalidate(addr, size);
        return true;
    }
    kr = vm_protect(
        mach_task_self(),
        (vm_address_t)(uintptr_t)addr,
        (vm_size_t)size,
        FALSE,
        VM_PROT_READ | VM_PROT_EXECUTE | VM_PROT_COPY
    );
    if (kr == KERN_SUCCESS) {
        sys_icache_invalidate(addr, size);
        return true;
    }
    if (mprotect(addr, size, PROT_READ | PROT_EXEC) == 0) {
        sys_icache_invalidate(addr, size);
        return true;
    }
    return false;
}
#endif

mc_status_t mc_macho_load_image(
    const uint8_t *buf,
    size_t len,
    bool require_exec_prot,
    mc_symbol_resolver_fn resolver,
    void *resolver_ctx,
    mc_loaded_image_t *out_image
) {
    if (!buf || !out_image) return MC_ERR_INVALID_ARG;
    memset(out_image, 0, sizeof(*out_image));
    g_last_err_detail[0] = '\0';

    mc_status_t st = mc_macho_parse(buf, len, &out_image->info);
    if (st != MC_OK) return st;

#ifdef __APPLE__
    if (require_exec_prot && !mc_runtime_is_jit_enabled()) {
        return MC_ERR_JIT_REQUIRED;
    }
    mc_darwin_resolver_ctx_t default_rctx;
    memset(&default_rctx, 0, sizeof(default_rctx));
    default_rctx.info = &out_image->info;
    if (!resolver) {
        resolver = mc_default_darwin_resolver;
        resolver_ctx = &default_rctx;
    }
#endif

    uint64_t min_vm = UINT64_MAX;
    uint64_t max_vm = 0;
    for (uint32_t i = 0; i < out_image->info.segment_count; i++) {
        const mc_segment_t *seg = &out_image->info.segments[i];
        if (strcmp(seg->segname, "__PAGEZERO") == 0 || seg->vmsize == 0) continue;
        if (seg->vmaddr < min_vm) min_vm = seg->vmaddr;
        if (seg->vmaddr + seg->vmsize > max_vm) max_vm = seg->vmaddr + seg->vmsize;
    }
    if (min_vm >= max_vm) return MC_ERR_TRUNCATED;

    long page_sz = sysconf(_SC_PAGESIZE);
    if (page_sz <= 0) page_sz = 16384;
    uint64_t span = max_vm - min_vm;
    if (span > 512ull * 1024ull * 1024ull) return MC_ERR_MMAP_FAILED;
    size_t total_size = (size_t)((span + (uint64_t)page_sz - 1u) & ~((uint64_t)page_sz - 1u));

    /* Allocate RW anonymous pages (no MAP_JIT / PROT_EXEC on initial mmap so StikJIT CS_DEBUGGED succeeds on iOS 17-27). */
    void *base = mmap(NULL, total_size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    if (base == MAP_FAILED) {
        return MC_ERR_MMAP_FAILED;
    }

    out_image->base_addr = base;
    out_image->mapped_size = total_size;
    out_image->min_vmaddr = min_vm;
    out_image->slide = (uint64_t)(uintptr_t)base - min_vm;

    const uint8_t *slice = buf + out_image->info.slice_offset;
    for (uint32_t i = 0; i < out_image->info.segment_count; i++) {
        const mc_segment_t *seg = &out_image->info.segments[i];
        if (strcmp(seg->segname, "__PAGEZERO") == 0 || seg->vmsize == 0) continue;
        uint64_t dest_off = seg->vmaddr - min_vm;
        if (seg->filesize > 0) {
            if (seg->fileoff + seg->filesize > out_image->info.slice_size ||
                dest_off + seg->filesize > total_size) {
                st = MC_ERR_TRUNCATED;
                goto fail;
            }
            memcpy((uint8_t *)base + dest_off, slice + seg->fileoff, (size_t)seg->filesize);
        }
    }

    if (out_image->info.has_chained_fixups) {
        st = apply_chained_fixups(slice, (size_t)out_image->info.slice_size, out_image, resolver, resolver_ctx);
        if (st != MC_OK) goto fail;
    } else if (out_image->info.has_dyld_info) {
        st = apply_dyld_info(slice, (size_t)out_image->info.slice_size, out_image, resolver, resolver_ctx);
        if (st != MC_OK) goto fail;
    }

    if (require_exec_prot) {
        for (uint32_t i = 0; i < out_image->info.segment_count; i++) {
            const mc_segment_t *seg = &out_image->info.segments[i];
            if (seg->vmsize == 0 || strcmp(seg->segname, "__PAGEZERO") == 0) continue;
            if ((seg->initprot & 4u) != 0 || strcmp(seg->segname, "__TEXT") == 0) {
                uint64_t dest_off = seg->vmaddr - min_vm;
                size_t seg_sz = (size_t)((seg->vmsize + (uint64_t)page_sz - 1u) & ~((uint64_t)page_sz - 1u));
                if (dest_off + seg_sz > total_size) seg_sz = total_size - (size_t)dest_off;
                void *seg_addr = (uint8_t *)base + dest_off;
#ifdef __APPLE__
                if (!mc_apple_protect_rx(seg_addr, seg_sz)) {
                    st = MC_ERR_MMAP_FAILED;
                    goto fail;
                }
#else
                if (mprotect(seg_addr, seg_sz, PROT_READ | PROT_EXEC) != 0) {
                    st = MC_ERR_MMAP_FAILED;
                    goto fail;
                }
#endif
                out_image->jit_rx_active = true;
            }
        }
    }

    if (out_image->info.entry_offset > 0 && out_image->info.entry_offset < total_size) {
        out_image->entry_point = (uint8_t *)base + out_image->info.entry_offset;
    }
    return MC_OK;

fail:
    mc_macho_unload_image(out_image);
    return st;
}

void mc_macho_unload_image(mc_loaded_image_t *image) {
    if (!image) return;
    if (image->base_addr && image->mapped_size > 0) {
        munmap(image->base_addr, image->mapped_size);
    }
    memset(image, 0, sizeof(*image));
}


static void write_u32_le_buf(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static void write_u64_le_buf(uint8_t *p, uint64_t v) {
    write_u32_le_buf(p, (uint32_t)(v & 0xFFFFFFFFu));
    write_u32_le_buf(p + 4, (uint32_t)(v >> 32));
}

mc_status_t mc_macho_patch_to_dylib(const char *src_path, const char *dst_path) {
    if (!src_path || !dst_path) return MC_ERR_INVALID_ARG;
    FILE *in = fopen(src_path, "rb");
    if (!in) return MC_ERR_IO;
    if (fseek(in, 0, SEEK_END) != 0) { fclose(in); return MC_ERR_IO; }
    long sz = ftell(in);
    if (sz <= 32 || sz > 256L * 1024L * 1024L) { fclose(in); return MC_ERR_IO; }
    rewind(in);
    uint8_t *buf = (uint8_t *)malloc((size_t)sz);
    if (!buf) { fclose(in); return MC_ERR_MMAP_FAILED; }
    if (fread(buf, 1, (size_t)sz, in) != (size_t)sz) { free(buf); fclose(in); return MC_ERR_IO; }
    fclose(in);

    mc_macho_info_t info;
    mc_status_t st = mc_macho_parse(buf, (size_t)sz, &info);
    if (st != MC_OK) { free(buf); return st; }

    uint8_t *slice = buf + info.slice_offset;
    size_t slice_len = (size_t)info.slice_size;

    /* Convert MH_EXECUTE (2) -> MH_DYLIB (6) */
    write_u32_le_buf(slice + 12, 6u);

    /* Clear __PAGEZERO vmsize so dyld accepts the MH_DYLIB mapping */
    uint32_t ncmds = read_u32_le(slice + 16);
    uint32_t sizeofcmds = read_u32_le(slice + 20);
    uint64_t cursor = 32;
    for (uint32_t i = 0; i < ncmds && cursor + 8 <= (uint64_t)32 + sizeofcmds; i++) {
        uint32_t cmd = read_u32_le(slice + cursor);
        uint32_t cmdsize = read_u32_le(slice + cursor + 4);
        if (cmdsize < 8 || cursor + cmdsize > (uint64_t)32 + sizeofcmds) break;
        if (cmd == MC_LC_SEGMENT_64 && cmdsize >= 72) {
            if (memcmp(slice + cursor + 8, "__PAGEZERO", 10) == 0) {
                memcpy(slice + cursor + 8, "__NONE____", 10);
                write_u64_le_buf(slice + cursor + 24, 0u);
                write_u64_le_buf(slice + cursor + 32, 0u);
            }
        }
        cursor += cmdsize;
    }

    FILE *out = fopen(dst_path, "wb");
    if (!out) { free(buf); return MC_ERR_IO; }
    size_t written = fwrite(slice, 1, slice_len, out);
    fclose(out);
    free(buf);
    return (written == slice_len) ? MC_OK : MC_ERR_IO;
}
