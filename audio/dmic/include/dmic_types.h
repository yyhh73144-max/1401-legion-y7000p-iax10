#ifndef DMIC_TYPES_H
#define DMIC_TYPES_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
#define DMIC_STATIC_ASSERT(expr, msg) _Static_assert(expr, msg)
#elif defined(__cplusplus) && __cplusplus >= 201103L
#define DMIC_STATIC_ASSERT(expr, msg) static_assert(expr, msg)
#else
#define DMIC_STATIC_ASSERT(expr, msg) typedef char dmic_sa_##__LINE__[(expr) ? 1 : -1]
#endif

#define DMIC_ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define DMIC_ALIGN_UP(x, a) (((x) + ((a) - 1U)) & ~((a) - 1U))
#define DMIC_IS_POW2(x) ((x) != 0U && (((x) & ((x) - 1U)) == 0U))

#define DMIC_MIN(a, b) ((a) < (b) ? (a) : (b))
#define DMIC_MAX(a, b) ((a) > (b) ? (a) : (b))

/* Common status codes across the ACE/IPC4 DMIC prototype core. */
typedef enum dmic_status {
    DMIC_OK = 0,
    DMIC_ERR_INVALID_ARG = -1,
    DMIC_ERR_BOUNDS = -2,
    DMIC_ERR_BAD_MAGIC = -3,
    DMIC_ERR_UNSUPPORTED = -4,
    DMIC_ERR_OVERFLOW = -5,
    DMIC_ERR_ALIGNMENT = -6,
    DMIC_ERR_NO_SPACE = -7,
    DMIC_ERR_NO_DATA = -8,
    DMIC_ERR_CORRUPT = -9,
    DMIC_ERR_IO = -10,
    DMIC_ERR_NOT_READY = -11,
    DMIC_ERR_NOT_FOUND = -12,
    DMIC_ERR_HARDWARE = -13,
} dmic_status_t;

const char *dmic_status_str(dmic_status_t st);

/* 16-byte GUID/UUID stored in raw Intel/Windows little-endian wire order. */
typedef struct dmic_uuid {
    uint8_t b[16];
} dmic_uuid_t;

DMIC_STATIC_ASSERT(sizeof(dmic_uuid_t) == 16, "dmic_uuid_t must be 16 bytes");

/* Formats supported by the PCM bridge and DMA format descriptors. */
typedef enum dmic_sample_fmt {
    DMIC_FMT_S16_LE = 0,     /* Signed 16-bit PCM, 2 bytes/sample */
    DMIC_FMT_S24_3LE = 1,    /* Signed 24-bit packed PCM, 3 bytes/sample */
    DMIC_FMT_S24_4LE_LSB = 2,/* Signed 24-bit in low 24 bits of 32-bit container */
    DMIC_FMT_S24_4LE_MSB = 3,/* Signed 24-bit in high 24 bits of 32-bit container */
    DMIC_FMT_S32_LE = 4,     /* Signed 32-bit PCM, 4 bytes/sample */
    DMIC_FMT_F32_LE = 5,     /* IEEE-754 float32 [-1.0, 1.0], 4 bytes/sample */
} dmic_sample_fmt_t;

/* Canonical UUID parsing/formatting (standard 8-4-4-4-12 text <-> LE wire bytes). */
dmic_status_t dmic_uuid_parse(const char *str, dmic_uuid_t *out);
dmic_status_t dmic_uuid_format(const dmic_uuid_t *uuid, char *out, size_t out_size);
bool dmic_uuid_equal(const dmic_uuid_t *a, const dmic_uuid_t *b);

/* Overflow-safe integer arithmetic helpers (no UB on wraparound). */
static inline bool dmic_mul_size_overflow(size_t a, size_t b, size_t *out) {
    if (out == NULL) {
        return true;
    }
    if (a != 0U && b > SIZE_MAX / a) {
        return true;
    }
    *out = a * b;
    return false;
}

static inline bool dmic_add_size_overflow(size_t a, size_t b, size_t *out) {
    if (out == NULL) {
        return true;
    }
    if (b > SIZE_MAX - a) {
        return true;
    }
    *out = a + b;
    return false;
}

static inline bool dmic_add_u32_overflow(uint32_t a, uint32_t b, uint32_t *out) {
    if (out == NULL) {
        return true;
    }
    if (b > UINT32_MAX - a) {
        return true;
    }
    *out = a + b;
    return false;
}

static inline bool dmic_check_range(size_t total_len, size_t offset, size_t len) {
    if (offset > total_len) {
        return false;
    }
    return len <= (total_len - offset);
}

/* Endian-safe, alignment-independent little-endian load/store helpers. */
static inline uint16_t dmic_read_le16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static inline uint32_t dmic_read_le32(const uint8_t *p) {
    return (uint32_t)p[0] |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static inline uint64_t dmic_read_le64(const uint8_t *p) {
    return (uint64_t)dmic_read_le32(p) |
           ((uint64_t)dmic_read_le32(p + 4) << 32);
}

static inline void dmic_write_le16(uint8_t *p, uint16_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
}

static inline void dmic_write_le32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
    p[2] = (uint8_t)((v >> 16) & 0xFFU);
    p[3] = (uint8_t)((v >> 24) & 0xFFU);
}

static inline void dmic_write_le64(uint8_t *p, uint64_t v) {
    dmic_write_le32(p, (uint32_t)(v & 0xFFFFFFFFULL));
    dmic_write_le32(p + 4, (uint32_t)((v >> 32) & 0xFFFFFFFFULL));
}

#ifdef __cplusplus
}
#endif

#endif /* DMIC_TYPES_H */
