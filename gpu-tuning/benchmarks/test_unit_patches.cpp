#include <cassert>
#include <cstdint>
#include <cstdio>
#include "work/NVRMFB/nvrm_edp_backlight.h"
#include "work/NVRMFB/fb/nvrm-allocation-table.h"

static unsigned blob_v3_ref(unsigned percent) {
    unsigned p = percent;
    if (p < 5u) p = 5u;
    if (p > 100u) p = 100u;
    uint64_t num = (uint64_t)(p - 5u) * 4034ull + 47ull;
    return (unsigned)((num * 0x2b1da47ull) >> 32) + 61u;
}

int main() {
    // 1. Exhaustive 12-bit CSOT 0e77:1659 brightness v3 parity (0..105)
    for (unsigned p = 0; p <= 105; p++) {
        unsigned got = edpBacklightLevel(p, true, true);
        unsigned ref = blob_v3_ref(p);
        assert(got == ref);
        assert(got >= 61u && got <= 4095u);
        EdpBacklightCaps c = edpBacklightCaps(0x9b, 0xa7);
        assert(c.auxSet && c.twoBytes && !c.twelveBit);
        c.twelveBit = true;
        EdpWrite w[5];
        unsigned n = edpBacklightPlan(c, 0x02, 0x01, p, w);
        assert(n == 2);
        assert(w[0].addr == 0x722 && w[0].value == (unsigned char)(ref >> 8));
        assert(w[1].addr == 0x723 && w[1].value == (unsigned char)(ref & 0xff));
    }
    // Check monotonicity & boundaries
    assert(edpBacklightLevel(0, true, true) == 61u);
    assert(edpBacklightLevel(5, true, true) == 61u);
    assert(edpBacklightLevel(100, true, true) == 4095u);
    assert(edpBacklightLevel(100, true, false) == 0xFFFFu);
    assert(edpBacklightLevel(100, false, false) == 0xFFu);

    // 2. NVRMAllocationTable highWater & unique cookie tests
    NVRMAllocationTable<int, 8> tab;
    int mem[10] = {};
    unsigned long long c[8];
    for (int i = 0; i < 8; i++) {
        c[i] = tab.insert(&mem[i], 4096ull * (unsigned)(i + 1));
        assert(c[i] == (unsigned long long)(i + 1));
    }
    assert(tab.insert(&mem[0], 4096) == 0);   // duplicate rejected
    assert(tab.insert(&mem[8], 4096) == 0);   // full rejected
    assert(tab.remove(&mem[7], c[7]));        // top slot shrinks highWater
    assert(tab.remove(&mem[6], c[6]));
    assert(tab.size(&mem[7], c[7]) == 0);
    unsigned long long c8 = tab.insert(&mem[7], 8192);
    assert(c8 == 9ull);                       // strictly monotonic cookie never repeats!
    assert(tab.size(&mem[7], c[7]) == 0);     // stale cookie rejected even at same pointer!
    assert(tab.size(&mem[7], c8) == 8192);    // new cookie accepted
    for (int i = 0; i < 6; i++) assert(tab.remove(&mem[i], c[i]));
    assert(tab.remove(&mem[7], c8));
    assert(tab.insert(&mem[9], 65536) == 10ull);

    printf("ALL UNIT TESTS PASSED: 12-bit brightness v3 (0..105 exact parity with blob_v3.S) + NVRMAllocationTable highWater/cookie invariants\n");
    return 0;
}
