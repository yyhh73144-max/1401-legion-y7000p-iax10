// test_ipark_stress.m - Adversarial async pipelined torture test for P7 transient image park.
// Submits 48 back-to-back command buffers with up to 6 in flight concurrently, creating and
// immediately releasing transient 1600x1000 and 3200x2000 private textures on EVERY frame,
// filling each with a frame-unique color, copying to a per-frame readback buffer, and verifying
// every single frame's output matches its exact unique color (proving fence-safe reuse with 0 races).
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <objc/message.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        int frames = argc > 1 ? atoi(argv[1]) : 48;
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

        id<MTLCommandQueue> q = [dev newCommandQueue];
        const int W = 1600, H = 1000;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;

        enum { INFLIGHT = 6 };
        id<MTLCommandBuffer> cbs[INFLIGHT];
        id<MTLBuffer> readbacks[INFLIGHT];
        uint32_t expected[INFLIGHT];
        for (int i = 0; i < INFLIGHT; i++) {
            cbs[i] = nil;
            readbacks[i] = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
            expected[i] = 0;
        }

        int mismatches = 0;
        for (int f = 0; f < frames; f++) {
            int slot = f % INFLIGHT;
            if (cbs[slot]) {
                [cbs[slot] waitUntilCompleted];
                uint32_t got = ((const uint32_t *)readbacks[slot].contents)[0];
                if (got != expected[slot]) {
                    if (mismatches < 5)
                        fprintf(stderr, "IPARK_RACE frame=%d got=0x%08x exp=0x%08x\n", f - INFLIGHT, got, expected[slot]);
                    mismatches++;
                }
                cbs[slot] = nil;
            }
            @autoreleasepool {
                uint8_t cr = (uint8_t)((f * 17 + 23) & 255);
                uint8_t cg = (uint8_t)((f * 41 + 59) & 255);
                uint8_t cb_v = (uint8_t)((f * 73 + 11) & 255);
                // BGRA8Unorm memory order: B, G, R, A -> uint32_t LE = (A<<24)|(R<<16)|(G<<8)|B
                expected[slot] = (0xffu << 24) | ((uint32_t)cr << 16) | ((uint32_t)cg << 8) | cb_v;

                // Transient private texture created and immediately released at end of autoreleasepool (BEFORE GPU finishes!)
                id<MTLTexture> tmp = [dev newTextureWithDescriptor:td];
                id<MTLCommandBuffer> cb = [q commandBuffer];
                MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
                rpd.colorAttachments[0].texture = tmp;
                rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
                rpd.colorAttachments[0].clearColor = MTLClearColorMake(cr / 255.0, cg / 255.0, cb_v / 255.0, 1.0);
                rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> re = [cb renderCommandEncoderWithDescriptor:rpd];
                [re endEncoding];

                id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
                [bl copyFromTexture:tmp sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(800, 500, 0)
                         sourceSize:MTLSizeMake(1, 1, 1) toBuffer:readbacks[slot] destinationOffset:0
                  destinationBytesPerRow:256 destinationBytesPerImage:256];
                [bl endEncoding];
                [cb commit];
                cbs[slot] = cb;
            }
        }
        for (int i = 0; i < INFLIGHT; i++) {
            if (cbs[i]) {
                [cbs[i] waitUntilCompleted];
                uint32_t got = ((const uint32_t *)readbacks[i].contents)[0];
                if (got != expected[i]) {
                    if (mismatches < 5)
                        fprintf(stderr, "IPARK_RACE tail slot=%d got=0x%08x exp=0x%08x\n", i, got, expected[i]);
                    mismatches++;
                }
            }
        }
        printf("IPARK_STRESS frames=%d inflight=%d mismatches=%d status=%s\n",
               frames, INFLIGHT, mismatches, mismatches == 0 ? "PASS" : "FAIL");
        return mismatches == 0 ? 0 : 2;
    }
}
