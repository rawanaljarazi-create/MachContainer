#define _POSIX_C_SOURCE 200809L

#include "mc_deb.h"

#include <ctype.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static mc_compression_t detect_comp(const char *name) {
    size_t len = strlen(name);
    if (len >= 4 && strcmp(name + len - 4, ".zst") == 0) return MC_COMP_ZSTD;
    if (len >= 3 && strcmp(name + len - 3, ".gz") == 0)  return MC_COMP_GZIP;
    if (len >= 3 && strcmp(name + len - 3, ".xz") == 0)  return MC_COMP_XZ;
    if (len >= 5 && strcmp(name + len - 5, ".lzma") == 0) return MC_COMP_LZMA;
    return MC_COMP_NONE;
}

mc_status_t mc_deb_inspect(const uint8_t *buf, size_t len, mc_deb_layout_t *out_layout) {
    if (!buf || !out_layout || len < 8) return MC_ERR_INVALID_ARG;
    if (memcmp(buf, "!<arch>\n", 8) != 0) return MC_ERR_BAD_MAGIC;

    memset(out_layout, 0, sizeof(*out_layout));
    size_t pos = 8;
    while (pos + 60 <= len) {
        const char *hdr = (const char *)(buf + pos);
        if (hdr[58] != '`' || hdr[59] != '\n') return MC_ERR_TRUNCATED;

        char name[17];
        memcpy(name, hdr, 16);
        name[16] = '\0';
        for (int i = 15; i >= 0; i--) {
            if (name[i] == ' ' || name[i] == '/') name[i] = '\0';
            else break;
        }

        char sz_str[11];
        memcpy(sz_str, hdr + 48, 10);
        sz_str[10] = '\0';
        long member_sz = strtol(sz_str, NULL, 10);
        if (member_sz < 0) return MC_ERR_TRUNCATED;

        size_t data_off = pos + 60;
        if (data_off + (size_t)member_sz > len) return MC_ERR_TRUNCATED;

        if (strcmp(name, "debian-binary") == 0) {
            size_t cpy = (size_t)member_sz < sizeof(out_layout->debian_binary) - 1
                ? (size_t)member_sz : sizeof(out_layout->debian_binary) - 1;
            memcpy(out_layout->debian_binary, buf + data_off, cpy);
            out_layout->debian_binary[cpy] = '\0';
            while (cpy > 0 && (out_layout->debian_binary[cpy - 1] == '\n' || out_layout->debian_binary[cpy - 1] == '\r')) {
                out_layout->debian_binary[--cpy] = '\0';
            }
        } else if (strncmp(name, "control.tar", 11) == 0) {
            snprintf(out_layout->control_member, sizeof(out_layout->control_member), "%s", name);
            out_layout->control_offset = data_off;
            out_layout->control_size = (uint64_t)member_sz;
            out_layout->control_comp = detect_comp(name);
        } else if (strncmp(name, "data.tar", 8) == 0) {
            snprintf(out_layout->data_member, sizeof(out_layout->data_member), "%s", name);
            out_layout->data_offset = data_off;
            out_layout->data_size = (uint64_t)member_sz;
            out_layout->data_comp = detect_comp(name);
        }

        pos = data_off + (size_t)member_sz;
        if (pos & 1u) pos++; /* ar 2-byte alignment */
    }

    if (out_layout->data_size == 0) return MC_ERR_TRUNCATED;
    return MC_OK;
}

static void copy_field(const char *val, size_t vlen, char *dst, size_t cap) {
    while (vlen > 0 && (*val == ' ' || *val == '\t')) { val++; vlen--; }
    while (vlen > 0 && (val[vlen - 1] == '\r' || val[vlen - 1] == '\n' || val[vlen - 1] == ' ')) vlen--;
    if (vlen >= cap) vlen = cap - 1;
    memcpy(dst, val, vlen);
    dst[vlen] = '\0';
}

mc_status_t mc_deb_parse_control(const char *control_text, size_t len, mc_deb_control_t *out_ctrl) {
    if (!control_text || !out_ctrl) return MC_ERR_INVALID_ARG;
    memset(out_ctrl, 0, sizeof(*out_ctrl));

    size_t i = 0;
    while (i < len) {
        size_t line_start = i;
        while (i < len && control_text[i] != '\n') i++;
        size_t line_len = i - line_start;
        if (i < len && control_text[i] == '\n') i++;

        const char *line = control_text + line_start;
        const char *colon = memchr(line, ':', line_len);
        if (!colon) continue;
        size_t klen = (size_t)(colon - line);
        const char *val = colon + 1;
        size_t vlen = line_len - klen - 1;

        if (klen == 7 && strncmp(line, "Package", 7) == 0) {
            copy_field(val, vlen, out_ctrl->package, sizeof(out_ctrl->package));
        } else if (klen == 7 && strncmp(line, "Version", 7) == 0) {
            copy_field(val, vlen, out_ctrl->version, sizeof(out_ctrl->version));
        } else if (klen == 12 && strncmp(line, "Architecture", 12) == 0) {
            copy_field(val, vlen, out_ctrl->architecture, sizeof(out_ctrl->architecture));
        } else if (klen == 10 && strncmp(line, "Maintainer", 10) == 0) {
            copy_field(val, vlen, out_ctrl->maintainer, sizeof(out_ctrl->maintainer));
        } else if (klen == 11 && strncmp(line, "Description", 11) == 0) {
            copy_field(val, vlen, out_ctrl->description, sizeof(out_ctrl->description));
        }
    }
    return out_ctrl->package[0] != '\0' ? MC_OK : MC_ERR_TRUNCATED;
}

static uint64_t parse_octal(const uint8_t *p, size_t n) {
    uint64_t val = 0;
    for (size_t i = 0; i < n && p[i] != '\0'; i++) {
        if (p[i] >= '0' && p[i] <= '7') {
            val = (val << 3) | (uint64_t)(p[i] - '0');
        }
    }
    return val;
}

static mc_status_t ensure_parent_dirs(const char *filepath) {
    char tmp[MC_MAX_PATH];
    size_t len = strlen(filepath);
    if (len == 0 || len >= sizeof(tmp)) return MC_ERR_INVALID_ARG;
    memcpy(tmp, filepath, len + 1);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) return MC_ERR_IO;
            *p = '/';
        }
    }
    return MC_OK;
}

static bool has_unsafe_path(const char *rel) {
    if (!rel || rel[0] == '\0') return true;
    const char *p = rel;
    while (*p) {
        if (p[0] == '.' && p[1] == '.' && (p[2] == '/' || p[2] == '\0')) return true;
        while (*p && *p != '/') p++;
        while (*p == '/') p++;
    }
    return false;
}

static void parse_pax_records(
    const uint8_t *data,
    size_t len,
    char *out_path,
    size_t path_cap,
    char *out_link,
    size_t link_cap
) {
    size_t i = 0;
    while (i < len) {
        size_t rec_len = 0;
        size_t start = i;
        while (i < len && data[i] >= '0' && data[i] <= '9') {
            rec_len = rec_len * 10u + (size_t)(data[i] - '0');
            i++;
        }
        if (rec_len == 0 || i >= len || data[i] != ' ' || start + rec_len > len) break;
        i++; /* skip space */
        size_t rec_end = start + rec_len;
        const char *kv = (const char *)(data + i);
        size_t kv_len = rec_end - i;
        if (kv_len > 0 && kv[kv_len - 1] == '\n') kv_len--;

        if (kv_len > 5 && strncmp(kv, "path=", 5) == 0) {
            size_t vlen = kv_len - 5;
            if (vlen >= path_cap) vlen = path_cap - 1;
            memcpy(out_path, kv + 5, vlen);
            out_path[vlen] = '\0';
        } else if (kv_len > 9 && strncmp(kv, "linkpath=", 9) == 0) {
            size_t vlen = kv_len - 9;
            if (vlen >= link_cap) vlen = link_cap - 1;
            memcpy(out_link, kv + 9, vlen);
            out_link[vlen] = '\0';
        }
        i = rec_end;
    }
}

mc_status_t mc_tar_extract_buffer(
    const uint8_t *tar_buf,
    size_t tar_len,
    const char *dest_root,
    uint32_t *out_files_extracted
) {
    if (!tar_buf || !dest_root || tar_len < 512) return MC_ERR_INVALID_ARG;
    uint32_t count = 0;
    size_t pos = 0;

    char next_long_path[MC_MAX_PATH];
    char next_long_link[MC_MAX_PATH];
    next_long_path[0] = '\0';
    next_long_link[0] = '\0';

    while (pos + 512 <= tar_len) {
        const uint8_t *hdr = tar_buf + pos;
        bool all_zero = true;
        for (size_t i = 0; i < 512; i++) {
            if (hdr[i] != 0) { all_zero = false; break; }
        }
        if (all_zero) break;

        uint64_t fsize = parse_octal(hdr + 124, 12);
        uint32_t mode = (uint32_t)parse_octal(hdr + 100, 8);
        uint8_t typeflag = hdr[156];
        pos += 512;

        if (pos + fsize > tar_len) return MC_ERR_TRUNCATED;

        /* Handle GNU LongLink ('L' path, 'K' linkname) and PAX extended header ('x') */
        if (typeflag == 'L') {
            size_t cpy = (size_t)fsize < sizeof(next_long_path) - 1 ? (size_t)fsize : sizeof(next_long_path) - 1;
            memcpy(next_long_path, tar_buf + pos, cpy);
            next_long_path[cpy] = '\0';
            while (cpy > 0 && next_long_path[cpy - 1] == '\0') cpy--;
        } else if (typeflag == 'K') {
            size_t cpy = (size_t)fsize < sizeof(next_long_link) - 1 ? (size_t)fsize : sizeof(next_long_link) - 1;
            memcpy(next_long_link, tar_buf + pos, cpy);
            next_long_link[cpy] = '\0';
        } else if (typeflag == 'x') {
            parse_pax_records(tar_buf + pos, (size_t)fsize, next_long_path, sizeof(next_long_path), next_long_link, sizeof(next_long_link));
        } else if (typeflag == 'g') {
            /* Global PAX header — ignore safely */
        } else {
            char name[MC_MAX_PATH];
            memset(name, 0, sizeof(name));
            if (next_long_path[0] != '\0') {
                snprintf(name, sizeof(name), "%s", next_long_path);
                next_long_path[0] = '\0';
            } else if (hdr[345] != '\0') {
                snprintf(name, sizeof(name), "%.155s/%.100s", (const char *)(hdr + 345), (const char *)hdr);
            } else {
                snprintf(name, sizeof(name), "%.100s", (const char *)hdr);
            }

            char linktarget[MC_MAX_PATH];
            memset(linktarget, 0, sizeof(linktarget));
            if (next_long_link[0] != '\0') {
                snprintf(linktarget, sizeof(linktarget), "%s", next_long_link);
                next_long_link[0] = '\0';
            } else {
                snprintf(linktarget, sizeof(linktarget), "%.100s", (const char *)(hdr + 157));
            }

            const char *clean = name;
            while (clean[0] == '.' && clean[1] == '/') clean += 2;
            while (clean[0] == '/') clean++;

            if (clean[0] != '\0' && !has_unsafe_path(clean)) {
                char out_path[MC_MAX_PATH];
                int n = snprintf(out_path, sizeof(out_path), "%.250s/%.250s", dest_root, clean);
                if (n > 0 && (size_t)n < sizeof(out_path)) {
                    if (typeflag == '5') {
                        ensure_parent_dirs(out_path);
                        mkdir(out_path, 0755);
                    } else if (typeflag == '2' && linktarget[0] != '\0') {
                        /* Symbolic link (essential for Procursus dylibs & /var/jb/usr/bin tools) */
                        mc_status_t st = ensure_parent_dirs(out_path);
                        if (st != MC_OK) return st;
                        unlink(out_path);
                        if (symlink(linktarget, out_path) == 0) {
                            count++;
                        }
                    } else if (typeflag == '1' && linktarget[0] != '\0') {
                        /* Hard link jailed inside dest_root */
                        const char *lclean = linktarget;
                        while (lclean[0] == '.' && lclean[1] == '/') lclean += 2;
                        while (lclean[0] == '/') lclean++;
                        if (!has_unsafe_path(lclean)) {
                            char existing_path[MC_MAX_PATH];
                            int ln = snprintf(existing_path, sizeof(existing_path), "%.250s/%.250s", dest_root, lclean);
                            if (ln > 0 && (size_t)ln < sizeof(existing_path)) {
                                ensure_parent_dirs(out_path);
                                unlink(out_path);
                                if (link(existing_path, out_path) == 0) {
                                    count++;
                                }
                            }
                        }
                    } else if (typeflag == '0' || typeflag == '\0') {
                        mc_status_t st = ensure_parent_dirs(out_path);
                        if (st != MC_OK) return st;
                        FILE *f = fopen(out_path, "wb");
                        if (!f) return MC_ERR_IO;
                        if (fsize > 0 && fwrite(tar_buf + pos, 1, (size_t)fsize, f) != (size_t)fsize) {
                            fclose(f);
                            return MC_ERR_IO;
                        }
                        fclose(f);
                        if (mode != 0) chmod(out_path, (mode_t)(mode & 0777u));
                        count++;
                    }
                }
            }
        }

        size_t padded = (size_t)((fsize + 511u) & ~511u);
        if (pos + padded > tar_len) break;
        pos += padded;
    }

    if (out_files_extracted) *out_files_extracted = count;
    return MC_OK;
}
