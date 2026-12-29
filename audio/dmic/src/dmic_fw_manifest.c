#include "dmic_fw_manifest.h"

#include <string.h>

static bool is_valid_bcd_digit(uint32_t nib) {
    return nib <= 9U;
}

bool dmic_fw_validate_bcd_date(uint32_t date_bcd) {
    uint32_t year;
    uint32_t month;
    uint32_t day;
    for (uint32_t shift = 0; shift < 32U; shift += 4U) {
        if (!is_valid_bcd_digit((date_bcd >> shift) & 0x0FU)) {
            return false;
        }
    }
    year = (((date_bcd >> 28) & 0xFU) * 1000U) +
           (((date_bcd >> 24) & 0xFU) * 100U) +
           (((date_bcd >> 20) & 0xFU) * 10U) +
           ((date_bcd >> 16) & 0xFU);
    month = (((date_bcd >> 12) & 0xFU) * 10U) + ((date_bcd >> 8) & 0xFU);
    day = (((date_bcd >> 4) & 0xFU) * 10U) + (date_bcd & 0xFU);
    return (year >= 2015U && year <= 2099U && month >= 1U && month <= 12U &&
            day >= 1U && day <= 31U);
}

static bool ends_with(const char *s, const char *suffix) {
    size_t slen = strlen(s);
    size_t suflen = strlen(suffix);
    if (slen < suflen) {
        return false;
    }
    return strcmp(s + (slen - suflen), suffix) == 0;
}

static dmic_status_t parse_css_manifest(const uint8_t *data,
                                        size_t total_size,
                                        uint32_t man_off,
                                        uint32_t man_len,
                                        dmic_fw_css_info_t *css) {
    uint32_t header_len_dw;
    uint32_t total_dw;
    uint32_t total_bytes;

    if (!dmic_check_range(total_size, (size_t)man_off, (size_t)man_len)) {
        return DMIC_ERR_BOUNDS;
    }
    if (man_len < 0x80U) {
        return DMIC_ERR_BOUNDS;
    }

    css->file_offset = man_off;
    css->manifest_size = man_len;
    css->header_type = dmic_read_le32(data + man_off + 0x00U);
    header_len_dw = dmic_read_le32(data + man_off + 0x04U);
    css->header_version = dmic_read_le32(data + man_off + 0x08U);
    css->vendor_id = dmic_read_le32(data + man_off + 0x10U);
    css->date_bcd = dmic_read_le32(data + man_off + 0x14U);
    total_dw = dmic_read_le32(data + man_off + 0x18U);

    if (header_len_dw > (UINT32_MAX / 4U) || total_dw > (UINT32_MAX / 4U)) {
        return DMIC_ERR_OVERFLOW;
    }
    css->header_len_bytes = header_len_dw * 4U;
    total_bytes = total_dw * 4U;
    css->total_size_bytes = total_bytes;

    if (css->header_type != 4U) {
        return DMIC_ERR_UNSUPPORTED;
    }
    if (css->vendor_id != DMIC_FW_VENDOR_INTEL) {
        return DMIC_ERR_BAD_MAGIC;
    }
    if (total_bytes == 0U || total_bytes > man_len) {
        return DMIC_ERR_BOUNDS;
    }
    if (css->header_len_bytes < 0x80U || css->header_len_bytes > man_len) {
        return DMIC_ERR_BOUNDS;
    }
    if (!dmic_fw_validate_bcd_date(css->date_bcd)) {
        return DMIC_ERR_CORRUPT;
    }

    /* Optional $MN2 block at +0x1c. */
    if (dmic_check_range((size_t)man_len, 0x1CU, 0x1CU)) {
        uint32_t mn2_off = man_off + 0x1CU;
        if (dmic_read_le32(data + mn2_off) == DMIC_FW_MAGIC_MN2) {
            css->has_mn2 = true;
            for (size_t i = 0; i < 4U; i++) {
                css->fw_ver[i] = dmic_read_le16(data + mn2_off + 8U + (i * 2U));
                css->hw_compat[i] = dmic_read_le16(data + mn2_off + 0x14U + (i * 2U));
            }
        }
    }

    /* RSA-3072 modulus (384 B) + exponent (4 B) + signature (384 B) at +0x80. */
    if (dmic_check_range((size_t)man_len, 0x80U, (DMIC_FW_RSA3072_BYTES * 2U) + 4U)) {
        uint32_t mod_off = man_off + 0x80U;
        uint32_t exp_off = mod_off + DMIC_FW_RSA3072_BYTES;
        uint32_t sig_off = exp_off + 4U;
        uint32_t exp_val = dmic_read_le32(data + exp_off);
        if (exp_val != DMIC_FW_RSA_EXP_65537) {
            return DMIC_ERR_CORRUPT;
        }
        css->has_rsa3072 = true;
        css->rsa_mod_offset = mod_off;
        css->rsa_exp_offset = exp_off;
        css->rsa_exponent = exp_val;
        css->rsa_sig_offset = sig_off;
    }

    return DMIC_OK;
}

dmic_status_t dmic_fw_manifest_parse(const uint8_t *data,
                                     size_t size,
                                     bool require_code,
                                     dmic_fw_manifest_info_t *out) {
    uint32_t magic;
    uint32_t ext_hdr_len;
    uint32_t ext_ver;
    uint32_t ext_count;
    size_t off;
    uint32_t cpd_off;
    size_t entries_off;
    size_t entries_bytes = 0U;
    uint32_t man_off = 0U;
    uint32_t man_len = 0U;
    bool has_man = false;
    dmic_status_t st;

    if (data == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    memset(out, 0, sizeof(*out));

    if (size < DMIC_FW_MIN_SIZE) {
        return DMIC_ERR_BOUNDS;
    }
    if (size > DMIC_FW_MAX_SIZE) {
        return DMIC_ERR_OVERFLOW;
    }
    out->file_size = size;

    magic = dmic_read_le32(data + 0x00U);
    if (magic != DMIC_FW_MAGIC_AE1) {
        return DMIC_ERR_BAD_MAGIC;
    }
    ext_hdr_len = dmic_read_le32(data + 0x04U);
    ext_ver = dmic_read_le32(data + 0x08U);
    ext_count = dmic_read_le32(data + 0x0CU);

    if (ext_hdr_len < 0x10U || (size_t)ext_hdr_len > size) {
        return DMIC_ERR_BOUNDS;
    }
    if (ext_ver != 1U) {
        return DMIC_ERR_UNSUPPORTED;
    }
    if (ext_count > DMIC_FW_MAX_AE1_ELEMS) {
        return DMIC_ERR_BOUNDS;
    }

    out->ae1_ext_hdr_len = ext_hdr_len;
    out->ae1_header_version = ext_ver;
    out->ae1_declared_count = ext_count;

    off = 0x10U;
    for (uint32_t i = 0; i < ext_count; i++) {
        uint32_t elem_sz;
        dmic_fw_ae1_elem_t *el = &out->ae1_elems[i];
        if (!dmic_check_range((size_t)ext_hdr_len, off, 4U)) {
            return DMIC_ERR_CORRUPT;
        }
        elem_sz = dmic_read_le32(data + off);
        if (elem_sz < 20U || !dmic_check_range((size_t)ext_hdr_len, off, (size_t)elem_sz)) {
            return DMIC_ERR_CORRUPT;
        }
        el->file_offset = (uint32_t)off;
        el->size = elem_sz;
        memcpy(el->uuid.b, data + off + 4U, 16U);
        if (elem_sz >= 0x34U && elem_sz != 0x28U) {
            el->has_module_desc = true;
            el->ver_flags = dmic_read_le32(data + off + 20U);
            el->load_hint = dmic_read_le32(data + off + 24U);
            el->module_id = dmic_read_le32(data + off + 28U);
        }
        off += (size_t)elem_sz;
        out->ae1_parsed_count++;
    }

    if (off != (size_t)ext_hdr_len) {
        return DMIC_ERR_CORRUPT;
    }

    /* $CPD immediately follows $AE1 extended header. */
    cpd_off = ext_hdr_len;
    if (!dmic_check_range(size, (size_t)cpd_off, 20U)) {
        return DMIC_ERR_BOUNDS;
    }
    if (dmic_read_le32(data + cpd_off) != DMIC_FW_MAGIC_CPD) {
        return DMIC_ERR_BAD_MAGIC;
    }

    out->cpd_offset = cpd_off;
    out->cpd_num_modules = dmic_read_le32(data + cpd_off + 0x04U);
    out->cpd_header_version = data[cpd_off + 0x08U];
    out->cpd_entry_version = data[cpd_off + 0x09U];
    out->cpd_header_len = data[cpd_off + 0x0AU];
    out->cpd_checksum = data[cpd_off + 0x0BU];
    memcpy(out->cpd_name, data + cpd_off + 0x0CU, 4U);
    out->cpd_name[4] = '\0';

    if (out->cpd_num_modules == 0U || out->cpd_num_modules > DMIC_FW_MAX_CPD_MODS) {
        return DMIC_ERR_BOUNDS;
    }
    if (out->cpd_header_len < 16U) {
        return DMIC_ERR_CORRUPT;
    }
    if (dmic_add_size_overflow((size_t)cpd_off, (size_t)out->cpd_header_len, &entries_off) ||
        dmic_mul_size_overflow((size_t)out->cpd_num_modules, 24U, &entries_bytes) ||
        !dmic_check_range(size, entries_off, entries_bytes)) {
        return DMIC_ERR_BOUNDS;
    }

    for (uint32_t i = 0; i < out->cpd_num_modules; i++) {
        size_t eo = entries_off + ((size_t)i * 24U);
        uint32_t moff_raw = dmic_read_le32(data + eo + 12U);
        uint32_t mlen = dmic_read_le32(data + eo + 16U);
        uint8_t flags = (uint8_t)((moff_raw >> 24) & 0xFFU);
        uint32_t rel = moff_raw & 0x00FFFFFFU;
        uint32_t abs_off = 0U;
        dmic_fw_cpd_entry_t *ce = &out->cpd_entries[i];

        memcpy(ce->name, data + eo, 12U);
        ce->name[12] = '\0';
        if (dmic_add_u32_overflow(cpd_off, rel, &abs_off) ||
            !dmic_check_range(size, (size_t)abs_off, (size_t)mlen)) {
            return DMIC_ERR_BOUNDS;
        }
        ce->flags = flags;
        ce->rel_offset = rel;
        ce->file_offset = abs_off;
        ce->size = mlen;

        if (ends_with(ce->name, ".man")) {
            has_man = true;
            man_off = abs_off;
            man_len = mlen;
        } else if (ends_with(ce->name, ".met")) {
            if (mlen < 24U) {
                return DMIC_ERR_CORRUPT;
            }
            out->has_metadata = true;
            out->met_offset = abs_off;
            out->met_size = mlen;
            out->met_vendor_word = dmic_read_le32(data + abs_off + 20U);
        } else if (mlen > 0U) {
            out->has_code_entry = true;
            out->code_offset = abs_off;
            out->code_size = mlen;
        }
    }

    if (!has_man) {
        return DMIC_ERR_NOT_FOUND;
    }
    st = parse_css_manifest(data, size, man_off, man_len, &out->css);
    if (st != DMIC_OK) {
        return st;
    }
    out->has_css = true;

    if (require_code && !out->has_code_entry) {
        return DMIC_ERR_NOT_FOUND;
    }
    return DMIC_OK;
}
