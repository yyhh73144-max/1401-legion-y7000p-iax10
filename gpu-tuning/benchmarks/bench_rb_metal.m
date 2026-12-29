// bench_rb_metal.m - Reproducible 3200x2000 HiDPI RenderBox/LiquidGlass/WindowServer Metal microbenchmark.
// Exercises all 6 observed hotspots simultaneously with pixel-hash correctness verification:
//   1. nvmtlSamplerPipeline (pixel-coordinate linear & nearest samplers across encoders & switches)
//   2. nvmtlBindSamplerPipeline (high-frequency indexed UI draws + pipeline/sampler rebinds)
//   3. nvmtl_snapshot_set_c -> nvk_AllocateDescriptorSets & nvmtl_address_snapshot (per-draw uniform + tex changes)
//   4. nvmtl_vk_cmd_begin_pass (24 dynamic-rendering passes/frame under NVMTL_HAZARD=1)
//   5. nvk_CmdDrawIndexed (240 indexed draws/frame reusing vertex/index buffers + triangle topology)
//   6. nvmtl_gsub_finish (multi-CB commit/wait/retire + GPU pipeline barrier stalls)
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

typedef struct { float x, y, u, v; } UIVert;
typedef struct { float tint[4]; float rect[4]; float radius; float pad[3]; } UIUniform;

static NSString *const kShaderSrc = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct UIVert { float2 pos [[attribute(0)]]; float2 uv [[attribute(1)]]; };\n"
"struct UIUniform { float4 tint; float4 rect; float radius; float3 pad; };\n"
"struct VOut { float4 pos [[position]]; float2 uv; float2 px; };\n"
"vertex VOut ui_vs(UIVert in [[stage_in]], constant UIUniform &u [[buffer(1)]]) {\n"
"    VOut o;\n"
"    float2 p = u.rect.xy + in.pos * u.rect.zw;\n"
"    o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);\n"
"    o.uv = in.uv;\n"
"    o.px = in.uv * float2(512.0, 512.0);\n"
"    return o;\n"
"}\n"
"fragment float4 ui_blur_fs(VOut in [[stage_in]], constant UIUniform &u [[buffer(0)]],\n"
"                           texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"    float4 acc = float4(0.0);\n"
"    float wsum = 0.0;\n"
"    for (int k = -3; k <= 3; k++) {\n"
"        float w = 1.0 - abs(float(k)) * 0.22;\n"
"        acc += tex.sample(s, in.px + float2(float(k) * u.radius, float(k) * 0.5)) * w;\n"
"        wsum += w;\n"
"    }\n"
"    return (acc / wsum) * u.tint;\n"
"}\n"
"fragment float4 ui_card_fs(VOut in [[stage_in]], constant UIUniform &u [[buffer(0)]],\n"
"                           texture2d<float> tex [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"    float4 c = tex.sample(s, in.px);\n"
"    return mix(c, u.tint, 0.35);\n"
"}\n"
"kernel void ui_post_cs(texture2d<float, access::read> src [[texture(0)]],\n"
"                       texture2d<float, access::write> dst [[texture(1)]],\n"
"                       constant UIUniform &u [[buffer(0)]],\n"
"                       uint2 gid [[thread_position_in_grid]]) {\n"
"    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;\n"
"    float4 c = src.read(gid);\n"
"    dst.write(clamp(c * u.tint + float4(0.01, 0.01, 0.01, 0.0), 0.0, 1.0), gid);\n"
"}\n";

int main(int argc, char **argv) {
    @autoreleasepool {
        int frames = argc > 1 ? atoi(argv[1]) : 40;
        int warmup = argc > 2 ? atoi(argv[2]) : 6;
        // Mode: 0=combined (passes+draws+pixel-samplers+compute), 1=cpu-draw-heavy (600 small draws), 2=gpu-blur-heavy (fullscreen 3200x2000 pixel-sampler passes)
        int mode = argc > 3 ? atoi(argv[3]) : 0;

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

        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:kShaderSrc options:nil error:&err];
        if (!lib) { fprintf(stderr, "lib err: %s\n", err.description.UTF8String); return 2; }

        MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
        vd.attributes[0].format = MTLVertexFormatFloat2; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0;
        vd.attributes[1].format = MTLVertexFormatFloat2; vd.attributes[1].offset = 8; vd.attributes[1].bufferIndex = 0;
        vd.layouts[0].stride = sizeof(UIVert);

        MTLRenderPipelineDescriptor *rpd = [MTLRenderPipelineDescriptor new];
        rpd.vertexDescriptor = vd;
        rpd.vertexFunction = [lib newFunctionWithName:@"ui_vs"];
        rpd.fragmentFunction = [lib newFunctionWithName:@"ui_blur_fs"];
        rpd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        rpd.colorAttachments[0].blendingEnabled = YES;
        rpd.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        rpd.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        id<MTLRenderPipelineState> psBlur = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
        if (!psBlur) { fprintf(stderr, "psBlur err: %s\n", err.description.UTF8String); return 3; }

        rpd.fragmentFunction = [lib newFunctionWithName:@"ui_card_fs"];
        id<MTLRenderPipelineState> psCard = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
        if (!psCard) { fprintf(stderr, "psCard err: %s\n", err.description.UTF8String); return 4; }

        id<MTLComputePipelineState> cpsPost = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"ui_post_cs"] error:&err];
        if (!cpsPost) { fprintf(stderr, "cpsPost err: %s\n", err.description.UTF8String); return 5; }

        // Two pixel-coordinate samplers (linear + nearest) — exactly what RenderBox/CoreImage use
        MTLSamplerDescriptor *sdLin = [MTLSamplerDescriptor new];
        sdLin.normalizedCoordinates = NO;
        sdLin.minFilter = sdLin.magFilter = MTLSamplerMinMagFilterLinear;
        sdLin.sAddressMode = sdLin.tAddressMode = MTLSamplerAddressModeClampToEdge;
        id<MTLSamplerState> sampPixLin = [dev newSamplerStateWithDescriptor:sdLin];

        MTLSamplerDescriptor *sdNear = [MTLSamplerDescriptor new];
        sdNear.normalizedCoordinates = NO;
        sdNear.minFilter = sdNear.magFilter = MTLSamplerMinMagFilterNearest;
        sdNear.sAddressMode = sdNear.tAddressMode = MTLSamplerAddressModeClampToEdge;
        id<MTLSamplerState> sampPixNear = [dev newSamplerStateWithDescriptor:sdNear];

        UIVert verts[4] = { {0,0,0,0}, {1,0,1,0}, {0,1,0,1}, {1,1,1,1} };
        uint16_t inds[6] = { 0,1,2, 2,1,3 };
        id<MTLBuffer> vbuf = [dev newBufferWithBytes:verts length:sizeof(verts) options:MTLResourceStorageModeShared];
        id<MTLBuffer> ibuf = [dev newBufferWithBytes:inds length:sizeof(inds) options:MTLResourceStorageModeShared];

        // 8 distinct source textures (512x512 BGRA8) with deterministic patterns
        id<MTLTexture> srcTex[8];
        uint32_t *tmp = malloc(512 * 512 * 4);
        for (int t = 0; t < 8; t++) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:512 height:512 mipmapped:NO];
            td.usage = MTLTextureUsageShaderRead;
            srcTex[t] = [dev newTextureWithDescriptor:td];
            for (int y = 0; y < 512; y++)
                for (int x = 0; x < 512; x++) {
                    uint8_t r = (uint8_t)((x + t * 29) & 255);
                    uint8_t g = (uint8_t)((y + t * 47) & 255);
                    uint8_t b = (uint8_t)(((x ^ y) + t * 13) & 255);
                    tmp[y * 512 + x] = (0xffu << 24) | ((uint32_t)r << 16) | ((uint32_t)g << 8) | b;
                }
            [srcTex[t] replaceRegion:MTLRegionMake2D(0, 0, 512, 512) mipmapLevel:0 withBytes:tmp bytesPerRow:512 * 4];
        }
        free(tmp);

        // Render targets: 4 independent offscreen tiles (800x500) + main 3200x2000 HiDPI target + post output
        id<MTLTexture> tiles[4];
        for (int i = 0; i < 4; i++) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:800 height:500 mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            tiles[i] = [dev newTextureWithDescriptor:td];
        }
        MTLTextureDescriptor *mtd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:3200 height:2000 mipmapped:NO];
        mtd.storageMode = MTLStorageModePrivate;
        mtd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        id<MTLTexture> mainRT = [dev newTextureWithDescriptor:mtd];
        id<MTLTexture> postRT = [dev newTextureWithDescriptor:mtd];

        id<MTLCommandQueue> q = [dev newCommandQueue];

        int nPasses = (mode == 1) ? 16 : (mode == 2) ? 8 : 12;
        int drawsPerPass = (mode == 1) ? 40 : (mode == 2) ? 4 : 16;

        for (int f = -warmup; f < frames; f++) {
            if (f == 0) {
                // Ensure warmup completed
                id<MTLCommandBuffer> sync = [q commandBuffer]; [sync commit]; [sync waitUntilCompleted];
            }
            @autoreleasepool {
                double t0_dummy = 0; (void)t0_dummy;
                // Record work
                id<MTLCommandBuffer> cb = [q commandBuffer];
                for (int p = 0; p < nPasses; p++) {
                    id<MTLTexture> target = (mode == 2) ? mainRT : tiles[p & 3];
                    MTLRenderPassDescriptor *rpdPass = [MTLRenderPassDescriptor renderPassDescriptor];
                    rpdPass.colorAttachments[0].texture = target;
                    rpdPass.colorAttachments[0].loadAction = (p < 4 && mode != 2) ? MTLLoadActionClear : (p == 0 ? MTLLoadActionClear : MTLLoadActionLoad);
                    rpdPass.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.08, 0.12, 1.0);
                    rpdPass.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpdPass];
                    [enc setVertexBuffer:vbuf offset:0 atIndex:0];
                    for (int d = 0; d < drawsPerPass; d++) {
                        BOOL useBlur = (mode == 2) ? YES : ((d & 1) == 0);
                        [enc setRenderPipelineState:useBlur ? psBlur : psCard];
                        [enc setFragmentSamplerState:useBlur ? sampPixLin : sampPixNear atIndex:0];
                        [enc setFragmentTexture:srcTex[(p + d) & 7] atIndex:0];
                        UIUniform u;
                        u.tint[0] = 0.85f; u.tint[1] = 0.90f; u.tint[2] = 0.95f; u.tint[3] = 0.75f;
                        if (mode == 2) {
                            u.rect[0] = 0.0f; u.rect[1] = 0.0f; u.rect[2] = 1.0f; u.rect[3] = 1.0f;
                        } else {
                            u.rect[0] = (float)(d % 8) * 0.11f; u.rect[1] = (float)((d / 8) % 5) * 0.18f;
                            u.rect[2] = 0.18f; u.rect[3] = 0.22f;
                        }
                        u.radius = 2.0f + (float)((f + d) & 3);
                        u.pad[0] = u.pad[1] = u.pad[2] = 0.0f;
                        [enc setVertexBytes:&u length:sizeof(u) atIndex:1];
                        [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
                        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:ibuf indexBufferOffset:0];
                    }
                    [enc endEncoding];
                }
                // Composite tiles onto 3200x2000 mainRT
                if (mode != 2) {
                    MTLRenderPassDescriptor *rpdMain = [MTLRenderPassDescriptor renderPassDescriptor];
                    rpdMain.colorAttachments[0].texture = mainRT;
                    rpdMain.colorAttachments[0].loadAction = MTLLoadActionClear;
                    rpdMain.colorAttachments[0].clearColor = MTLClearColorMake(0.02, 0.02, 0.04, 1.0);
                    rpdMain.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpdMain];
                    [enc setRenderPipelineState:psBlur];
                    [enc setVertexBuffer:vbuf offset:0 atIndex:0];
                    [enc setFragmentSamplerState:sampPixLin atIndex:0];
                    for (int t = 0; t < 4; t++) {
                        [enc setFragmentTexture:tiles[t] atIndex:0];
                        UIUniform u = { {1,1,1,1}, { (t & 1) * 0.5f, (t >> 1) * 0.5f, 0.5f, 0.5f }, 1.5f, {0,0,0} };
                        [enc setVertexBytes:&u length:sizeof(u) atIndex:1];
                        [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
                        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:ibuf indexBufferOffset:0];
                    }
                    [enc endEncoding];
                }
                // Post compute pass (tests render->compute ordering & hazard tracking!)
                id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
                [ce setComputePipelineState:cpsPost];
                [ce setTexture:mainRT atIndex:0];
                [ce setTexture:postRT atIndex:1];
                UIUniform cu = { {0.98f, 0.99f, 1.0f, 1.0f}, {0,0,1,1}, 0, {0,0,0} };
                [ce setBytes:&cu length:sizeof(cu) atIndex:0];
                [ce dispatchThreads:MTLSizeMake(3200, 2000, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
                [ce endEncoding];

                [cb commit];
                [cb waitUntilCompleted];
            }
            if (f == -1) {
                // Start timers right before f == 0
            }
        }
        // Re-run cleanly with timers outside loop!
        id<MTLCommandBuffer> s0 = [q commandBuffer]; [s0 commit]; [s0 waitUntilCompleted];
        double c0 = cpu_ms(), t0 = wall_ms();
        for (int f = 0; f < frames; f++) {
            @autoreleasepool {
                id<MTLCommandBuffer> cb = [q commandBuffer];
                for (int p = 0; p < nPasses; p++) {
                    id<MTLTexture> target = (mode == 2) ? mainRT : tiles[p & 3];
                    MTLRenderPassDescriptor *rpdPass = [MTLRenderPassDescriptor renderPassDescriptor];
                    rpdPass.colorAttachments[0].texture = target;
                    rpdPass.colorAttachments[0].loadAction = (p < 4 && mode != 2) ? MTLLoadActionClear : (p == 0 ? MTLLoadActionClear : MTLLoadActionLoad);
                    rpdPass.colorAttachments[0].clearColor = MTLClearColorMake(0.05, 0.08, 0.12, 1.0);
                    rpdPass.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpdPass];
                    [enc setVertexBuffer:vbuf offset:0 atIndex:0];
                    for (int d = 0; d < drawsPerPass; d++) {
                        BOOL useBlur = (mode == 2) ? YES : ((d & 1) == 0);
                        [enc setRenderPipelineState:useBlur ? psBlur : psCard];
                        [enc setFragmentSamplerState:useBlur ? sampPixLin : sampPixNear atIndex:0];
                        [enc setFragmentTexture:srcTex[(p + d) & 7] atIndex:0];
                        UIUniform u;
                        u.tint[0] = 0.85f; u.tint[1] = 0.90f; u.tint[2] = 0.95f; u.tint[3] = 0.75f;
                        if (mode == 2) {
                            u.rect[0] = 0.0f; u.rect[1] = 0.0f; u.rect[2] = 1.0f; u.rect[3] = 1.0f;
                        } else {
                            u.rect[0] = (float)(d % 8) * 0.11f; u.rect[1] = (float)((d / 8) % 5) * 0.18f;
                            u.rect[2] = 0.18f; u.rect[3] = 0.22f;
                        }
                        u.radius = 2.0f + (float)((f + d) & 3);
                        u.pad[0] = u.pad[1] = u.pad[2] = 0.0f;
                        [enc setVertexBytes:&u length:sizeof(u) atIndex:1];
                        [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
                        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:ibuf indexBufferOffset:0];
                    }
                    [enc endEncoding];
                }
                if (mode != 2) {
                    MTLRenderPassDescriptor *rpdMain = [MTLRenderPassDescriptor renderPassDescriptor];
                    rpdMain.colorAttachments[0].texture = mainRT;
                    rpdMain.colorAttachments[0].loadAction = MTLLoadActionClear;
                    rpdMain.colorAttachments[0].clearColor = MTLClearColorMake(0.02, 0.02, 0.04, 1.0);
                    rpdMain.colorAttachments[0].storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpdMain];
                    [enc setRenderPipelineState:psBlur];
                    [enc setVertexBuffer:vbuf offset:0 atIndex:0];
                    [enc setFragmentSamplerState:sampPixLin atIndex:0];
                    for (int t = 0; t < 4; t++) {
                        [enc setFragmentTexture:tiles[t] atIndex:0];
                        UIUniform u = { {1,1,1,1}, { (t & 1) * 0.5f, (t >> 1) * 0.5f, 0.5f, 0.5f }, 1.5f, {0,0,0} };
                        [enc setVertexBytes:&u length:sizeof(u) atIndex:1];
                        [enc setFragmentBytes:&u length:sizeof(u) atIndex:0];
                        [enc drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:ibuf indexBufferOffset:0];
                    }
                    [enc endEncoding];
                }
                id<MTLComputeCommandEncoder> ce = [cb computeCommandEncoder];
                [ce setComputePipelineState:cpsPost];
                [ce setTexture:mainRT atIndex:0];
                [ce setTexture:postRT atIndex:1];
                UIUniform cu = { {0.98f, 0.99f, 1.0f, 1.0f}, {0,0,1,1}, 0, {0,0,0} };
                [ce setBytes:&cu length:sizeof(cu) atIndex:0];
                [ce dispatchThreads:MTLSizeMake(3200, 2000, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
                [ce endEncoding];

                [cb commit];
                [cb waitUntilCompleted];
            }
        }
        double t1 = wall_ms(), c1 = cpu_ms();

        // Read back a 512x512 region via blit to shared buffer for pixel-hash verification
        size_t rb = 512 * 4, sz = 512 * rb;
        id<MTLBuffer> readBuf = [dev newBufferWithLength:sz options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> rcb = [q commandBuffer];
        id<MTLBlitCommandEncoder> be = [rcb blitCommandEncoder];
        [be copyFromTexture:postRT sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(100, 100, 0) sourceSize:MTLSizeMake(512, 512, 1) toBuffer:readBuf destinationOffset:0 destinationBytesPerRow:rb destinationBytesPerImage:sz];
        [be endEncoding];
        [rcb commit]; [rcb waitUntilCompleted];
        const uint8_t *b = (const uint8_t *)readBuf.contents;
        uint64_t hv = 14695981039346656037ULL;
        size_t nz = 0;
        for (size_t i = 0; i < sz; i += 16) { hv = (hv ^ b[i]) * 1099511628211ULL; if (b[i]) nz++; }
        printf("METAL_UI mode=%d frames=%d wall=%.3f ms/frame  cpu=%.3f ms/frame  fps=%.1f  hash=0x%llx nz=%zu\n",
               mode, frames, (t1 - t0) / frames, (c1 - c0) / frames, frames * 1000.0 / (t1 - t0), (unsigned long long)hv, nz);
    }
    return 0;
}
