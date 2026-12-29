#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <time.h>

static uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static int64_t read_q(const char *name) {
    int64_t v = 0;
    size_t sz = sizeof(v);
    if (sysctlbyname(name, &v, &sz, NULL, 0) != 0) return -1;
    return v;
}

typedef struct {
    int64_t grants, grant_bytes, releases, release_bytes;
    int64_t vm_alloc, res_new, res_free;
    int64_t isr, isr_h, evt_posts, evt_waits, kms_timers;
    int64_t flip_n, flip_us_sum, flip_us_max;
    int64_t surf_marks, surf_waits, surf_timeouts;
} Snap;

static Snap take_snap(void) {
    Snap s = {0};
    s.grants        = read_q("debug.nvrmfb_vram_grants");
    s.grant_bytes   = read_q("debug.nvrmfb_vram_grant_bytes");
    s.releases      = read_q("debug.nvrmfb_vram_releases");
    s.release_bytes = read_q("debug.nvrmfb_vram_release_bytes");
    s.vm_alloc      = read_q("debug.nvaccel_vm_alloc");
    s.res_new       = read_q("debug.nvaccel_res_new");
    s.res_free      = read_q("debug.nvaccel_res_free");
    s.isr           = read_q("debug.nvrm_isr_count");
    s.isr_h         = read_q("debug.nvrm_isr_handled");
    s.evt_posts     = read_q("debug.nvrm_evt_posts");
    s.evt_waits     = read_q("debug.nvrm_evt_waits");
    s.kms_timers    = read_q("debug.nvrm_kms_timer_executed");
    s.flip_n        = read_q("debug.nvrmfb_flip_n");
    s.flip_us_sum   = read_q("debug.nvrmfb_flip_us_sum");
    s.flip_us_max   = read_q("debug.nvrmfb_flip_us_max");
    s.surf_marks    = read_q("debug.nvaccel_surface_gpu_marks");
    s.surf_waits    = read_q("debug.nvaccel_surface_gpu_waits");
    s.surf_timeouts = read_q("debug.nvaccel_surface_gpu_timeouts");
    return s;
}

static IOSurfaceRef make_surf(uint32_t w, uint32_t h) {
    size_t bpr = ((size_t)w * 4 + 255) & ~255ULL;
    size_t sz  = bpr * h;
    NSDictionary *props = @{
        (id)kIOSurfaceWidth: @(w),
        (id)kIOSurfaceHeight: @(h),
        (id)kIOSurfaceBytesPerElement: @(4),
        (id)kIOSurfaceBytesPerRow: @(bpr),
        (id)kIOSurfaceAllocSize: @(sz),
        (id)kIOSurfacePixelFormat: @(0x42475241u), // 'BGRA'
    };
    return IOSurfaceCreate((__bridge CFDictionaryRef)props);
}

static int cmp_u64(const void *a, const void *b) {
    uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
    return (x > y) - (x < y);
}

static void bench_size(id<MTLDevice> dev, id<MTLCommandQueue> q, uint32_t w, uint32_t h, int iters) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeShared;

    // Warmup
    for (int i = 0; i < 4; i++) {
        @autoreleasepool {
            IOSurfaceRef sf = make_surf(w, h);
            id<MTLTexture> tx = [dev newTextureWithDescriptor:td iosurface:sf plane:0];
            id<MTLCommandBuffer> cb = [q commandBuffer];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = tx;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            rp.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1.0);
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            tx = nil;
            CFRelease(sf);
        }
    }

    uint64_t *t_create = calloc((size_t)iters, sizeof(uint64_t));
    uint64_t *t_render = calloc((size_t)iters, sizeof(uint64_t));
    uint64_t *t_free   = calloc((size_t)iters, sizeof(uint64_t));

    Snap s0 = take_snap();
    uint64_t wall0 = now_ns();
    for (int i = 0; i < iters; i++) {
        @autoreleasepool {
            IOSurfaceRef sf = make_surf(w, h);
            uint64_t a0 = now_ns();
            id<MTLTexture> tx = [dev newTextureWithDescriptor:td iosurface:sf plane:0];
            uint64_t a1 = now_ns();

            id<MTLCommandBuffer> cb = [q commandBuffer];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = tx;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            rp.colorAttachments[0].clearColor = MTLClearColorMake(0.2, 0.4, 0.6, 1.0);
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            uint64_t a2 = now_ns();

            tx = nil;
            CFRelease(sf);
            uint64_t a3 = now_ns();

            t_create[i] = a1 - a0;
            t_render[i] = a2 - a1;
            t_free[i]   = a3 - a2;
        }
    }
    uint64_t wall1 = now_ns();
    Snap s1 = take_snap();

    qsort(t_create, (size_t)iters, sizeof(uint64_t), cmp_u64);
    qsort(t_render, (size_t)iters, sizeof(uint64_t), cmp_u64);
    qsort(t_free,   (size_t)iters, sizeof(uint64_t), cmp_u64);

    double mb = (double)(((size_t)w * 4 + 255) & ~255ULL) * h / (1024.0 * 1024.0);
    printf("SIZE %ux%u (%.2f MiB, N=%d) wall=%.1f ms | create p50=%.1f us p95=%.1f us | render+dirty p50=%.1f us | free p50=%.1f us\n",
           w, h, mb, iters, (wall1 - wall0) / 1e6,
           t_create[iters / 2] / 1e3, t_create[(iters * 95) / 100] / 1e3,
           t_render[iters / 2] / 1e3, t_free[iters / 2] / 1e3);
    printf("  SYSCTL deltas: grants=%+lld (+%.1f MiB) releases=%+lld vm_alloc=%+lld res_new=%+lld res_free=%+lld | isr=%+lld evt_posts=%+lld kms_timers=%+lld\n",
           s1.grants - s0.grants, (s1.grant_bytes - s0.grant_bytes) / (1024.0 * 1024.0),
           s1.releases - s0.releases, s1.vm_alloc - s0.vm_alloc,
           s1.res_new - s0.res_new, s1.res_free - s0.res_free,
           s1.isr - s0.isr, s1.evt_posts - s0.evt_posts, s1.kms_timers - s0.kms_timers);

    free(t_create); free(t_render); free(t_free);
}

static void bench_reuse_dirty(id<MTLDevice> dev, id<MTLCommandQueue> q, uint32_t w, uint32_t h, int iters) {
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                  width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModeShared;

    IOSurfaceRef sf = make_surf(w, h);
    id<MTLTexture> tx = [dev newTextureWithDescriptor:td iosurface:sf plane:0];

    // Warmup
    for (int i = 0; i < 8; i++) {
        @autoreleasepool {
            id<MTLCommandBuffer> cb = [q commandBuffer];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = tx;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
        }
    }

    Snap s0 = take_snap();
    uint64_t t0 = now_ns();
    for (int i = 0; i < iters; i++) {
        @autoreleasepool {
            id<MTLCommandBuffer> cb = [q commandBuffer];
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = tx;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
        }
    }
    uint64_t t1 = now_ns();
    Snap s1 = take_snap();
    double dt_s = (t1 - t0) / 1e9;
    printf("REUSE %ux%u (N=%d) wall=%.1f ms (%.1f us/submit, %.0f/s)\n",
           w, h, iters, dt_s * 1e3, (t1 - t0) / 1e3 / iters, iters / dt_s);
    printf("  SYSCTL deltas: grants=%+lld releases=%+lld | isr=%+lld (%.1f/submit) evt_posts=%+lld (%.1f/submit, %.0f/s) evt_waits=%+lld kms_timers=%+lld (%.1f/submit)\n",
           s1.grants - s0.grants, s1.releases - s0.releases,
           s1.isr - s0.isr, (double)(s1.isr - s0.isr) / iters,
           s1.evt_posts - s0.evt_posts, (double)(s1.evt_posts - s0.evt_posts) / iters, (s1.evt_posts - s0.evt_posts) / dt_s,
           s1.evt_waits - s0.evt_waits,
           s1.kms_timers - s0.kms_timers, (double)(s1.kms_timers - s0.kms_timers) / iters);
    tx = nil;
    CFRelease(sf);
}

int main(void) {
    @autoreleasepool {
        dlopen("/Library/GPUBundles/NVMTLDriver.bundle/Contents/MacOS/NVMTLDriver", RTLD_NOW | RTLD_GLOBAL);
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) { fprintf(stderr, "No MTLDevice\n"); return 1; }
        printf("MTLDevice: %s\n", dev.name.UTF8String);
        id<MTLCommandQueue> q = [dev newCommandQueue];

        bench_size(dev, q, 128, 128, 60);    // 64 KiB (0x10000)
        bench_size(dev, q, 512, 512, 60);    // 1 MiB
        bench_size(dev, q, 1024, 1024, 50);  // 4 MiB
        bench_size(dev, q, 1920, 1080, 40);  // ~8 MiB (0x840000 class)
        bench_size(dev, q, 2560, 1600, 30);  // 15.6 MiB
        bench_size(dev, q, 3200, 2000, 25);  // 24.4 MiB (HiDPI full screen)
        bench_reuse_dirty(dev, q, 1920, 1080, 300);
    }
    return 0;
}
