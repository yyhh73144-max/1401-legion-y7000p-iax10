// bench_iosurface_wrap.m - Measures frame-by-frame IOSurface texture wrap + render + release
// (WindowServer / CoreAnimation compositing pattern) + live kernel nvaccel_vm_alloc delta.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <time.h>

static double wall_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}
static double cpu_ms(void) {
    struct rusage ru; getrusage(RUSAGE_SELF, &ru);
    return (ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) * 1000.0 + (ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1000.0;
}
static uint64_t read_u64_sysctl(const char *name) {
    uint64_t v = 0; size_t l = sizeof(v);
    if (sysctlbyname(name, &v, &l, NULL, 0) != 0) return 0;
    return v;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        int frames = argc > 1 ? atoi(argv[1]) : 120;
        int warmup = argc > 2 ? atoi(argv[2]) : 10;
        const char *drv = getenv("BENCH_DRIVER");
        id<MTLDevice> dev = nil;
        if (drv && *drv) {
            void *h = dlopen(drv, RTLD_NOW | RTLD_GLOBAL);
            if (!h) { fprintf(stderr, "dlopen %s failed: %s\n", drv, dlerror()); return 1; }
            io_service_t accel = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
            Class cls = objc_getClass("NVMTLDevice");
            dev = ((id (*)(id, SEL, mach_port_t))objc_msgSend)([cls alloc], sel_registerName("initWithAcceleratorPort:"), accel);
            IOObjectRelease(accel);
        } else {
            dev = MTLCreateSystemDefaultDevice();
        }
        if (!dev) { fprintf(stderr, "NO MTLDevice\n"); return 1; }

        // Create 4 persistent IOSurfaces (like 4 app window backing stores at 1600x1000 BGRA8)
        const int W = 1600, H = 1000, BPR = W * 4;
        IOSurfaceRef surfs[4];
        for (int i = 0; i < 4; i++) {
            NSDictionary *props = @{
                (__bridge id)kIOSurfaceWidth: @(W),
                (__bridge id)kIOSurfaceHeight: @(H),
                (__bridge id)kIOSurfaceBytesPerElement: @4,
                (__bridge id)kIOSurfaceBytesPerRow: @(BPR),
                (__bridge id)kIOSurfacePixelFormat: @((uint32_t)'BGRA'),
            };
            surfs[i] = IOSurfaceCreate((__bridge CFDictionaryRef)props);
            IOSurfaceLock(surfs[i], 0, NULL);
            uint32_t *p = (uint32_t *)IOSurfaceGetBaseAddress(surfs[i]);
            for (int k = 0; k < W * H; k++) p[k] = 0xff224466u + (uint32_t)i * 0x00111111u;
            IOSurfaceUnlock(surfs[i], 0, NULL);
        }

        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        id<MTLCommandQueue> q = [dev newCommandQueue];

        // Warmup
        for (int f = 0; f < warmup; f++) {
            @autoreleasepool {
                id<MTLCommandBuffer> cb = [q commandBuffer];
                for (int i = 0; i < 4; i++) {
                    id<MTLTexture> tex = [dev newTextureWithDescriptor:td iosurface:surfs[i] plane:0];
                    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
                    rpd.colorAttachments[0].texture = tex;
                    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
                    rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.1 * i, 0.3, 0.5, 1.0);
                    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
                    [enc endEncoding];
                }
                [cb commit];
                [cb waitUntilCompleted];
            }
        }

        uint64_t vm0 = read_u64_sysctl("debug.nvaccel_vm_alloc");
        uint64_t res0 = read_u64_sysctl("debug.nvaccel_res_new");
        uint64_t gr0 = read_u64_sysctl("debug.nvrmfb_vram_grants");
        uint64_t mk0 = read_u64_sysctl("debug.nvaccel_surface_gpu_marks");
        double c0 = cpu_ms(), t0 = wall_ms();
        for (int f = 0; f < frames; f++) {
            @autoreleasepool {
                id<MTLCommandBuffer> cb = [q commandBuffer];
                for (int i = 0; i < 4; i++) {
                    id<MTLTexture> tex = [dev newTextureWithDescriptor:td iosurface:surfs[i] plane:0];
                    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
                    rpd.colorAttachments[0].texture = tex;
                    rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
                    rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.1 * i, 0.3, 0.5, 1.0);
                    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
                    [enc endEncoding];
                }
                [cb commit];
                [cb waitUntilCompleted];
            }
        }
        double t1 = wall_ms(), c1 = cpu_ms();
        uint64_t vm1 = read_u64_sysctl("debug.nvaccel_vm_alloc");
        uint64_t res1 = read_u64_sysctl("debug.nvaccel_res_new");
        uint64_t gr1 = read_u64_sysctl("debug.nvrmfb_vram_grants");
        uint64_t mk1 = read_u64_sysctl("debug.nvaccel_surface_gpu_marks");

        // Verify pixel readback via IOSurfaceLock
        IOSurfaceLock(surfs[1], kIOSurfaceLockReadOnly, NULL);
        uint32_t px = ((const uint32_t *)IOSurfaceGetBaseAddress(surfs[1]))[100];
        IOSurfaceUnlock(surfs[1], kIOSurfaceLockReadOnly, NULL);

        printf("IOSURF_WRAP frames=%d wall=%.3f ms/frame  cpu=%.3f ms/frame  vm_alloc_delta=%llu  res_new_delta=%llu  vram_grants_delta=%llu  gpu_marks_delta=%llu  px=0x%08x\n",
               frames, (t1 - t0) / frames, (c1 - c0) / frames,
               (unsigned long long)(vm1 - vm0), (unsigned long long)(res1 - res0),
               (unsigned long long)(gr1 - gr0), (unsigned long long)(mk1 - mk0), px);
        for (int i = 0; i < 4; i++) CFRelease(surfs[i]);
    }
    return 0;
}
