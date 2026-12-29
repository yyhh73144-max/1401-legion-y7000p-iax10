#include "dmic_dma.h"
#include "dmic_fw_manifest.h"
#include "dmic_ipc4.h"
#include "dmic_macos_adapter.h"
#include "dmic_pcm.h"
#include "dmic_ringbuf.h"
#include "dmic_topology.h"
#include "dmic_types.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint8_t *read_entire_file(const char *path, size_t *out_size) {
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
    if (sz < 0 || (size_t)sz > DMIC_FW_MAX_SIZE) {
        fclose(fp);
        return NULL;
    }
    if (fseek(fp, 0, SEEK_SET) != 0) {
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

static int probe_firmware_file(const char *path, const char *label, bool require_code) {
    size_t sz = 0U;
    uint8_t *buf = read_entire_file(path, &sz);
    dmic_fw_manifest_info_t info;
    dmic_status_t st;

    if (buf == NULL) {
        fprintf(stderr, "[MISS] %s: cannot read %s\n", label, path);
        return 1;
    }
    st = dmic_fw_manifest_parse(buf, sz, require_code, &info);
    free(buf);
    if (st != DMIC_OK) {
        fprintf(stderr, "[FAIL] %s: %s (%s)\n", label, path, dmic_status_str(st));
        return 1;
    }

    printf("[OK]   %s (%zu B)\n", label, info.file_size);
    printf("       $AE1: ext_hdr_len=0x%x ver=%u elems=%u/%u\n",
           info.ae1_ext_hdr_len,
           info.ae1_header_version,
           info.ae1_parsed_count,
           info.ae1_declared_count);
    printf("       $CPD: off=0x%x name='%s' nmod=%u hver=%u ever=%u cksum=0x%02x\n",
           info.cpd_offset,
           info.cpd_name,
           info.cpd_num_modules,
           info.cpd_header_version,
           info.cpd_entry_version,
           info.cpd_checksum);
    if (info.has_css) {
        printf("       CSS : vendor=0x%04x date_bcd=%08x fw_ver=%u.%u.%u.%u rsa3072=%s exp=%u\n",
               info.css.vendor_id,
               info.css.date_bcd,
               info.css.fw_ver[0], info.css.fw_ver[1], info.css.fw_ver[2], info.css.fw_ver[3],
               info.css.has_rsa3072 ? "yes" : "no",
               info.css.rsa_exponent);
    }
    if (info.has_code_entry) {
        printf("       CODE: off=0x%x size=%u B\n", info.code_offset, info.code_size);
    }
    return 0;
}

static int probe_topology_oec(const char *path) {
    size_t sz = 0U;
    uint8_t *buf = read_entire_file(path, &sz);
    dmic_oec_topology_t topo;
    dmic_status_t st;
    int p_dmic;

    if (buf == NULL) {
        fprintf(stderr, "[MISS] topology_oec: cannot read %s\n", path);
        return 1;
    }
    st = dmic_oec_parse(buf, sz, &topo);
    free(buf);
    if (st != DMIC_OK) {
        fprintf(stderr, "[FAIL] topology_oec: %s (%s)\n", path, dmic_status_str(st));
        return 1;
    }

    printf("[OK]   topology_oec (%zu B, expected %zu B)\n",
           sz, topo.header.expected_file_size);
    printf("       hdr : ver=%u max_paths=%u max_nodes=%u max_streams=%u num_paths=%u num_streams=%u\n",
           topo.header.version,
           topo.header.max_paths,
           topo.header.max_nodes_per_path,
           topo.header.max_streams,
           topo.header.num_paths,
           topo.header.num_streams);
    printf("       data: populated_paths=%u (dmic=%u), populated_streams=%u (dmic=%u)\n",
           topo.populated_paths, topo.dmic_path_count,
           topo.populated_streams, topo.dmic_stream_count);

    p_dmic = dmic_oec_find_path(&topo, "DMIC");
    if (p_dmic >= 0) {
        printf("       dmic path[%d]: %s\n", p_dmic, topo.paths[p_dmic].name);
    }
    for (uint32_t i = 0; i < topo.header.max_streams; i++) {
        if (topo.streams[i].populated && strstr(topo.streams[i].name, "DMIC") != NULL) {
            printf("       dmic stream[%u]: %s\n", i, topo.streams[i].name);
        }
    }
    return 0;
}

static int run_dryrun_selftest(const uint8_t *fw_data, size_t fw_size) {
    uint8_t ring_mem[4096];
    uint8_t scratch_hw[512];
    uint8_t out_f32[512];
    uint8_t pdm_blob[DMIC_PDM_CFG_BLOB_BYTES];
    dmic_hw_ops_t ops = dmic_stub_hw_ops();
    dmic_stream_desc_t sd;
    dmic_adapter_t ad;
    dmic_pdm_gateway_cfg_t gw = dmic_pdm_gateway_default_proto();
    dmic_ipc4_hdr_t hdr;
    dmic_ipc4_create_pipeline_t cp;
    size_t blob_len = 0U;
    size_t delivered = 0U;
    dmic_status_t st;

    sd.sample_rate = 48000U;
    sd.channels = 2U;
    sd.hw_fmt = DMIC_FMT_S24_4LE_LSB;
    sd.host_fmt = DMIC_FMT_F32_LE;
    sd.period_frames = 128U;
    sd.period_count = 4U;

    st = dmic_pdm_gateway_encode(&gw, pdm_blob, sizeof(pdm_blob), &blob_len);
    if (st != DMIC_OK) {
        fprintf(stderr, "[FAIL] pdm_gateway_encode: %s\n", dmic_status_str(st));
        return 1;
    }

    cp.ppl_id = gw.pipeline_id;
    cp.priority = 0U;
    cp.ppl_mem_pages = 4U;
    cp.low_power = true;
    cp.core_id = 0U;
    st = dmic_ipc4_encode_create_pipeline(&cp, &hdr);
    if (st != DMIC_OK) {
        fprintf(stderr, "[FAIL] ipc4_encode_create_pipeline: %s\n", dmic_status_str(st));
        return 1;
    }

    st = dmic_adapter_init(&ad, &ops, &sd, ring_mem, sizeof(ring_mem), true);
    if (st != DMIC_OK ||
        dmic_adapter_map(&ad) != DMIC_OK ||
        dmic_adapter_reset(&ad) != DMIC_OK ||
        dmic_adapter_boot_fw(&ad, fw_data, fw_size) != DMIC_OK ||
        dmic_adapter_load_topology(&ad) != DMIC_OK ||
        dmic_adapter_prepare(&ad, 0x10000000ULL) != DMIC_OK ||
        dmic_adapter_start(&ad) != DMIC_OK) {
        fprintf(stderr, "[FAIL] dry-run adapter state machine failed at %s (%s)\n",
                dmic_state_str(ad.state), dmic_status_str(ad.last_error));
        dmic_adapter_shutdown(&ad);
        return 1;
    }

    /* Pull 0-frame underrun check (no hardware DMA producer in dry-run). */
    st = dmic_adapter_pull_audio(&ad, scratch_hw, sizeof(scratch_hw),
                                 out_f32, sizeof(out_f32), 64U, &delivered);
    if (st != DMIC_ERR_NO_DATA) {
        fprintf(stderr, "[FAIL] expected NO_DATA on empty dry-run ringbuf, got %s\n",
                dmic_status_str(st));
        dmic_adapter_shutdown(&ad);
        return 1;
    }

    printf("[OK]   dry-run simulation (NO hardware touched!)\n");
    printf("       BAR0=0x%llx BAR4=0x%llx state=%s bdl_entries=%u total_dma=%u B\n",
           (unsigned long long)ad.bar0_len,
           (unsigned long long)ad.bar4_len,
           dmic_state_str(ad.state),
           ad.dma_plan.entry_count,
           ad.dma_plan.total_bytes);
    printf("       IPC4 CREATE_PIPELINE: primary=0x%08x ext=0x%08x\n",
           hdr.primary, hdr.extension);
    printf("       PDM proto config: %zu B (provisional 2ch/48kHz/24-in-32, mclk=%u pdm=%u)\n",
           blob_len, gw.mclk_hz, gw.pdm_clk_hz);
    dmic_adapter_shutdown(&ad);
    return 0;
}

static void print_usage(const char *prog) {
    fprintf(stderr,
            "Usage: %s [--dir <local-firmware-dir>]\n"
            "Offline dry-run validator for Intel ACE 1.5/2.0 (8086:7f50) firmware & topology.\n"
            "Does NOT touch PCI hardware, MMIO, kexts, or /Volumes.\n",
            prog);
}

int main(int argc, char **argv) {
    const char *fw_dir = "local-firmware";
    char path[1024];
    int rc = 0;
    size_t fw_sz = 0U;
    uint8_t *fw_buf = NULL;
    static const char *const libs[] = {
        "dsp_lib_asrc_mtl-s_qs.bin",
        "dsp_lib_intel_wov_mtl-s_qs.bin",
        "dsp_lib_nld_mtl-s_qs.bin",
        "dsp_lib_whm_mtl-s_qs.bin",
    };

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--dir") == 0 && i + 1 < argc) {
            fw_dir = argv[++i];
        } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            print_usage(argv[0]);
            return 0;
        } else {
            print_usage(argv[0]);
            return 2;
        }
    }

    printf("=== dmic_probe (offline dry-run, 8086:7f50 / ACE 1.5-2.0) ===\n");
    printf("NOTE: On Legion Y7000P 2025 IAX10 (PCI subsys 17aa:3d73, codec 17aa:3908),\n");
    printf("      Windows routes the internal mic via ALC287 NID 18 (rtmicarwave), NOT IntcDMic.\n");
    printf("      This probe validates the extracted IntcOED FW/topology offline only.\n");
    printf("Directory: %s\n\n", fw_dir);

    snprintf(path, sizeof(path), "%s/Fw/%s", fw_dir, DMIC_FW_PRIMARY_NAME);
    if (probe_firmware_file(path, "base_firmware", true) != 0) {
        rc = 1;
    } else {
        fw_buf = read_entire_file(path, &fw_sz);
    }

    for (size_t i = 0; i < DMIC_ARRAY_SIZE(libs); i++) {
        snprintf(path, sizeof(path), "%s/Libs/%s", fw_dir, libs[i]);
        if (probe_firmware_file(path, libs[i], true) != 0) {
            rc = 1;
        }
    }

    snprintf(path, sizeof(path), "%s/Topology/IntcOEDTopology.oec", fw_dir);
    if (probe_topology_oec(path) != 0) {
        rc = 1;
    }

    if (fw_buf != NULL) {
        if (run_dryrun_selftest(fw_buf, fw_sz) != 0) {
            rc = 1;
        }
        free(fw_buf);
    } else {
        uint8_t dummy[1] = {0};
        if (run_dryrun_selftest(dummy, sizeof(dummy)) != 0) {
            rc = 1;
        }
    }

    printf("\nResult: %s\n", (rc == 0) ? "PASS (offline validation only)" : "FAIL");
    return rc;
}
