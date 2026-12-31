/*
 * Pure standby framebuffer helpers for MXDS=2 live external hot-plug (nvfbstandby=1).
 * Kept free of XNU headers so host unit tests can exercise the exact rules.
 */
#ifndef NVRMFB_STANDBY_H
#define NVRMFB_STANDBY_H

#include <stdint.h>

static const uint32_t kNvrmfbStandbyDefaultW = 1920u;
static const uint32_t kNvrmfbStandbyDefaultH = 1080u;
static const uint32_t kNvrmfbStandbyMaxW     = 3840u;
static const uint32_t kNvrmfbStandbyMaxH     = 2160u;

// Only pre-start fb1 when nvfbstandby=1 on BIOS Discrete (MXDS=2) with exactly 1 boot display.
static inline bool nvrmfbStandbyEligible(int nDpy, unsigned fbIndex, uint32_t numHeads, bool standbyAllowed)
{
    return standbyAllowed && nDpy == 1 && fbIndex == 1u && numHeads >= 2u;
}

static inline bool nvrmfbStandbyCanBind(bool isStandby, uint64_t boundDisplay, unsigned fbIndex, int targetIndex)
{
    return isStandby && boundDisplay == 0 && targetIndex >= 0 && fbIndex == (unsigned)targetIndex;
}

static inline bool nvrmfbStandbyIsUnbound(bool isStandby, uint64_t boundDisplay)
{
    return isStandby && boundDisplay == 0;
}

static inline bool nvrmfbStandbyNeedsHwGuard(bool isStandby, uint64_t boundDisplay, bool dpyLost)
{
    return (isStandby && boundDisplay == 0) || boundDisplay == 0 || dpyLost;
}

static inline uint32_t nvrmfbStandbyAlignPitch(uint32_t width, uint32_t pitchAlign)
{
    const uint64_t raw = (uint64_t)width * 4ull;
    const uint64_t align = pitchAlign ? (uint64_t)pitchAlign : 256ull;
    return (uint32_t)((raw + align - 1ull) & ~(align - 1ull));
}

static inline uint64_t nvrmfbStandbyAllocBytes(uint32_t maxW, uint32_t maxH, uint32_t pitchAlign)
{
    const uint64_t pitch = nvrmfbStandbyAlignPitch(maxW, pitchAlign);
    return (pitch * (uint64_t)maxH + 0xffffull) & ~0xffffull;
}

// 1920x1080@60.000 Hz CTA timing used for AGDC K5 NVRMTiming and safe initial mode while unbound.
template <typename Timings>
static inline void nvrmfbStandbyFillDefaultTimings(Timings *t)
{
    *t = Timings{};
    t->pixelClockHz = 148500000u;
    t->hVisible = 1920u;
    t->hSyncStart = 2008u;
    t->hSyncEnd = 2052u;
    t->hTotal = 2200u;
    t->vVisible = 1080u;
    t->vSyncStart = 1084u;
    t->vSyncEnd = 1089u;
    t->vTotal = 1125u;
    t->refreshRate = 60000u;
    t->flags.hSyncPos = 1u;
    t->flags.vSyncPos = 1u;
}

// Compare active video signal timings only, ignoring mode name/mm metadata and 1 mHz rounding.
template <typename Timings>
static inline bool nvrmfbSameSignalTimings(const Timings &a, const Timings &b)
{
    return a.pixelClockHz == b.pixelClockHz &&
           a.hVisible == b.hVisible && a.hSyncStart == b.hSyncStart &&
           a.hSyncEnd == b.hSyncEnd && a.hTotal == b.hTotal &&
           a.vVisible == b.vVisible && a.vSyncStart == b.vSyncStart &&
           a.vSyncEnd == b.vSyncEnd && a.vTotal == b.vTotal &&
           a.flags.interlaced == b.flags.interlaced &&
           a.flags.doubleScan == b.flags.doubleScan &&
           a.flags.hSyncPos == b.flags.hSyncPos &&
           a.flags.vSyncPos == b.flags.vSyncPos;
}

#endif /* NVRMFB_STANDBY_H */
