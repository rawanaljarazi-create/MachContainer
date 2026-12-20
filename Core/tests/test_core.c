#define _POSIX_C_SOURCE 200809L

#include "mc_macho.h"
#include "mc_vfs.h"
#include "mc_deb.h"
#include "mc_runtime.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static void write_u32_le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static void write_u64_le(uint8_t *p, uint64_t v) {
    write_u32_le(p, (uint32_t)(v & 0xFFFFFFFFu));
    write_u32_le(p + 4, (uint32_t)(v >> 32));
}

static void write_u16_le(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static void *test_resolver(const char *sym, const char *hint, void *ctx) {
    (void)hint;
    (void)ctx;
    if (strcmp(sym, "_puts") == 0) return (void *)(uintptr_t)0xdeadbeef00001000ull;
    return NULL;
}

static void test_macho_parse_and_chained_fixups(void) {
    uint8_t img[8192];
    memset(img, 0, sizeof(img));

    /* Mach-O 64 header: arm64 */
    write_u32_le(img + 0, MC_MH_MAGIC_64);
    write_u32_le(img + 4, MC_CPU_TYPE_ARM64);
    write_u32_le(img + 8, MC_CPU_SUBTYPE_ALL);
    write_u32_le(img + 12, 2); /* MH_EXECUTE */
    write_u32_le(img + 16, 4); /* ncmds */
    write_u32_le(img + 20, 72 + 72 + 24 + 16); /* sizeofcmds */

    /* LC_SEGMENT_64 __TEXT */
    uint8_t *lc = img + 32;
    write_u32_le(lc + 0, MC_LC_SEGMENT_64);
    write_u32_le(lc + 4, 72);
    memcpy(lc + 8, "__TEXT", 6);
    write_u64_le(lc + 24, 0x100000000ull);
    write_u64_le(lc + 32, 4096);
    write_u64_le(lc + 40, 0);
    write_u64_le(lc + 48, 4096);
    write_u32_le(lc + 56, 5);
    write_u32_le(lc + 60, 5);
    lc += 72;

    /* LC_SEGMENT_64 __DATA */
    write_u32_le(lc + 0, MC_LC_SEGMENT_64);
    write_u32_le(lc + 4, 72);
    memcpy(lc + 8, "__DATA", 6);
    write_u64_le(lc + 24, 0x100001000ull);
    write_u64_le(lc + 32, 4096);
    write_u64_le(lc + 40, 4096);
    write_u64_le(lc + 48, 4096);
    write_u32_le(lc + 56, 3);
    write_u32_le(lc + 60, 3);
    lc += 72;

    /* LC_MAIN */
    write_u32_le(lc + 0, MC_LC_MAIN);
    write_u32_le(lc + 4, 24);
    write_u64_le(lc + 8, 0x400);
    lc += 24;

    /* LC_DYLD_CHAINED_FIXUPS pointing to offset 5120 */
    write_u32_le(lc + 0, MC_LC_DYLD_CHAINED_FIXUPS);
    write_u32_le(lc + 4, 16);
    write_u32_le(lc + 8, 5120);
    write_u32_le(lc + 12, 256);

    /* Put a bind fixup at __DATA offset 0 (image offset 4096): bind ordinal 0, addend 0, next=0 */
    uint64_t bind_ptr = (1ull << 63) | 0ull;
    write_u64_le(img + 4096, bind_ptr);

    /* Build dyld_chained_fixups_header at offset 5120 */
    uint8_t *cf = img + 5120;
    write_u32_le(cf + 4, 32);   /* starts_offset */
    write_u32_le(cf + 8, 128);  /* imports_offset */
    write_u32_le(cf + 12, 160); /* symbols_offset */
    write_u32_le(cf + 16, 1);   /* imports_count */
    write_u32_le(cf + 20, 1);   /* DYLD_CHAINED_IMPORT */

    /* starts_in_image at cf + 32 */
    uint8_t *starts = cf + 32;
    write_u32_le(starts + 0, 1);  /* seg_count */
    write_u32_le(starts + 4, 16); /* seg_info_offset[0] */
    uint8_t *si = starts + 16;
    write_u16_le(si + 4, 4096);   /* page_size */
    write_u16_le(si + 6, 6);      /* DYLD_CHAINED_PTR_64_OFFSET */
    write_u64_le(si + 8, 4096);   /* segment_offset (__DATA) */
    write_u16_le(si + 20, 1);     /* page_count */
    write_u16_le(si + 22, 0);     /* page_start[0] = 0 */

    /* imports[0]: lib_ordinal=1, weak=0, name_offset=0 */
    write_u32_le(cf + 128, 1u);
    memcpy(cf + 160, "_puts", 6);

    mc_loaded_image_t loaded;
    mc_status_t st = mc_macho_load_image(img, sizeof(img), true, test_resolver, NULL, &loaded);
    assert(st == MC_OK);
    assert(loaded.fixups_applied == 1);
    assert(loaded.symbols_bound == 1);
    uint64_t resolved = *(uint64_t *)((uint8_t *)loaded.base_addr + 4096);
    assert(resolved == 0xdeadbeef00001000ull);

    mc_mem_region_t regs[MC_MAX_SEGMENTS];
    uint32_t rc = mc_runtime_snapshot_regions(&loaded, regs, MC_MAX_SEGMENTS);
    assert(rc == 2);
    assert(strcmp(regs[0].name, "__TEXT") == 0);
    assert(strcmp(regs[1].name, "__DATA") == 0);

    mc_macho_unload_image(&loaded);

    /* Verify arm64e rejection */
    write_u32_le(img + 8, MC_CPU_SUBTYPE_ARM64E);
    mc_macho_info_t info;
    assert(mc_macho_parse(img, sizeof(img), &info) == MC_ERR_ARM64E_UNSUPPORTED);
    printf("[PASS] test_macho_parse_and_chained_fixups\n");
}

static void test_vfs_translation_and_escape(void) {
    mc_vfs_t vfs;
    assert(mc_vfs_init(&vfs, "/tmp/mc_test_rootfs") == MC_OK);
    assert(mc_vfs_prepare_layout(&vfs) == MC_OK);

    char out[MC_MAX_PATH];
    assert(mc_vfs_translate(&vfs, "/var/jb/usr/bin/dpkg", out, sizeof(out)) == MC_OK);
    assert(strcmp(out, "/tmp/mc_test_rootfs/var/jb/usr/bin/dpkg") == 0);

    /* Traversal attempt must stay jailed inside container_root */
    assert(mc_vfs_translate(&vfs, "/var/jb/../../../../etc/passwd", out, sizeof(out)) == MC_OK);
    assert(strcmp(out, "/tmp/mc_test_rootfs/etc/passwd") == 0);

    /* System framework passthrough */
    assert(mc_vfs_translate(&vfs, "/System/Library/Frameworks/UIKit.framework/UIKit", out, sizeof(out)) == MC_OK);
    assert(strcmp(out, "/System/Library/Frameworks/UIKit.framework/UIKit") == 0);

    assert(mc_vfs_virtual_euid() == 0);
    printf("[PASS] test_vfs_translation_and_escape\n");
}

static void test_deb_and_control(void) {
    const char *ctrl =
        "Package: org.coolstar.sileo\n"
        "Version: 2.5.1\n"
        "Architecture: iphoneos-arm64\n"
        "Maintainer: Sileo Team\n"
        "Description: Modern APT package manager\n";
    mc_deb_control_t parsed;
    assert(mc_deb_parse_control(ctrl, strlen(ctrl), &parsed) == MC_OK);
    assert(strcmp(parsed.package, "org.coolstar.sileo") == 0);
    assert(strcmp(parsed.version, "2.5.1") == 0);
    assert(strcmp(parsed.architecture, "iphoneos-arm64") == 0);

    /* Minimal valid ar .deb in memory */
    uint8_t deb[512];
    size_t p = 0;
    memcpy(deb + p, "!<arch>\n", 8); p += 8;
    p += (size_t)snprintf((char *)deb + p, sizeof(deb) - p, "%-16s%-12d%-6d%-6d%-8o%-10d`\n",
                          "debian-binary", 0, 0, 0, 0100644, 4);
    memcpy(deb + p, "2.0\n", 4); p += 4;
    p += (size_t)snprintf((char *)deb + p, sizeof(deb) - p, "%-16s%-12d%-6d%-6d%-8o%-10d`\n",
                          "control.tar.zst", 0, 0, 0, 0100644, 4);
    memcpy(deb + p, "CTRL", 4); p += 4;
    p += (size_t)snprintf((char *)deb + p, sizeof(deb) - p, "%-16s%-12d%-6d%-6d%-8o%-10d`\n",
                          "data.tar.zst", 0, 0, 0, 0100644, 4);
    memcpy(deb + p, "DATA", 4); p += 4;

    mc_deb_layout_t layout;
    assert(mc_deb_inspect(deb, p, &layout) == MC_OK);
    assert(strcmp(layout.debian_binary, "2.0") == 0);
    assert(layout.control_comp == MC_COMP_ZSTD);
    assert(layout.data_comp == MC_COMP_ZSTD);
    printf("[PASS] test_deb_and_control\n");
}


static void test_expandable_app_scanner(void) {
    mc_vfs_t vfs;
    char tmpl[] = "/tmp/mc_test_rootfs_XXXXXX";
    char *root = mkdtemp(tmpl);
    assert(root != NULL);
    assert(mc_vfs_init(&vfs, root) == MC_OK);
    assert(mc_vfs_prepare_layout(&vfs) == MC_OK);

    mc_app_entry_t apps[8];
    assert(mc_vfs_scan_apps(&vfs, apps, 8) == 0);

    char p1[512], p2[512], p3[512];
    snprintf(p1, sizeof(p1), "%s/var/jb/Applications/Sileo.app", root);
    snprintf(p2, sizeof(p2), "%s/var/jb/Applications/Sileo.app/Info.plist", root);
    snprintf(p3, sizeof(p3), "%s/var/jb/Applications/Filza.app", root);
    mkdir(p1, 0755);
    FILE *f1 = fopen(p2, "wb");
    assert(f1 != NULL);
    fputs("plist", f1);
    fclose(f1);
    assert(mc_vfs_scan_apps(&vfs, apps, 8) == 1);
    assert(apps[0].has_info_plist == true);

    mkdir(p3, 0755);
    assert(mc_vfs_scan_apps(&vfs, apps, 8) == 2);
    printf("[PASS] test_expandable_app_scanner\n");
}


#include <unistd.h>

static void make_tar_hdr(uint8_t *hdr, const char *name, uint64_t size, uint8_t typeflag, const char *linkname) {
    memset(hdr, 0, 512);
    snprintf((char *)hdr, 100, "%s", name);
    snprintf((char *)(hdr + 100), 8, "%07o", 0755);
    snprintf((char *)(hdr + 124), 12, "%011llo", (unsigned long long)size);
    hdr[156] = typeflag;
    if (linkname) snprintf((char *)(hdr + 157), 100, "%s", linkname);
    memcpy(hdr + 257, "ustar", 6);
    memset(hdr + 148, ' ', 8);
    unsigned sum = 0;
    for (int i = 0; i < 512; i++) sum += hdr[i];
    snprintf((char *)(hdr + 148), 8, "%06o", sum);
}

static void test_tar_symlinks_and_longlink(void) {
    uint8_t tar[512 * 6];
    memset(tar, 0, sizeof(tar));

    /* Entry 1: GNU LongLink ('L') setting a long path for the next file */
    const char *long_name = "var/jb/usr/lib/libprocursus_example_very_long_library_name.1.dylib";
    make_tar_hdr(tar + 0, "././@LongLink", strlen(long_name) + 1, 'L', NULL);
    memcpy(tar + 512, long_name, strlen(long_name) + 1);

    /* Entry 2: regular file using the long path */
    make_tar_hdr(tar + 1024, "truncated", 4, '0', NULL);
    memcpy(tar + 1536, "DYLI", 4);

    /* Entry 3: symlink ('2') libprocursus.dylib -> libprocursus_example_very_long_library_name.1.dylib */
    make_tar_hdr(tar + 2048, "var/jb/usr/lib/libprocursus.dylib", 0, '2', "libprocursus_example_very_long_library_name.1.dylib");

    uint32_t extracted = 0;
    assert(mc_tar_extract_buffer(tar, sizeof(tar), "/tmp/mc_test_tar", &extracted) == MC_OK);
    assert(extracted == 2);

    char target[256];
    ssize_t n = readlink("/tmp/mc_test_tar/var/jb/usr/lib/libprocursus.dylib", target, sizeof(target) - 1);
    assert(n > 0);
    target[n] = '\0';
    assert(strcmp(target, "libprocursus_example_very_long_library_name.1.dylib") == 0);
    printf("[PASS] test_tar_symlinks_and_longlink\n");
}

int main(void) {
    test_macho_parse_and_chained_fixups();
    test_vfs_translation_and_escape();
    test_deb_and_control();
    test_expandable_app_scanner();
    test_tar_symlinks_and_longlink();
    printf("ALL CORE TESTS PASSED (5/5)\n");
    return 0;
}
