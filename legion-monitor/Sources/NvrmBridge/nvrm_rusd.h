#ifndef LEGION_NVRM_RUSD_H
#define LEGION_NVRM_RUSD_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LegionNvrmRusdSample {
    int32_t valid;
    int32_t has_temperature;
    double temperature_c;
    int32_t has_power;
    double power_w;
    int32_t has_power_limit;
    double power_limit_requested_w;
    double power_limit_enforced_w;
    int32_t has_clocks;
    uint32_t clock_graphics_mhz;
    uint32_t clock_graphics_target_mhz;
    uint32_t clock_memory_mhz;
    uint32_t clock_memory_target_mhz;
    uint32_t clock_video_mhz;
    uint32_t clock_video_target_mhz;
    uint32_t clock_sm_mhz;
    int32_t has_pstate;
    uint32_t pstate_raw;
    int32_t has_util;
    uint32_t util_gpu_pct;
    uint32_t util_memory_pct;
    uint32_t util_nvenc_pct;
    uint32_t util_nvdec_pct;
    int32_t has_throttle;
    uint32_t throttle_reasons;
    int32_t has_fan;
    uint32_t fan_rpm;
} LegionNvrmRusdSample;

typedef struct LegionNvrmRusdClient LegionNvrmRusdClient;

LegionNvrmRusdClient *legion_nvrm_rusd_open(uint32_t gpu_index);
int32_t legion_nvrm_rusd_read(LegionNvrmRusdClient *client, LegionNvrmRusdSample *out_sample);
void legion_nvrm_rusd_close(LegionNvrmRusdClient *client);

#ifdef __cplusplus
}
#endif

#endif
