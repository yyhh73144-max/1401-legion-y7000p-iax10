#include "dmic_ringbuf.h"

#include <string.h>

dmic_status_t dmic_ringbuf_init(dmic_ringbuf_t *rb, uint8_t *storage, size_t capacity_bytes) {
    if (rb == NULL || storage == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (capacity_bytes < 2U || !DMIC_IS_POW2(capacity_bytes)) {
        return DMIC_ERR_ALIGNMENT;
    }

    rb->storage = storage;
    rb->capacity = capacity_bytes;
    rb->mask = capacity_bytes - 1U;
    atomic_init(&rb->write_pos, 0U);
    atomic_init(&rb->read_pos, 0U);
    atomic_init(&rb->overruns, 0ULL);
    atomic_init(&rb->underruns, 0ULL);
    atomic_init(&rb->bytes_written, 0ULL);
    atomic_init(&rb->bytes_read, 0ULL);
    return DMIC_OK;
}

void dmic_ringbuf_reset(dmic_ringbuf_t *rb) {
    if (rb == NULL) {
        return;
    }
    atomic_store_explicit(&rb->write_pos, 0U, memory_order_release);
    atomic_store_explicit(&rb->read_pos, 0U, memory_order_release);
    atomic_store_explicit(&rb->overruns, 0ULL, memory_order_relaxed);
    atomic_store_explicit(&rb->underruns, 0ULL, memory_order_relaxed);
    atomic_store_explicit(&rb->bytes_written, 0ULL, memory_order_relaxed);
    atomic_store_explicit(&rb->bytes_read, 0ULL, memory_order_relaxed);
}

size_t dmic_ringbuf_readable(const dmic_ringbuf_t *rb) {
    size_t w;
    size_t r;
    if (rb == NULL || rb->storage == NULL) {
        return 0U;
    }
    w = atomic_load_explicit(&rb->write_pos, memory_order_acquire);
    r = atomic_load_explicit(&rb->read_pos, memory_order_acquire);
    return w - r;
}

size_t dmic_ringbuf_writable(const dmic_ringbuf_t *rb) {
    size_t used;
    if (rb == NULL || rb->storage == NULL) {
        return 0U;
    }
    used = dmic_ringbuf_readable(rb);
    return (used <= rb->capacity) ? (rb->capacity - used) : 0U;
}

dmic_status_t dmic_ringbuf_write(dmic_ringbuf_t *rb,
                                 const uint8_t *data,
                                 size_t len,
                                 bool allow_partial,
                                 size_t *out_written) {
    size_t w;
    size_t r;
    size_t used;
    size_t avail;
    size_t to_write;
    size_t idx;
    size_t first;

    if (out_written != NULL) {
        *out_written = 0U;
    }
    if (rb == NULL || rb->storage == NULL || (data == NULL && len > 0U)) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (len == 0U) {
        return DMIC_OK;
    }

    w = atomic_load_explicit(&rb->write_pos, memory_order_relaxed);
    r = atomic_load_explicit(&rb->read_pos, memory_order_acquire);
    used = w - r;
    avail = (used <= rb->capacity) ? (rb->capacity - used) : 0U;

    if (avail < len) {
        atomic_fetch_add_explicit(&rb->overruns, 1ULL, memory_order_relaxed);
        if (!allow_partial) {
            return DMIC_ERR_NO_SPACE;
        }
        to_write = avail;
        if (to_write == 0U) {
            return DMIC_ERR_NO_SPACE;
        }
    } else {
        to_write = len;
    }

    idx = w & rb->mask;
    first = DMIC_MIN(to_write, rb->capacity - idx);
    memcpy(rb->storage + idx, data, first);
    if (to_write > first) {
        memcpy(rb->storage, data + first, to_write - first);
    }

    atomic_store_explicit(&rb->write_pos, w + to_write, memory_order_release);
    atomic_fetch_add_explicit(&rb->bytes_written, (uint64_t)to_write, memory_order_relaxed);
    if (out_written != NULL) {
        *out_written = to_write;
    }
    return DMIC_OK;
}

dmic_status_t dmic_ringbuf_peek(const dmic_ringbuf_t *rb,
                                uint8_t *out,
                                size_t len,
                                size_t *out_peeked) {
    size_t r;
    size_t w;
    size_t avail;
    size_t to_read;
    size_t idx;
    size_t first;

    if (out_peeked != NULL) {
        *out_peeked = 0U;
    }
    if (rb == NULL || rb->storage == NULL || (out == NULL && len > 0U)) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (len == 0U) {
        return DMIC_OK;
    }

    r = atomic_load_explicit(&rb->read_pos, memory_order_relaxed);
    w = atomic_load_explicit(&rb->write_pos, memory_order_acquire);
    avail = w - r;
    to_read = DMIC_MIN(len, avail);
    if (to_read == 0U) {
        return DMIC_ERR_NO_DATA;
    }

    idx = r & rb->mask;
    first = DMIC_MIN(to_read, rb->capacity - idx);
    memcpy(out, rb->storage + idx, first);
    if (to_read > first) {
        memcpy(out + first, rb->storage, to_read - first);
    }
    if (out_peeked != NULL) {
        *out_peeked = to_read;
    }
    return DMIC_OK;
}

dmic_status_t dmic_ringbuf_read(dmic_ringbuf_t *rb,
                                uint8_t *out,
                                size_t len,
                                bool allow_partial,
                                size_t *out_read) {
    size_t r;
    size_t w;
    size_t avail;
    size_t to_read;
    size_t idx;
    size_t first;

    if (out_read != NULL) {
        *out_read = 0U;
    }
    if (rb == NULL || rb->storage == NULL || (out == NULL && len > 0U)) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (len == 0U) {
        return DMIC_OK;
    }

    r = atomic_load_explicit(&rb->read_pos, memory_order_relaxed);
    w = atomic_load_explicit(&rb->write_pos, memory_order_acquire);
    avail = w - r;

    if (avail < len) {
        atomic_fetch_add_explicit(&rb->underruns, 1ULL, memory_order_relaxed);
        if (!allow_partial) {
            return DMIC_ERR_NO_DATA;
        }
        to_read = avail;
        if (to_read == 0U) {
            return DMIC_ERR_NO_DATA;
        }
    } else {
        to_read = len;
    }

    idx = r & rb->mask;
    first = DMIC_MIN(to_read, rb->capacity - idx);
    memcpy(out, rb->storage + idx, first);
    if (to_read > first) {
        memcpy(out + first, rb->storage, to_read - first);
    }

    atomic_store_explicit(&rb->read_pos, r + to_read, memory_order_release);
    atomic_fetch_add_explicit(&rb->bytes_read, (uint64_t)to_read, memory_order_relaxed);
    if (out_read != NULL) {
        *out_read = to_read;
    }
    return DMIC_OK;
}

dmic_status_t dmic_ringbuf_skip(dmic_ringbuf_t *rb, size_t len, size_t *out_skipped) {
    size_t r;
    size_t w;
    size_t avail;
    size_t to_skip;

    if (out_skipped != NULL) {
        *out_skipped = 0U;
    }
    if (rb == NULL || rb->storage == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (len == 0U) {
        return DMIC_OK;
    }

    r = atomic_load_explicit(&rb->read_pos, memory_order_relaxed);
    w = atomic_load_explicit(&rb->write_pos, memory_order_acquire);
    avail = w - r;
    to_skip = DMIC_MIN(len, avail);
    if (to_skip == 0U) {
        return DMIC_ERR_NO_DATA;
    }

    atomic_store_explicit(&rb->read_pos, r + to_skip, memory_order_release);
    atomic_fetch_add_explicit(&rb->bytes_read, (uint64_t)to_skip, memory_order_relaxed);
    if (out_skipped != NULL) {
        *out_skipped = to_skip;
    }
    return DMIC_OK;
}

dmic_status_t dmic_ringbuf_write_frames(dmic_ringbuf_t *rb,
                                        const uint8_t *data,
                                        size_t frame_count,
                                        size_t frame_bytes,
                                        bool allow_partial,
                                        size_t *out_frames) {
    size_t req_bytes;
    size_t written = 0U;
    dmic_status_t st;

    if (out_frames != NULL) {
        *out_frames = 0U;
    }
    if (rb == NULL || frame_bytes == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_mul_size_overflow(frame_count, frame_bytes, &req_bytes)) {
        return DMIC_ERR_OVERFLOW;
    }

    if (allow_partial) {
        size_t avail_frames = dmic_ringbuf_writable(rb) / frame_bytes;
        size_t frames_to_write = DMIC_MIN(frame_count, avail_frames);
        if (frames_to_write == 0U && frame_count > 0U) {
            atomic_fetch_add_explicit(&rb->overruns, 1ULL, memory_order_relaxed);
            return DMIC_ERR_NO_SPACE;
        }
        if (frames_to_write < frame_count) {
            atomic_fetch_add_explicit(&rb->overruns, 1ULL, memory_order_relaxed);
        }
        req_bytes = frames_to_write * frame_bytes;
    }

    st = dmic_ringbuf_write(rb, data, req_bytes, false, &written);
    if (st == DMIC_OK && out_frames != NULL) {
        *out_frames = written / frame_bytes;
    }
    return st;
}

dmic_status_t dmic_ringbuf_read_frames(dmic_ringbuf_t *rb,
                                       uint8_t *out,
                                       size_t frame_count,
                                       size_t frame_bytes,
                                       bool allow_partial,
                                       size_t *out_frames) {
    size_t req_bytes;
    size_t read_bytes = 0U;
    dmic_status_t st;

    if (out_frames != NULL) {
        *out_frames = 0U;
    }
    if (rb == NULL || frame_bytes == 0U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (dmic_mul_size_overflow(frame_count, frame_bytes, &req_bytes)) {
        return DMIC_ERR_OVERFLOW;
    }

    if (allow_partial) {
        size_t avail_frames = dmic_ringbuf_readable(rb) / frame_bytes;
        size_t frames_to_read = DMIC_MIN(frame_count, avail_frames);
        if (frames_to_read == 0U && frame_count > 0U) {
            atomic_fetch_add_explicit(&rb->underruns, 1ULL, memory_order_relaxed);
            return DMIC_ERR_NO_DATA;
        }
        if (frames_to_read < frame_count) {
            atomic_fetch_add_explicit(&rb->underruns, 1ULL, memory_order_relaxed);
        }
        req_bytes = frames_to_read * frame_bytes;
    }

    st = dmic_ringbuf_read(rb, out, req_bytes, false, &read_bytes);
    if (st == DMIC_OK && out_frames != NULL) {
        *out_frames = read_bytes / frame_bytes;
    }
    return st;
}
