#include "dmic_types.h"

#include <string.h>

const char *dmic_status_str(dmic_status_t st) {
    switch (st) {
        case DMIC_OK:              return "OK";
        case DMIC_ERR_INVALID_ARG: return "INVALID_ARG";
        case DMIC_ERR_BOUNDS:      return "BOUNDS";
        case DMIC_ERR_BAD_MAGIC:   return "BAD_MAGIC";
        case DMIC_ERR_UNSUPPORTED: return "UNSUPPORTED";
        case DMIC_ERR_OVERFLOW:    return "OVERFLOW";
        case DMIC_ERR_ALIGNMENT:   return "ALIGNMENT";
        case DMIC_ERR_NO_SPACE:    return "NO_SPACE";
        case DMIC_ERR_NO_DATA:     return "NO_DATA";
        case DMIC_ERR_CORRUPT:     return "CORRUPT";
        case DMIC_ERR_IO:          return "IO";
        case DMIC_ERR_NOT_READY:   return "NOT_READY";
        case DMIC_ERR_NOT_FOUND:   return "NOT_FOUND";
        case DMIC_ERR_HARDWARE:    return "HARDWARE";
        default:                   return "UNKNOWN";
    }
}

static int hex_val(char c) {
    if (c >= '0' && c <= '9') {
        return c - '0';
    }
    if (c >= 'a' && c <= 'f') {
        return 10 + (c - 'a');
    }
    if (c >= 'A' && c <= 'F') {
        return 10 + (c - 'A');
    }
    return -1;
}

static bool parse_hex_byte(const char *s, uint8_t *out) {
    int hi = hex_val(s[0]);
    int lo = hex_val(s[1]);
    if (hi < 0 || lo < 0) {
        return false;
    }
    *out = (uint8_t)((hi << 4) | lo);
    return true;
}

/*
 * Parses "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx" (optionally wrapped in {..})
 * into Intel/Windows GUID little-endian byte order:
 *   Data1 (uint32 LE), Data2 (uint16 LE), Data3 (uint16 LE), Data4 (8 raw bytes).
 */
dmic_status_t dmic_uuid_parse(const char *str, dmic_uuid_t *out) {
    uint8_t raw[16];
    const char *p;
    size_t len;
    size_t idx = 0;

    if (str == NULL || out == NULL) {
        return DMIC_ERR_INVALID_ARG;
    }

    p = str;
    len = strlen(p);
    if (len == 38U && p[0] == '{' && p[37] == '}') {
        p++;
        len = 36U;
    }
    if (len != 36U) {
        return DMIC_ERR_INVALID_ARG;
    }
    if (p[8] != '-' || p[13] != '-' || p[18] != '-' || p[23] != '-') {
        return DMIC_ERR_INVALID_ARG;
    }

    for (size_t i = 0; i < 36U; ) {
        if (p[i] == '-') {
            i++;
            continue;
        }
        if (idx >= 16U || !parse_hex_byte(p + i, &raw[idx])) {
            return DMIC_ERR_INVALID_ARG;
        }
        idx++;
        i += 2U;
    }

    /* Convert big-endian textual Data1/Data2/Data3 to LE wire order. */
    out->b[0] = raw[3];
    out->b[1] = raw[2];
    out->b[2] = raw[1];
    out->b[3] = raw[0];
    out->b[4] = raw[5];
    out->b[5] = raw[4];
    out->b[6] = raw[7];
    out->b[7] = raw[6];
    memcpy(&out->b[8], &raw[8], 8U);
    return DMIC_OK;
}

dmic_status_t dmic_uuid_format(const dmic_uuid_t *uuid, char *out, size_t out_size) {
    static const char hex[] = "0123456789abcdef";
    uint8_t be[16];
    size_t pos = 0;

    if (uuid == NULL || out == NULL || out_size < 37U) {
        return DMIC_ERR_INVALID_ARG;
    }

    be[0] = uuid->b[3];
    be[1] = uuid->b[2];
    be[2] = uuid->b[1];
    be[3] = uuid->b[0];
    be[4] = uuid->b[5];
    be[5] = uuid->b[4];
    be[6] = uuid->b[7];
    be[7] = uuid->b[6];
    memcpy(&be[8], &uuid->b[8], 8U);

    for (size_t i = 0; i < 16U; i++) {
        if (i == 4U || i == 6U || i == 8U || i == 10U) {
            out[pos++] = '-';
        }
        out[pos++] = hex[(be[i] >> 4) & 0x0FU];
        out[pos++] = hex[be[i] & 0x0FU];
    }
    out[pos] = '\0';
    return DMIC_OK;
}

bool dmic_uuid_equal(const dmic_uuid_t *a, const dmic_uuid_t *b) {
    if (a == NULL || b == NULL) {
        return false;
    }
    return memcmp(a->b, b->b, 16U) == 0;
}
