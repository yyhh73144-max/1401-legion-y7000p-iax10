#include "dmic_macos_adapter.h"

#include <string.h>

const char *dmic_state_str(dmic_state_t st) {
    switch (st) {
        case DMIC_STATE_UNINITIALIZED:   return "UNINITIALIZED";
        case DMIC_STATE_BAR4_MAPPED:     return "BAR4_MAPPED";
        case DMIC_STATE_DSP_RESET:       return "DSP_RESET";
        case DMIC_STATE_FW_LOADING:      return "FW_LOADING";
        case DMIC_STATE_FW_READY:        return "FW_READY";
        case DMIC_STATE_TOPOLOGY_READY:  return "TOPOLOGY_READY";
        case DMIC_STATE_STREAM_PREPARED: return "STREAM_PREPARED";
        case DMIC_STATE_RUNNING:         return "RUNNING";
        case DMIC_STATE_SUSPENDED:       return "SUSPENDED";
        case DMIC_STATE_ERROR:           return "ERROR";
        default:                         return "UNKNOWN";
    }
}

static dmic_status_t stub_map_bars(void *ctx, uint64_t *bar0_len, uint64_t *bar4_len) {
    (void)ctx;
    if (bar0_len != NULL) {
        *bar0_len = 0x4000ULL;    /* 16 KiB BAR0 (8086:7f50 ioreg) */
    }
    if (bar4_len != NULL) {
        *bar4_len = 0x200000ULL;  /* 2 MiB BAR4 (8086:7f50 ioreg) */
    }
    return DMIC_OK;
}

static void stub_unmap_bars(void *ctx) {
    (void)ctx;
}

static dmic_status_t stub_ok_only(void *ctx) {
    (void)ctx;
    return DMIC_OK;
}

static dmic_status_t stub_load_fw(void *ctx, const uint8_t *fw_data, size_t fw_size) {
    (void)ctx;
    return (fw_data != NULL && fw_size > 0U) ? DMIC_OK : DMIC_ERR_INVALID_ARG;
}

static dmic_status_t stub_prepare(void *ctx, const dmic_bdl_entry_t *bdl, size_t count) {
    (void)ctx;
    return (bdl != NULL && count >= DMIC_BDL_MIN_ENTRIES) ? DMIC_OK : DMIC_ERR_INVALID_ARG;
}

static dmic_status_t stub_read_pos(void *ctx, uint32_t *out_pos_bytes) {
    (void)ctx;
    if (out_pos_bytes != NULL) {
        *out_pos_bytes = 0U;
    }
    return DMIC_OK;
}

dmic_hw_ops_t dmic_stub_hw_ops(void) {
    dmic_hw_ops_t ops;
    memset(&ops, 0, sizeof(ops));
    ops.map_bars = stub_map_bars;
    ops.unmap_bars = stub_unmap_bars;
    ops.reset_dsp = stub_ok_only;
    ops.load_firmware = stub_load_fw;
    ops.apply_topology = stub_ok_only;
    ops.prepare_stream = stub_prepare;
    ops.start_stream = stub_ok_only;
    ops.stop_stream = stub_ok_only;
    ops.read_hw_pos = stub_read_pos;
    return ops;
}

static dmic_status_t fail_state(dmic_adapter_t *ad, dmic_status_t err) {
    ad->last_error = err;
    ad->state = DMIC_STATE_ERROR;
    return err;
}

dmic_status_t dmic_adapter_init(dmic_adapter_t *ad,
                                const dmic_hw_ops_t *ops,
                                const dmic_stream_desc_t *stream,
                                uint8_t *ring_storage,
                                size_t ring_capacity,
                                bool dry_run) {
    dmic_status_t st;
    size_t hw_fb = 0U;
    size_t host_fb = 0U;

    if (ad == NULL || ops == NULL || stream == NULL || ring_storage == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (stream->sample_rate == 0U || stream->channels == 0U ||
        stream->period_frames == 0U || stream->period_count < DMIC_BDL_MIN_ENTRIES) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_pcm_frame_bytes(stream->hw_fmt, stream->channels, &hw_fb) != DMIC_OK ||
        dmic_pcm_frame_bytes(stream->host_fmt, stream->channels, &host_fb) != DMIC_OK) {
        return DMIC_ERR_INVALID_ARG;
    }

    memset(ad, 0, sizeof(*ad));
    st = dmic_ringbuf_init(&ad->ringbuf, ring_storage, ring_capacity);
    if (st != DMIC_OK) {
        return st;
    }

    ad->ops = *ops;
    ad->stream = *stream;
    ad->dry_run = dry_run;
    ad->state = DMIC_STATE_UNINITIALIZED;
    ad->last_error = DMIC_OK;
    return DMIC_OK;
}

dmic_status_t dmic_adapter_map(dmic_adapter_t *ad) {
    dmic_status_t st;
    if (ad == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (ad->state != DMIC_STATE_UNINITIALIZED) {
        return DMIC_ERR_NOT_READY;
    }
    if (ad->ops.map_bars == NULL) {
        return fail_state(ad, DMIC_ERR_UNSUPPORTED);
    }
    st = ad->ops.map_bars(ad->ops.ctx, &ad->bar0_len, &ad->bar4_len);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    if (ad->bar4_len == 0ULL) {
        return fail_state(ad, DMIC_ERR_HARDWARE);
    }
    ad->state = DMIC_STATE_BAR4_MAPPED;
    return DMIC_OK;
}

dmic_status_t dmic_adapter_reset(dmic_adapter_t *ad) {
    dmic_status_t st;
    if (ad == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (ad->state != DMIC_STATE_BAR4_MAPPED && ad->state != DMIC_STATE_SUSPENDED) {
        return DMIC_ERR_NOT_READY;
    }
    if (ad->ops.reset_dsp == NULL) {
        return fail_state(ad, DMIC_ERR_UNSUPPORTED);
    }
    st = ad->ops.reset_dsp(ad->ops.ctx);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    ad->state = DMIC_STATE_DSP_RESET;
    return DMIC_OK;
}

dmic_status_t dmic_adapter_boot_fw(dmic_adapter_t *ad, const uint8_t *fw, size_t fw_size) {
    dmic_status_t st;
    if (ad == NULL || fw == NULL || fw_size == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (ad->state != DMIC_STATE_DSP_RESET) {
        return DMIC_ERR_NOT_READY;
    }
    if (ad->ops.load_firmware == NULL) {
        return fail_state(ad, DMIC_ERR_UNSUPPORTED);
    }
    ad->state = DMIC_STATE_FW_LOADING;
    st = ad->ops.load_firmware(ad->ops.ctx, fw, fw_size);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    ad->state = DMIC_STATE_FW_READY;
    return DMIC_OK;
}

dmic_status_t dmic_adapter_load_topology(dmic_adapter_t *ad) {
    dmic_status_t st;
    if (ad == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (ad->state != DMIC_STATE_FW_READY) {
        return DMIC_ERR_NOT_READY;
    }
    if (ad->ops.apply_topology == NULL) {
        return fail_state(ad, DMIC_ERR_UNSUPPORTED);
    }
    st = ad->ops.apply_topology(ad->ops.ctx);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    ad->state = DMIC_STATE_TOPOLOGY_READY;
    return DMIC_OK;
}

dmic_status_t dmic_adapter_prepare(dmic_adapter_t *ad, uint64_t dma_base_phys) {
    dmic_status_t st;
    size_t hw_fb = 0U;
    size_t period_bytes_sz = 0U;

    if (ad == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (ad->state != DMIC_STATE_TOPOLOGY_READY && ad->state != DMIC_STATE_STREAM_PREPARED) {
        return DMIC_ERR_NOT_READY;
    }
    if (ad->ops.prepare_stream == NULL) {
        return fail_state(ad, DMIC_ERR_UNSUPPORTED);
    }
    st = dmic_pcm_frame_bytes(ad->stream.hw_fmt, ad->stream.channels, &hw_fb);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    if (dmic_mul_size_overflow((size_t)ad->stream.period_frames, hw_fb, &period_bytes_sz) ||
        period_bytes_sz > UINT32_MAX || hw_fb > UINT32_MAX) {
        return fail_state(ad, DMIC_ERR_OVERFLOW);
    }

    st = dmic_bdl_build_cyclic(ad->bdl,
                               DMIC_BDL_MAX_ENTRIES,
                               dma_base_phys,
                               ad->stream.period_count,
                               (uint32_t)period_bytes_sz,
                               (uint32_t)hw_fb,
                               true,
                               &ad->dma_plan);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    st = dmic_dma_pos_init(&ad->pos, ad->dma_plan.total_bytes);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    dmic_ringbuf_reset(&ad->ringbuf);

    st = ad->ops.prepare_stream(ad->ops.ctx, ad->bdl, ad->dma_plan.entry_count);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    ad->state = DMIC_STATE_STREAM_PREPARED;
    return DMIC_OK;
}

dmic_status_t dmic_adapter_start(dmic_adapter_t *ad) {
    dmic_status_t st;
    if (ad == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (ad->state != DMIC_STATE_STREAM_PREPARED) {
        return DMIC_ERR_NOT_READY;
    }
    if (ad->ops.start_stream == NULL) {
        return fail_state(ad, DMIC_ERR_UNSUPPORTED);
    }
    st = ad->ops.start_stream(ad->ops.ctx);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    ad->state = DMIC_STATE_RUNNING;
    return DMIC_OK;
}

dmic_status_t dmic_adapter_stop(dmic_adapter_t *ad) {
    dmic_status_t st;
    if (ad == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (ad->state != DMIC_STATE_RUNNING) {
        return DMIC_ERR_NOT_READY;
    }
    if (ad->ops.stop_stream == NULL) {
        return fail_state(ad, DMIC_ERR_UNSUPPORTED);
    }
    st = ad->ops.stop_stream(ad->ops.ctx);
    if (st != DMIC_OK) {
        return fail_state(ad, st);
    }
    ad->state = DMIC_STATE_STREAM_PREPARED;
    return DMIC_OK;
}

void dmic_adapter_shutdown(dmic_adapter_t *ad) {
    if (ad == NULL) {
        return;
    }
    if (ad->state == DMIC_STATE_RUNNING && ad->ops.stop_stream != NULL) {
        (void)ad->ops.stop_stream(ad->ops.ctx);
    }
    if (ad->state >= DMIC_STATE_BAR4_MAPPED && ad->state != DMIC_STATE_UNINITIALIZED &&
        ad->ops.unmap_bars != NULL) {
        ad->ops.unmap_bars(ad->ops.ctx);
    }
    ad->bar0_len = 0ULL;
    ad->bar4_len = 0ULL;
    ad->state = DMIC_STATE_UNINITIALIZED;
    ad->last_error = DMIC_OK;
}

dmic_status_t dmic_adapter_pull_audio(dmic_adapter_t *ad,
                                      uint8_t *scratch_hw,
                                      size_t scratch_hw_bytes,
                                      uint8_t *out_host,
                                      size_t out_host_bytes,
                                      size_t frame_count,
                                      size_t *out_frames_delivered) {
    size_t hw_fb = 0U;
    size_t host_fb = 0U;
    size_t req_hw = 0U;
    size_t req_host = 0U;
    size_t got_frames = 0U;
    dmic_status_t st;

    if (out_frames_delivered != NULL) {
        *out_frames_delivered = 0U;
    }
    if (ad == NULL || scratch_hw == NULL || out_host == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (ad->state != DMIC_STATE_RUNNING) {
        return DMIC_ERR_NOT_READY;
    }
    if (frame_count == 0U) {
        return DMIC_OK;
    }

    st = dmic_pcm_frame_bytes(ad->stream.hw_fmt, ad->stream.channels, &hw_fb);
    if (st != DMIC_OK) {
        return st;
    }
    st = dmic_pcm_frame_bytes(ad->stream.host_fmt, ad->stream.channels, &host_fb);
    if (st != DMIC_OK) {
        return st;
    }
    if (dmic_mul_size_overflow(frame_count, hw_fb, &req_hw) ||
        dmic_mul_size_overflow(frame_count, host_fb, &req_host)) {
        return DMIC_ERR_OVERFLOW;
    }
    if (req_hw > scratch_hw_bytes || req_host > out_host_bytes) {
        return DMIC_ERR_BOUNDS;
    }

    st = dmic_ringbuf_read_frames(&ad->ringbuf, scratch_hw, frame_count, hw_fb, true, &got_frames);
    if (st == DMIC_ERR_NO_DATA) {
        /* Silence-fill entire host buffer on total underrun. */
        memset(out_host, 0, req_host);
        return DMIC_ERR_NO_DATA;
    }
    if (st != DMIC_OK) {
        return st;
    }

    st = dmic_pcm_convert(scratch_hw,
                          got_frames * hw_fb,
                          ad->stream.hw_fmt,
                          out_host,
                          got_frames * host_fb,
                          ad->stream.host_fmt,
                          ad->stream.channels,
                          got_frames,
                          NULL);
    if (st != DMIC_OK) {
        return st;
    }

    if (got_frames < frame_count) {
        size_t done_bytes = got_frames * host_fb;
        memset(out_host + done_bytes, 0, req_host - done_bytes);
    }
    if (out_frames_delivered != NULL) {
        *out_frames_delivered = got_frames;
    }
    return DMIC_OK;
}
