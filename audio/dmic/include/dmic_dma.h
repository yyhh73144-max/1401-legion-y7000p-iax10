#ifndef DMIC_DMA_H
#define DMIC_DMA_H

#include "dmic_types.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Intel HDA / ACE Host DMA Buffer Descriptor List (BDL) hardware rules. */
#define DMIC_BDL_TABLE_ALIGN      128U   /* BDL base address must be 128-byte aligned */
#define DMIC_BDL_ENTRY_ALIGN      128U   /* Buffer segment address/length recommended 128B align */
#define DMIC_BDL_MIN_ENTRIES      2U     /* Cyclic DMA needs >= 2 descriptors */
#define DMIC_BDL_MAX_ENTRIES      256U   /* HDA spec max BDL entries */
#define DMIC_BDL_IOC_BIT          0x01U  /* Bit 0: Interrupt On Completion */
#define DMIC_HDA_PAGE_SIZE        4096U

/* 16-byte HDA/ACE Buffer Descriptor List entry (little-endian on wire). */
typedef struct dmic_bdl_entry {
    uint32_t addr_lo;
    uint32_t addr_hi;
    uint32_t length;
    uint32_t ioc;
} dmic_bdl_entry_t;

DMIC_STATIC_ASSERT(sizeof(dmic_bdl_entry_t) == 16, "HDA BDL entry must be 16 bytes");

/* Built DMA plan metadata (all values host-endian). */
typedef struct dmic_dma_plan {
    uint32_t entry_count;
    uint32_t period_bytes;
    uint32_t total_bytes;
    uint32_t frame_bytes;
    uint32_t period_frames;
    uint32_t total_frames;
} dmic_dma_plan_t;

/*
 * Builds a cyclic HDA/ACE BDL covering `period_count` contiguous periods starting at
 * physical address `base_phys_addr`. Every period sets IOC when `ioc_every_period` is true.
 * Validates 128-byte alignment, 64-bit address wrap overflow, and HDA entry limits.
 */
dmic_status_t dmic_bdl_build_cyclic(dmic_bdl_entry_t *entries,
                                    size_t max_entries,
                                    uint64_t base_phys_addr,
                                    uint32_t period_count,
                                    uint32_t period_bytes,
                                    uint32_t frame_bytes,
                                    bool ioc_every_period,
                                    dmic_dma_plan_t *out_plan);

/*
 * Validates an existing BDL table for alignment, nonzero length, entry count bounds,
 * and optional total-bytes / IOC sanity.
 */
dmic_status_t dmic_bdl_validate(const dmic_bdl_entry_t *entries,
                                size_t entry_count,
                                uint32_t *out_total_bytes);

/* Encodes a single entry in little-endian byte buffer (16 bytes). */
dmic_status_t dmic_bdl_encode_entry_le(const dmic_bdl_entry_t *entry,
                                       uint8_t out[16]);

/*
 * Tracks circular DMA position (from HDA SDnLPIB or Intel ACE DPIB register)
 * and computes forward byte delta safely across wraparound.
 */
typedef struct dmic_dma_pos_tracker {
    uint32_t buffer_bytes;
    uint32_t last_pos;
    uint64_t total_bytes;
    uint64_t wrap_count;
    bool initialized;
} dmic_dma_pos_tracker_t;

dmic_status_t dmic_dma_pos_init(dmic_dma_pos_tracker_t *tr, uint32_t buffer_bytes);
dmic_status_t dmic_dma_pos_update(dmic_dma_pos_tracker_t *tr,
                                  uint32_t hw_pos,
                                  uint32_t *out_delta_bytes);

#ifdef __cplusplus
}
#endif

#endif /* DMIC_DMA_H */
