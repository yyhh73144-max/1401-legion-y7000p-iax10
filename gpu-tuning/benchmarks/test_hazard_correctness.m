// test_hazard_correctness.m - Adversarial GPU RAW/WAR/WAW hazard correctness test suite.
// Exercises render->compute, compute->render, compute->compute, render->render ping-pong,
// blit->compute/render, and compute->indirect-draw within a SINGLE command buffer across 20 iterations.
// Any missing GPU barrier (e.g. from NVMTL_NO_ORDER_BARRIER=1 or NVMTL_IMAGE_LAYOUT_GENERAL=1)
// will corrupt deterministic checksums vs CPU golden reference!
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static NSString *const kShaderSrc =
@"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct VOut { float4 pos [[position]]; float2 uv; };\n"
"vertex VOut vs_quad(uint vid [[vertex_id]]) {\n"
"    float2 p[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };\n"
"    VOut o;\n"
"    o.pos = float4(p[vid], 0, 1);\n"
"    o.uv = p[vid] * 0.5 + 0.5;\n"
"    return o;\n"
"}\n"
"fragment float4 fs_fill(VOut in [[stage_in]], constant uint &seed [[buffer(0)]]) {\n"
"    uint x = uint(in.pos.x);\n"
"    uint y = uint(in.pos.y);\n"
"    uint v = ((x * 73u + y * 139u + seed * 37u) & 255u);\n"
"    uint g = ((x * 19u ^ y * 53u ^ seed * 17u) & 255u);\n"
"    uint b = ((x + y + seed * 11u) & 255u);\n"
"    return float4(float(v) / 255.0, float(g) / 255.0, float(b) / 255.0, 1.0);\n"
"}\n"
"kernel void cs_tex_to_buf(texture2d<float, access::read> tex [[texture(0)]],\n"
"                          device uint *buf [[buffer(0)]],\n"
"                          constant uint &seed [[buffer(1)]],\n"
"                          uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x >= tex.get_width() || gid.y >= tex.get_height()) return;\n"
"    float4 c = tex.read(gid);\n"
"    uint r = uint(round(c.r * 255.0));\n"
"    uint g = uint(round(c.g * 255.0));\n"
"    uint b = uint(round(c.b * 255.0));\n"
"    uint idx = gid.y * tex.get_width() + gid.x;\n"
"    buf[idx] = (r << 16) | (g << 8) | b ^ (seed * 0x10101u);\n"
"}\n"
"kernel void cs_buf_to_tex(device uint *buf [[buffer(0)]],\n"
"                          texture2d<float, access::write> dst [[texture(0)]],\n"
"                          constant uint &seed [[buffer(1)]],\n"
"                          uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
"    uint idx = gid.y * dst.get_width() + gid.x;\n"
"    uint v = buf[idx] ^ (seed * 0x10101u);\n"
"    uint r = (v >> 16) & 255u;\n"
"    uint g = (v >> 8) & 255u;\n"
"    uint b = v & 255u;\n"
"    float4 out = float4(float((g + 7u) & 255u) / 255.0,\n"
"                        float((b + 13u) & 255u) / 255.0,\n"
"                        float((r + 29u) & 255u) / 255.0, 1.0);\n"
"    dst.write(out, gid);\n"
"    buf[idx] = v + 1u;\n"
"}\n"
"fragment float4 fs_combine(VOut in [[stage_in]],\n"
"                           texture2d<float, access::sample> tex [[texture(0)]],\n"
"                           device const uint *buf [[buffer(0)]],\n"
"                           constant uint &W [[buffer(1)]]) {\n"
"    constexpr sampler s(coord::pixel, filter::nearest, address::clamp_to_edge);\n"
"    float4 c = tex.sample(s, in.pos.xy);\n"
"    uint x = uint(in.pos.x);\n"
"    uint y = uint(in.pos.y);\n"
"    uint bv = buf[y * W + x];\n"
"    uint r = (uint(round(c.r * 255.0)) ^ (bv & 255u)) & 255u;\n"
"    uint g = (uint(round(c.g * 255.0)) ^ ((bv >> 8) & 255u)) & 255u;\n"
"    uint b = (uint(round(c.b * 255.0)) ^ ((bv >> 16) & 255u)) & 255u;\n"
"    return float4(float(r) / 255.0, float(g) / 255.0, float(b) / 255.0, 1.0);\n"
"}\n"
"struct DrawArgs { uint vcount; uint icount; uint vstart; uint binst; };\n"
"kernel void cs_write_indirect(device DrawArgs *args [[buffer(0)]], uint tid [[thread_position_in_grid]]) {\n"
"    if (tid == 0) { args[0] = { 3u, 1u, 0u, 0u }; }\n"
"}\n"
"fragment float4 fs_copy_indirect(VOut in [[stage_in]],\n"
"                                 texture2d<float, access::sample> tex [[texture(0)]]) {\n"
"    constexpr sampler s(coord::pixel, filter::nearest, address::clamp_to_edge);\n"
"    float4 c = tex.sample(s, in.pos.xy);\n"
"    uint r = (uint(round(c.r * 255.0)) + 3u) & 255u;\n"
"    uint g = (uint(round(c.g * 255.0)) + 5u) & 255u;\n"
"    uint b = (uint(round(c.b * 255.0)) + 7u) & 255u;\n"
"    return float4(float(r) / 255.0, float(g) / 255.0, float(b) / 255.0, 1.0);\n"
"}\n";

static void expected_pixel(uint32_t x, uint32_t y, uint32_t seed, uint8_t out[4]) {
    uint32_t r0 = (x * 73u + y * 139u + seed * 37u) & 255u;
    uint32_t g0 = (x * 19u ^ y * 53u ^ seed * 17u) & 255u;
    uint32_t b0 = (x + y + seed * 11u) & 255u;
    // Note operator precedence in Metal: (r << 16) | (g << 8) | b ^ (seed * 0x10101u)
    // In C/Metal '^' has higher precedence than '|', so: (r << 16) | (g << 8) | (b ^ (seed * 0x10101u))
    uint32_t raw = (r0 << 16) | (g0 << 8) | (b0 ^ (seed * 0x10101u));
    uint32_t v = raw ^ (seed * 0x10101u);
    uint32_t r1 = (v >> 16) & 255u, g1 = (v >> 8) & 255u, b1 = v & 255u;
    uint32_t cr = (g1 + 7u) & 255u;
    uint32_t cg = (b1 + 13u) & 255u;
    uint32_t cb = (r1 + 29u) & 255u;
    uint32_t bv = v + 1u;
    uint32_t r2 = (cr ^ (bv & 255u)) & 255u;
    uint32_t g2 = (cg ^ ((bv >> 8) & 255u)) & 255u;
    uint32_t b2 = (cb ^ ((bv >> 16) & 255u)) & 255u;
    out[0] = (uint8_t)((r2 + 3u) & 255u);
    out[1] = (uint8_t)((g2 + 5u) & 255u);
    out[2] = (uint8_t)((b2 + 7u) & 255u);
    out[3] = 255u;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        int rounds = argc > 1 ? atoi(argv[1]) : 25;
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
        if (!dev) { fprintf(stderr, "NO MTLDevice\n"); return 1; }

        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:kShaderSrc options:nil error:&err];
        if (!lib) { fprintf(stderr, "compile err: %s\n", err.localizedDescription.UTF8String); return 1; }

        id<MTLRenderPipelineState> (^mkRender)(NSString *) = ^(NSString *fn) {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [lib newFunctionWithName:@"vs_quad"];
            d.fragmentFunction = [lib newFunctionWithName:fn];
            d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            NSError *e = nil;
            id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
            if (!p) { fprintf(stderr, "pso %s err: %s\n", fn.UTF8String, e.localizedDescription.UTF8String); exit(1); }
            return p;
        };
        id<MTLComputePipelineState> (^mkComp)(NSString *) = ^(NSString *fn) {
            NSError *e = nil;
            id<MTLComputePipelineState> p = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:fn] error:&e];
            if (!p) { fprintf(stderr, "cpso %s err: %s\n", fn.UTF8String, e.localizedDescription.UTF8String); exit(1); }
            return p;
        };

        id<MTLRenderPipelineState> rpFill = mkRender(@"fs_fill");
        id<MTLRenderPipelineState> rpComb = mkRender(@"fs_combine");
        id<MTLRenderPipelineState> rpInd  = mkRender(@"fs_copy_indirect");
        id<MTLComputePipelineState> cpT2B = mkComp(@"cs_tex_to_buf");
        id<MTLComputePipelineState> cpB2T = mkComp(@"cs_buf_to_tex");
        id<MTLComputePipelineState> cpInd = mkComp(@"cs_write_indirect");

        const uint32_t W = 1024, H = 1024;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:W height:H mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> t1 = [dev newTextureWithDescriptor:td];
        id<MTLTexture> t2 = [dev newTextureWithDescriptor:td];
        id<MTLTexture> t3 = [dev newTextureWithDescriptor:td];
        td.storageMode = MTLStorageModeShared;
        id<MTLTexture> tOut = [dev newTextureWithDescriptor:td];

        id<MTLBuffer> workBuf = [dev newBufferWithLength:(size_t)W * H * sizeof(uint32_t) options:MTLResourceStorageModePrivate];
        id<MTLBuffer> indBuf  = [dev newBufferWithLength:64 options:MTLResourceStorageModePrivate];
        id<MTLCommandQueue> q = [dev newCommandQueue];
        uint8_t *got = malloc((size_t)W * H * 4);
        int total_mismatches = 0;

        for (int r = 0; r < rounds; r++) {
            @autoreleasepool {
                uint32_t seed = (uint32_t)(r * 13 + 5);
                id<MTLCommandBuffer> cb = [q commandBuffer];

                // 0. Blit-clear indirect buffer to 0 so draw MUST wait for cs_write_indirect
                id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
                [bl fillBuffer:indBuf range:NSMakeRange(0, 64) value:0];
                [bl endEncoding];

                // 1. Render pass 1 -> t1
                MTLRenderPassDescriptor *rpd1 = [MTLRenderPassDescriptor renderPassDescriptor];
                rpd1.colorAttachments[0].texture = t1;
                rpd1.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                rpd1.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> re1 = [cb renderCommandEncoderWithDescriptor:rpd1];
                [re1 setRenderPipelineState:rpFill];
                [re1 setFragmentBytes:&seed length:4 atIndex:0];
                [re1 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                [re1 endEncoding];

                // 2. Compute pass A (render->compute RAW on t1) -> workBuf
                id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
                [ce setComputePipelineState:cpT2B];
                [ce setTexture:t1 atIndex:0];
                [ce setBuffer:workBuf offset:0 atIndex:0];
                [ce setBytes:&seed length:4 atIndex:1];
                [ce dispatchThreads:MTLSizeMake(W, H, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];

                // 3. Compute pass B (compute->compute RAW/WAW on workBuf inside SAME encoder) -> t2
                [ce setComputePipelineState:cpB2T];
                [ce setBuffer:workBuf offset:0 atIndex:0];
                [ce setTexture:t2 atIndex:0];
                [ce setBytes:&seed length:4 atIndex:1];
                [ce dispatchThreads:MTLSizeMake(W, H, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];

                // 4. Compute pass C (blit->compute WAW on indBuf) -> indBuf
                [ce setComputePipelineState:cpInd];
                [ce setBuffer:indBuf offset:0 atIndex:0];
                [ce dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
                [ce endEncoding];

                // 5. Render pass 2 (compute->render RAW on t2 & workBuf) -> t3
                MTLRenderPassDescriptor *rpd2 = [MTLRenderPassDescriptor renderPassDescriptor];
                rpd2.colorAttachments[0].texture = t3;
                rpd2.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                rpd2.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> re2 = [cb renderCommandEncoderWithDescriptor:rpd2];
                [re2 setRenderPipelineState:rpComb];
                [re2 setFragmentTexture:t2 atIndex:0];
                [re2 setFragmentBuffer:workBuf offset:0 atIndex:0];
                [re2 setFragmentBytes:&W length:4 atIndex:1];
                [re2 drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                [re2 endEncoding];

                // 6. Render pass 3 (render->render RAW on t3 + compute->indirect RAW on indBuf) -> tOut
                MTLRenderPassDescriptor *rpd3 = [MTLRenderPassDescriptor renderPassDescriptor];
                rpd3.colorAttachments[0].texture = tOut;
                rpd3.colorAttachments[0].loadAction = MTLLoadActionClear;
                rpd3.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
                rpd3.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> re3 = [cb renderCommandEncoderWithDescriptor:rpd3];
                [re3 setRenderPipelineState:rpInd];
                [re3 setFragmentTexture:t3 atIndex:0];
                [re3 drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:indBuf indirectBufferOffset:0];
                [re3 endEncoding];

                [cb commit];
                [cb waitUntilCompleted];

                [tOut getBytes:got bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
                int bad = 0;
                for (uint32_t y = 0; y < H; y += 7) {
                    for (uint32_t x = 0; x < W; x += 7) {
                        uint8_t exp[4];
                        expected_pixel(x, y, seed, exp);
                        const uint8_t *p = got + ((size_t)y * W + x) * 4;
                        if (p[0] != exp[0] || p[1] != exp[1] || p[2] != exp[2] || p[3] != exp[3]) {
                            if (bad < 3) {
                                fprintf(stderr, "MISMATCH round=%d (%u,%u): got=(%u,%u,%u,%u) exp=(%u,%u,%u,%u)\n",
                                        r, x, y, p[0], p[1], p[2], p[3], exp[0], exp[1], exp[2], exp[3]);
                            }
                            bad++;
                        }
                    }
                }
                total_mismatches += bad;
            }
        }
        free(got);
        printf("HAZARD_TEST rounds=%d total_mismatches=%d status=%s\n", rounds, total_mismatches, total_mismatches == 0 ? "PASS" : "FAIL");
        return total_mismatches == 0 ? 0 : 2;
    }
}
