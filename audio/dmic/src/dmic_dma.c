#include "dmic_dma.h"

dmic_status_t dmic_bdl_build_cyclic(dmic_bdl_entry_t *entries,
                                    size_t max_entries,
                                    uint64_t base_phys_addr,
                                    uint32_t period_count,
                                    uint32_t period_bytes,
                                    uint32_t frame_bytes,
                                    bool ioc_every_period,
                                    dmic_dma_plan_t *out_plan) {
    uint32_t total_bytes = 0U;
    uint64_t total_bytes_u64;

    if (entries == NULL || period_bytes == 0U || frame_bytes == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (period_count < DMIC_BDL_MIN_ENTRIES ||
        period_count > DMIC_BDL_MAX_ENTRIES ||
        period_count > max_entries) {
        return DMIC_ERR_BOUNDS;
    }
    if ((base_phys_addr & (DMIC_BDL_ENTRY_ALIGN - 1ULL)) != 0ULL) {
        return DMIC_ERR_ALIGNMENT;
    }
    if ((period_bytes & (DMIC_BDL_ENTRY_ALIGN - 1U)) != 0U) {
        return DMIC_ERR_ALIGNMENT;
    }
    if ((period_bytes % frame_bytes) != 0U) {
        return DMIC_ERR_ALIGNMENT;
    }

    total_bytes_u64 = (uint64_t)period_count * (uint64_t)period_bytes;
    if (total_bytes_u64 == 0ULL || total_bytes_u64 > UINT32_MAX) {
        return DMIC_ERR_OVERFLOW;
    }
    if (base_phys_addr > UINT64_MAX - total_bytes_u64) {
        return DMIC_ERR_OVERFLOW;
    }
    total_bytes = (uint32_t)total_bytes_u64;

    for (uint32_t i = 0; i < period_count; i++) {
        uint64_t addr = base_phys_addr + ((uint64_t)i * (uint64_t)period_bytes);
        entries[i].addr_lo = (uint32_t)(addr & 0xFFFFFFFFULL);
        entries[i].addr_hi = (uint32_t)((addr >> 32) & 0xFFFFFFFFULL);
        entries[i].length = period_bytes;
        entries[i].ioc = (ioc_every_period || (i + 1U == period_count))
                             ? DMIC_BDL_IOC_BIT
                             : 0U;
    }

    if (out_plan != NULL) {
        out_plan->entry_count = period_count;
        out_plan->period_bytes = period_bytes;
        out_plan->total_bytes = total_bytes;
        out_plan->frame_bytes = frame_bytes;
        out_plan->period_frames = period_bytes / frame_bytes;
        out_plan->total_frames = total_bytes / frame_bytes;
    }
    return DMIC_OK;
}

dmic_status_t dmic_bdl_validate(const dmic_bdl_entry_t *entries,
                                size_t entry_count,
                                uint32_t *out_total_bytes) {
    uint32_t total = 0U;
    bool has_ioc = false;

    if (entries == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (entry_count < DMIC_BDL_MIN_ENTRIES || entry_count > DMIC_BDL_MAX_ENTRIES) {
        return DMIC_ERR_BOUNDS;
    }

    for (size_t i = 0; i < entry_count; i++) {
        uint64_t addr = (uint64_t)entries[i].addr_lo |
                        ((uint64_t)entries[i].addr_hi << 32);
        if (entries[i].length == 0U) {
            return DMIC_ERR_INVALID_ARG;
        }
        if ((addr & (DMIC_BDL_ENTRY_ALIGN - 1ULL)) != 0ULL) {
            return DMIC_ERR_ALIGNMENT;
        }
        if ((entries[i].length & (DMIC_BDL_ENTRY_ALIGN - 1U)) != 0U) {
            return DMIC_ERR_ALIGNMENT;
        }
        if (addr > UINT64_MAX - (uint64_t)entries[i].length) {
            return DMIC_ERR_OVERFLOW;
        }
        if ((entries[i].ioc & ~DMIC_BDL_IOC_BIT) != 0U) {
            return DMIC_ERR_INVALID_ARG;
        }
        if ((entries[i].ioc & DMIC_BDL_IOC_BIT) != 0U) {
            has_ioc = true;
        }
        if (dmic_add_u32_overflow(total, entries[i].length, &total)) {
            return DMIC_ERR_OVERFLOW;
        }
    }

    if (!has_ioc) {
        return DMIC_ERR_CORRUPT;
    }
    if (out_total_bytes != NULL) {
        *out_total_bytes = total;
    }
    return DMIC_OK;
}

dmic_status_t dmic_bdl_encode_entry_le(const dmic_bdl_entry_t *entry,
                                       uint8_t out[16]) {
    if (entry == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    dmic_write_le32(out + 0, entry->addr_lo);
    dmic_write_le32(out + 4, entry->addr_hi);
    dmic_write_le32(out + 8, entry->length);
    dmic_write_le32(out + 12, entry->ioc);
    return DMIC_OK;
}

dmic_status_t dmic_dma_pos_init(dmic_dma_pos_tracker_t *tr, uint32_t buffer_bytes) {
    if (tr == NULL || buffer_bytes == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    tr->buffer_bytes = buffer_bytes;
    tr->last_pos = 0U;
    tr->total_bytes = 0ULL;
    tr->wrap_count = 0ULL;
    tr->initialized = true;
    return DMIC_OK;
}

dmic_status_t dmic_dma_pos_update(dmic_dma_pos_tracker_t *tr,
                                  uint32_t hw_pos,
                                  uint32_t *out_delta_bytes) {
    uint32_t delta;

    if (tr == NULL || !tr->initialized) {
        return DMIC_ERR_NOT_READY;
    }
    if (hw_pos >= tr->buffer_bytes) {
        return DMIC_ERR_BOUNDS;
    }

    if (hw_pos >= tr->last_pos) {
        delta = hw_pos - tr->last_pos;
    } else {
        delta = (tr->buffer_bytes - tr->last_pos) + hw_pos;
        tr->wrap_count++;
    }

    tr->last_pos = hw_pos;
    tr->total_bytes += (uint64_t)delta;
    if (out_delta_bytes != NULL) {
        *out_delta_bytes = delta;
    }
    return DMIC_OK;
}
