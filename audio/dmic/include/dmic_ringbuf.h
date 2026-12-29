#ifndef DMIC_RINGBUF_H
#define DMIC_RINGBUF_H

#include "dmic_types.h"

#include <stdatomic.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Bounded, lock-free Single-Producer Single-Consumer (SPSC) byte ring buffer.
 * Designed for DMA/ISR producer -> CoreAudio IOAudioEngine/HAL consumer.
 *
 * Requirements:
 *   - Caller owns backing memory `storage` of `capacity_bytes` (must be power of two >= 2).
 *   - Zero heap allocations.
 *   - Strictly one producer thread/context and one consumer thread/context.
 *   - Uses acquire/release memory ordering on free-running size_t head/tail indices.
 */
typedef struct dmic_ringbuf {
    uint8_t *storage;
    size_t capacity;      /* Power of two */
    size_t mask;          /* capacity - 1 */
    _Atomic size_t write_pos;
    _Atomic size_t read_pos;
    _Atomic uint64_t overruns;
    _Atomic uint64_t underruns;
    _Atomic uint64_t bytes_written;
    _Atomic uint64_t bytes_read;
} dmic_ringbuf_t;

dmic_status_t dmic_ringbuf_init(dmic_ringbuf_t *rb, uint8_t *storage, size_t capacity_bytes);
void dmic_ringbuf_reset(dmic_ringbuf_t *rb);

size_t dmic_ringbuf_readable(const dmic_ringbuf_t *rb);
size_t dmic_ringbuf_writable(const dmic_ringbuf_t *rb);

/*
 * Producer: writes up to `len` bytes.
 * If `allow_partial` is false and free space < len, writes 0 bytes, increments
 * `overruns`, and returns DMIC_ERR_NO_SPACE (keeps frames intact).
 */
dmic_status_t dmic_ringbuf_write(dmic_ringbuf_t *rb,
                                 const uint8_t *data,
                                 size_t len,
                                 bool allow_partial,
                                 size_t *out_written);

/*
 * Consumer: reads up to `len` bytes into `out`.
 * If `allow_partial` is false and available bytes < len, reads 0 bytes, increments
 * `underruns`, and returns DMIC_ERR_NO_DATA.
 */
dmic_status_t dmic_ringbuf_read(dmic_ringbuf_t *rb,
                                uint8_t *out,
                                size_t len,
                                bool allow_partial,
                                size_t *out_read);

/* Consumer: inspect bytes without advancing read_pos. */
dmic_status_t dmic_ringbuf_peek(const dmic_ringbuf_t *rb,
                                uint8_t *out,
                                size_t len,
                                size_t *out_peeked);

/* Consumer: advance read_pos by `len` bytes (up to readable if partial). */
dmic_status_t dmic_ringbuf_skip(dmic_ringbuf_t *rb, size_t len, size_t *out_skipped);

/*
 * Producer convenience: write whole frames only (never splits a PCM frame).
 */
dmic_status_t dmic_ringbuf_write_frames(dmic_ringbuf_t *rb,
                                        const uint8_t *data,
                                        size_t frame_count,
                                        size_t frame_bytes,
                                        bool allow_partial,
                                        size_t *out_frames);

/*
 * Consumer convenience: read whole frames only.
 */
dmic_status_t dmic_ringbuf_read_frames(dmic_ringbuf_t *rb,
                                       uint8_t *out,
                                       size_t frame_count,
                                       size_t frame_bytes,
                                       bool allow_partial,
                                       size_t *out_frames);

#ifdef __cplusplus
}
#endif

#endif /* DMIC_RINGBUF_H */
