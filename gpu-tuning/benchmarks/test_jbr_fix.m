#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static id<MTLDevice> load_driver(const char *path) {
    if (!path || !*path) return MTLCreateSystemDefaultDevice();
    void *h = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
    if (!h) { fprintf(stderr, "dlopen(%s): %s\n", path, dlerror()); exit(2); }
    io_service_t accel = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("NVAccel"));
    Class cls = objc_getClass("NVMTLDevice");
    id<MTLDevice> dev = ((id (*)(id, SEL, mach_port_t))objc_msgSend)([cls alloc], sel_registerName("initWithAcceleratorPort:"), accel);
    IOObjectRelease(accel);
    return dev;
}

int main(void) {
    @autoreleasepool {
        const char *drv = getenv("BENCH_DRIVER");
        id<MTLDevice> dev = load_driver(drv);
        if (!dev) { fprintf(stderr, "no device\n"); return 2; }
        printf("driver=%s name=%s\n", drv ? drv : "system", dev.name.UTF8String);
        NSURL *url = [NSURL fileURLWithPath:@"/Applications/Android Studio.app/Contents/jbr/Contents/Home/lib/shaders.metallib"];
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithURL:url error:&err];
        if (!lib) { fprintf(stderr, "lib err: %s\n", err.description.UTF8String); return 2; }

        MTLVertexDescriptor *vd = [MTLVertexDescriptor vertexDescriptor];
        vd.attributes[0].format = MTLVertexFormatFloat2; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0;
        vd.attributes[1].format = MTLVertexFormatFloat2; vd.attributes[1].offset = 8; vd.attributes[1].bufferIndex = 0;
        vd.layouts[0].stride = 16;
        MTLRenderPipelineDescriptor *rpd = [MTLRenderPipelineDescriptor new];
        rpd.vertexFunction = [lib newFunctionWithName:@"vert_txt_col"];
        rpd.fragmentFunction = [lib newFunctionWithName:@"frag_txt_col"];
        rpd.vertexDescriptor = vd;
        rpd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        rpd.colorAttachments[0].blendingEnabled = NO;
        id<MTLRenderPipelineState> ps = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
        if (!ps) { fprintf(stderr, "pso err: %s\n", err.description.UTF8String); return 2; }

        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatA8Unorm width:256 height:160 mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
        uint8_t zero[256 * 160]; memset(zero, 0, sizeof zero);
        [tex replaceRegion:MTLRegionMake2D(0, 0, 256, 160) mipmapLevel:0 withBytes:zero bytesPerRow:256];
        uint8_t v223_127 = 0x11, v224_127 = 0x22, v223_128 = 0x33, v224_128 = 0x44;
        [tex replaceRegion:MTLRegionMake2D(223, 127, 1, 1) mipmapLevel:0 withBytes:&v223_127 bytesPerRow:1];
        [tex replaceRegion:MTLRegionMake2D(224, 127, 1, 1) mipmapLevel:0 withBytes:&v224_127 bytesPerRow:1];
        [tex replaceRegion:MTLRegionMake2D(223, 128, 1, 1) mipmapLevel:0 withBytes:&v223_128 bytesPerRow:1];
        [tex replaceRegion:MTLRegionMake2D(224, 128, 1, 1) mipmapLevel:0 withBytes:&v224_128 bytesPerRow:1];

        MTLTextureDescriptor *rtd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:16 height:16 mipmapped:NO];
        rtd.storageMode = MTLStorageModePrivate; rtd.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> rt = [dev newTextureWithDescriptor:rtd];
        MTLSamplerDescriptor *sdN = [MTLSamplerDescriptor new];
        sdN.minFilter = MTLSamplerMinMagFilterNearest; sdN.magFilter = MTLSamplerMinMagFilterNearest;
        sdN.sAddressMode = MTLSamplerAddressModeClampToEdge; sdN.tAddressMode = MTLSamplerAddressModeClampToEdge;
        id<MTLSamplerState> sNear = [dev newSamplerStateWithDescriptor:sdN];

        id<MTLCommandQueue> q = [dev newCommandQueue];
        struct V { float x, y, u, v; };
        uint8_t col4[4] = { 0xFF, 0xFF, 0xFF, 0xFF };
        float idm[16] = { 1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1 };
        struct { float color[4]; uint32_t mode; uint32_t isSrcOpaque; float extra; uint32_t pad; } ubo = { {0}, 0, 0, 1.0f, 0 };

        // 1. Exact JBR corner (0.875, 0.800)
        float u = 0.875f, v = 0.800f;
        struct V verts[6] = { {-1,-1,u,v}, {1,-1,u,v}, {-1,1,u,v}, {1,-1,u,v}, {1,1,u,v}, {-1,1,u,v} };
        id<MTLCommandBuffer> cb = [q commandBuffer];
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = rt; rp.colorAttachments[0].loadAction = MTLLoadActionClear; rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
        [enc setRenderPipelineState:ps];
        [enc setVertexBytes:verts length:sizeof verts atIndex:0];
        [enc setVertexBytes:idm length:sizeof idm atIndex:2];
        [enc setVertexBytes:col4 length:sizeof col4 atIndex:3];
        [enc setFragmentTexture:tex atIndex:0];
        [enc setFragmentBytes:&ubo length:sizeof ubo atIndex:1];
        [enc setFragmentSamplerState:sNear atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [enc endEncoding]; [cb commit]; [cb waitUntilCompleted];
        uint32_t px = 0;
        [rt getBytes:&px bytesPerRow:4 fromRegion:MTLRegionMake2D(8, 8, 1, 1) mipmapLevel:0];
        printf("JBR (0.875, 0.800) alpha=0x%02x (expect 0x44)\n", (px >> 24) & 0xFF);

        // 2. Sweep all integer rows y=0..159 on NPOT 256x160!
        uint8_t *rows = calloc(256 * 160, 1);
        for (int y = 0; y < 160; y++) rows[y * 256 + 224] = (uint8_t)y;
        [tex replaceRegion:MTLRegionMake2D(0, 0, 256, 160) mipmapLevel:0 withBytes:rows bytesPerRow:256];
        free(rows);
        int bad = 0;
        for (int y = 0; y < 160; y++) {
            u = 224.0f / 256.0f; v = (float)y / 160.0f;
            struct V v2[6] = { {-1,-1,u,v}, {1,-1,u,v}, {-1,1,u,v}, {1,-1,u,v}, {1,1,u,v}, {-1,1,u,v} };
            cb = [q commandBuffer]; enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc setRenderPipelineState:ps];
            [enc setVertexBytes:v2 length:sizeof v2 atIndex:0];
            [enc setVertexBytes:idm length:sizeof idm atIndex:2];
            [enc setVertexBytes:col4 length:sizeof col4 atIndex:3];
            [enc setFragmentTexture:tex atIndex:0];
            [enc setFragmentBytes:&ubo length:sizeof ubo atIndex:1];
            [enc setFragmentSamplerState:sNear atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [enc endEncoding]; [cb commit]; [cb waitUntilCompleted];
            [rt getBytes:&px bytesPerRow:4 fromRegion:MTLRegionMake2D(8, 8, 1, 1) mipmapLevel:0];
            if ((int)((px >> 24) & 0xFF) != y) bad++;
        }
        printf("Sweep 256x160 rows 0..159: bad=%d/160\n", bad);

        // 3. Sweep all integer rows y=0..199 on 4x200!
        MTLTextureDescriptor *td2 = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatA8Unorm width:4 height:200 mipmapped:NO];
        td2.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> t2 = [dev newTextureWithDescriptor:td2];
        uint8_t *r2 = malloc(4 * 200);
        for (int y = 0; y < 200; y++) for (int x = 0; x < 4; x++) r2[y * 4 + x] = (uint8_t)y;
        [t2 replaceRegion:MTLRegionMake2D(0, 0, 4, 200) mipmapLevel:0 withBytes:r2 bytesPerRow:4];
        free(r2);
        int bad2 = 0;
        for (int y = 0; y < 200; y++) {
            u = 0.5f; v = (float)y / 200.0f;
            struct V v2[6] = { {-1,-1,u,v}, {1,-1,u,v}, {-1,1,u,v}, {1,-1,u,v}, {1,1,u,v}, {-1,1,u,v} };
            cb = [q commandBuffer]; enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc setRenderPipelineState:ps];
            [enc setVertexBytes:v2 length:sizeof v2 atIndex:0];
            [enc setVertexBytes:idm length:sizeof idm atIndex:2];
            [enc setVertexBytes:col4 length:sizeof col4 atIndex:3];
            [enc setFragmentTexture:t2 atIndex:0];
            [enc setFragmentBytes:&ubo length:sizeof ubo atIndex:1];
            [enc setFragmentSamplerState:sNear atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [enc endEncoding]; [cb commit]; [cb waitUntilCompleted];
            [rt getBytes:&px bytesPerRow:4 fromRegion:MTLRegionMake2D(8, 8, 1, 1) mipmapLevel:0];
            if ((int)((px >> 24) & 0xFF) != y) bad2++;
        }
        printf("Sweep 4x200 rows 0..199: bad=%d/200\n", bad2);

        // 4. Verify pixel center, near-end, last row, and origin
        float check[][2] = { {224.5f/256, 128.5f/160}, {224.99f/256, 128.99f/160}, {224.0f/256, 159.0f/160}, {0.0f, 0.0f} };
        int exp_y[] = { 128, 128, 159, 0 };
        for (int i = 0; i < 4; i++) {
            u = check[i][0]; v = check[i][1];
            struct V v2[6] = { {-1,-1,u,v}, {1,-1,u,v}, {-1,1,u,v}, {1,-1,u,v}, {1,1,u,v}, {-1,1,u,v} };
            cb = [q commandBuffer]; enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc setRenderPipelineState:ps];
            [enc setVertexBytes:v2 length:sizeof v2 atIndex:0];
            [enc setVertexBytes:idm length:sizeof idm atIndex:2];
            [enc setVertexBytes:col4 length:sizeof col4 atIndex:3];
            [enc setFragmentTexture:tex atIndex:0];
            [enc setFragmentBytes:&ubo length:sizeof ubo atIndex:1];
            [enc setFragmentSamplerState:sNear atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            [enc endEncoding]; [cb commit]; [cb waitUntilCompleted];
            [rt getBytes:&px bytesPerRow:4 fromRegion:MTLRegionMake2D(8, 8, 1, 1) mipmapLevel:0];
            printf("Edge check i=%d -> row=%u (expect %d)\n", i, (px >> 24) & 0xFF, exp_y[i]);
        }
    }
    return 0;
}
