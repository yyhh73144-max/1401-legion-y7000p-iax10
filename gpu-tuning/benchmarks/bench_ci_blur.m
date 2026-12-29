// bench_ci_blur.m - Self-contained CoreImage GPU blur + color filter benchmark with pixel hash.
// Runs on the live /Library/GPUBundles NVMTLDriver (supports NVMTL_PROCESS_ENV=1 config A/B).
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CoreImage/CoreImage.h>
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

int main(int argc, char **argv) {
    @autoreleasepool {
        int frames = argc > 1 ? atoi(argv[1]) : 40;
        int warmup = argc > 2 ? atoi(argv[2]) : 5;
        int W = argc > 3 ? atoi(argv[3]) : 1600;
        int H = argc > 4 ? atoi(argv[4]) : 1000;

        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) { fprintf(stderr, "NO MTLDevice\n"); return 1; }
        id<MTLCommandQueue> q = [dev newCommandQueue];
        CIContext *ci = [CIContext contextWithMTLCommandQueue:q options:@{
            kCIContextWorkingFormat: @(kCIFormatRGBAh),
            kCIContextCacheIntermediates: @NO,
        }];

        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModeShared;
        id<MTLTexture> src = [dev newTextureWithDescriptor:td];
        id<MTLTexture> dst = [dev newTextureWithDescriptor:td];

        uint8_t *buf = malloc((size_t)W * H * 4);
        for (int y = 0; y < H; y++) {
            for (int x = 0; x < W; x++) {
                size_t i = ((size_t)y * W + x) * 4;
                buf[i+0] = (uint8_t)((x * 3 + y) & 255);
                buf[i+1] = (uint8_t)((x + y * 5) & 255);
                buf[i+2] = (uint8_t)(((x ^ y) * 7) & 255);
                buf[i+3] = 255;
            }
        }
        [src replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:buf bytesPerRow:W * 4];
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CIImage *ciSrc = [CIImage imageWithMTLTexture:src options:@{ kCIImageColorSpace: (__bridge id)cs }];

        void (^render_one)(int) = ^(int idx) {
            double radius = 12.0 + (idx % 4) * 2.0;
            CIImage *clamped = [ciSrc imageByClampingToExtent];
            CIFilter *blur = [CIFilter filterWithName:@"CIGaussianBlur"];
            [blur setValue:clamped forKey:kCIInputImageKey];
            [blur setValue:@(radius) forKey:kCIInputRadiusKey];
            CIFilter *cc = [CIFilter filterWithName:@"CIColorControls"];
            [cc setValue:blur.outputImage forKey:kCIInputImageKey];
            [cc setValue:@(1.15) forKey:kCIInputSaturationKey];
            [cc setValue:@(1.05) forKey:kCIInputContrastKey];
            CIImage *outImg = [cc.outputImage imageByCroppingToRect:CGRectMake(0, 0, W, H)];

            id<MTLCommandBuffer> cb = [q commandBuffer];
            [ci render:outImg toMTLTexture:dst commandBuffer:cb bounds:CGRectMake(0, 0, W, H) colorSpace:cs];
            [cb commit];
            [cb waitUntilCompleted];
        };

        for (int i = 0; i < warmup; i++) @autoreleasepool { render_one(i); }

        double c0 = cpu_ms(), t0 = wall_ms();
        for (int i = 0; i < frames; i++) @autoreleasepool { render_one(i); }
        double t1 = wall_ms(), c1 = cpu_ms();

        [dst getBytes:buf bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        uint64_t hv = 14695981039346656037ULL;
        size_t nz = 0;
        for (size_t i = 0; i < (size_t)W * H * 4; i += 16) {
            hv = (hv ^ buf[i]) * 1099511628211ULL;
            if (buf[i]) nz++;
        }
        printf("CI_BLUR %dx%d frames=%d wall=%.3f ms/frame  cpu=%.3f ms/frame  hash=0x%llx\n",
               W, H, frames, (t1 - t0) / frames, (c1 - c0) / frames, (unsigned long long)(nz ? hv : 0));
        CGColorSpaceRelease(cs);
        free(buf);
    }
    return 0;
}
