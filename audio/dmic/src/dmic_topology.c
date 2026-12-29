#include "dmic_topology.h"

#include <string.h>

static void copy_name_cstr(const uint8_t *src, char out[DMIC_OEC_NAME_BYTES + 1U]) {
    size_t n = 0U;
    while (n < DMIC_OEC_NAME_BYTES && src[n] != '\0') {
        out[n] = (char)src[n];
        n++;
    }
    out[n] = '\0';
}

static bool contains_ci(const char *haystack, const char *needle) {
    size_t nlen;
    if (haystack == NULL || needle == NULL) {
        return false;
    }
    nlen = strlen(needle);
    if (nlen == 0U) {
        return true;
    }
    for (const char *h = haystack; *h != '\0'; h++) {
        size_t i = 0U;
        while (i < nlen && h[i] != '\0') {
            char a = h[i];
            char b = needle[i];
            if (a >= 'A' && a <= 'Z') {
                a = (char)(a + ('a' - 'A'));
            }
            if (b >= 'A' && b <= 'Z') {
                b = (char)(b + ('a' - 'A'));
            }
            if (a != b) {
                break;
            }
            i++;
        }
        if (i == nlen) {
            return true;
        }
    }
    return false;
}

dmic_status_t dmic_oec_parse(const uint8_t *data,
                             size_t size,
                             dmic_oec_topology_t *out) {
    size_t paths_bytes = 0U;
    size_t streams_bytes = 0U;
    size_t expected = 0U;
    size_t streams_off = 0U;
    dmic_oec_header_t *h;

    if (data == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    memset(out, 0, sizeof(*out));
    h = &out->header;

    if (size < DMIC_OEC_HEADER_BYTES) {
        return DMIC_ERR_BOUNDS;
    }

    h->version = data[0];
    h->reserved = data[1];
    h->max_paths = data[2];
    h->max_nodes_per_path = data[3];
    h->max_streams = data[4];
    h->dims[0] = data[5];
    h->dims[1] = data[6];
    h->dims[2] = data[7];
    h->pad = data[8];
    h->num_streams = dmic_read_le32(data + 9U);
    h->num_paths = dmic_read_le32(data + 13U);

    if (h->version != DMIC_OEC_VERSION_V1) {
        return DMIC_ERR_UNSUPPORTED;
    }
    if (h->max_paths == 0U || h->max_paths > DMIC_OEC_MAX_SLOTS ||
        h->max_streams == 0U || h->max_streams > DMIC_OEC_MAX_SLOTS ||
        h->max_nodes_per_path == 0U) {
        return DMIC_ERR_BOUNDS;
    }
    if (h->num_paths > h->max_paths || h->num_streams > h->max_streams) {
        return DMIC_ERR_CORRUPT;
    }

    if (dmic_mul_size_overflow((size_t)h->max_paths, DMIC_OEC_PATH_STRIDE, &paths_bytes) ||
        dmic_mul_size_overflow((size_t)h->max_streams, DMIC_OEC_STREAM_STRIDE, &streams_bytes) ||
        dmic_add_size_overflow(DMIC_OEC_HEADER_BYTES, paths_bytes, &streams_off) ||
        dmic_add_size_overflow(streams_off, streams_bytes, &expected)) {
        return DMIC_ERR_OVERFLOW;
    }
    if (size != expected) {
        return DMIC_ERR_BOUNDS;
    }

    h->paths_offset = DMIC_OEC_HEADER_BYTES;
    h->streams_offset = (uint32_t)streams_off;
    h->expected_file_size = expected;

    for (uint32_t i = 0; i < h->max_paths; i++) {
        const uint8_t *slot = data + h->paths_offset + ((size_t)i * DMIC_OEC_PATH_STRIDE);
        dmic_oec_entry_t *pe = &out->paths[i];
        pe->index = i;
        copy_name_cstr(slot, pe->name);
        memcpy(pe->meta_head, slot + DMIC_OEC_NAME_BYTES, sizeof(pe->meta_head));
        pe->populated = (pe->name[0] != '\0');
        if (pe->populated) {
            out->populated_paths++;
            if (contains_ci(pe->name, "DMIC")) {
                out->dmic_path_count++;
            }
        }
    }

    for (uint32_t i = 0; i < h->max_streams; i++) {
        const uint8_t *slot = data + h->streams_offset + ((size_t)i * DMIC_OEC_STREAM_STRIDE);
        dmic_oec_entry_t *se = &out->streams[i];
        se->index = i;
        copy_name_cstr(slot, se->name);
        memcpy(se->meta_head, slot + DMIC_OEC_NAME_BYTES, sizeof(se->meta_head));
        se->populated = (se->name[0] != '\0');
        if (se->populated) {
            out->populated_streams++;
            if (contains_ci(se->name, "DMIC")) {
                out->dmic_stream_count++;
            }
        }
    }

    return DMIC_OK;
}

int dmic_oec_find_path(const dmic_oec_topology_t *topo, const char *substr) {
    if (topo == NULL || substr == NULL) {
        return -1;
    }
    for (uint32_t i = 0; i < topo->header.max_paths; i++) {
        if (topo->paths[i].populated && contains_ci(topo->paths[i].name, substr)) {
            return (int)i;
        }
    }
    return -1;
}

int dmic_oec_find_stream(const dmic_oec_topology_t *topo, const char *substr) {
    if (topo == NULL || substr == NULL) {
        return -1;
    }
    for (uint32_t i = 0; i < topo->header.max_streams; i++) {
        if (topo->streams[i].populated && contains_ci(topo->streams[i].name, substr)) {
            return (int)i;
        }
    }
    return -1;
}

dmic_pdm_gateway_cfg_t dmic_pdm_gateway_default_proto(void) {
    dmic_pdm_gateway_cfg_t cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.controller_id = 0U;
    cfg.channels = 2U;
    cfg.valid_bit_depth = 24U;
    cfg.container_bits = 32U;
    cfg.sample_rate_hz = 48000U;
    cfg.mclk_hz = 24576000U;  /* Observed clock constant in IntcDMic.sys */
    cfg.pdm_clk_hz = 3072000U;/* Provisional 64 * 48 kHz oversampling */
    cfg.pipeline_id = 3U;     /* Matches eIntcOECapturePipeWindowsVAD index */
    cfg.copier_inst_id = 0U;
    cfg.copier_mod_id = 0U;   /* Placeholder — fill from live FW module table */
    cfg.whm_inst_id = 0U;
    cfg.whm_mod_id = 0U;      /* Placeholder — fill from live FW module table */
    return cfg;
}

dmic_status_t dmic_pdm_gateway_validate(const dmic_pdm_gateway_cfg_t *cfg) {
    if (cfg == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (cfg->controller_id > 1U) {
        return DMIC_ERR_BOUNDS;
    }
    if (cfg->channels != 1U && cfg->channels != 2U && cfg->channels != 4U) {
        return DMIC_ERR_UNSUPPORTED;
    }
    if (cfg->container_bits != 16U && cfg->container_bits != 32U) {
        return DMIC_ERR_UNSUPPORTED;
    }
    if (cfg->valid_bit_depth != 16U && cfg->valid_bit_depth != 24U &&
        cfg->valid_bit_depth != 32U) {
        return DMIC_ERR_UNSUPPORTED;
    }
    if (cfg->valid_bit_depth > cfg->container_bits) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (cfg->sample_rate_hz != 16000U && cfg->sample_rate_hz != 48000U) {
        return DMIC_ERR_UNSUPPORTED;
    }
    if (cfg->mclk_hz == 0U || cfg->pdm_clk_hz == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (cfg->pdm_clk_hz > cfg->mclk_hz || (cfg->mclk_hz % cfg->pdm_clk_hz) != 0U) {
        return DMIC_ERR_ALIGNMENT;
    }
    return DMIC_OK;
}

dmic_status_t dmic_pdm_gateway_encode(const dmic_pdm_gateway_cfg_t *cfg,
                                      uint8_t *out,
                                      size_t out_size,
                                      size_t *out_written) {
    dmic_status_t st;
    uint32_t clk_div;
    uint32_t byte_rate;
    uint32_t node_id;

    if (out_written != NULL) {
        *out_written = 0U;
    }
    if (out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (out_size < DMIC_PDM_CFG_BLOB_BYTES) {
        return DMIC_ERR_NO_SPACE;
    }
    st = dmic_pdm_gateway_validate(cfg);
    if (st != DMIC_OK) {
        return st;
    }

    clk_div = cfg->mclk_hz / cfg->pdm_clk_hz;
    byte_rate = cfg->sample_rate_hz * (uint32_t)cfg->channels * (uint32_t)(cfg->container_bits / 8U);
    /* Prototype node identifier packing (ctrl_id + link tag). */
    node_id = (0x0DU << 8) | ((uint32_t)cfg->controller_id & 0xFFU);

    memset(out, 0, DMIC_PDM_CFG_BLOB_BYTES);
    dmic_write_le32(out + 0x00U, byte_rate);
    dmic_write_le32(out + 0x04U, cfg->sample_rate_hz);
    dmic_write_le16(out + 0x08U, cfg->valid_bit_depth);
    dmic_write_le16(out + 0x0AU, cfg->container_bits);
    out[0x0CU] = cfg->channels;
    out[0x0DU] = cfg->controller_id;
    out[0x0EU] = cfg->pipeline_id;
    out[0x0FU] = cfg->copier_inst_id;
    dmic_write_le32(out + 0x10U, cfg->mclk_hz);
    dmic_write_le32(out + 0x14U, cfg->pdm_clk_hz);
    dmic_write_le32(out + 0x18U, clk_div);
    dmic_write_le32(out + 0x1CU, node_id);

    if (out_written != NULL) {
        *out_written = DMIC_PDM_CFG_BLOB_BYTES;
    }
    return DMIC_OK;
}
