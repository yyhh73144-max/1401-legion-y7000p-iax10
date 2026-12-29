#include "dmic_pcm.h"

#include <string.h>

size_t dmic_sample_fmt_bytes(dmic_sample_fmt_t fmt) {
    switch (fmt) {
        case DMIC_FMT_S16_LE:      return 2U;
        case DMIC_FMT_S24_3LE:     return 3U;
        case DMIC_FMT_S24_4LE_LSB: return 4U;
        case DMIC_FMT_S24_4LE_MSB: return 4U;
        case DMIC_FMT_S32_LE:      return 4U;
        case DMIC_FMT_F32_LE:      return 4U;
        default:                   return 0U;
    }
}

dmic_status_t dmic_pcm_frame_bytes(dmic_sample_fmt_t fmt,
                                   uint32_t channels,
                                   size_t *out_frame_bytes) {
    size_t sb = dmic_sample_fmt_bytes(fmt);
    if (out_frame_bytes == NULL || sb == 0U || channels == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_mul_size_overflow(sb, (size_t)channels, out_frame_bytes)) {
        return DMIC_ERR_OVERFLOW;
    }
    return DMIC_OK;
}

static int32_t sign_extend_24(uint32_t v) {
    v &= 0x00FFFFFFU;
    if ((v & 0x00800000U) != 0U) {
        v |= 0xFF000000U;
    }
    return (int32_t)v;
}

static float bits_to_f32(uint32_t bits) {
    float f;
    memcpy(&f, &bits, sizeof(f));
    return f;
}

static uint32_t f32_to_bits(float f) {
    uint32_t bits;
    memcpy(&bits, &f, sizeof(bits));
    return bits;
}

/* Decode any supported sample to signed 32-bit full-scale Q31 representation. */
static int32_t decode_to_s32(const uint8_t *p, dmic_sample_fmt_t fmt) {
    switch (fmt) {
        case DMIC_FMT_S16_LE: {
            int16_t s = (int16_t)dmic_read_le16(p);
            return (int32_t)((uint32_t)(int32_t)s << 16);
        }
        case DMIC_FMT_S24_3LE: {
            uint32_t raw = (uint32_t)p[0] |
                           ((uint32_t)p[1] << 8) |
                           ((uint32_t)p[2] << 16);
            return (int32_t)(raw << 8);
        }
        case DMIC_FMT_S24_4LE_LSB: {
            int32_t s24 = sign_extend_24(dmic_read_le32(p));
            return (int32_t)((uint32_t)s24 << 8);
        }
        case DMIC_FMT_S24_4LE_MSB: {
            uint32_t raw = dmic_read_le32(p) & 0xFFFFFF00U;
            return (int32_t)raw;
        }
        case DMIC_FMT_S32_LE:
            return (int32_t)dmic_read_le32(p);
        case DMIC_FMT_F32_LE: {
            float f = bits_to_f32(dmic_read_le32(p));
            double scaled;
            if (f != f) { /* NaN guard */
                return 0;
            }
            if (f >= 1.0f) {
                return INT32_MAX;
            }
            if (f <= -1.0f) {
                return INT32_MIN;
            }
            scaled = (double)f * 2147483648.0;
            if (scaled >= (double)INT32_MAX) {
                return INT32_MAX;
            }
            if (scaled <= (double)INT32_MIN) {
                return INT32_MIN;
            }
            return (int32_t)scaled;
        }
        default:
            return 0;
    }
}

static void encode_from_s32(uint8_t *p, int32_t s, dmic_sample_fmt_t fmt) {
    switch (fmt) {
        case DMIC_FMT_S16_LE: {
            /* Arithmetic shift right with round-half-up away from overflow. */
            int32_t v = s;
            if (v <= INT32_MAX - 0x8000) {
                v += 0x8000;
            }
            dmic_write_le16(p, (uint16_t)((uint32_t)v >> 16));
            break;
        }
        case DMIC_FMT_S24_3LE: {
            int32_t v = s;
            if (v <= INT32_MAX - 0x80) {
                v += 0x80;
            }
            uint32_t u = (uint32_t)v >> 8;
            p[0] = (uint8_t)(u & 0xFFU);
            p[1] = (uint8_t)((u >> 8) & 0xFFU);
            p[2] = (uint8_t)((u >> 16) & 0xFFU);
            break;
        }
        case DMIC_FMT_S24_4LE_LSB: {
            int32_t v = s;
            if (v <= INT32_MAX - 0x80) {
                v += 0x80;
            }
            /* Preserve sign in upper byte (0x00 or 0xFF) as 24-bit signed in 32-bit slot. */
            int32_t s24 = v >> 8;
            dmic_write_le32(p, (uint32_t)s24);
            break;
        }
        case DMIC_FMT_S24_4LE_MSB: {
            int32_t v = s;
            if (v <= INT32_MAX - 0x80) {
                v += 0x80;
            }
            dmic_write_le32(p, (uint32_t)v & 0xFFFFFF00U);
            break;
        }
        case DMIC_FMT_S32_LE:
            dmic_write_le32(p, (uint32_t)s);
            break;
        case DMIC_FMT_F32_LE: {
            float f = (float)((double)s / 2147483648.0);
            if (f > 1.0f) {
                f = 1.0f;
            } else if (f < -1.0f) {
                f = -1.0f;
            }
            dmic_write_le32(p, f32_to_bits(f));
            break;
        }
        default:
            break;
    }
}

dmic_status_t dmic_pcm_convert(const uint8_t *src,
                               size_t src_bytes,
                               dmic_sample_fmt_t src_fmt,
                               uint8_t *dst,
                               size_t dst_bytes,
                               dmic_sample_fmt_t dst_fmt,
                               uint32_t channels,
                               size_t frame_count,
                               size_t *out_dst_bytes) {
    size_t src_sb = dmic_sample_fmt_bytes(src_fmt);
    size_t dst_sb = dmic_sample_fmt_bytes(dst_fmt);
    size_t sample_count = 0U;
    size_t req_src = 0U;
    size_t req_dst = 0U;

    if (out_dst_bytes != NULL) {
        *out_dst_bytes = 0U;
    }
    if (src_sb == 0U || dst_sb == 0U || channels == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (frame_count == 0U) {
        return DMIC_OK;
    }
    if (src == NULL || dst == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_mul_size_overflow(frame_count, (size_t)channels, &sample_count) ||
        dmic_mul_size_overflow(sample_count, src_sb, &req_src) ||
        dmic_mul_size_overflow(sample_count, dst_sb, &req_dst)) {
        return DMIC_ERR_OVERFLOW;
    }
    if (req_src > src_bytes || req_dst > dst_bytes) {
        return DMIC_ERR_BOUNDS;
    }

    if (src_fmt == dst_fmt) {
        memmove(dst, src, req_dst);
    } else {
        for (size_t i = 0; i < sample_count; i++) {
            int32_t s = decode_to_s32(src + (i * src_sb), src_fmt);
            encode_from_s32(dst + (i * dst_sb), s, dst_fmt);
        }
    }

    if (out_dst_bytes != NULL) {
        *out_dst_bytes = req_dst;
    }
    return DMIC_OK;
}

dmic_status_t dmic_pcm_remap_s32(const int32_t *src,
                                 size_t src_frames,
                                 uint32_t src_channels,
                                 int32_t *dst,
                                 size_t dst_frames,
                                 uint32_t dst_channels,
                                 const int32_t *src_ch_map) {
    if (src == NULL || dst == NULL || src_ch_map == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (src_channels == 0U || dst_channels == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dst_frames < src_frames) {
        return DMIC_ERR_BOUNDS;
    }
    for (uint32_t o = 0; o < dst_channels; o++) {
        if (src_ch_map[o] >= (int32_t)src_channels) {
            return DMIC_ERR_BOUNDS;
        }
    }

    for (size_t f = 0; f < src_frames; f++) {
        const int32_t *in_frame = src + (f * (size_t)src_channels);
        int32_t *out_frame = dst + (f * (size_t)dst_channels);
        for (uint32_t o = 0; o < dst_channels; o++) {
            int32_t idx = src_ch_map[o];
            out_frame[o] = (idx >= 0) ? in_frame[(size_t)idx] : 0;
        }
    }
    return DMIC_OK;
}

dmic_status_t dmic_pcm_measure_i32(const uint8_t *src,
                                   size_t src_bytes,
                                   dmic_sample_fmt_t fmt,
                                   size_t sample_count,
                                   dmic_pcm_stats_i32_t *out_stats) {
    size_t sb = dmic_sample_fmt_bytes(fmt);
    size_t req_bytes = 0U;
    uint32_t peak = 0U;
    uint64_t energy = 0ULL;
    bool clipped = false;

    if (out_stats == NULL || sb == 0U || (src == NULL && sample_count > 0U)) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_mul_size_overflow(sample_count, sb, &req_bytes)) {
        return DMIC_ERR_OVERFLOW;
    }
    if (req_bytes > src_bytes) {
        return DMIC_ERR_BOUNDS;
    }

    for (size_t i = 0; i < sample_count; i++) {
        int32_t s = decode_to_s32(src + (i * sb), fmt);
        uint32_t mag = (s == INT32_MIN) ? 0x80000000U : (uint32_t)(s < 0 ? -s : s);
        uint64_t norm = (uint64_t)(mag >> 16); /* Q15 amplitude */
        if (mag > peak) {
            peak = mag;
        }
        if (mag >= 0x7FFF0000U) {
            clipped = true;
        }
        /* norm^2 is Q30; shift safely to avoid overflow across large buffers. */
        energy += (norm * norm) >> 10;
    }

    out_stats->sample_count = sample_count;
    out_stats->peak_abs = peak;
    out_stats->energy_sum_q20 = energy;
    out_stats->clipped = clipped;
    return DMIC_OK;
}
