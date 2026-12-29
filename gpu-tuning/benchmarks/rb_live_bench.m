#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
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

static uint64_t hash_cgimage(CGImageRef img) {
    if (!img) return 0;
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    size_t rb = w * 4;
    uint8_t *buf = calloc(h, rb);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(buf, w, h, 8, rb, cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
    uint64_t hv = 14695981039346656037ULL;
    size_t nz = 0;
    for (size_t i = 0; i < h * rb; i += 16) {
        hv = (hv ^ buf[i]) * 1099511628211ULL;
        if (buf[i]) nz++;
    }
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    free(buf);
    return nz ? hv : 0;
}

static id build_display_list(Class RBDisplayListCls, int frameIdx) {
    id dl = [RBDisplayListCls new];
    ((void (*)(id, SEL, CGRect))objc_msgSend)(dl, sel_registerName("setContentRect:"), CGRectMake(0, 0, 1600, 1000));
    ((void (*)(id, SEL, double))objc_msgSend)(dl, sel_registerName("setDeviceScale:"), 2.0);

    // Background colorful cards + gradients (like QQMusic / Tahoe app)
    CGContextRef cg = ((CGContextRef (*)(id, SEL, float))objc_msgSend)(dl, sel_registerName("beginCGContextWithAlpha:"), 1.0f);
    if (cg) {
        CGContextSetRGBFillColor(cg, 0.08, 0.10, 0.16, 1.0);
        CGContextFillRect(cg, CGRectMake(0, 0, 1600, 1000));
        float shift = (frameIdx % 60) * 1.5f;
        for (int i = 0; i < 48; i++) {
            float x = 40 + (i % 8) * 190 + (i % 3) * 4;
            float y = 40 + (i / 8) * 155 + (float)((int)shift % 20) * 0.25f;
            CGContextSetRGBFillColor(cg, 0.2f + 0.6f * ((i * 37) % 10) / 10.0f,
                                         0.25f + 0.5f * ((i * 53) % 10) / 10.0f,
                                         0.35f + 0.55f * ((i * 71) % 10) / 10.0f, 0.92f);
            CGPathRef path = CGPathCreateWithRoundedRect(CGRectMake(x, y, 165, 130), 16, 16, NULL);
            CGContextAddPath(cg, path);
            CGContextFillPath(cg);
            CGPathRelease(path);
        }
        ((void (*)(id, SEL))objc_msgSend)(dl, sel_registerName("endCGContext"));
    }

    // 6 overlapping translucent Liquid-Glass style blurred panels + HiDPI text
    CTFontRef font = CTFontCreateWithName(CFSTR("HelveticaNeue"), 18.0, NULL);
    for (int p = 0; p < 6; p++) {
        ((void (*)(id, SEL))objc_msgSend)(dl, sel_registerName("beginLayer"));
        CGRect rect = CGRectMake(80 + p * 210, 120 + (p % 2) * 320, 360, 420);
        CGContextRef lcg = ((CGContextRef (*)(id, SEL, float))objc_msgSend)(dl, sel_registerName("beginCGContextWithAlpha:"), 0.85f);
        if (lcg) {
            CGPathRef path = CGPathCreateWithRoundedRect(rect, 24, 24, NULL);
            CGContextSetRGBFillColor(lcg, 0.95, 0.97, 1.0, 0.28);
            CGContextAddPath(lcg, path);
            CGContextFillPath(lcg);
            CGContextSetRGBStrokeColor(lcg, 1.0, 1.0, 1.0, 0.55);
            CGContextSetLineWidth(lcg, 1.5);
            CGContextAddPath(lcg, path);
            CGContextStrokePath(lcg);
            CGPathRelease(path);
            // Crisp HiDPI text lines inside glass panel
            for (int row = 0; row < 12; row++) {
                NSString *txt = [NSString stringWithFormat:@"Track %02d - HiDPI Liquid Glass %d", p * 12 + row, frameIdx % 10];
                NSDictionary *attrs = @{ (__bridge id)kCTFontAttributeName: (__bridge id)font,
                                         (__bridge id)kCTForegroundColorFromContextAttributeName: @YES };
                NSAttributedString *as = [[NSAttributedString alloc] initWithString:txt attributes:attrs];
                CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
                CGContextSetRGBFillColor(lcg, 1.0, 1.0, 1.0, 0.95);
                CGContextSetTextPosition(lcg, rect.origin.x + 18, rect.origin.y + 30 + row * 30);
                CTLineDraw(line, lcg);
                CFRelease(line);
            }
            ((void (*)(id, SEL))objc_msgSend)(dl, sel_registerName("endCGContext"));
        }
        ((void (*)(id, SEL, float))objc_msgSend)(dl, sel_registerName("addBlurFilterWithRadius:"), 12.0f + p * 2.0f);
        ((void (*)(id, SEL, float, int))objc_msgSend)(dl, sel_registerName("drawLayerWithAlpha:blendMode:"), 0.92f, 0);
    }
    CFRelease(font);
    return dl;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        int iters = argc > 1 ? atoi(argv[1]) : 40;
        int warmup = argc > 2 ? atoi(argv[2]) : 5;
        const char *drv = getenv("RB_DRIVER");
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

        dlopen("/System/Library/PrivateFrameworks/RenderBox.framework/RenderBox", RTLD_NOW);
        Class RBDeviceCls = objc_getClass("RBDevice");
        Class RBSurfaceCls = objc_getClass("RBSurface");
        Class RBDisplayListCls = objc_getClass("RBDisplayList");

        id rbDev = ((id (*)(id, SEL, id))objc_msgSend)([RBDeviceCls alloc], sel_registerName("initWithDevice:"), dev);
        id surf = [RBSurfaceCls new];
        ((void (*)(id, SEL, CGSize))objc_msgSend)(surf, sel_registerName("setSize:"), CGSizeMake(3200, 2000));
        ((void (*)(id, SEL, double))objc_msgSend)(surf, sel_registerName("setScale:"), 2.0);
        ((void (*)(id, SEL, BOOL))objc_msgSend)(surf, sel_registerName("setClearsBackground:"), YES);

        // Pre-build 4 display lists so we measure GPU + RenderBox encoding/submission, not CoreText layout
        id dls[4];
        for (int k = 0; k < 4; k++) dls[k] = build_display_list(RBDisplayListCls, k);

        for (int i = 0; i < warmup; i++) {
            @autoreleasepool {
                ((void (*)(id, SEL, id))objc_msgSend)(surf, sel_registerName("setDisplayList:"), dls[i & 3]);
                ((void (*)(id, SEL, id))objc_msgSend)(surf, sel_registerName("updateUsingDevice:"), rbDev);
            }
        }
        // Sync GPU before timing
        CGImageRef img0 = ((CGImageRef (*)(id, SEL, id))objc_msgSend)(surf, sel_registerName("copyCGImageUsingDevice:"), rbDev);
        if (img0) CGImageRelease(img0);

        double c0 = cpu_ms(), t0 = wall_ms();
        for (int i = 0; i < iters; i++) {
            @autoreleasepool {
                ((void (*)(id, SEL, id))objc_msgSend)(surf, sel_registerName("setDisplayList:"), dls[i & 3]);
                ((void (*)(id, SEL, id))objc_msgSend)(surf, sel_registerName("updateUsingDevice:"), rbDev);
            }
        }
        // Force GPU completion by copying final frame and hashing pixels for correctness
        CGImageRef img1 = ((CGImageRef (*)(id, SEL, id))objc_msgSend)(surf, sel_registerName("copyCGImageUsingDevice:"), rbDev);
        double t1 = wall_ms(), c1 = cpu_ms();
        uint64_t hv = hash_cgimage(img1);
        if (img1) CGImageRelease(img1);
        printf("RB_RESULT iters=%d wall=%.3f ms/frame  cpu=%.3f ms/frame  fps=%.1f  hash=0x%llx\n",
               iters, (t1 - t0) / iters, (c1 - c0) / iters, iters * 1000.0 / (t1 - t0), (unsigned long long)hv);
    }
    return 0;
}
