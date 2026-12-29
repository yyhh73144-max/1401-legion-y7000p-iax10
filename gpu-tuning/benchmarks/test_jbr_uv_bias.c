#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include "nvmtl_jbr_uv_bias.h"

static void dump_check(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); return; }
    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
    uint32_t *buf = malloc((size_t)sz);
    fread(buf, 1, (size_t)sz, f); fclose(f);
    size_t nw = (size_t)sz / 4, outw = 0;
    char matched[32] = "";
    uint32_t *out = nvmtl_jbr_bias_mask_uv(buf, nw, &outw, matched, sizeof matched);
    if (!out) {
        printf("SKIP %s (%zu B)\n", path, (size_t)sz);
        free(buf); return;
    }
    printf("REWRITTEN %s -> matched=%s words %zu->%zu bound %u->%u\n",
           path, matched, nw, outw, buf[3], out[3]);
    /* Verify every instruction walk and bounds */
    size_t i = 5, fadds = 0, samples = 0, eps_cnt = 0, comp_cnt = 0;
    while (i < outw) {
        uint32_t wc = out[i] >> 16, op = out[i] & 0xffffu;
        if (!wc || i + wc > outw) { printf("  ERROR malformed at %zu\n", i); exit(1); }
        if (op == JUB_OpConstant && wc == 4 && out[i+3] == JUB_EPS_F32_BITS) eps_cnt++;
        if (op == JUB_OpConstantComposite && wc == 5 && out[i+3] == out[i+4]) comp_cnt++;
        if (op == JUB_OpFAdd && wc == 5) {
            fadds++;
            printf("  OpFAdd t=%u res=%u a=%u b=%u\n", out[i+1], out[i+2], out[i+3], out[i+4]);
        }
        if (op == JUB_OpImageSampleImplicitLod) {
            samples++;
            printf("  OpImageSampleImplicitLod res=%u img=%u coord=%u\n", out[i+2], out[i+3], out[i+4]);
        }
        i += wc;
    }
    if (i != outw || eps_cnt != 1 || comp_cnt < 1 || fadds < 1) {
        printf("  ERROR unexpected counts i=%zu/%zu eps=%zu comp=%zu fadds=%zu\n", i, outw, eps_cnt, comp_cnt, fadds);
        exit(1);
    }
    /* Ensure idempotence: rewriting twice shouldn't trigger again because coord comes from OpFAdd, not OpLoad! */
    size_t outw2 = 0;
    uint32_t *out2 = nvmtl_jbr_bias_mask_uv(out, outw, &outw2, matched, sizeof matched);
    if (out2) { printf("  ERROR NOT IDEMPOTENT!\n"); free(out2); exit(1); }
    printf("  OK idempotent, samples=%zu, fadds=%zu\n", samples, fadds);
    free(out); free(buf);
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) dump_check(argv[i]);
    return 0;
}
