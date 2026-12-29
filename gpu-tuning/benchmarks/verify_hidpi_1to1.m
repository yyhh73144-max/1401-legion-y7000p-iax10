// verify_hidpi_1to1.m - Independent verifier check: proves Layer 3 HW pixel-linear filter
// produces 100.00% bit-exact output (0 LSB delta, zero blur) on 1:1 pixel-center (x+0.5, y+0.5)
// HiDPI glyph/UI sampling across a full 3200x2000 texture.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static NSString *const kSrc =
@"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct VOut { float4 pos [[position]]; };\n"
"vertex VOut vs_tri(uint vid [[vertex_id]]) {\n"
"    float2 p[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };\n"
"    VOut o; o.pos = float4(p[vid], 0, 1); return o;\n"
"}\n"
"fragment float4 fs_hidpi_1to1(VOut in [[stage_in]], texture2d<float, access::sample> tex [[texture(0)]]) {\n"
"    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge, mip_filter::none);\n"
"    return tex.sample(s, in.pos.xy);\n"
"}\n";

int main(void) {
    @autoreleasepool {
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
        if (!lib) { fprintf(stderr, "lib err: %s\n", err.localizedDescription.UTF8String); return 1; }
        MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
        d.vertexFunction = [lib newFunctionWithName:@"vs_tri"];
        d.fragmentFunction = [lib newFunctionWithName:@"fs_hidpi_1to1"];
        d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        id<MTLRenderPipelineState> pso = [dev newRenderPipelineStateWithDescriptor:d error:&err];
        if (!pso) { fprintf(stderr, "pso err: %s\n", err.localizedDescription.UTF8String); return 1; }

        const NSUInteger W = 3200, H = 2000;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
        td.storageMode = MTLStorageModeShared;
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        id<MTLTexture> src = [dev newTextureWithDescriptor:td];
        id<MTLTexture> dst = [dev newTextureWithDescriptor:td];

        uint32_t *inBuf = malloc(W * H * 4);
        uint32_t *outBuf = malloc(W * H * 4);
        // 1-pixel high-contrast checkerboard + thin 1px glyph strokes across entire 3200x2000 HiDPI plane
        for (NSUInteger y = 0; y < H; y++) {
            for (NSUInteger x = 0; x < W; x++) {
                uint8_t v = ((x ^ y) & 1) ? 255 : 0;
                if ((x % 17 == 0) || (y % 13 == 0)) v = (uint8_t)((x * 37 + y * 53) & 255);
                inBuf[y * W + x] = 0xff000000u | ((uint32_t)v << 16) | ((uint32_t)(255 - v) << 8) | v;
            }
        }
        [src replaceRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0 withBytes:inBuf bytesPerRow:W * 4];

        id<MTLCommandQueue> q = [dev newCommandQueue];
        id<MTLCommandBuffer> cb = [q commandBuffer];
        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = dst;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.5, 0.25, 0.75, 1.0);
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
        [re setRenderPipelineState:pso];
        [re setFragmentTexture:src atIndex:0];
        [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [re endEncoding];
        [cb commit];
        [cb waitUntilCompleted];

        [dst getBytes:outBuf bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
        size_t diffPx = 0;
        for (size_t i = 0; i < W * H; i++) {
            if (outBuf[i] != inBuf[i]) { if (diffPx < 8) printf("  diff@(%zu,%zu) in=0x%08x out=0x%08x\n", i%W, i/W, inBuf[i], outBuf[i]); diffPx++; }
        }
        printf("HIDPI_3200x2000_1TO1 diff_pixels=%zu/%zu status=%s\n", diffPx, (size_t)(W * H), diffPx == 0 ? "PASS" : "FAIL");
        free(inBuf);
        free(outBuf);
        return diffPx == 0 ? 0 : 2;
    }
}
