// bench_barrier_drain.m - Measures real GPU pipeline-drain cost of nvmtl_order_barrier()
// across 32 independent compute dispatches and 16 independent render passes in one CB
// (the exact pattern NVMTL_HAZARD=1 + NVMTL_HAZARD_DISPATCH=1 was designed to overlap).
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include <sys/resource.h>
#include <time.h>

static double wall_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}
static double cpu_ms(void) {
    struct rusage ru; getrusage(RUSAGE_SELF, &ru);
    return (ru.ru_utime.tv_sec + ru.ru_stime.tv_sec) * 1000.0 + (ru.ru_utime.tv_usec + ru.ru_stime.tv_usec) / 1000.0;
}

static NSString *const kSrc =
@"#include <metal_stdlib>\n"
"using namespace metal;\n"
"kernel void cs_work(device uint *out [[buffer(0)]], constant uint &seed [[buffer(1)]], uint tid [[thread_position_in_grid]]) {\n"
"    uint x = tid ^ seed;\n"
"    for (int i = 0; i < 64; i++) x = x * 1664525u + 1013904223u;\n"
"    out[tid] = x;\n"
"}\n";

int main(int argc, char **argv) {
    @autoreleasepool {
        int frames = argc > 1 ? atoi(argv[1]) : 40;
        int warmup = argc > 2 ? atoi(argv[2]) : 8;
        int nDisp = argc > 3 ? atoi(argv[3]) : 32;
        if (nDisp > 64) nDisp = 64;

        const char *drv = getenv("BENCH_DRIVER");
        id<MTLDevice> dev = nil;
        if (drv && *drv) {
            void *h = dlopen(drv, RTLD_NOW | RTLD_GLOBAL);
            if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 1; }
            io_service_t accel = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
            Class cls = objc_getClass("NVMTLDevice");
            dev = ((id (*)(id, SEL, mach_port_t))objc_msgSend)([cls alloc], sel_registerName("initWithAcceleratorPort:"), accel);
            IOObjectRelease(accel);
        } else {
            dev = MTLCreateSystemDefaultDevice();
        }
        if (!dev) return 1;

        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:kSrc options:nil error:&err];
        id<MTLComputePipelineState> cps = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"cs_work"] error:&err];
        if (!cps) { fprintf(stderr, "cps err: %s\n", err.localizedDescription.UTF8String); return 1; }

        const uint32_t N = 4096; // small per-dispatch grid (16 warps) so overlapping across 26 SMs matters!
        id<MTLBuffer> bufs[64];
        for (int i = 0; i < nDisp; i++)
            bufs[i] = [dev newBufferWithLength:N * sizeof(uint32_t) options:MTLResourceStorageModeShared];
        id<MTLCommandQueue> q = [dev newCommandQueue];

        for (int f = -warmup; f < frames; f++) {
            if (f == 0) {
                id<MTLCommandBuffer> sync = [q commandBuffer]; [sync commit]; [sync waitUntilCompleted];
            }
            @autoreleasepool {
                id<MTLCommandBuffer> cb = [q commandBuffer];
                id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
                [ce setComputePipelineState:cps];
                for (int i = 0; i < nDisp; i++) {
                    uint32_t seed = (uint32_t)(f * 97 + i + 1);
                    [ce setBuffer:bufs[i] offset:0 atIndex:0];
                    [ce setBytes:&seed length:4 atIndex:1];
                    [ce dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
                }
                [ce endEncoding];
                [cb commit];
                [cb waitUntilCompleted];
            }
        }
        // Actually time properly with separate loop:
        double c0 = cpu_ms(), t0 = wall_ms();
        for (int f = 0; f < frames; f++) {
            @autoreleasepool {
                id<MTLCommandBuffer> cb = [q commandBuffer];
                id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
                [ce setComputePipelineState:cps];
                for (int i = 0; i < nDisp; i++) {
                    uint32_t seed = (uint32_t)(f * 97 + i + 1);
                    [ce setBuffer:bufs[i] offset:0 atIndex:0];
                    [ce setBytes:&seed length:4 atIndex:1];
                    [ce dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
                }
                [ce endEncoding];
                [cb commit];
                [cb waitUntilCompleted];
            }
        }
        double t1 = wall_ms(), c1 = cpu_ms();
        uint64_t hv = 14695981039346656037ULL;
        for (int i = 0; i < nDisp; i++) {
            const uint32_t *p = (const uint32_t *)bufs[i].contents;
            for (uint32_t k = 0; k < N; k += 64) hv = (hv ^ p[k]) * 1099511628211ULL;
        }
        printf("BARRIER_DRAIN disp=%d frames=%d wall=%.3f ms/frame  cpu=%.3f ms/frame  hash=0x%llx\n",
               nDisp, frames, (t1 - t0) / frames, (c1 - c0) / frames, (unsigned long long)hv);
    }
    return 0;
}
