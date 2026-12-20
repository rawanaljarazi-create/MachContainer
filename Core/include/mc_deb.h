#ifndef MC_DEB_H
#define MC_DEB_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "mc_macho.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    MC_COMP_NONE = 0,
    MC_COMP_GZIP = 1,
    MC_COMP_ZSTD = 2,
    MC_COMP_XZ   = 3,
    MC_COMP_LZMA = 4
} mc_compression_t;

typedef struct {
    char             debian_binary[32];
    char             control_member[128];
    uint64_t         control_offset;
    uint64_t         control_size;
    mc_compression_t control_comp;
    char             data_member[128];
    uint64_t         data_offset;
    uint64_t         data_size;
    mc_compression_t data_comp;
} mc_deb_layout_t;

typedef struct {
    char package[128];
    char version[128];
    char architecture[64];
    char maintainer[256];
    char description[512];
} mc_deb_control_t;

/* Inspect a real .deb ar archive in memory without executing external shell commands. */
mc_status_t mc_deb_inspect(const uint8_t *buf, size_t len, mc_deb_layout_t *out_layout);

/* Parse Debian RFC-822 control text into structured fields. */
mc_status_t mc_deb_parse_control(const char *control_text, size_t len, mc_deb_control_t *out_ctrl);

/* Extract an uncompressed USTAR/PAX tar stream safely into dest_root (blocking path traversal). */
mc_status_t mc_tar_extract_buffer(
    const uint8_t *tar_buf,
    size_t tar_len,
    const char *dest_root,
    uint32_t *out_files_extracted
);

#ifdef __cplusplus
}
#endif

#endif /* MC_DEB_H */
