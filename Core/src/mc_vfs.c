#define _POSIX_C_SOURCE 200809L

#include "mc_vfs.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

static mc_status_t mkdir_p(const char *path) {
    char tmp[MC_MAX_PATH];
    size_t len = strlen(path);
    if (len == 0 || len >= sizeof(tmp)) return MC_ERR_INVALID_ARG;
    memcpy(tmp, path, len + 1);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return MC_ERR_IO;
            *p = '/';
        }
    }
    if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return MC_ERR_IO;
    return MC_OK;
}

mc_status_t mc_vfs_init(mc_vfs_t *vfs, const char *container_root) {
    if (!vfs || !container_root || container_root[0] != '/') {
        return MC_ERR_INVALID_ARG;
    }
    size_t len = strlen(container_root);
    if (len == 0 || len >= MC_MAX_PATH - 32) return MC_ERR_INVALID_ARG;

    memset(vfs, 0, sizeof(*vfs));
    memcpy(vfs->container_root, container_root, len + 1);
    while (len > 1 && vfs->container_root[len - 1] == '/') {
        vfs->container_root[--len] = '\0';
    }
    memcpy(vfs->jb_prefix, vfs->container_root, len);
    memcpy(vfs->jb_prefix + len, "/var/jb", 8);
    return MC_OK;
}

mc_status_t mc_vfs_prepare_layout(const mc_vfs_t *vfs) {
    if (!vfs || vfs->container_root[0] == '\0') return MC_ERR_INVALID_ARG;
    static const char *dirs[] = {
        "/var/jb",
        "/var/jb/Applications",
        "/var/jb/usr/bin",
        "/var/jb/usr/lib",
        "/var/jb/etc/apt/sources.list.d",
        "/var/jb/var/lib/dpkg/info",
        "/var/jb/var/lib/dpkg/updates",
        "/var/jb/var/cache/apt/archives/partial",
        "/var/jb/tmp",
        "/tmp"
    };
    char full[MC_MAX_PATH];
    for (size_t i = 0; i < sizeof(dirs) / sizeof(dirs[0]); i++) {
        int n = snprintf(full, sizeof(full), "%s%s", vfs->container_root, dirs[i]);
        if (n < 0 || (size_t)n >= sizeof(full)) return MC_ERR_INVALID_ARG;
        mc_status_t st = mkdir_p(full);
        if (st != MC_OK) return st;
    }
    return MC_OK;
}

mc_status_t mc_vfs_translate(const mc_vfs_t *vfs, const char *guest_path, char *out_host_path, size_t out_cap) {
    if (!vfs || !guest_path || !out_host_path || out_cap == 0) return MC_ERR_INVALID_ARG;

    /* Normalize guest path components cleanly so '..' cannot escape container_root. */
    const char *parts[64];
    size_t lens[64];
    size_t depth = 0;

    const char *p = guest_path;
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        const char *start = p;
        while (*p && *p != '/') p++;
        size_t clen = (size_t)(p - start);
        if (clen == 1 && start[0] == '.') {
            continue;
        } else if (clen == 2 && start[0] == '.' && start[1] == '.') {
            if (depth > 0) depth--;
        } else {
            if (depth >= 64) return MC_ERR_INVALID_ARG;
            parts[depth] = start;
            lens[depth] = clen;
            depth++;
        }
    }

    char norm[MC_MAX_PATH];
    size_t pos = 0;
    if (depth == 0) {
        norm[pos++] = '/';
    } else {
        for (size_t i = 0; i < depth; i++) {
            if (pos + 1 + lens[i] >= sizeof(norm)) return MC_ERR_INVALID_ARG;
            norm[pos++] = '/';
            memcpy(norm + pos, parts[i], lens[i]);
            pos += lens[i];
        }
    }
    norm[pos] = '\0';

    /* Pass through read-only iOS system paths untouched. */
    if (strncmp(norm, "/System/", 8) == 0 ||
        strncmp(norm, "/usr/lib/", 9) == 0 ||
        strcmp(norm, "/dev/null") == 0 ||
        strcmp(norm, "/dev/urandom") == 0) {
        if (pos + 1 > out_cap) return MC_ERR_INVALID_ARG;
        memcpy(out_host_path, norm, pos + 1);
        return MC_OK;
    }

    int written = snprintf(out_host_path, out_cap, "%s%s", vfs->container_root, norm);
    if (written < 0 || (size_t)written >= out_cap) return MC_ERR_INVALID_ARG;
    return MC_OK;
}

uint32_t mc_vfs_virtual_euid(void) {
    return 0u;
}

#include <dirent.h>

static void scan_apps_in_dir(
    const char *host_dir,
    const char *guest_dir,
    mc_app_entry_t *out_apps,
    uint32_t max_apps,
    uint32_t *io_count
) {
    DIR *d = opendir(host_dir);
    if (!d) return;

    struct dirent *ent;
    while ((ent = readdir(d)) != NULL && *io_count < max_apps) {
        size_t nlen = strlen(ent->d_name);
        if (nlen <= 4 || strcmp(ent->d_name + nlen - 4, ".app") != 0) continue;

        char host_bundle[MC_MAX_PATH];
        int hn = snprintf(host_bundle, sizeof(host_bundle), "%s/%s", host_dir, ent->d_name);
        if (hn <= 0 || (size_t)hn >= sizeof(host_bundle)) continue;

        struct stat st;
        if (stat(host_bundle, &st) != 0 || !S_ISDIR(st.st_mode)) continue;

        mc_app_entry_t *app = &out_apps[*io_count];
        memset(app, 0, sizeof(*app));
        snprintf(app->bundle_name, sizeof(app->bundle_name), "%.127s", ent->d_name);
        snprintf(app->guest_bundle_path, sizeof(app->guest_bundle_path), "%s/%.127s", guest_dir, ent->d_name);
        snprintf(app->host_bundle_path, sizeof(app->host_bundle_path), "%s", host_bundle);

        int pn = snprintf(app->info_plist_path, sizeof(app->info_plist_path), "%.495s/Info.plist", host_bundle);
        if (pn > 0 && (size_t)pn < sizeof(app->info_plist_path)) {
            struct stat pst;
            if (stat(app->info_plist_path, &pst) == 0 && S_ISREG(pst.st_mode)) {
                app->has_info_plist = true;
            }
        }

        /* Probe default executable matching bundle stem (e.g. Sileo.app/Sileo) */
        char stem[124];
        size_t stem_len = nlen - 4;
        if (stem_len >= sizeof(stem)) stem_len = sizeof(stem) - 1;
        memcpy(stem, ent->d_name, stem_len);
        stem[stem_len] = '\0';

        int en = snprintf(app->executable_path, sizeof(app->executable_path), "%.380s/%s", host_bundle, stem);
        if (en > 0 && (size_t)en < sizeof(app->executable_path)) {
            mc_macho_info_t minfo;
            mc_status_t ms = mc_macho_parse_file(app->executable_path, &minfo);
            if (ms == MC_OK) {
                app->has_arm64_macho = true;
            } else if (ms == MC_ERR_ARM64E_UNSUPPORTED) {
                app->is_arm64e_only = true;
            }
        }

        (*io_count)++;
    }
    closedir(d);
}

uint32_t mc_vfs_scan_apps(const mc_vfs_t *vfs, mc_app_entry_t *out_apps, uint32_t max_apps) {
    if (!vfs || !out_apps || max_apps == 0) return 0;
    uint32_t count = 0;

    char dir_path[MC_MAX_PATH];
    int n1 = snprintf(dir_path, sizeof(dir_path), "%.480s/var/jb/Applications", vfs->container_root);
    if (n1 > 0 && (size_t)n1 < sizeof(dir_path)) {
        scan_apps_in_dir(dir_path, "/var/jb/Applications", out_apps, max_apps, &count);
    }

    int n2 = snprintf(dir_path, sizeof(dir_path), "%.480s/Applications", vfs->container_root);
    if (n2 > 0 && (size_t)n2 < sizeof(dir_path)) {
        scan_apps_in_dir(dir_path, "/Applications", out_apps, max_apps, &count);
    }

    return count;
}
