#ifndef DMIC_MACOS_ADAPTER_H
#define DMIC_MACOS_ADAPTER_H

#include "dmic_dma.h"
#include "dmic_pcm.h"
#include "dmic_ringbuf.h"

#ifdef __cplusplus
extern "C" {
#endif

/*
 * macOS 26 Tahoe integration boundary skeleton.
 *
 * Ownership constraint on Lenovo Legion Y7000P IAX10 (8086:7f50, class 0x040100):
 *   VoodooHDA_BL already owns IOPCIDevice HDAS@1F,3 (BAR0 = 16 KiB, BAR4 = 2 MiB).
 *   Two separate kexts CANNOT attach to the same IOPCIDevice simultaneously.
 *
 *   This adapter defines a platform-agnostic ops vtable (`dmic_hw_ops_t`) and
 *   bring-up state machine (`dmic_adapter_t`) suitable for:
 *     (A) Integrated BAR4 DSP sub-driver inside a VoodooHDA_BL fork (recommended
 *         long-term kernel path if PCH DMIC / SST offload is required), OR
 *     (B) VoodooHDA_BL IOUserClient bridge -> user-space CoreAudio AudioServerPlugIn
 *         (preferred low-panic-risk prototyping path once BAR4 MMIO works).
 *
 * IMPORTANT: No live kernel MMIO/DMA implementation is included here. All hardware
 * access goes through caller-supplied callbacks; offline unit tests inject mock ops.
 */

typedef enum dmic_state {
    DMIC_STATE_UNINITIALIZED = 0,
    DMIC_STATE_BAR4_MAPPED = 1,
    DMIC_STATE_DSP_RESET = 2,
    DMIC_STATE_FW_LOADING = 3,
    DMIC_STATE_FW_READY = 4,
    DMIC_STATE_TOPOLOGY_READY = 5,
    DMIC_STATE_STREAM_PREPARED = 6,
    DMIC_STATE_RUNNING = 7,
    DMIC_STATE_SUSPENDED = 8,
    DMIC_STATE_ERROR = 9,
} dmic_state_t;

const char *dmic_state_str(dmic_state_t st);

typedef struct dmic_hw_ops {
    void *ctx;
    /* Map PCI BAR4 (2 MiB on 8086:7f50) and BAR0 (16 KiB) if needed. */
    dmic_status_t (*map_bars)(void *ctx, uint64_t *bar0_len, uint64_t *bar4_len);
    void (*unmap_bars)(void *ctx);
    /* Reset ACE DSP core and power well (D0i0, HDA DSP CTL/STS). */
    dmic_status_t (*reset_dsp)(void *ctx);
    /* Load signed firmware image via HDA Code Loader DMA and wait for FW_READY. */
    dmic_status_t (*load_firmware)(void *ctx, const uint8_t *fw_data, size_t fw_size);
    /* Create IPC4 pipelines, initialize module instances, bind, configure gateway. */
    dmic_status_t (*apply_topology)(void *ctx);
    /* Arm cyclic host capture DMA BDL and position tracker. */
    dmic_status_t (*prepare_stream)(void *ctx, const dmic_bdl_entry_t *bdl, size_t count);
    /* Trigger pipeline RUN / PAUSE / RESET. */
    dmic_status_t (*start_stream)(void *ctx);
    dmic_status_t (*stop_stream)(void *ctx);
    /* Read hardware DMA write pointer (DPIB / SDnLPIB). */
    dmic_status_t (*read_hw_pos)(void *ctx, uint32_t *out_pos_bytes);
} dmic_hw_ops_t;

typedef struct dmic_stream_desc {
    uint32_t sample_rate;
    uint32_t channels;
    dmic_sample_fmt_t hw_fmt;     /* Format emitted by DSP host capture gateway */
    dmic_sample_fmt_t host_fmt;   /* Format delivered to CoreAudio (typically F32_LE) */
    uint32_t period_frames;
    uint32_t period_count;
} dmic_stream_desc_t;

typedef struct dmic_adapter {
    dmic_state_t state;
    dmic_status_t last_error;
    dmic_hw_ops_t ops;
    dmic_stream_desc_t stream;
    dmic_bdl_entry_t bdl[DMIC_BDL_MAX_ENTRIES];
    dmic_dma_plan_t dma_plan;
    dmic_dma_pos_tracker_t pos;
    dmic_ringbuf_t ringbuf;
    uint64_t bar0_len;
    uint64_t bar4_len;
    bool dry_run;
} dmic_adapter_t;

/* Initialize adapter with ops table, stream format, and caller-owned ring buffer storage. */
dmic_status_t dmic_adapter_init(dmic_adapter_t *ad,
                                const dmic_hw_ops_t *ops,
                                const dmic_stream_desc_t *stream,
                                uint8_t *ring_storage,
                                size_t ring_capacity,
                                bool dry_run);

/* Step-by-step bring-up transitions (enforcing strict state ordering). */
dmic_status_t dmic_adapter_map(dmic_adapter_t *ad);
dmic_status_t dmic_adapter_reset(dmic_adapter_t *ad);
dmic_status_t dmic_adapter_boot_fw(dmic_adapter_t *ad, const uint8_t *fw, size_t fw_size);
dmic_status_t dmic_adapter_load_topology(dmic_adapter_t *ad);
dmic_status_t dmic_adapter_prepare(dmic_adapter_t *ad, uint64_t dma_base_phys);
dmic_status_t dmic_adapter_start(dmic_adapter_t *ad);
dmic_status_t dmic_adapter_stop(dmic_adapter_t *ad);
void dmic_adapter_shutdown(dmic_adapter_t *ad);

/*
 * Stub for CoreAudio IOAudioEngine::convertInputSamples() / AudioServerPlugIn pull path.
 * Reads `frame_count` frames in `hw_fmt` from the lock-free ring buffer and converts
 * them to `host_fmt` (zero-filling on underrun so real-time audio never emits stale data).
 */
dmic_status_t dmic_adapter_pull_audio(dmic_adapter_t *ad,
                                      uint8_t *scratch_hw,
                                      size_t scratch_hw_bytes,
                                      uint8_t *out_host,
                                      size_t out_host_bytes,
                                      size_t frame_count,
                                      size_t *out_frames_delivered);

/* Stub returning a no-op ops table suitable only for dry-run host simulation. */
dmic_hw_ops_t dmic_stub_hw_ops(void);

#ifdef __cplusplus
}
#endif

#endif /* DMIC_MACOS_ADAPTER_H */
