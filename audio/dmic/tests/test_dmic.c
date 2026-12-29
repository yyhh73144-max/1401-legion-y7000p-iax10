#include "dmic_dma.h"
#include "dmic_fw_manifest.h"
#include "dmic_ipc4.h"
#include "dmic_macos_adapter.h"
#include "dmic_pcm.h"
#include "dmic_ringbuf.h"
#include "dmic_topology.h"
#include "dmic_types.h"

#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int g_pass = 0;
static int g_fail = 0;

#define ASSERT_TRUE(expr) do { \
    if (!(expr)) { \
        fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #expr); \
        g_fail++; \
        return; \
    } \
} while (0)

#define ASSERT_EQ_INT(a, b) do { \
    long long _va = (long long)(a); \
    long long _vb = (long long)(b); \
    if (_va != _vb) { \
        fprintf(stderr, "FAIL %s:%d: %s (%lld) != %s (%lld)\n", \
                __FILE__, __LINE__, #a, _va, #b, _vb); \
        g_fail++; \
        return; \
    } \
} while (0)

#define ASSERT_EQ_U32(a, b) do { \
    uint32_t _va = (uint32_t)(a); \
    uint32_t _vb = (uint32_t)(b); \
    if (_va != _vb) { \
        fprintf(stderr, "FAIL %s:%d: %s (0x%08x) != %s (0x%08x)\n", \
                __FILE__, __LINE__, #a, _va, #b, _vb); \
        g_fail++; \
        return; \
    } \
} while (0)

#define RUN_TEST(fn) do { \
    int _before = g_fail; \
    fn(); \
    if (g_fail == _before) { \
        g_pass++; \
        printf("[PASS] %s\n", #fn); \
    } \
} while (0)

static uint8_t *load_file_opt(const char *path, size_t *out_size) {
    FILE *fp = fopen(path, "rb");
    long sz;
    uint8_t *buf;
    size_t got;
    if (fp == NULL) {
        return NULL;
    }
    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return NULL;
    }
    sz = ftell(fp);
    if (sz < 0 || (size_t)sz > DMIC_FW_MAX_SIZE || fseek(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return NULL;
    }
    buf = (uint8_t *)malloc((size_t)sz > 0U ? (size_t)sz : 1U);
    if (buf == NULL) {
        fclose(fp);
        return NULL;
    }
    got = fread(buf, 1U, (size_t)sz, fp);
    fclose(fp);
    if (got != (size_t)sz) {
        free(buf);
        return NULL;
    }
    *out_size = got;
    return buf;
}

static void test_types_uuid_and_math(void) {
    dmic_uuid_t u1, u2;
    char buf[40];
    uint8_t raw8[8];
    size_t sz_out = 0U;
    uint32_t u32_out = 0U;

    ASSERT_EQ_INT(dmic_uuid_parse("39656eb2-3b71-4049-8d3f-f92cd5c43c09", &u1), DMIC_OK);
    ASSERT_EQ_INT(dmic_uuid_parse("{39656EB2-3B71-4049-8D3F-F92CD5C43C09}", &u2), DMIC_OK);
    ASSERT_TRUE(dmic_uuid_equal(&u1, &u2));
    ASSERT_EQ_INT(u1.b[0], 0xb2);
    ASSERT_EQ_INT(u1.b[3], 0x39);
    ASSERT_EQ_INT(u1.b[8], 0x8d);
    ASSERT_EQ_INT(dmic_uuid_format(&u1, buf, sizeof(buf)), DMIC_OK);
    ASSERT_EQ_INT(strcmp(buf, "39656eb2-3b71-4049-8d3f-f92cd5c43c09"), 0);
    ASSERT_EQ_INT(dmic_uuid_parse("bad-uuid", &u1), DMIC_ERR_INVALID_ARG);
    ASSERT_EQ_INT(dmic_uuid_format(&u1, buf, 10U), DMIC_ERR_INVALID_ARG);

    dmic_write_le64(raw8, 0x1122334455667788ULL);
    ASSERT_EQ_INT(dmic_read_le16(raw8), 0x7788);
    ASSERT_EQ_U32(dmic_read_le32(raw8), 0x55667788U);
    ASSERT_TRUE(dmic_read_le64(raw8) == 0x1122334455667788ULL);

    ASSERT_TRUE(dmic_mul_size_overflow(SIZE_MAX / 2U + 1U, 2U, &sz_out));
    ASSERT_TRUE(!dmic_mul_size_overflow(16U, 32U, &sz_out) && sz_out == 512U);
    ASSERT_TRUE(dmic_add_u32_overflow(UINT32_MAX - 1U, 4U, &u32_out));
    ASSERT_TRUE(dmic_add_size_overflow(SIZE_MAX - 2U, 3U, &sz_out));
    ASSERT_TRUE(!dmic_check_range(100U, 95U, 6U));
    ASSERT_TRUE(dmic_check_range(100U, 95U, 5U));
}

static void test_ipc4_bar4_constants_and_roundtrips(void) {
    dmic_ipc4_hdr_t hdr, hdr2;
    uint8_t wire[8];

    /* Cross-check @win-dmic-re (#9) verified IntcOED.sys BAR4 offsets. */
    ASSERT_EQ_U32(DMIC_ACE_REG_HFDSSCS, 0x001000U);
    ASSERT_EQ_U32(DMIC_ACE_REG_HFIPCXTDR, 0x073200U);
    ASSERT_EQ_U32(DMIC_ACE_REG_HFIPCXIDR, 0x073210U);
    ASSERT_EQ_U32(DMIC_ACE_REG_HFIPCXCTL, 0x073228U);
    ASSERT_EQ_U32(DMIC_ACE_MBOX_A_OFFSET, 0x073300U);
    ASSERT_EQ_U32(DMIC_ACE_MBOX_B_OFFSET, 0x073380U);
    ASSERT_EQ_U32(DMIC_ACE_REG_DSP2CXCTL_PRIMARY, 0x178d00U);
    ASSERT_EQ_U32(DMIC_ACE_SRAM_MEMWIN0_OFF, 0x180000U);
    ASSERT_EQ_U32(DMIC_ACE_SRAM_MEMWIN5_OFF, 0x1a8000U);

    /* CREATE_PIPELINE */
    {
        dmic_ipc4_create_pipeline_t in = { .ppl_id = 3, .priority = 5, .ppl_mem_pages = 12, .low_power = true, .core_id = 1 };
        dmic_ipc4_create_pipeline_t out;
        ASSERT_EQ_INT(dmic_ipc4_encode_create_pipeline(&in, &hdr), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_hdr_encode_le(&hdr, wire), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_hdr_decode_le(wire, &hdr2), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_decode_create_pipeline(&hdr2, &out), DMIC_OK);
        ASSERT_EQ_INT(out.ppl_id, 3);
        ASSERT_EQ_INT(out.priority, 5);
        ASSERT_EQ_INT(out.ppl_mem_pages, 12);
        ASSERT_TRUE(out.low_power);
        ASSERT_EQ_INT(out.core_id, 1);

        in.ppl_mem_pages = 0x900U;
        ASSERT_EQ_INT(dmic_ipc4_encode_create_pipeline(&in, &hdr), DMIC_ERR_BOUNDS);
    }

    /* SET_PIPELINE_STATE */
    {
        dmic_ipc4_pipeline_state_cmd_t in = { .ppl_id = 5, .state = DMIC_IPC4_PIPE_RUNNING, .multi_ppl = true, .sync_stop_start = false };
        dmic_ipc4_pipeline_state_cmd_t out;
        ASSERT_EQ_INT(dmic_ipc4_encode_set_pipeline_state(&in, &hdr), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_decode_set_pipeline_state(&hdr, &out), DMIC_OK);
        ASSERT_EQ_INT(out.ppl_id, 5);
        ASSERT_EQ_INT(out.state, DMIC_IPC4_PIPE_RUNNING);
        ASSERT_TRUE(out.multi_ppl && !out.sync_stop_start);
        ASSERT_EQ_INT(dmic_ipc4_decode_create_pipeline(&hdr, &(dmic_ipc4_create_pipeline_t){0}), DMIC_ERR_BAD_MAGIC);
    }

    /* INIT_INSTANCE */
    {
        dmic_ipc4_init_instance_t in = { .module_id = 0x1234, .instance_id = 7, .core_id = 2, .proc_domain = 1, .ppl_id = 3, .param_block_size_dw = 64 };
        dmic_ipc4_init_instance_t out;
        ASSERT_EQ_INT(dmic_ipc4_encode_init_instance(&in, &hdr), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_decode_init_instance(&hdr, &out), DMIC_OK);
        ASSERT_EQ_U32(out.module_id, 0x1234U);
        ASSERT_EQ_INT(out.instance_id, 7);
        ASSERT_EQ_INT(out.core_id, 2);
        ASSERT_EQ_INT(out.proc_domain, 1);
        ASSERT_EQ_INT(out.ppl_id, 3);
        ASSERT_EQ_INT(out.param_block_size_dw, 64);
    }

    /* BIND / UNBIND */
    {
        dmic_ipc4_bind_t in = { .src_module_id = 10, .src_instance_id = 1, .src_queue = 2, .dst_module_id = 20, .dst_instance_id = 3, .dst_queue = 4 };
        dmic_ipc4_bind_t out;
        bool is_unbind = false;
        ASSERT_EQ_INT(dmic_ipc4_encode_bind(&in, false, &hdr), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_decode_bind(&hdr, &is_unbind, &out), DMIC_OK);
        ASSERT_TRUE(!is_unbind);
        ASSERT_EQ_U32(out.src_module_id, 10U);
        ASSERT_EQ_INT(out.src_queue, 2);
        ASSERT_EQ_U32(out.dst_module_id, 20U);
        ASSERT_EQ_INT(out.dst_queue, 4);

        ASSERT_EQ_INT(dmic_ipc4_encode_bind(&in, true, &hdr), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_decode_bind(&hdr, &is_unbind, &out), DMIC_OK);
        ASSERT_TRUE(is_unbind);
    }

    /* LARGE_CONFIG_SET */
    {
        dmic_ipc4_large_config_t in = { .module_id = 0x55, .instance_id = 2, .param_id = 0xFE, .data_off_or_size = 128, .init_block = true, .final_block = true, .is_set = true };
        dmic_ipc4_large_config_t out;
        ASSERT_EQ_INT(dmic_ipc4_encode_large_config(&in, &hdr), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_decode_large_config(&hdr, &out), DMIC_OK);
        ASSERT_TRUE(out.is_set && out.init_block && out.final_block);
        ASSERT_EQ_INT(out.param_id, 0xFE);
        ASSERT_EQ_U32(out.data_off_or_size, 128U);
        in.data_off_or_size = 0x100000U;
        ASSERT_EQ_INT(dmic_ipc4_encode_large_config(&in, &hdr), DMIC_ERR_BOUNDS);
    }

    /* MODULE_MSG + NOTIFICATION + REPLY */
    {
        dmic_ipc4_notif_t n_in = { .notif_type = DMIC_IPC4_NOTIFY_FW_READY, .notif_data = 0x0001, .extension = 0xDEADBEEFU };
        dmic_ipc4_notif_t n_out;
        dmic_ipc4_reply_t rep;

        ASSERT_EQ_INT(dmic_ipc4_encode_module_msg(0x01, 0x02, DMIC_IPC4_MOD_SET_D0IX, 0x05U, &hdr), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_get_target(hdr.primary), DMIC_IPC4_TARGET_MODULE_MSG);
        ASSERT_EQ_INT(dmic_ipc4_get_type(hdr.primary), DMIC_IPC4_MOD_SET_D0IX);

        ASSERT_EQ_INT(dmic_ipc4_encode_notification(&n_in, &hdr), DMIC_OK);
        ASSERT_EQ_INT(dmic_ipc4_decode_notification(&hdr, &n_out), DMIC_OK);
        ASSERT_EQ_INT(n_out.notif_type, DMIC_IPC4_NOTIFY_FW_READY);
        ASSERT_EQ_U32(n_out.extension, 0xDEADBEEFU);

        hdr.primary = dmic_ipc4_make_primary(DMIC_IPC4_TARGET_FW_GEN_MSG,
                                             DMIC_IPC4_DIR_REPLY,
                                             DMIC_IPC4_GLB_CREATE_PIPELINE,
                                             DMIC_IPC4_FW_OUT_OF_MEMORY);
        hdr.extension = 0x42U;
        ASSERT_EQ_INT(dmic_ipc4_decode_reply(&hdr, &rep), DMIC_OK);
        ASSERT_EQ_INT(rep.status, DMIC_IPC4_FW_OUT_OF_MEMORY);
        ASSERT_EQ_U32(rep.extension, 0x42U);
    }
}

static size_t build_synthetic_fw(uint8_t *buf, size_t cap) {
    /*
     * Layout:
     *   0x000..0x040: $AE1 (hdr 16B + 1 elem 48B -> ext_hdr_len = 0x40)
     *   0x040..0x09C: $CPD (20B hdr + 3*24B entries = 92B)
     *   0x09C..0x49C: ADSP.man (1024B CSS + $MN2 + RSA-3072)
     *   0x49C..0x4DC: ADSP (64B code payload)
     *   0x4DC..0x4F4: ADSP.met (24B metadata)
     */
    const uint32_t ae1_len = 0x40U;
    const uint32_t cpd_off = ae1_len;
    const uint32_t man_rel = 20U + (3U * 24U);
    const uint32_t man_len = 0x400U;
    const uint32_t code_rel = man_rel + man_len;
    const uint32_t code_len = 0x40U;
    const uint32_t met_rel = code_rel + code_len;
    const uint32_t met_len = 24U;
    const uint32_t total = cpd_off + met_rel + met_len;
    if (total > cap) {
        return 0U;
    }
    memset(buf, 0, total);

    /* $AE1 */
    dmic_write_le32(buf + 0x00, DMIC_FW_MAGIC_AE1);
    dmic_write_le32(buf + 0x04, ae1_len);
    dmic_write_le32(buf + 0x08, 1U);
    dmic_write_le32(buf + 0x0C, 1U);
    dmic_write_le32(buf + 0x10, 0x30U); /* elem size = 48 B */
    dmic_write_le32(buf + 0x14, 0x11223344U);

    /* $CPD */
    dmic_write_le32(buf + cpd_off + 0x00, DMIC_FW_MAGIC_CPD);
    dmic_write_le32(buf + cpd_off + 0x04, 3U);
    buf[cpd_off + 0x08] = 2U;
    buf[cpd_off + 0x09] = 1U;
    buf[cpd_off + 0x0A] = 20U;
    buf[cpd_off + 0x0B] = 0x80U;
    memcpy(buf + cpd_off + 0x0C, "ADSP", 4U);

    /* Entry 0: ADSP.man */
    memcpy(buf + cpd_off + 20U + 0U, "ADSP.man", 8U);
    dmic_write_le32(buf + cpd_off + 20U + 12U, man_rel);
    dmic_write_le32(buf + cpd_off + 20U + 16U, man_len);
    /* Entry 1: ADSP */
    memcpy(buf + cpd_off + 20U + 24U, "ADSP", 4U);
    dmic_write_le32(buf + cpd_off + 20U + 36U, code_rel);
    dmic_write_le32(buf + cpd_off + 20U + 40U, code_len);
    /* Entry 2: ADSP.met */
    memcpy(buf + cpd_off + 20U + 48U, "ADSP.met", 8U);
    dmic_write_le32(buf + cpd_off + 20U + 60U, met_rel);
    dmic_write_le32(buf + cpd_off + 20U + 64U, met_len);

    /* CSS + $MN2 + RSA-3072 */
    uint8_t *css = buf + cpd_off + man_rel;
    dmic_write_le32(css + 0x00, 4U);
    dmic_write_le32(css + 0x04, 0xE1U);
    dmic_write_le32(css + 0x08, 0x21000U);
    dmic_write_le32(css + 0x10, DMIC_FW_VENDOR_INTEL);
    dmic_write_le32(css + 0x14, 0x20260330U);
    dmic_write_le32(css + 0x18, man_len / 4U);
    dmic_write_le32(css + 0x1C, DMIC_FW_MAGIC_MN2);
    dmic_write_le16(css + 0x24, 20U);
    dmic_write_le16(css + 0x26, 40U);
    dmic_write_le16(css + 0x28, 3202U);
    dmic_write_le16(css + 0x2A, 0U);
    dmic_write_le32(css + 0x80U + 384U, DMIC_FW_RSA_EXP_65537);

    /* Metadata vendor word */
    dmic_write_le32(buf + cpd_off + met_rel + 20U, 0x80860030U);
    return (size_t)total;
}

static void test_fw_manifest_synthetic_and_malformed(void) {
    uint8_t buf[2048];
    size_t sz = build_synthetic_fw(buf, sizeof(buf));
    dmic_fw_manifest_info_t info;

    ASSERT_TRUE(sz > 0U);
    ASSERT_EQ_INT(dmic_fw_manifest_parse(buf, sz, true, &info), DMIC_OK);
    ASSERT_EQ_U32(info.ae1_parsed_count, 1U);
    ASSERT_TRUE(info.has_css && info.css.has_mn2 && info.css.has_rsa3072);
    ASSERT_EQ_INT(info.css.fw_ver[0], 20);
    ASSERT_EQ_INT(info.css.fw_ver[1], 40);
    ASSERT_EQ_INT(info.css.fw_ver[2], 3202);
    ASSERT_EQ_U32(info.met_vendor_word, 0x80860030U);
    ASSERT_TRUE(info.has_code_entry && info.code_size == 0x40U);

    /* Truncated inputs */
    ASSERT_EQ_INT(dmic_fw_manifest_parse(buf, 8U, true, &info), DMIC_ERR_BOUNDS);
    ASSERT_EQ_INT(dmic_fw_manifest_parse(buf, sz - 1U, true, &info), DMIC_ERR_BOUNDS);

    /* Bad $AE1 magic */
    buf[0] = 'X';
    ASSERT_EQ_INT(dmic_fw_manifest_parse(buf, sz, true, &info), DMIC_ERR_BAD_MAGIC);
    buf[0] = '$';

    /* Bad vendor ID */
    dmic_write_le32(buf + 0x40U + 92U + 0x10U, 0x1234U);
    ASSERT_EQ_INT(dmic_fw_manifest_parse(buf, sz, true, &info), DMIC_ERR_BAD_MAGIC);
    dmic_write_le32(buf + 0x40U + 92U + 0x10U, DMIC_FW_VENDOR_INTEL);

    /* Bad BCD date */
    dmic_write_le32(buf + 0x40U + 92U + 0x14U, 0x20261399U);
    ASSERT_EQ_INT(dmic_fw_manifest_parse(buf, sz, true, &info), DMIC_ERR_CORRUPT);
    dmic_write_le32(buf + 0x40U + 92U + 0x14U, 0x20260330U);

    /* Bad RSA exponent */
    dmic_write_le32(buf + 0x40U + 92U + 0x80U + 384U, 3U);
    ASSERT_EQ_INT(dmic_fw_manifest_parse(buf, sz, true, &info), DMIC_ERR_CORRUPT);
    dmic_write_le32(buf + 0x40U + 92U + 0x80U + 384U, DMIC_FW_RSA_EXP_65537);

    /* Overflowed $AE1 element size */
    dmic_write_le32(buf + 0x10U, 0xFFFFFFF0U);
    ASSERT_EQ_INT(dmic_fw_manifest_parse(buf, sz, true, &info), DMIC_ERR_CORRUPT);
}

static void test_fw_manifest_real_if_present(void) {
    size_t sz = 0U;
    uint8_t *fw = load_file_opt("../local-firmware/Fw/dsp_fw_mtl-s_qs.bin", &sz);
    dmic_fw_manifest_info_t info;
    if (fw == NULL) {
        printf("[SKIP] test_fw_manifest_real_if_present (local-firmware absent)\n");
        return;
    }
    ASSERT_EQ_INT(dmic_fw_manifest_parse(fw, sz, true, &info), DMIC_OK);
    ASSERT_EQ_U32((uint32_t)sz, 768216U);
    ASSERT_EQ_U32(info.ae1_ext_hdr_len, 0x8d8U);
    ASSERT_EQ_U32(info.ae1_parsed_count, 26U);
    ASSERT_EQ_U32(info.cpd_offset, 0x8d8U);
    ASSERT_EQ_U32(info.cpd_num_modules, 3U);
    ASSERT_EQ_INT(strcmp(info.cpd_name, "ADSP"), 0);
    ASSERT_EQ_INT(info.css.fw_ver[0], 20);
    ASSERT_EQ_INT(info.css.fw_ver[1], 40);
    ASSERT_EQ_INT(info.css.fw_ver[2], 3202);
    ASSERT_EQ_INT(info.css.fw_ver[3], 0);
    ASSERT_EQ_U32(info.css.date_bcd, 0x20260330U);
    ASSERT_TRUE(info.css.has_rsa3072 && info.css.rsa_mod_offset == 0xa74U);
    ASSERT_EQ_U32(info.code_offset, 0xe98U);
    ASSERT_EQ_U32(info.code_size, 764480U);
    free(fw);
}

static void test_topology_oec_and_pdm_gateway(void) {
    /* Synthetic tiny OEC (2 paths, 2 streams) */
    const size_t syn_sz = DMIC_OEC_HEADER_BYTES + (2U * DMIC_OEC_PATH_STRIDE) + (2U * DMIC_OEC_STREAM_STRIDE);
    uint8_t *syn = (uint8_t *)calloc(1U, syn_sz);
    dmic_oec_topology_t topo;
    dmic_pdm_gateway_cfg_t cfg = dmic_pdm_gateway_default_proto();
    uint8_t blob[DMIC_PDM_CFG_BLOB_BYTES];
    size_t blob_len = 0U;

    ASSERT_TRUE(syn != NULL);
    syn[0] = 1U;
    syn[2] = 2U;
    syn[3] = 8U;
    syn[4] = 2U;
    dmic_write_le32(syn + 9U, 1U);
    dmic_write_le32(syn + 13U, 1U);
    memcpy(syn + DMIC_OEC_HEADER_BYTES, "Capture link speech DMIC", 24U);
    memcpy(syn + DMIC_OEC_HEADER_BYTES + (2U * DMIC_OEC_PATH_STRIDE), "Capture DMIC test", 17U);

    ASSERT_EQ_INT(dmic_oec_parse(syn, syn_sz, &topo), DMIC_OK);
    ASSERT_EQ_INT(dmic_oec_find_path(&topo, "dmic"), 0);
    ASSERT_EQ_INT(dmic_oec_find_stream(&topo, "dmic"), 0);
    ASSERT_EQ_INT(dmic_oec_parse(syn, syn_sz - 1U, &topo), DMIC_ERR_BOUNDS);
    syn[0] = 9U;
    ASSERT_EQ_INT(dmic_oec_parse(syn, syn_sz, &topo), DMIC_ERR_UNSUPPORTED);
    free(syn);

    /* PDM gateway config encode/validate */
    ASSERT_EQ_INT(dmic_pdm_gateway_encode(&cfg, blob, sizeof(blob), &blob_len), DMIC_OK);
    ASSERT_EQ_U32((uint32_t)blob_len, DMIC_PDM_CFG_BLOB_BYTES);
    ASSERT_EQ_U32(dmic_read_le32(blob + 0x04U), 48000U);
    ASSERT_EQ_U32(dmic_read_le32(blob + 0x18U), 24576000U / 3072000U);
    ASSERT_EQ_INT(dmic_pdm_gateway_encode(&cfg, blob, 8U, &blob_len), DMIC_ERR_NO_SPACE);

    cfg.channels = 3U;
    ASSERT_EQ_INT(dmic_pdm_gateway_validate(&cfg), DMIC_ERR_UNSUPPORTED);
    cfg.channels = 2U;
    cfg.pdm_clk_hz = 5000000U; /* does not evenly divide 24.576 MHz */
    ASSERT_EQ_INT(dmic_pdm_gateway_validate(&cfg), DMIC_ERR_ALIGNMENT);

    /* Real extracted IntcOEDTopology.oec check */
    {
        size_t oec_sz = 0U;
        uint8_t *oec = load_file_opt("../local-firmware/Topology/IntcOEDTopology.oec", &oec_sz);
        if (oec == NULL) {
            printf("[SKIP] real IntcOEDTopology.oec check (local-firmware absent)\n");
            return;
        }
        ASSERT_EQ_INT(dmic_oec_parse(oec, oec_sz, &topo), DMIC_OK);
        ASSERT_EQ_U32((uint32_t)oec_sz, 58449U);
        ASSERT_EQ_U32(topo.header.num_paths, 31U);
        ASSERT_EQ_U32(topo.header.num_streams, 21U);
        ASSERT_EQ_INT(dmic_oec_find_path(&topo, "Capture link speech DMIC"),
                      (int)DMIC_OEC_PATH_IDX_CAPTURE_LINK_SPEECH_DMIC);
        ASSERT_TRUE(strstr(topo.streams[DMIC_OEC_STREAM_IDX_WINVAD_DMIC].name, "DMIC") != NULL);
        ASSERT_TRUE(strstr(topo.streams[DMIC_OEC_STREAM_IDX_ACA_DMIC].name, "DMIC") != NULL);
        ASSERT_TRUE(strstr(topo.streams[DMIC_OEC_STREAM_IDX_PASSIVE_DET_DMIC].name, "DMIC") != NULL);
        free(oec);
    }
}

static void test_dma_bdl_and_pos_tracker(void) {
    dmic_bdl_entry_t bdl[8];
    dmic_dma_plan_t plan;
    uint32_t total = 0U;
    uint8_t le[16];
    dmic_dma_pos_tracker_t tr;
    uint32_t delta = 0U;

    ASSERT_EQ_INT(dmic_bdl_build_cyclic(bdl, 8U, 0x10000080ULL, 4U, 1024U, 8U, true, &plan), DMIC_OK);
    ASSERT_EQ_U32(plan.total_bytes, 4096U);
    ASSERT_EQ_U32(plan.total_frames, 512U);
    ASSERT_EQ_INT(dmic_bdl_validate(bdl, 4U, &total), DMIC_OK);
    ASSERT_EQ_U32(total, 4096U);
    ASSERT_EQ_INT(dmic_bdl_encode_entry_le(&bdl[0], le), DMIC_OK);
    ASSERT_EQ_U32(dmic_read_le32(le), 0x10000080U);
    ASSERT_EQ_U32(dmic_read_le32(le + 8), 1024U);
    ASSERT_EQ_U32(dmic_read_le32(le + 12), DMIC_BDL_IOC_BIT);

    /* Reject unaligned address, unaligned period, too few entries, overflow, missing IOC */
    ASSERT_EQ_INT(dmic_bdl_build_cyclic(bdl, 8U, 0x10000040ULL, 4U, 1024U, 8U, true, &plan), DMIC_ERR_ALIGNMENT);
    ASSERT_EQ_INT(dmic_bdl_build_cyclic(bdl, 8U, 0x10000000ULL, 4U, 1000U, 8U, true, &plan), DMIC_ERR_ALIGNMENT);
    ASSERT_EQ_INT(dmic_bdl_build_cyclic(bdl, 8U, 0x10000000ULL, 1U, 1024U, 8U, true, &plan), DMIC_ERR_BOUNDS);
    ASSERT_EQ_INT(dmic_bdl_build_cyclic(bdl, 8U, UINT64_MAX - 127ULL, 2U, 1024U, 8U, true, &plan), DMIC_ERR_OVERFLOW);
    bdl[0].ioc = 0U; bdl[1].ioc = 0U; bdl[2].ioc = 0U; bdl[3].ioc = 0U;
    ASSERT_EQ_INT(dmic_bdl_validate(bdl, 4U, &total), DMIC_ERR_CORRUPT);

    /* Position tracker wraparound */
    ASSERT_EQ_INT(dmic_dma_pos_init(&tr, 4096U), DMIC_OK);
    ASSERT_EQ_INT(dmic_dma_pos_update(&tr, 3000U, &delta), DMIC_OK);
    ASSERT_EQ_U32(delta, 3000U);
    ASSERT_EQ_INT(dmic_dma_pos_update(&tr, 500U, &delta), DMIC_OK);
    ASSERT_EQ_U32(delta, 1596U);
    ASSERT_TRUE(tr.wrap_count == 1ULL && tr.total_bytes == 4596ULL);
    ASSERT_EQ_INT(dmic_dma_pos_update(&tr, 4096U, &delta), DMIC_ERR_BOUNDS);
}

struct spsc_ctx {
    dmic_ringbuf_t *rb;
    size_t total_items;
    bool ok;
};

static void *spsc_producer(void *arg) {
    struct spsc_ctx *c = (struct spsc_ctx *)arg;
    for (size_t i = 0; i < c->total_items; i++) {
        uint8_t b[4];
        dmic_write_le32(b, (uint32_t)i);
        while (dmic_ringbuf_write(c->rb, b, 4U, false, NULL) == DMIC_ERR_NO_SPACE) {
            /* spin */
        }
    }
    return NULL;
}

static void *spsc_consumer(void *arg) {
    struct spsc_ctx *c = (struct spsc_ctx *)arg;
    c->ok = true;
    for (size_t i = 0; i < c->total_items; i++) {
        uint8_t b[4];
        while (dmic_ringbuf_read(c->rb, b, 4U, false, NULL) == DMIC_ERR_NO_DATA) {
            /* spin */
        }
        if (dmic_read_le32(b) != (uint32_t)i) {
            c->ok = false;
            return NULL;
        }
    }
    return NULL;
}

static void test_ringbuf_wrap_overflow_and_spsc_thread(void) {
    uint8_t mem[32];
    uint8_t bad[30];
    uint8_t in[24], out[24], peeked[8];
    dmic_ringbuf_t rb;
    size_t got = 0U;
    pthread_t tp, tc;
    uint8_t big_mem[256];
    dmic_ringbuf_t big_rb;
    struct spsc_ctx ctx;

    ASSERT_EQ_INT(dmic_ringbuf_init(&rb, bad, sizeof(bad)), DMIC_ERR_ALIGNMENT);
    ASSERT_EQ_INT(dmic_ringbuf_init(&rb, mem, sizeof(mem)), DMIC_OK);

    for (size_t i = 0; i < sizeof(in); i++) {
        in[i] = (uint8_t)(i + 1U);
    }
    ASSERT_EQ_INT(dmic_ringbuf_write(&rb, in, 20U, false, &got), DMIC_OK);
    ASSERT_EQ_INT(got, 20);
    ASSERT_EQ_INT(dmic_ringbuf_write(&rb, in, 16U, false, &got), DMIC_ERR_NO_SPACE);
    ASSERT_EQ_INT(atomic_load(&rb.overruns), 1);

    ASSERT_EQ_INT(dmic_ringbuf_peek(&rb, peeked, 8U, &got), DMIC_OK);
    ASSERT_EQ_INT(got, 8);
    ASSERT_EQ_INT(memcmp(peeked, in, 8U), 0);
    ASSERT_EQ_INT(dmic_ringbuf_skip(&rb, 16U, &got), DMIC_OK);
    ASSERT_EQ_INT(got, 16);

    /* Force wraparound write across boundary (4 bytes left at end, 28 writable) */
    ASSERT_EQ_INT(dmic_ringbuf_write(&rb, in, 24U, false, &got), DMIC_OK);
    ASSERT_EQ_INT(dmic_ringbuf_skip(&rb, 4U, &got), DMIC_OK);
    ASSERT_EQ_INT(dmic_ringbuf_read(&rb, out, 24U, false, &got), DMIC_OK);
    ASSERT_EQ_INT(memcmp(out, in, 24U), 0);
    ASSERT_EQ_INT(dmic_ringbuf_read(&rb, out, 4U, false, &got), DMIC_ERR_NO_DATA);
    ASSERT_EQ_INT(atomic_load(&rb.underruns), 1);

    /* Multi-threaded SPSC stress test */
    ASSERT_EQ_INT(dmic_ringbuf_init(&big_rb, big_mem, sizeof(big_mem)), DMIC_OK);
    ctx.rb = &big_rb;
    ctx.total_items = 20000U;
    ctx.ok = false;
    ASSERT_EQ_INT(pthread_create(&tp, NULL, spsc_producer, &ctx), 0);
    ASSERT_EQ_INT(pthread_create(&tc, NULL, spsc_consumer, &ctx), 0);
    pthread_join(tp, NULL);
    pthread_join(tc, NULL);
    ASSERT_TRUE(ctx.ok);
}

static void test_pcm_conversions_remap_and_stats(void) {
    uint8_t s16[4];
    uint8_t s24_3[6];
    uint8_t s24_4l[8];
    uint8_t s24_4m[8];
    uint8_t s32[8];
    uint8_t f32[8];
    uint8_t s16_back[4];
    size_t out_bytes = 0U;
    int32_t src_ch[4] = { 100, 200, -100, -200 };
    int32_t dst_ch[6];
    int32_t ch_map[3] = { 1, -1, 0 };
    dmic_pcm_stats_i32_t stats;
    float f_val;

    /* Two samples: +0.5 (16384) and -0.5 (-16384) */
    dmic_write_le16(s16 + 0, (uint16_t)16384);
    dmic_write_le16(s16 + 2, (uint16_t)(int16_t)-16384);

    ASSERT_EQ_INT(dmic_pcm_convert(s16, sizeof(s16), DMIC_FMT_S16_LE, s24_3, sizeof(s24_3), DMIC_FMT_S24_3LE, 2U, 1U, &out_bytes), DMIC_OK);
    ASSERT_EQ_INT(out_bytes, 6);
    ASSERT_EQ_INT(dmic_pcm_convert(s24_3, sizeof(s24_3), DMIC_FMT_S24_3LE, s24_4l, sizeof(s24_4l), DMIC_FMT_S24_4LE_LSB, 2U, 1U, &out_bytes), DMIC_OK);
    ASSERT_EQ_INT(dmic_pcm_convert(s24_4l, sizeof(s24_4l), DMIC_FMT_S24_4LE_LSB, s24_4m, sizeof(s24_4m), DMIC_FMT_S24_4LE_MSB, 2U, 1U, &out_bytes), DMIC_OK);
    ASSERT_EQ_INT(dmic_pcm_convert(s24_4m, sizeof(s24_4m), DMIC_FMT_S24_4LE_MSB, s32, sizeof(s32), DMIC_FMT_S32_LE, 2U, 1U, &out_bytes), DMIC_OK);
    ASSERT_EQ_INT(dmic_pcm_convert(s32, sizeof(s32), DMIC_FMT_S32_LE, f32, sizeof(f32), DMIC_FMT_F32_LE, 2U, 1U, &out_bytes), DMIC_OK);
    memcpy(&f_val, f32, sizeof(f_val));
    ASSERT_TRUE(fabsf(f_val - 0.5f) < 1e-3f);
    memcpy(&f_val, f32 + 4, sizeof(f_val));
    ASSERT_TRUE(fabsf(f_val + 0.5f) < 1e-3f);

    ASSERT_EQ_INT(dmic_pcm_convert(f32, sizeof(f32), DMIC_FMT_F32_LE, s16_back, sizeof(s16_back), DMIC_FMT_S16_LE, 2U, 1U, &out_bytes), DMIC_OK);
    ASSERT_TRUE(abs((int)(int16_t)dmic_read_le16(s16_back) - 16384) <= 1);
    ASSERT_TRUE(abs((int)(int16_t)dmic_read_le16(s16_back + 2) + 16384) <= 1);

    /* Bounds & NaN/clipping guard */
    ASSERT_EQ_INT(dmic_pcm_convert(s16, 2U, DMIC_FMT_S16_LE, s32, sizeof(s32), DMIC_FMT_S32_LE, 2U, 1U, NULL), DMIC_ERR_BOUNDS);
    {
        uint32_t nan_bits = 0x7FC00000U;
        uint8_t nan_buf[4], nan_out[4];
        dmic_write_le32(nan_buf, nan_bits);
        ASSERT_EQ_INT(dmic_pcm_convert(nan_buf, 4U, DMIC_FMT_F32_LE, nan_out, 4U, DMIC_FMT_S32_LE, 1U, 1U, NULL), DMIC_OK);
        ASSERT_EQ_U32(dmic_read_le32(nan_out), 0U);
    }

    /* Channel remap */
    ASSERT_EQ_INT(dmic_pcm_remap_s32(src_ch, 2U, 2U, dst_ch, 2U, 3U, ch_map), DMIC_OK);
    ASSERT_EQ_INT(dst_ch[0], 200);
    ASSERT_EQ_INT(dst_ch[1], 0);
    ASSERT_EQ_INT(dst_ch[2], 100);
    ASSERT_EQ_INT(dst_ch[3], -200);

    /* Integer stats */
    ASSERT_EQ_INT(dmic_pcm_measure_i32(s16, sizeof(s16), DMIC_FMT_S16_LE, 2U, &stats), DMIC_OK);
    ASSERT_TRUE(!stats.clipped && stats.peak_abs == 0x40000000U && stats.energy_sum_q20 > 0ULL);
}

static dmic_status_t fail_reset_op(void *ctx) {
    (void)ctx;
    return DMIC_ERR_HARDWARE;
}

static void test_macos_adapter_state_machine(void) {
    uint8_t ring[2048];
    uint8_t scratch[512];
    uint8_t host_f32[512];
    uint8_t fake_fw[16] = { 1, 2, 3 };
    uint8_t hw_frames[16 * 8]; /* 16 stereo S24_4LE frames */
    dmic_hw_ops_t ops = dmic_stub_hw_ops();
    dmic_stream_desc_t sd = { 48000U, 2U, DMIC_FMT_S24_4LE_LSB, DMIC_FMT_F32_LE, 64U, 4U };
    dmic_adapter_t ad;
    size_t delivered = 0U;
    float sample0;

    ASSERT_EQ_INT(dmic_adapter_init(&ad, &ops, &sd, ring, sizeof(ring), true), DMIC_OK);
    /* Out-of-order rejection */
    ASSERT_EQ_INT(dmic_adapter_reset(&ad), DMIC_ERR_NOT_READY);
    ASSERT_EQ_INT(dmic_adapter_start(&ad), DMIC_ERR_NOT_READY);

    ASSERT_EQ_INT(dmic_adapter_map(&ad), DMIC_OK);
    ASSERT_EQ_INT(dmic_adapter_reset(&ad), DMIC_OK);
    ASSERT_EQ_INT(dmic_adapter_boot_fw(&ad, fake_fw, sizeof(fake_fw)), DMIC_OK);
    ASSERT_EQ_INT(dmic_adapter_load_topology(&ad), DMIC_OK);
    ASSERT_EQ_INT(dmic_adapter_prepare(&ad, 0x20000000ULL), DMIC_OK);
    ASSERT_EQ_INT(dmic_adapter_start(&ad), DMIC_OK);

    /* Partial pull + zero-fill tail */
    memset(hw_frames, 0, sizeof(hw_frames));
    dmic_write_le32(hw_frames, 0x00400000U); /* +0.5 in S24_4LE_LSB */
    ASSERT_EQ_INT(dmic_ringbuf_write_frames(&ad.ringbuf, hw_frames, 16U, 8U, false, NULL), DMIC_OK);
    memset(host_f32, 0xAA, sizeof(host_f32));
    ASSERT_EQ_INT(dmic_adapter_pull_audio(&ad, scratch, sizeof(scratch), host_f32, sizeof(host_f32), 32U, &delivered), DMIC_OK);
    ASSERT_EQ_INT(delivered, 16);
    memcpy(&sample0, host_f32, sizeof(sample0));
    ASSERT_TRUE(fabsf(sample0 - 0.5f) < 1e-3f);
    ASSERT_EQ_U32(dmic_read_le32(host_f32 + (16U * 8U)), 0U); /* tail silence-filled */

    ASSERT_EQ_INT(dmic_adapter_stop(&ad), DMIC_OK);
    dmic_adapter_shutdown(&ad);
    ASSERT_EQ_INT(ad.state, DMIC_STATE_UNINITIALIZED);

    /* Error propagation */
    ops.reset_dsp = fail_reset_op;
    ASSERT_EQ_INT(dmic_adapter_init(&ad, &ops, &sd, ring, sizeof(ring), true), DMIC_OK);
    ASSERT_EQ_INT(dmic_adapter_map(&ad), DMIC_OK);
    ASSERT_EQ_INT(dmic_adapter_reset(&ad), DMIC_ERR_HARDWARE);
    ASSERT_EQ_INT(ad.state, DMIC_STATE_ERROR);
    dmic_adapter_shutdown(&ad);
}

int main(void) {
    printf("=== dmic unit tests ===\n");
    RUN_TEST(test_types_uuid_and_math);
    RUN_TEST(test_ipc4_bar4_constants_and_roundtrips);
    RUN_TEST(test_fw_manifest_synthetic_and_malformed);
    RUN_TEST(test_fw_manifest_real_if_present);
    RUN_TEST(test_topology_oec_and_pdm_gateway);
    RUN_TEST(test_dma_bdl_and_pos_tracker);
    RUN_TEST(test_ringbuf_wrap_overflow_and_spsc_thread);
    RUN_TEST(test_pcm_conversions_remap_and_stats);
    RUN_TEST(test_macos_adapter_state_machine);
    printf("\nSummary: %d passed, %d failed\n", g_pass, g_fail);
    return (g_fail == 0) ? 0 : 1;
}
