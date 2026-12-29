#ifndef DMIC_PCM_H
#define DMIC_PCM_H

#include "dmic_types.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Returns bytes per single sample (NOT per frame). Returns 0 for unknown format. */
size_t dmic_sample_fmt_bytes(dmic_sample_fmt_t fmt);

/*
 * Computes frame size = sample_bytes * channels with overflow protection.
 */
dmic_status_t dmic_pcm_frame_bytes(dmic_sample_fmt_t fmt,
                                   uint32_t channels,
                                   size_t *out_frame_bytes);

/*
 * Converts interleaved PCM samples from `src_fmt` to `dst_fmt` (same channel count).
 * Supports S16_LE, S24_3LE, S24_4LE_LSB, S24_4LE_MSB, S32_LE, and F32_LE.
 *
 * Kernel-safety note:
 *   - Integer <-> integer paths use pure 32/64-bit integer math (no FP/SSE).
 *   - F32_LE conversions are intended for CoreAudio IOAudioEngine::convertInputSamples
 *     or user-space AudioServerPlugIn HAL bridges where floating-point is permitted.
 */
dmic_status_t dmic_pcm_convert(const uint8_t *src,
                               size_t src_bytes,
                               dmic_sample_fmt_t src_fmt,
                               uint8_t *dst,
                               size_t dst_bytes,
                               dmic_sample_fmt_t dst_fmt,
                               uint32_t channels,
                               size_t frame_count,
                               size_t *out_dst_bytes);

/*
 * Channel remap / upmix / downmix in S32_LE intermediate space using a caller map.
 * Each output channel `o` reads from `src_ch_map[o]` (or outputs 0 if < 0).
 */
dmic_status_t dmic_pcm_remap_s32(const int32_t *src,
                                 size_t src_frames,
                                 uint32_t src_channels,
                                 int32_t *dst,
                                 size_t dst_frames,
                                 uint32_t dst_channels,
                                 const int32_t *src_ch_map);

/* Integer-only diagnostics (peak abs normalized to 0..UINT32_MAX full-scale, DC sum). */
typedef struct dmic_pcm_stats_i32 {
    size_t sample_count;
    uint32_t peak_abs;
    uint64_t energy_sum_q20; /* Sum of ((|sample|>>16)^2 >> 10) for integer RMS */
    bool clipped;
} dmic_pcm_stats_i32_t;

dmic_status_t dmic_pcm_measure_i32(const uint8_t *src,
                                   size_t src_bytes,
                                   dmic_sample_fmt_t fmt,
                                   size_t sample_count,
                                   dmic_pcm_stats_i32_t *out_stats);

#ifdef __cplusplus
}
#endif

#endif /* DMIC_PCM_H */
