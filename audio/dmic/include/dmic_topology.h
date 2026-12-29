#ifndef DMIC_TOPOLOGY_H
#define DMIC_TOPOLOGY_H

#include "dmic_types.h"

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Intel IntcOEDTopology.oec (v1 binary) parser + PDM DMIC gateway config builder.
 *
 * Verified binary layout (@win-dmic-re #9, docs/04-dsp-topology-analysis.md §4):
 *   Header (17 B):
 *     u8  version            = 1
 *     u8  reserved           = 0
 *     u8  max_paths          = 32
 *     u8  max_nodes_per_path = 8
 *     u8  max_streams        = 32
 *     u8  dims[3]            = {8, 8, 8}
 *     u8  pad                = 0
 *     u32 num_streams        = 21 (LE)
 *     u32 num_paths          = 31 (LE)
 *   Path[max_paths]:   stride = 1652 B (0x674), starts at offset 0x0011
 *     char name[64] + u8 meta_nodes[1588]
 *   Stream[max_streams]: stride = 174 B (0x00ae), starts at offset 0xce91
 *     char name[64] + u8 meta[110]
 *   Total for active 20.40.12741.9 file: 17 + 32*1652 + 32*174 = 58,449 B exact.
 *
 * IMPORTANT HARDWARE FINDING (@win-dmic-re #7):
 *   On Lenovo Legion Y7000P 2025 IAX10 (8086:7f50, PCI subsys 17aa:3d73), the
 *   built-in mic array is wired to Realtek ALC287 NID 18 (`rtmicarwave`), NOT
 *   Intel PCH DMIC (`IntcDMic`, AE20). IntcOEDTopology.oec also does NOT store
 *   PDM clock / sample rate / channel count (those come from ACPI NHLT on PCH-DMIC SKUs).
 */

#define DMIC_OEC_HEADER_BYTES      17U
#define DMIC_OEC_PATH_STRIDE       1652U
#define DMIC_OEC_STREAM_STRIDE     174U
#define DMIC_OEC_NAME_BYTES        64U
#define DMIC_OEC_VERSION_V1        1U
#define DMIC_OEC_MAX_SLOTS         32U

/* Verified indices in IntcOEDTopology.{xml,oec} v2.1 / 20.00.12741.9. */
#define DMIC_OEC_PATH_IDX_CAPTURE_LINK_SPEECH_DMIC   27U
#define DMIC_OEC_STREAM_IDX_WINVAD_DMIC              16U
#define DMIC_OEC_STREAM_IDX_ACA_DMIC                 18U
#define DMIC_OEC_STREAM_IDX_PASSIVE_DET_DMIC         20U

typedef struct dmic_oec_header {
    uint8_t  version;
    uint8_t  reserved;
    uint8_t  max_paths;
    uint8_t  max_nodes_per_path;
    uint8_t  max_streams;
    uint8_t  dims[3];
    uint8_t  pad;
    uint32_t num_streams;
    uint32_t num_paths;
    uint32_t paths_offset;
    uint32_t streams_offset;
    size_t   expected_file_size;
} dmic_oec_header_t;

typedef struct dmic_oec_entry {
    uint32_t index;
    char     name[DMIC_OEC_NAME_BYTES + 1U];
    bool     populated;
    uint8_t  meta_head[8]; /* First 8 raw bytes after name (for diagnostics) */
} dmic_oec_entry_t;

typedef struct dmic_oec_topology {
    dmic_oec_header_t header;
    uint32_t populated_paths;
    uint32_t populated_streams;
    uint32_t dmic_path_count;
    uint32_t dmic_stream_count;
    dmic_oec_entry_t paths[DMIC_OEC_MAX_SLOTS];
    dmic_oec_entry_t streams[DMIC_OEC_MAX_SLOTS];
} dmic_oec_topology_t;

/* Parses and validates an entire IntcOEDTopology.oec buffer (exact size check). */
dmic_status_t dmic_oec_parse(const uint8_t *data,
                             size_t size,
                             dmic_oec_topology_t *out);

/* Returns index of first path/stream whose name contains `substr`, or -1. */
int dmic_oec_find_path(const dmic_oec_topology_t *topo, const char *substr);
int dmic_oec_find_stream(const dmic_oec_topology_t *topo, const char *substr);

/*
 * Parameterized DMIC PDM gateway configuration (supplied by platform NHLT or caller).
 * All defaults are explicitly provisional on SKUs without ACPI NHLT DMIC descriptors.
 */
typedef struct dmic_pdm_gateway_cfg {
    uint8_t  controller_id;   /* 0 or 1 (PDM controller index) */
    uint8_t  channels;        /* 1, 2, or 4 */
    uint16_t valid_bit_depth; /* 16, 24, or 32 */
    uint16_t container_bits;  /* 16 or 32 */
    uint32_t sample_rate_hz;  /* 16000 or 48000 */
    uint32_t mclk_hz;         /* Typical Intel ACE XTAL/MCLK: 24576000 or 38400000 */
    uint32_t pdm_clk_hz;      /* Typical PDM clock: 768000, 1536000, 2400000, 3072000 */
    uint8_t  pipeline_id;
    uint8_t  copier_inst_id;
    uint16_t copier_mod_id;
    uint8_t  whm_inst_id;
    uint16_t whm_mod_id;
} dmic_pdm_gateway_cfg_t;

/*
 * Serializes a compact, little-endian, bounds-checked IPC4 Copier/DMIC gateway
 * configuration payload (28 bytes: base_cfg header + audio_fmt + gtw node/clk).
 * NOTE: Format follows a clean prototype layout matching parameterized fields;
 *       exact Intel ACE proprietary vendor blob layout for IntcOED must be
 *       confirmed against NHLT/live FW before hardware transmission.
 */
#define DMIC_PDM_CFG_BLOB_BYTES  32U

dmic_status_t dmic_pdm_gateway_validate(const dmic_pdm_gateway_cfg_t *cfg);
dmic_status_t dmic_pdm_gateway_encode(const dmic_pdm_gateway_cfg_t *cfg,
                                      uint8_t *out,
                                      size_t out_size,
                                      size_t *out_written);

/* Returns a clearly labeled provisional 2ch/48kHz/24-in-32 prototype config. */
dmic_pdm_gateway_cfg_t dmic_pdm_gateway_default_proto(void);

#ifdef __cplusplus
}
#endif

#endif /* DMIC_TOPOLOGY_H */
