#ifndef DMIC_FW_MANIFEST_H
#define DMIC_FW_MANIFEST_H

#include "dmic_types.h"

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Intel ACE 1.x signed DSP firmware container parser ($AE1 / $CPD / CSS $MN2).
 * Verified against local-firmware/Fw/dsp_fw_mtl-s_qs.bin (768,216 B, 20.40.3202.0)
 * and dmic/tools/parse_fw_manifest.py (@win-dmic-re #9).
 *
 * Security / kernel-safety guarantees:
 *   - Pure read-only bounds-checked parsing; zero heap allocation.
 *   - Rejects truncated headers, overflowed offsets, invalid magic, wrong vendor ID,
 *     and oversized entry counts before reading any entry.
 */

#define DMIC_FW_MAGIC_AE1      0x31454124U /* "$AE1" in LE u32 */
#define DMIC_FW_MAGIC_CPD      0x44504324U /* "$CPD" in LE u32 */
#define DMIC_FW_MAGIC_MN2      0x324E4D24U /* "$MN2" in LE u32 */

#define DMIC_FW_VENDOR_INTEL   0x8086U
#define DMIC_FW_RSA3072_BYTES  384U
#define DMIC_FW_RSA_EXP_65537  65537U

#define DMIC_FW_MAX_AE1_ELEMS  64U
#define DMIC_FW_MAX_CPD_MODS   16U
#define DMIC_FW_MIN_SIZE       16U
#define DMIC_FW_MAX_SIZE       (4U * 1024U * 1024U) /* 4 MiB sanity cap */

/* Known primary firmware candidates (see dmic/firmware-manifest.json). */
#define DMIC_FW_PRIMARY_NAME   "dsp_fw_mtl-s_qs.bin"
#define DMIC_FW_ALT_NAME       "dsp_fw_mtl_qs.bin"

typedef struct dmic_fw_ae1_elem {
    uint32_t file_offset;
    uint32_t size;
    dmic_uuid_t uuid;
    bool has_module_desc;
    uint32_t ver_flags;
    uint32_t load_hint;
    uint32_t module_id;
} dmic_fw_ae1_elem_t;

typedef struct dmic_fw_cpd_entry {
    char name[13];         /* NUL-terminated 12-byte CPD entry name */
    uint8_t flags;
    uint32_t rel_offset;
    uint32_t file_offset;
    uint32_t size;
} dmic_fw_cpd_entry_t;

typedef struct dmic_fw_css_info {
    uint32_t file_offset;
    uint32_t manifest_size;
    uint32_t header_type;
    uint32_t header_len_bytes;
    uint32_t header_version;
    uint32_t vendor_id;
    uint32_t date_bcd;     /* e.g. 0x20260330 => 2026-03-30 */
    uint32_t total_size_bytes;
    bool has_mn2;
    uint16_t fw_ver[4];    /* major, minor, hotfix, build */
    uint16_t hw_compat[4];
    bool has_rsa3072;
    uint32_t rsa_mod_offset;
    uint32_t rsa_exp_offset;
    uint32_t rsa_exponent;
    uint32_t rsa_sig_offset;
} dmic_fw_css_info_t;

typedef struct dmic_fw_manifest_info {
    size_t file_size;
    uint32_t ae1_ext_hdr_len;
    uint32_t ae1_header_version;
    uint32_t ae1_declared_count;
    uint32_t ae1_parsed_count;
    dmic_fw_ae1_elem_t ae1_elems[DMIC_FW_MAX_AE1_ELEMS];

    uint32_t cpd_offset;
    uint32_t cpd_num_modules;
    uint8_t cpd_header_version;
    uint8_t cpd_entry_version;
    uint8_t cpd_header_len;
    uint8_t cpd_checksum;
    char cpd_name[5];
    dmic_fw_cpd_entry_t cpd_entries[DMIC_FW_MAX_CPD_MODS];

    bool has_css;
    dmic_fw_css_info_t css;

    bool has_metadata;
    uint32_t met_offset;
    uint32_t met_size;
    uint32_t met_vendor_word;

    bool has_code_entry;
    uint32_t code_offset;
    uint32_t code_size;
} dmic_fw_manifest_info_t;

/*
 * Parses and validates an ACE 1.x firmware or loadable DSP library image (`*.bin`).
 * Requires `$AE1` -> `$CPD` -> valid `.man` CSS/$MN2 entry and non-empty code entry
 * (when `require_code` is true; base FW has code entry `ADSP`, libs have `<LIB>`).
 */
dmic_status_t dmic_fw_manifest_parse(const uint8_t *data,
                                     size_t size,
                                     bool require_code,
                                     dmic_fw_manifest_info_t *out);

/* Returns true if `date_bcd` encodes a plausible YYYYMMDD BCD date. */
bool dmic_fw_validate_bcd_date(uint32_t date_bcd);

#ifdef __cplusplus
}
#endif

#endif /* DMIC_FW_MANIFEST_H */
