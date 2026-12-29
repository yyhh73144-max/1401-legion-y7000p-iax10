// test_pixel_hw_filter.m - Adversarial correctness & visual parity test for Layer 3
// (fragment pixel-coordinate linear ClampToEdge MipFilter::None -> OpImageSampleExplicitLod(0.0)).
// Test A (MFX_NORMALIZE mip-bleed guard): 512x512 mipmapped texture with mip0=GREEN, mip1..9=RED,
// sampled in a minified 64x64 fragment pass via both constexpr and runtime pixel-coord samplers.
// Must read 100% GREEN (0 red bleed), proving explicit Lod 0.0 prevents implicit-LOD mip selection.
// Test B (visual parity): fractional-offset 7-tap fragment blur dumped to file for exact channel-diff vs SW 4-fetch.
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
// 8x minification: in a 64x64 RT, in.pos.xy * 8.0 spans 0..512 (dCoord/dx = 8 -> implicit LOD = 3!).
"fragment float4 fs_mip_constexpr(VOut in [[stage_in]], texture2d<float, access::sample> tex [[texture(0)]]) {\n"
"    constexpr sampler s(coord::pixel, filter::linear, address::clamp_to_edge, mip_filter::none);\n"
"    return tex.sample(s, in.pos.xy * 8.0);\n"
"}\n"
"fragment float4 fs_mip_runtime(VOut in [[stage_in]], texture2d<float, access::sample> tex [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"    return tex.sample(s, in.pos.xy * 8.0);\n"
"}\n"
"fragment float4 fs_blur7(VOut in [[stage_in]], texture2d<float, access::sample> tex [[texture(0)]], sampler s [[sampler(0)]]) {\n"
"    float2 p = in.pos.xy;\n"
"    float4 acc = tex.sample(s, p) * 0.22;\n"
"    acc += tex.sample(s, p + float2( 1.35,  0.40)) * 0.16;\n"
"    acc += tex.sample(s, p + float2(-1.35, -0.40)) * 0.16;\n"
"    acc += tex.sample(s, p + float2( 2.65, -1.15)) * 0.13;\n"
"    acc += tex.sample(s, p + float2(-2.65,  1.15)) * 0.13;\n"
"    acc += tex.sample(s, p + float2( 0.55,  3.25)) * 0.10;\n"
"    acc += tex.sample(s, p + float2(-0.55, -3.25)) * 0.10;\n"
"    return acc;\n"
"}\n";

int main(int argc, char **argv) {
    @autoreleasepool {
        const char *dumpPath = argc > 1 ? argv[1] : NULL;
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

        id<MTLRenderPipelineState> (^mkPso)(NSString *) = ^(NSString *fn) {
            MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [lib newFunctionWithName:@"vs_tri"];
            d.fragmentFunction = [lib newFunctionWithName:fn];
            d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            NSError *e = nil;
            id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
            if (!p) { fprintf(stderr, "pso %s err: %s\n", fn.UTF8String, e.localizedDescription.UTF8String); exit(1); }
            return p;
        };
        id<MTLRenderPipelineState> pConst = mkPso(@"fs_mip_constexpr");
        id<MTLRenderPipelineState> pRun   = mkPso(@"fs_mip_runtime");
        id<MTLRenderPipelineState> pBlur  = mkPso(@"fs_blur7");

        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.normalizedCoordinates = NO;
        sd.minFilter = MTLSamplerMinMagFilterLinear;
        sd.magFilter = MTLSamplerMinMagFilterLinear;
        sd.mipFilter = MTLSamplerMipFilterNotMipmapped;
        sd.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
        id<MTLSamplerState> pixSamp = [dev newSamplerStateWithDescriptor:sd];

        // Mipmapped 512x512 texture: mip 0 = pure GREEN, mips 1..9 = pure RED
        MTLTextureDescriptor *mtd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:512 height:512 mipmapped:YES];
        mtd.storageMode = MTLStorageModeShared;
        mtd.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> mipTex = [dev newTextureWithDescriptor:mtd];
        uint32_t *tmp = malloc(512 * 512 * 4);
        for (NSUInteger lvl = 0; lvl < mipTex.mipmapLevelCount; lvl++) {
            NSUInteger lw = MAX(1u, 512u >> lvl), lh = MAX(1u, 512u >> lvl);
            uint32_t col = (lvl == 0) ? 0xff00ff00u : 0xff0000ffu; // RGBA8 LE: lvl0=(0,255,0,255), lvl>0=(255,0,0,255)
            for (NSUInteger i = 0; i < lw * lh; i++) tmp[i] = col;
            [mipTex replaceRegion:MTLRegionMake2D(0, 0, lw, lh) mipmapLevel:lvl withBytes:tmp bytesPerRow:lw * 4];
        }

        // Pattern texture for blur7 parity check
        MTLTextureDescriptor *ptd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:256 height:256 mipmapped:NO];
        ptd.storageMode = MTLStorageModeShared;
        ptd.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> patTex = [dev newTextureWithDescriptor:ptd];
        for (int y = 0; y < 256; y++)
            for (int x = 0; x < 256; x++) {
                uint8_t r = (uint8_t)((x * 3 + y) & 255);
                uint8_t g = (uint8_t)((y * 5 + ((x ^ y) & 31)) & 255);
                uint8_t b = (uint8_t)(((x * y) >> 3) & 255);
                tmp[y * 256 + x] = (0xffu << 24) | ((uint32_t)b << 16) | ((uint32_t)g << 8) | r;
            }
        [patTex replaceRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0 withBytes:tmp bytesPerRow:256 * 4];

        MTLTextureDescriptor *otd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
        otd.storageMode = MTLStorageModeShared;
        otd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> outConst = [dev newTextureWithDescriptor:otd];
        id<MTLTexture> outRun   = [dev newTextureWithDescriptor:otd];

        MTLTextureDescriptor *btd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:256 height:256 mipmapped:NO];
        btd.storageMode = MTLStorageModeShared;
        btd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> outBlur  = [dev newTextureWithDescriptor:btd];

        id<MTLCommandQueue> q = [dev newCommandQueue];
        id<MTLCommandBuffer> cb = [q commandBuffer];

        void (^runPass)(id<MTLTexture>, id<MTLRenderPipelineState>, id<MTLTexture>, id<MTLSamplerState>) =
        ^(id<MTLTexture> rt, id<MTLRenderPipelineState> pso, id<MTLTexture> src, id<MTLSamplerState> s) {
            MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
            rpd.colorAttachments[0].texture = rt;
            rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
            rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
            [re setRenderPipelineState:pso];
            [re setFragmentTexture:src atIndex:0];
            if (s) [re setFragmentSamplerState:s atIndex:0];
            [re drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [re endEncoding];
        };
        runPass(outConst, pConst, mipTex, nil);
        runPass(outRun,   pRun,   mipTex, pixSamp);
        runPass(outBlur,  pBlur,  patTex, pixSamp);
        [cb commit];
        [cb waitUntilCompleted];

        uint8_t got[64 * 64 * 4];
        int badConst = 0, badRun = 0;
        [outConst getBytes:got bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
        for (int i = 0; i < 64 * 64; i++) {
            if (got[i*4+0] != 0 || got[i*4+1] != 255 || got[i*4+2] != 0 || got[i*4+3] != 255) badConst++;
        }
        [outRun getBytes:got bytesPerRow:64 * 4 fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
        for (int i = 0; i < 64 * 64; i++) {
            if (got[i*4+0] != 0 || got[i*4+1] != 255 || got[i*4+2] != 0 || got[i*4+3] != 255) badRun++;
        }
        [outBlur getBytes:tmp bytesPerRow:256 * 4 fromRegion:MTLRegionMake2D(0, 0, 256, 256) mipmapLevel:0];
        if (dumpPath) {
            FILE *f = fopen(dumpPath, "wb");
            if (f) { fwrite(tmp, 1, 256 * 256 * 4, f); fclose(f); }
        }
        printf("MIP_BLEED_TEST constexpr_bad=%d/4096 runtime_bad=%d/4096 status=%s\n",
               badConst, badRun, (badConst == 0 && badRun == 0) ? "PASS" : "FAIL");
        free(tmp);
        return (badConst == 0 && badRun == 0) ? 0 : 2;
    }
}
