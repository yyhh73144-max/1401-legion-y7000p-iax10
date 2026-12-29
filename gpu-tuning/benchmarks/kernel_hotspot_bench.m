// Direct kernel hotspot microbenchmark (safe with sleeping or awake display):
//   1. Cross-thread NVRMDisplayGate / IOGraphicsAccelerator2 contention:
//      Paired alternating A (128x128 create alone) vs B (128x128 create alongside 3200x2000 churn)
//   2. MTLBuffer Shared (GART sysmem -> nv_alloc_pages / nv_free_pages + nv_q_put quarantine) latency & throughput
//   3. Rapid GPU submit storm: exact ISR : kms_timer : nv_post_event : evt_wait ratios + per-submit latency
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#import <CoreVideo/CoreVideo.h>
#include <sys/sysctl.h>
#include <mach/mach_time.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <pthread.h>

static mach_timebase_info_data_t gTB;
static double now_us(void) {
    return (double)mach_absolute_time() * (double)gTB.numer / (double)gTB.denom / 1e3;
}

static int64_t read_sysctl_i64(const char *name) {
    int64_t v64 = 0;
    size_t sz = sizeof(v64);
    if (sysctlbyname(name, &v64, &sz, NULL, 0) == 0) {
        if (sz == 4) return (int64_t)(*(int32_t *)&v64);
        return v64;
    }
    return -1;
}

static int cmp_dbl(const void *a, const void *b) {
    double da = *(const double *)a, db = *(const double *)b;
    return (da > db) - (da < db);
}

static _Atomic int gHeavyOn = 0;
static _Atomic int gHeavyStop = 0;
static _Atomic int gHeavyCount = 0;

static void *heavy_grant_worker(void *arg) {
    id<MTLDevice> dev = (__bridge id<MTLDevice>)arg;
    id<MTLCommandQueue> q = [dev newCommandQueue];
    NSDictionary *props = @{
        (id)kIOSurfaceWidth: @3200,
        (id)kIOSurfaceHeight: @2000,
        (id)kIOSurfaceBytesPerElement: @4,
        (id)kIOSurfacePixelFormat: @(kCVPixelFormatType_32BGRA),
    };
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:3200 height:2000 mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeManaged;

    while (!atomic_load(&gHeavyStop)) {
        if (!atomic_load(&gHeavyOn)) { usleep(2000); continue; }
        @autoreleasepool {
            IOSurfaceRef surf = IOSurfaceCreate((__bridge CFDictionaryRef)props);
            if (surf) {
                id<MTLTexture> tex = [dev newTextureWithDescriptor:td iosurface:surf plane:0];
                if (tex) {
                    id<MTLCommandBuffer> cb = [q commandBuffer];
                    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                    rp.colorAttachments[0].texture = tex;
                    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
                    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
                    [enc endEncoding];
                    [cb commit];
                    [cb waitUntilCompleted];
                    tex = nil;
                }
                CFRelease(surf);
                atomic_fetch_add(&gHeavyCount, 1);
            }
        }
        usleep(10000); // ~60-70 grants/s worst-case burst
    }
    return NULL;
}

static void bench_gate_contention(id<MTLDevice> dev) {
    printf("=== 1. PAIRED A/B CROSS-THREAD NVRMDisplayGate CONTENTION (128x128 probe vs 3200x2000 vramGrant) ===\n");
    id<MTLCommandQueue> q = [dev newCommandQueue];
    pthread_t th;
    pthread_create(&th, NULL, heavy_grant_worker, (__bridge void *)dev);

    NSDictionary *props = @{
        (id)kIOSurfaceWidth: @128,
        (id)kIOSurfaceHeight: @128,
        (id)kIOSurfaceBytesPerElement: @4,
        (id)kIOSurfacePixelFormat: @(kCVPixelFormatType_32BGRA),
    };
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:128 height:128 mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeManaged;

    const int order[] = { 0, 1, 0, 1, 0, 1 };
    const int N = 80;
    double create_lat[128];

    for (int r = 0; r < 6; r++) {
        int heavy = order[r];
        atomic_store(&gHeavyCount, 0);
        atomic_store(&gHeavyOn, heavy);
        usleep(100000); // settle

        int64_t g0 = read_sysctl_i64("debug.nvrmfb_vram_grants");
        int64_t b0 = read_sysctl_i64("debug.nvrmfb_vram_grant_bytes");
        int h0 = atomic_load(&gHeavyCount);

        for (int i = 0; i < N; i++) {
            @autoreleasepool {
                IOSurfaceRef surf = IOSurfaceCreate((__bridge CFDictionaryRef)props);
                double t0 = now_us();
                id<MTLTexture> tex = [dev newTextureWithDescriptor:td iosurface:surf plane:0];
                double t1 = now_us();
                create_lat[i] = t1 - t0;
                if (tex) {
                    id<MTLCommandBuffer> cb = [q commandBuffer];
                    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                    rp.colorAttachments[0].texture = tex;
                    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
                    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
                    [enc endEncoding];
                    [cb commit];
                    [cb waitUntilCompleted];
                    tex = nil;
                }
                CFRelease(surf);
            }
            usleep(2000);
        }

        int h1 = atomic_load(&gHeavyCount);
        int64_t g1 = read_sysctl_i64("debug.nvrmfb_vram_grants");
        int64_t b1 = read_sysctl_i64("debug.nvrmfb_vram_grant_bytes");
        qsort(create_lat, (size_t)N, sizeof(double), cmp_dbl);
        int over1ms = 0, over3ms = 0;
        for (int i = 0; i < N; i++) {
            if (create_lat[i] > 1000.0) over1ms++;
            if (create_lat[i] > 3000.0) over3ms++;
        }
        printf("R%d %-10s | 128x128 create(us): p50=%6.1f p90=%6.1f p95=%6.1f p99=%6.1f max=%6.1f | >1ms=%2d/%d >3ms=%2d/%d | grants=+%lld (%.1f MiB, heavy=%d)\n",
               r / 2 + 1, heavy ? "B_CONTEND" : "A_SOLO",
               create_lat[N/2], create_lat[(int)(N*0.90)], create_lat[(int)(N*0.95)],
               create_lat[(int)(N*0.99)], create_lat[N-1],
               over1ms, N, over3ms, N,
               (long long)(g1 - g0), (double)(b1 - b0) / (1024.0 * 1024.0), h1 - h0);
    }

    atomic_store(&gHeavyOn, 0);
    atomic_store(&gHeavyStop, 1);
    pthread_join(th, NULL);
}

static void bench_shared_buffers(id<MTLDevice> dev) {
    printf("\n=== 2. MTLBuffer Shared (nv_alloc_pages / nv_free_pages + os-xnu2.cpp nv_q_put quarantine) ===\n");
    const size_t sizes[] = { 64 * 1024, 256 * 1024, 1024 * 1024, 4 * 1024 * 1024, 16 * 1024 * 1024 };
    const int counts[]   = { 120, 100, 80, 40, 20 };

    for (int i = 0; i < 5; i++) {
        size_t sz = sizes[i];
        int N = counts[i];
        double alloc_us[128], free_us[128];
        int64_t g0 = read_sysctl_i64("debug.nvrmfb_vram_grants");
        int64_t isr0 = read_sysctl_i64("debug.nvrm_isr_handled");
        double w0 = now_us();

        for (int k = 0; k < N; k++) {
            @autoreleasepool {
                double t0 = now_us();
                id<MTLBuffer> buf = [dev newBufferWithLength:sz options:MTLResourceStorageModeShared];
                double t1 = now_us();
                if (buf) {
                    // Touch first and last page so mapping is live
                    volatile uint8_t *p = (volatile uint8_t *)buf.contents;
                    p[0] = (uint8_t)k;
                    p[sz - 1] = (uint8_t)k;
                }
                double t2 = now_us();
                buf = nil;
                double t3 = now_us();
                alloc_us[k] = t1 - t0;
                free_us[k]  = t3 - t2;
            }
        }

        double wall_ms = (now_us() - w0) / 1000.0;
        int64_t g1 = read_sysctl_i64("debug.nvrmfb_vram_grants");
        int64_t isr1 = read_sysctl_i64("debug.nvrm_isr_handled");
        qsort(alloc_us, (size_t)N, sizeof(double), cmp_dbl);
        qsort(free_us,  (size_t)N, sizeof(double), cmp_dbl);
        printf("Shared %5.2f MiB (N=%3d) wall=%6.1f ms | alloc p50=%7.1f p95=%7.1f us | free p50=%7.1f p95=%7.1f max=%7.1f us | grants=%+lld isr=%+lld\n",
               (double)sz / (1024.0 * 1024.0), N, wall_ms,
               alloc_us[N/2], alloc_us[(int)(N*0.95)],
               free_us[N/2], free_us[(int)(N*0.95)], free_us[N-1],
               (long long)(g1 - g0), (long long)(isr1 - isr0));
    }
}

static void bench_submit_storm(id<MTLDevice> dev) {
    printf("\n=== 3. GPU SUBMIT & EVENT BROADCAST / KMS-TIMER RATIO (N=1000 submits on reused surface) ===\n");
    id<MTLCommandQueue> q = [dev newCommandQueue];
    NSDictionary *props = @{
        (id)kIOSurfaceWidth: @256,
        (id)kIOSurfaceHeight: @256,
        (id)kIOSurfaceBytesPerElement: @4,
        (id)kIOSurfacePixelFormat: @(kCVPixelFormatType_32BGRA),
    };
    IOSurfaceRef surf = IOSurfaceCreate((__bridge CFDictionaryRef)props);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:256 height:256 mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeManaged;
    id<MTLTexture> tex = [dev newTextureWithDescriptor:td iosurface:surf plane:0];

    // Warmup 10 submits
    for (int i = 0; i < 10; i++) {
        @autoreleasepool {
            id<MTLCommandBuffer> cb = [q commandBuffer];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = tex;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
        }
    }

    int64_t isr0 = read_sysctl_i64("debug.nvrm_isr_count");
    int64_t hdl0 = read_sysctl_i64("debug.nvrm_isr_handled");
    int64_t evt0 = read_sysctl_i64("debug.nvrm_evt_posts");
    int64_t wat0 = read_sysctl_i64("debug.nvrm_evt_waits");
    int64_t kms0 = read_sysctl_i64("debug.nvrm_kms_timer_executed");
    int64_t gr0  = read_sysctl_i64("debug.nvrmfb_vram_grants");

    const int N = 1000;
    double lat[1024];
    double tStart = now_us();
    for (int i = 0; i < N; i++) {
        @autoreleasepool {
            double t0 = now_us();
            id<MTLCommandBuffer> cb = [q commandBuffer];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = tex;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            lat[i] = now_us() - t0;
        }
    }
    double wall_s = (now_us() - tStart) / 1e6;

    int64_t isr1 = read_sysctl_i64("debug.nvrm_isr_count");
    int64_t hdl1 = read_sysctl_i64("debug.nvrm_isr_handled");
    int64_t evt1 = read_sysctl_i64("debug.nvrm_evt_posts");
    int64_t wat1 = read_sysctl_i64("debug.nvrm_evt_waits");
    int64_t kms1 = read_sysctl_i64("debug.nvrm_kms_timer_executed");
    int64_t gr1  = read_sysctl_i64("debug.nvrmfb_vram_grants");

    qsort(lat, (size_t)N, sizeof(double), cmp_dbl);
    printf("N=%d wall=%.3f s (%.1f submits/s) | submit+wait(us): p50=%.1f p95=%.1f p99=%.1f max=%.1f\n",
           N, wall_s, (double)N / wall_s, lat[N/2], lat[(int)(N*0.95)], lat[(int)(N*0.99)], lat[N-1]);
    printf("  isr_cnt=%+lld isr_hdl=%+lld (%.2f/sub) | kms_timers=%+lld (%.2f/isr_hdl) | evt_posts=%+lld (%.2f/isr_hdl, %.0f/s) | evt_waits=%+lld (%.2f/sub) | grants=%+lld\n",
           (long long)(isr1 - isr0), (long long)(hdl1 - hdl0), (double)(hdl1 - hdl0) / N,
           (long long)(kms1 - kms0), (hdl1 > hdl0) ? (double)(kms1 - kms0) / (double)(hdl1 - hdl0) : 0.0,
           (long long)(evt1 - evt0), (hdl1 > hdl0) ? (double)(evt1 - evt0) / (double)(hdl1 - hdl0) : 0.0,
           (double)(evt1 - evt0) / wall_s,
           (long long)(wat1 - wat0), (double)(wat1 - wat0) / N,
           (long long)(gr1 - gr0));
    tex = nil;
    CFRelease(surf);
}

int main(void) {
    mach_timebase_info(&gTB);
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) { fprintf(stderr, "No MTLDevice\n"); return 1; }
        printf("MTLDevice: %s\n\n", dev.name.UTF8String);
        bench_gate_contention(dev);
        bench_shared_buffers(dev);
        bench_submit_storm(dev);
    }
    return 0;
}
