#include <stdint.h>
#include <stdio.h>
#include <string.h>

extern unsigned run_blob(int pct, unsigned char mode, unsigned char ctl,
                         unsigned char *out, unsigned char *out_ctl,
                         uint64_t *saved_check);

static unsigned expected_v3(int pct) {
    if (pct < 5) pct = 5;
    if (pct > 100) pct = 100;
    return (unsigned)(61 + (((pct - 5) * 4034 + 47) / 95));
}

static uint32_t read_u32(const unsigned char *p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}

int main(void) {
    const unsigned char modes[] = {0x00, 0x01, 0x02, 0x03, 0x06, 0x80, 0x82, 0xFD, 0xFE, 0xFF};
    const unsigned char ctls[]  = {0x00, 0x01, 0x55, 0xFE, 0xFF};
    int fails = 0, checks = 0;
    unsigned prev_v = 0;

    for (size_t mi = 0; mi < sizeof(modes); mi++) {
        for (size_t ci = 0; ci < sizeof(ctls); ci++) {
            unsigned char mode = modes[mi];
            unsigned char ctl  = ctls[ci];
            int need_mode = ((mode & 0x03u) != 0x02u);

            for (int p = 0; p <= 120; p++) {
                unsigned char out[48];
                unsigned char out_ctl = 0xAA;
                uint64_t saved[5] = {0};
                memset(out, 0x55, sizeof(out));

                unsigned cnt = run_blob(p, mode, ctl, out, &out_ctl, saved);
                checks++;

                unsigned exp_cnt = need_mode ? 3u : 2u;
                unsigned exp_v   = expected_v3(p);

                if (cnt != exp_cnt) {
                    fprintf(stderr, "FAIL cnt: p=%d mode=0x%02x ctl=0x%02x got=%u exp=%u\n",
                            p, mode, ctl, cnt, exp_cnt);
                    fails++;
                    continue;
                }
                if (out_ctl != ctl) {
                    fprintf(stderr, "FAIL ctl: p=%d mode=0x%02x ctl=0x%02x got=0x%02x\n",
                            p, mode, ctl, out_ctl);
                    fails++;
                }
                if (saved[0] != 0x1122334455667788ULL ||
                    saved[1] != (uint64_t)(uint32_t)p ||
                    saved[2] != 0x2233445566778899ULL ||
                    saved[3] != 0x33445566778899aaULL ||
                    saved[4] != 0x445566778899aabbULL) {
                    fprintf(stderr, "FAIL clobber: p=%d saved=%llx %llx %llx %llx %llx\n",
                            p, saved[0], saved[1], saved[2], saved[3], saved[4]);
                    fails++;
                }

                size_t idx = 0;
                if (need_mode) {
                    unsigned char exp_mode = (unsigned char)((mode & 0xFCu) | 0x02u);
                    if (read_u32(&out[0]) != 0x721u || out[4] != exp_mode) {
                        fprintf(stderr, "FAIL 0x721: p=%d mode=0x%02x got={0x%x,0x%02x} exp={0x721,0x%02x}\n",
                                p, mode, read_u32(&out[0]), out[4], exp_mode);
                        fails++;
                    }
                    idx = 8;
                }

                if (read_u32(&out[idx]) != 0x722u || out[idx + 4] != (unsigned char)(exp_v >> 8) ||
                    read_u32(&out[idx + 8]) != 0x723u || out[idx + 12] != (unsigned char)(exp_v & 0xFFu)) {
                    fprintf(stderr, "FAIL 0x722/0x723: p=%d mode=0x%02x V=%u(0x%04x) got={0x%x,0x%02x},{0x%x,0x%02x}\n",
                            p, mode, exp_v, exp_v,
                            read_u32(&out[idx]), out[idx + 4],
                            read_u32(&out[idx + 8]), out[idx + 12]);
                    fails++;
                }

                /* Ensure no writes beyond cnt entries (guard remains 0xCC). */
                for (size_t b = cnt * 8; b < sizeof(out); b++) {
                    if (out[b] != 0xCCu) {
                        fprintf(stderr, "FAIL overrun: p=%d mode=0x%02x byte[%zu]=0x%02x\n",
                                p, mode, b, out[b]);
                        fails++;
                        break;
                    }
                }

                if (exp_v > 0x0FFFu) {
                    fprintf(stderr, "FAIL overflow 12-bit: p=%d V=%u\n", p, exp_v);
                    fails++;
                }

                /* Verify strict monotonicity for p in [5, 100] on first mode/ctl pair. */
                if (mi == 0 && ci == 0) {
                    if (p == 5 && exp_v != 61u) {
                        fprintf(stderr, "FAIL min: V[5]=%u != 61\n", exp_v);
                        fails++;
                    }
                    if (p == 53 && exp_v != 2099u) {
                        fprintf(stderr, "FAIL mid: V[53]=%u != 2099\n", exp_v);
                        fails++;
                    }
                    if (p == 100 && exp_v != 4095u) {
                        fprintf(stderr, "FAIL max: V[100]=%u != 4095\n", exp_v);
                        fails++;
                    }
                    if (p > 5 && p <= 100 && exp_v <= prev_v) {
                        fprintf(stderr, "FAIL non-monotonic: p=%d V=%u <= prev=%u\n", p, exp_v, prev_v);
                        fails++;
                    }
                    if (p >= 5 && p <= 100) prev_v = exp_v;
                }
            }
        }
    }

    /* Also test negative percent (unsigned wrap guard: cast to uint32_t). */
    /* Note: applyFire produces 5..100; negative int = huge uint32_t -> upper clamp to 100. */
    {
        unsigned char out[48], out_ctl = 0;
        uint64_t saved[5] = {0};
        unsigned cnt = run_blob(-1, 0x02, 0x01, out, &out_ctl, saved);
        checks++;
        if (cnt != 2 || read_u32(&out[0]) != 0x722u || out[4] != 0x0F ||
            read_u32(&out[8]) != 0x723u || out[12] != 0xFF) {
            fprintf(stderr, "FAIL neg pct: got cnt=%u {0x%x,0x%02x},{0x%x,0x%02x}\n",
                    cnt, read_u32(&out[0]), out[4], read_u32(&out[8]), out[12]);
            fails++;
        }
    }

    /* Summary samples */
    const int samples[] = {0, 4, 5, 10, 25, 28, 50, 52, 53, 75, 76, 99, 100, 105};
    for (size_t i = 0; i < sizeof(samples) / sizeof(samples[0]); i++) {
        int p = samples[i];
        unsigned v = expected_v3(p);
        printf("  p=%3d -> V=%4u (0x%04x, %5.2f%% of 4096, 0x722=0x%02x 0x723=0x%02x)\n",
               p, v, v, v * 100.0 / 4096.0, v >> 8, v & 0xFF);
    }
    printf("checks=%d fails=%d\n", checks, fails);
    return fails ? 1 : 0;
}
