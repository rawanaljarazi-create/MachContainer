#ifndef MC_VFS_H
#define MC_VFS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "mc_macho.h"

#ifdef __cplusplus
extern "C" {
#endif

#define MC_MAX_APPS 128

typedef struct {
    char container_root[MC_MAX_PATH];   /* e.g. <AppContainer>/Documents/rootfs */
    char jb_prefix[MC_MAX_PATH];        /* "<container_root>/var/jb" */
} mc_vfs_t;

typedef struct {
    char     bundle_name[128];          /* e.g. "Sileo.app" */
    char     guest_bundle_path[MC_MAX_PATH]; /* e.g. "/var/jb/Applications/Sileo.app" */
    char     host_bundle_path[MC_MAX_PATH];
    char     info_plist_path[MC_MAX_PATH];
    char     executable_path[MC_MAX_PATH];
    bool     has_info_plist;
    bool     has_arm64_macho;
    bool     is_arm64e_only;
} mc_app_entry_t;

/* Initialize rootfs layout descriptors (<container_root>/var/jb, /tmp, /etc, /var/lib/dpkg). */
mc_status_t mc_vfs_init(mc_vfs_t *vfs, const char *container_root);

/* Create the standard Procursus rootless directory skeleton inside container_root. */
mc_status_t mc_vfs_prepare_layout(const mc_vfs_t *vfs);

/* Translate guest path (e.g. /var/jb/usr/bin/dpkg or /etc/apt) into sandboxed host path, preventing '..' escape. */
mc_status_t mc_vfs_translate(const mc_vfs_t *vfs, const char *guest_path, char *out_host_path, size_t out_cap);

/* Scan <container_root>/var/jb/Applications and <container_root>/Applications for installed .app bundles.
   Dynamically expands as Sileo, Zebra, Irisin, dpkg, or local .debs install new apps. */
uint32_t mc_vfs_scan_apps(const mc_vfs_t *vfs, mc_app_entry_t *out_apps, uint32_t max_apps);

/* Virtualized privilege check for guest dpkg/apt inside sandbox (returns 0). */
uint32_t mc_vfs_virtual_euid(void);

#ifdef __cplusplus
}
#endif

#endif /* MC_VFS_H */
