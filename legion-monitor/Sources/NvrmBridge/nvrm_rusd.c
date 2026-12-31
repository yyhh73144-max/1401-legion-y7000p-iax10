#include "nvrm_rusd.h"

#include <IOKit/IOKitLib.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define RUSD_CUSTOM_INTRINSICS 1
#include "nvtypes.h"
#include "nvos.h"
#include "nv-ioctl.h"
#include "nv_escape.h"
#include "nv-unix-nvos-params-wrappers.h"
#include "nvstatus.h"
#include "class/cl0080.h"
#include "class/cl2080.h"
#include "ctrl/ctrl0000/ctrl0000gpu.h"

static inline void RusdFenceFunction(void) {
    atomic_thread_fence(memory_order_acquire);
}

static inline void RusdCopyFunction(void *pDst, const void *pSrc, NvLength size) {
    memcpy(pDst, pSrc, size);
}

#include "class/cl00de.h"

enum {
    NVRM_SEL_ESC = 1,
    NVRM_SEL_BINDFD = 3,
    NVRM_ACCEL_OPEN_MASK = 0x4E560000u
};

struct LegionNvrmRusdClient {
    io_connect_t ctl_conn;
    io_connect_t map_conn;
    int ctl_fd;
    int map_fd;
    NvHandle h_client;
    NvHandle h_device;
    NvHandle h_sub;
    NvHandle h_rusd;
    void *stub_linear_address;
    void *mapped_address;
    size_t mapped_size;
    NV00DE_SHARED_DATA *shared_data;
};

static int open_nvrm_connection(uint32_t node_type, io_connect_t *out_conn, int *out_fd) {
    *out_conn = 0;
    *out_fd = -1;

    // 优先通过 NVAccel 创建连接以遵循 macOS 沙盒/所有权边界，不可用时回退直连 NVRM。
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
    uint32_t open_type = NVRM_ACCEL_OPEN_MASK | node_type;
    if (!svc) {
        svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVRM"));
        open_type = node_type;
    }
    if (!svc) {
        return -1;
    }

    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), open_type, &conn);
    if (kr != KERN_SUCCESS && open_type != node_type) {
        IOObjectRelease(svc);
        svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVRM"));
        if (svc) {
            kr = IOServiceOpen(svc, mach_task_self(), node_type, &conn);
        }
    }
    if (svc) {
        IOObjectRelease(svc);
    }
    if (kr != KERN_SUCCESS || !conn) {
        return -1;
    }

    int fd = open("/dev/null", O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        IOServiceClose(conn);
        return -1;
    }

    uint64_t bind_fd = (uint64_t)fd;
    kr = IOConnectCallScalarMethod(conn, NVRM_SEL_BINDFD, &bind_fd, 1, NULL, NULL);
    if (kr != KERN_SUCCESS) {
        close(fd);
        IOServiceClose(conn);
        return -1;
    }

    *out_conn = conn;
    *out_fd = fd;
    return 0;
}

static int nvrm_esc(io_connect_t conn, uint32_t cmd, void *data, uint32_t size) {
    uint64_t in = cmd;
    size_t out_size = size;
    kern_return_t kr = IOConnectCallMethod(conn, NVRM_SEL_ESC, &in, 1, data, size, NULL, NULL, data, &out_size);
    return kr == KERN_SUCCESS ? 0 : -1;
}

static NvU32 rm_alloc(LegionNvrmRusdClient *c, NvHandle h_parent, NvHandle *h_obj, NvU32 h_class, void *params) {
    NVOS21_PARAMETERS p;
    memset(&p, 0, sizeof(p));
    p.hRoot = c->h_client;
    p.hObjectParent = h_parent;
    p.hObjectNew = *h_obj;
    p.hClass = h_class;
    p.pAllocParms = params;
    if (nvrm_esc(c->ctl_conn, NV_ESC_RM_ALLOC, &p, sizeof(p)) != 0) {
        return NV_ERR_GENERIC;
    }
    *h_obj = p.hObjectNew;
    return p.status;
}

static NvU32 rm_control(LegionNvrmRusdClient *c, NvHandle h_obj, NvU32 cmd, void *params, NvU32 size) {
    NVOS54_PARAMETERS p;
    memset(&p, 0, sizeof(p));
    p.hClient = c->h_client;
    p.hObject = h_obj;
    p.cmd = cmd;
    p.params = params;
    p.paramsSize = size;
    if (nvrm_esc(c->ctl_conn, NV_ESC_RM_CONTROL, &p, sizeof(p)) != 0) {
        return NV_ERR_GENERIC;
    }
    return p.status;
}

static void rm_free(LegionNvrmRusdClient *c, NvHandle h_obj) {
    if (!c->ctl_conn || h_obj == 0) {
        return;
    }
    NVOS00_PARAMETERS p;
    memset(&p, 0, sizeof(p));
    p.hRoot = c->h_client;
    p.hObjectOld = h_obj;
    (void)nvrm_esc(c->ctl_conn, NV_ESC_RM_FREE, &p, sizeof(p));
}

static int rusd_timestamp_ok(NvU64 ts) {
    return ts != RUSD_TIMESTAMP_INVALID
        && ts != RUSD_TIMESTAMP_WRITE_IN_PROGRESS
        && !(ts >= RUSD_SEQ_START && (ts & 0x1llu));
}

LegionNvrmRusdClient *legion_nvrm_rusd_open(uint32_t gpu_index) {
    LegionNvrmRusdClient *c = calloc(1, sizeof(*c));
    if (!c) {
        return NULL;
    }
    c->ctl_fd = -1;
    c->map_fd = -1;

    if (open_nvrm_connection(0, &c->ctl_conn, &c->ctl_fd) != 0) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    if (rm_alloc(c, 0, &c->h_client, NV01_ROOT_CLIENT, NULL) != NV_OK || c->h_client == 0) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    NV0000_CTRL_GPU_GET_ATTACHED_IDS_PARAMS ids;
    memset(&ids, 0xff, sizeof(ids));
    if (rm_control(c, c->h_client, NV0000_CTRL_CMD_GPU_GET_ATTACHED_IDS, &ids, sizeof(ids)) != NV_OK
        || gpu_index >= NV0000_CTRL_GPU_MAX_ATTACHED_GPUS
        || ids.gpuIds[gpu_index] == NV0000_CTRL_GPU_INVALID_ID) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    NV0000_CTRL_GPU_GET_ID_INFO_V2_PARAMS id_info;
    memset(&id_info, 0, sizeof(id_info));
    id_info.gpuId = ids.gpuIds[gpu_index];
    if (rm_control(c, c->h_client, NV0000_CTRL_CMD_GPU_GET_ID_INFO_V2, &id_info, sizeof(id_info)) != NV_OK) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    NV0080_ALLOC_PARAMETERS dev_params;
    memset(&dev_params, 0, sizeof(dev_params));
    dev_params.deviceId = id_info.deviceInstance;
    dev_params.hClientShare = c->h_client;
    if (rm_alloc(c, c->h_client, &c->h_device, NV01_DEVICE_0, &dev_params) != NV_OK) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    NV2080_ALLOC_PARAMETERS sub_params;
    memset(&sub_params, 0, sizeof(sub_params));
    sub_params.subDeviceId = id_info.subDeviceInstance;
    if (rm_alloc(c, c->h_device, &c->h_sub, NV20_SUBDEVICE_0, &sub_params) != NV_OK) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    NV00DE_ALLOC_PARAMETERS rusd_params;
    memset(&rusd_params, 0, sizeof(rusd_params));
    rusd_params.polledDataMask = NV00DE_RUSD_POLL_CLOCK
        | NV00DE_RUSD_POLL_PERF
        | NV00DE_RUSD_POLL_POWER
        | NV00DE_RUSD_POLL_THERMAL
        | NV00DE_RUSD_POLL_FAN;
    if (rm_alloc(c, c->h_sub, &c->h_rusd, RM_USER_SHARED_DATA, &rusd_params) != NV_OK) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    // NVRM.kext 620 要求 RUSD 通过 sysmem ctl 节点 + 只读标志 + 精确结构长度映射，否则返回 0x1f/0x2e。
    if (open_nvrm_connection(0, &c->map_conn, &c->map_fd) != 0) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    nv_ioctl_nvos33_parameters_with_fd map_req;
    memset(&map_req, 0, sizeof(map_req));
    map_req.params.hClient = c->h_client;
    map_req.params.hDevice = c->h_device;
    map_req.params.hMemory = c->h_rusd;
    map_req.params.offset = 0;
    map_req.params.length = sizeof(NV00DE_SHARED_DATA);
    map_req.params.flags = NVOS33_FLAGS_ACCESS_READ_ONLY;
    map_req.fd = c->map_fd;

    if (nvrm_esc(c->ctl_conn, NV_ESC_RM_MAP_MEMORY, &map_req, sizeof(map_req)) != 0
        || map_req.params.status != NV_OK) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }
    c->stub_linear_address = map_req.params.pLinearAddress;

    mach_vm_address_t addr = 0;
    mach_vm_size_t map_len = 0;
    kern_return_t kr = IOConnectMapMemory64(c->map_conn, 0, mach_task_self(), &addr, &map_len, kIOMapAnywhere);
    if (kr != KERN_SUCCESS || addr == 0 || map_len < sizeof(NV00DE_SHARED_DATA)) {
        legion_nvrm_rusd_close(c);
        return NULL;
    }

    c->mapped_address = (void *)(uintptr_t)addr;
    c->mapped_size = (size_t)map_len;
    c->shared_data = (NV00DE_SHARED_DATA *)c->mapped_address;
    return c;
}

int32_t legion_nvrm_rusd_read(LegionNvrmRusdClient *client, LegionNvrmRusdSample *out_sample) {
    if (!client || !client->shared_data || !out_sample) {
        return 0;
    }
    memset(out_sample, 0, sizeof(*out_sample));
    NV00DE_SHARED_DATA *d = client->shared_data;
    int32_t any_field = 0;

    RUSD_TEMPERATURE temp;
    if (RUSD_READ_DATA(d, temperatures[RUSD_TEMPERATURE_TYPE_GPU], &temp)
        && rusd_timestamp_ok(temp.lastModifiedTimestamp)) {
        double c = (double)temp.temperature / 256.0;
        if (c > -40.0 && c < 150.0) {
            out_sample->has_temperature = 1;
            out_sample->temperature_c = c;
            any_field = 1;
        }
    }

    RUSD_INST_POWER_USAGE inst_pwr;
    if (RUSD_READ_DATA(d, instPowerUsage, &inst_pwr)
        && rusd_timestamp_ok(inst_pwr.lastModifiedTimestamp)) {
        double watts = (double)inst_pwr.info.instGpuPower / 1000.0;
        if (watts >= 0.0 && watts < 1000.0) {
            out_sample->has_power = 1;
            out_sample->power_w = watts;
            any_field = 1;
        }
    }

    RUSD_POWER_LIMITS limits;
    if (RUSD_READ_DATA(d, powerLimitGpu, &limits)
        && rusd_timestamp_ok(limits.lastModifiedTimestamp)) {
        NvU32 req = limits.info.requestedmW;
        NvU32 enf = limits.info.enforcedmW;
        // 移动端固件未指定请求上限时会填入 0xFFFFFFFF，需剔除以防显示异常值。
        double req_w = (req != 0xFFFFFFFFu && req < 500000u) ? ((double)req / 1000.0) : -1.0;
        double enf_w = (enf != 0xFFFFFFFFu && enf < 500000u) ? ((double)enf / 1000.0) : -1.0;
        if (enf_w > 0.0 || req_w > 0.0) {
            out_sample->has_power_limit = 1;
            out_sample->power_limit_requested_w = req_w;
            out_sample->power_limit_enforced_w = enf_w;
            any_field = 1;
        }
    }

    RUSD_CLK_PUBLIC_DOMAIN_INFOS clks;
    if (RUSD_READ_DATA(d, clkPublicDomainInfos, &clks)
        && rusd_timestamp_ok(clks.lastModifiedTimestamp)) {
        out_sample->has_clocks = 1;
        out_sample->clock_graphics_mhz = clks.info[RUSD_CLK_PUBLIC_DOMAIN_GRAPHICS].actualClkKHz / 1000u;
        out_sample->clock_graphics_target_mhz = clks.info[RUSD_CLK_PUBLIC_DOMAIN_GRAPHICS].targetClkMHz;
        out_sample->clock_memory_mhz = clks.info[RUSD_CLK_PUBLIC_DOMAIN_MEMORY].actualClkKHz / 1000u;
        out_sample->clock_memory_target_mhz = clks.info[RUSD_CLK_PUBLIC_DOMAIN_MEMORY].targetClkMHz;
        out_sample->clock_video_mhz = clks.info[RUSD_CLK_PUBLIC_DOMAIN_VIDEO].actualClkKHz / 1000u;
        out_sample->clock_video_target_mhz = clks.info[RUSD_CLK_PUBLIC_DOMAIN_VIDEO].targetClkMHz;
        out_sample->clock_sm_mhz = clks.info[RUSD_CLK_PUBLIC_DOMAIN_SM].actualClkKHz / 1000u;
        any_field = 1;
    }

    RUSD_PERF_CURRENT_PSTATE pstate;
    if (RUSD_READ_DATA(d, perfCurrentPstate, &pstate)
        && rusd_timestamp_ok(pstate.lastModifiedTimestamp)) {
        out_sample->has_pstate = 1;
        out_sample->pstate_raw = pstate.currentPstate;
        any_field = 1;
    }

    RUSD_PERF_DEVICE_UTILIZATION util;
    if (RUSD_READ_DATA(d, perfDevUtil, &util)
        && rusd_timestamp_ok(util.lastModifiedTimestamp)) {
        out_sample->has_util = 1;
        out_sample->util_gpu_pct = util.info.gpuPercentBusy > 100u ? 100u : util.info.gpuPercentBusy;
        out_sample->util_memory_pct = util.info.memoryPercentBusy > 100u ? 100u : util.info.memoryPercentBusy;
        out_sample->util_nvenc_pct = util.info.engUtil[RUSD_ENG_UTILIZATION_VID_ENG_NVENC].clkPercentBusy;
        out_sample->util_nvdec_pct = util.info.engUtil[RUSD_ENG_UTILIZATION_VID_ENG_NVDEC].clkPercentBusy;
        any_field = 1;
    }

    RUSD_CLK_THROTTLE_INFO throttle;
    if (RUSD_READ_DATA(d, clkThrottleInfo, &throttle)
        && rusd_timestamp_ok(throttle.lastModifiedTimestamp)) {
        out_sample->has_throttle = 1;
        out_sample->throttle_reasons = throttle.reasonMask;
        any_field = 1;
    }

    RUSD_FAN_COOLER_STATUS fan;
    if (RUSD_READ_DATA(d, fanCoolerStatus, &fan)
        && rusd_timestamp_ok(fan.lastModifiedTimestamp)
        && fan.info.rpmCurr[0] > 0) {
        out_sample->has_fan = 1;
        out_sample->fan_rpm = fan.info.rpmCurr[0];
        any_field = 1;
    }

    out_sample->valid = any_field;
    return any_field;
}

void legion_nvrm_rusd_close(LegionNvrmRusdClient *client) {
    if (!client) {
        return;
    }
    if (client->mapped_address && client->map_conn) {
        IOConnectUnmapMemory64(client->map_conn, 0, mach_task_self(), (mach_vm_address_t)(uintptr_t)client->mapped_address);
        client->mapped_address = NULL;
    }
    if (client->stub_linear_address && client->ctl_conn && client->h_rusd) {
        NVOS34_PARAMETERS unmap_req;
        memset(&unmap_req, 0, sizeof(unmap_req));
        unmap_req.hClient = client->h_client;
        unmap_req.hDevice = client->h_device;
        unmap_req.hMemory = client->h_rusd;
        unmap_req.pLinearAddress = client->stub_linear_address;
        (void)nvrm_esc(client->ctl_conn, NV_ESC_RM_UNMAP_MEMORY, &unmap_req, sizeof(unmap_req));
        client->stub_linear_address = NULL;
    }
    if (client->ctl_conn && client->h_client) {
        rm_free(client, client->h_rusd);
        rm_free(client, client->h_sub);
        rm_free(client, client->h_device);
        rm_free(client, client->h_client);
        client->h_rusd = 0;
        client->h_sub = 0;
        client->h_device = 0;
        client->h_client = 0;
    }
    if (client->map_conn) {
        uint64_t unbound = (uint64_t)(int64_t)-2;
        IOConnectCallScalarMethod(client->map_conn, NVRM_SEL_BINDFD, &unbound, 1, NULL, NULL);
        IOServiceClose(client->map_conn);
        client->map_conn = 0;
    }
    if (client->ctl_conn) {
        uint64_t unbound = (uint64_t)(int64_t)-2;
        IOConnectCallScalarMethod(client->ctl_conn, NVRM_SEL_BINDFD, &unbound, 1, NULL, NULL);
        IOServiceClose(client->ctl_conn);
        client->ctl_conn = 0;
    }
    if (client->map_fd >= 0) {
        close(client->map_fd);
        client->map_fd = -1;
    }
    if (client->ctl_fd >= 0) {
        close(client->ctl_fd);
        client->ctl_fd = -1;
    }
    free(client);
}
