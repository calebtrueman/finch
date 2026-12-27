/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What layers look like where a window shows them: in perspective and in space (transforms with m34, sublayer
   transforms, transform layers, backs that don't show), and on the way through a CATransition of each type and
   subtype. Apple's are drawn by a CARenderer into a Metal texture, Finch's by what its windows use; compared at points
   away from edges. */
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#define W 100
#define H 80
static uint8_t px[H][W][4]; /* rgba, row 0 at top, y up */
static void (*fdraw)(CALayer *, CGContextRef, CFTimeInterval);
static id<MTLDevice> dev;
static id<MTLTexture> tex;
static id<MTLCommandQueue> que;
static CARenderer *ren;
static CGColorRef rgb(CGFloat r, CGFloat g, CGFloat b) { return CGColorCreateSRGB(r, g, b, 1); }
/* Finch's plays only in trees that show, which AppKit says of its windows'. */
static BOOL shown(CALayer *root) { return YES; }
static void setup(CALayer *root) {
    fdraw = dlsym(RTLD_DEFAULT, "FinchCALayerDraw");
    if (fdraw) {
        BOOL (**is_shown)(CALayer *) = dlsym(RTLD_DEFAULT, "FinchCALayerIsShown");
        *is_shown = shown;
        return;
    }
    if (!dev) {
        dev = MTLCreateSystemDefaultDevice();
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                                     width:W
                                                                                    height:H
                                                                                 mipmapped:NO];
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        d.storageMode = MTLStorageModeShared;
        tex = [dev newTextureWithDescriptor:d];
        que = [dev newCommandQueue];
    }
    if (ren) {
    }
    ren = [CARenderer rendererWithMTLTexture:tex
                                     options:@{
                                         kCARendererMetalCommandQueue : que,
                                         kCARendererColorSpace : (__bridge_transfer id)CGColorSpaceCreateWithName(kCGColorSpaceSRGB)
                                     }];
    ren.layer = root;
    ren.bounds = CGRectMake(0, 0, W, H);
}
static void render(CALayer *root, CFTimeInterval t) {
    memset(px, 0, sizeof px);
    if (fdraw) {
        CGColorSpaceRef s = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(px, W, H, 8, W * 4, s, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        fdraw(root, c, t);
        CGContextRelease(c);
        CGColorSpaceRelease(s);
        return;
    }
    id<MTLCommandBuffer> b = [que commandBuffer];
    id<MTLBlitCommandEncoder> e;
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = tex;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> en = [b renderCommandEncoderWithDescriptor:rp];
    [en endEncoding];
    [b commit];
    [b waitUntilCompleted];
    [ren beginFrameAtTime:t timeStamp:NULL];
    [ren addUpdateRect:ren.bounds];
    [ren render];
    [ren endFrame];
    b = [que commandBuffer];
    e = [b blitCommandEncoder];
    [e synchronizeResource:tex];
    [e endEncoding];
    [b commit];
    [b waitUntilCompleted];
    [tex getBytes:px bytesPerRow:W * 4 fromRegion:MTLRegionMake2D(0, 0, W, H) mipmapLevel:0];
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            uint8_t q = px[y][x][0];
            px[y][x][0] = px[y][x][2];
            px[y][x][2] = q;
        }
}
static CALayer *box(CGFloat x, CGFloat y, CGFloat w, CGFloat h, CGFloat r, CGFloat g, CGFloat b) {
    CALayer *l = [CALayer layer];
    l.frame = CGRectMake(x, y, w, h);
    l.backgroundColor = rgb(r, g, b);
    return l;
}
static uint8_t *at(int x, int y) { return px[fdraw ? H - 1 - y : y][x]; } /* y up */
static CATransform3D persp(CGFloat d) {
    CATransform3D t = CATransform3DIdentity;
    t.m34 = -1 / d;
    return t;
}
static CALayer *img(CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    CALayer *l = box(x, y, w, h, 1, 0, 0);
    [l addSublayer:box(0, 0, w / 2, h / 2, 0, 1, 0)];
    [l addSublayer:box(w / 2, h / 2, w / 2, h / 2, 0, 0, 1)];
    return l;
}
static const char *names[] = {"self m34 rotY",
                              "parent m34 rotY",
                              "parent m34 rotX",
                              "parent m34 z 40",
                              "parent m34 z -80 rotZ",
                              "rotY no m34",
                              "back face",
                              "back face single",
                              "back rotX single",
                              "scale -1 single",
                              "flipped parent single",
                              "transform layer",
                              "transform layer two crossing",
                              "plain layer in rotated",
                              "m34 + corner",
                              "self m34 + opacity",
                              "behind viewer",
                              "nested",
                              "text-like clip",
                              "sublayer z order in transform layer",
                              "anchor 0",
                              "z order plain by z",
                              "single rot100",
                              "transform z trans",
                              "mask rot", "crossing siblings", "nearer by its transform", "cube corner", "crossing, half transparent"};
static CALayer *make(int k) {
    CALayer *root = box(0, 0, W, H, 0, 0, 0);
    CALayer *l = img(20, 20, 60, 40);
    CATransform3D p = persp(100), rY = CATransform3DMakeRotation(M_PI / 4, 0, 1, 0), rX = CATransform3DMakeRotation(M_PI / 4, 1, 0, 0);
    switch (k) {
    case 0:
        l.transform = CATransform3DConcat(rY, p);
        break;
    case 1:
        root.sublayerTransform = p;
        l.transform = rY;
        break;
    case 2:
        root.sublayerTransform = p;
        l.transform = rX;
        break;
    case 3:
        root.sublayerTransform = p;
        l.zPosition = 40;
        break;
    case 4:
        root.sublayerTransform = p;
        l.zPosition = -80;
        l.transform = CATransform3DMakeRotation(.5, 0, 0, 1);
        break;
    case 5:
        l.transform = rY;
        break;
    case 6:
        root.sublayerTransform = p;
        l.transform = CATransform3DMakeRotation(2.6, 0, 1, 0);
        break;
    case 7:
        root.sublayerTransform = p;
        l.transform = CATransform3DMakeRotation(2.6, 0, 1, 0);
        l.doubleSided = NO;
        break;
    case 8:
        l.transform = CATransform3DMakeRotation(M_PI * .8, 1, 0, 0);
        l.doubleSided = NO;
        break;
    case 9:
        l.transform = CATransform3DMakeScale(-1, 1, 1);
        l.doubleSided = NO;
        break;
    case 10:
        root.geometryFlipped = YES;
        l.doubleSided = NO;
        break;
    case 11:
    case 12:
    case 19: {
        CATransformLayer *t = [CATransformLayer layer];
        t.frame = CGRectMake(0, 0, W, H);
        root.sublayerTransform = p;
        t.transform = rY;
        l.transform = rY;
        [t addSublayer:l];
        if (k == 12) {
            CALayer *m = box(30, 10, 40, 60, 1, 1, 1);
            m.transform = CATransform3DMakeRotation(-M_PI / 4, 0, 1, 0);
            [t addSublayer:m];
        }
        if (k == 19) {
            l.transform = CATransform3DIdentity;
            t.transform = CATransform3DMakeRotation(M_PI * .8, 0, 1, 0);
            l.zPosition = 20;
            CALayer *m = box(30, 30, 40, 40, 1, 1, 1);
            [t addSublayer:m];
        }
        [root addSublayer:t];
        return root;
    }
    case 13: {
        CALayer *t = [CALayer layer];
        t.frame = CGRectMake(0, 0, W, H);
        root.sublayerTransform = p;
        t.transform = rY;
        l.transform = rY;
        [t addSublayer:l];
        [root addSublayer:t];
        return root;
    }
    case 14:
        root.sublayerTransform = p;
        l.transform = rY;
        l.cornerRadius = 12;
        l.masksToBounds = YES;
        l.borderWidth = 4;
        l.borderColor = rgb(1, 1, 1);
        break;
    case 15:
        l.transform = CATransform3DConcat(rY, p);
        l.opacity = .5;
        break;
    case 16:
        root.sublayerTransform = persp(25);
        l.transform = CATransform3DMakeRotation(1.2, 0, 1, 0);
        break;
    case 17: {
        root.sublayerTransform = p;
        l.transform = rY;
        l.sublayerTransform = persp(60);
        CALayer *m = box(10, 5, 30, 30, 1, 1, 1);
        m.transform = rX;
        [l addSublayer:m];
        break;
    }
    case 18:
        root.sublayerTransform = p;
        root.masksToBounds = YES;
        l.zPosition = 60;
        break;
    case 20:
        l.anchorPoint = CGPointMake(0, .5);
        l.position = CGPointMake(20, 40);
        l.transform = CATransform3DConcat(rY, p);
        break;
    case 21: {
        CALayer *m = box(40, 30, 50, 40, 1, 1, 1);
        l.zPosition = 5;
        [root addSublayer:l];
        [root addSublayer:m];
        m.transform = CATransform3DMakeTranslation(0, 0, -9);
        return root;
    }
    case 22:
        root.sublayerTransform = persp(100);
        l.transform = CATransform3DMakeRotation(1.65, 0, 1, 0);
        l.position = CGPointMake(85, 40);
        l.doubleSided = NO;
        break;
    case 23:
        l.transform = CATransform3DConcat(CATransform3DMakeTranslation(0, 0, 30), p);
        break;
    case 25:
    case 28: {
        CALayer *m = box(20, 20, 60, 40, 1, 1, 1);
        m.transform = CATransform3DMakeRotation(.7, 0, 1, 0);
        if (k == 28)
            l.opacity = .5;
        [root addSublayer:l];
        [root addSublayer:m];
        return root;
    }
    case 26: {
        CALayer *m = box(40, 30, 50, 40, 1, 1, 1);
        l.transform = CATransform3DMakeTranslation(0, 0, 7);
        m.zPosition = 6;
        [root addSublayer:l];
        [root addSublayer:m];
        return root;
    }
    case 27: {
        CATransformLayer *t = [CATransformLayer layer];
        t.frame = CGRectMake(0, 0, W, H);
        root.sublayerTransform = p;
        t.transform = CATransform3DConcat(CATransform3DMakeRotation(.6, 0, 1, 0), CATransform3DMakeRotation(.4, 1, 0, 0));
        CGFloat sides[][3] = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {1, 1, 0}, {0, 1, 1}, {1, 0, 1}};
        CATransform3D turns[] = {CATransform3DIdentity, CATransform3DMakeRotation(M_PI, 0, 1, 0), CATransform3DMakeRotation(M_PI_2, 0, 1, 0),
                                 CATransform3DMakeRotation(-M_PI_2, 0, 1, 0), CATransform3DMakeRotation(M_PI_2, 1, 0, 0),
                                 CATransform3DMakeRotation(-M_PI_2, 1, 0, 0)};
        for (int i = 0; i < 6; i++) {
            CALayer *side = box(30, 20, 40, 40, sides[i][0], sides[i][1], sides[i][2]);
            side.transform = CATransform3DConcat(CATransform3DMakeTranslation(0, 0, 20), turns[i]);
            [t addSublayer:side];
        }
        [root addSublayer:t];
        return root;
    }
    case 24: {
        root.sublayerTransform = p;
        l.transform = rY;
        CALayer *m = box(10, 5, 40, 30, 1, 1, 1);
        l.mask = m;
        break;
    }
    }
    [root addSublayer:l];
    return root;
}

/*
 * What Core Animation's own renderer draws of each scene, measured: a colour's letter where it is the same all around,
 * else a dot. Edges are smoothed differently by the two, so only what both have away from edges is compared.
 */
static const char letter[] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz+-";
static const char *const measured[] = {
    "0000000000000000000"
    "000...0000000000000"
    "000..m........00000"
    "000..mmmm.33..00000"
    "000..mmmm.33..00000"
    "000..CCCC.mm..00000"
    "000..CCCC.mm..00000"
    "000..........000000"
    "000..00000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "000...0000000000000"
    "000..m........00000"
    "000..mmmm.33..00000"
    "000..mmmm.33..00000"
    "000..CCCC.mm..00000"
    "000..CCCC.mm..00000"
    "000..........000000"
    "000..00000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "00...............00"
    "00..mmmmm.33333..00"
    "00..mmmmm.33333.000"
    "000..CCCC.mmmm..000"
    "000............0000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000",
    "..................."
    "mmmmmmmmm.333333333"
    "mmmmmmmmm.333333333"
    "mmmmmmmmm.333333333"
    "mmmmmmmmm.333333333"
    "CCCCCCCCC.mmmmmmmmm"
    "CCCCCCCCC.mmmmmmmmm"
    "CCCCCCCCC.mmmmmmmmm"
    "CCCCCCCCC.mmmmmmmmm"
    "...................",
    "0000000000000000000"
    "0000000000000000000"
    "0000000000..0000000"
    "0000000......000000"
    "00000.........00000"
    "00000.........00000"
    "000000.....00000000"
    "0000000.00000000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "00000.........00000"
    "00000.mmm.333.00000"
    "00000.mmm.333.00000"
    "00000.CCC.mmm.00000"
    "00000.CCC.mmm.00000"
    "00000.........00000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "0000............000"
    "0000..333.mmmmm.000"
    "0000..333.mmmmm.000"
    "0000..mmm.CCCCC.000"
    "0000..mmm.CCCCC.000"
    "0000............000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "000.............000"
    "000.33333.mmmmm.000"
    "000.33333.mmmmm.000"
    "000.mmmmm.CCCCC.000"
    "000.mmmmm.CCCCC.000"
    "000.............000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "000.............000"
    "000.CCCCC.mmmmm.000"
    "000.CCCCC.mmmmm.000"
    "000.mmmmm.33333.000"
    "000.mmmmm.33333.000"
    "000.............000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "00000.........00000"
    "00000.-------.00000"
    "00000.-------.00000"
    "00000.-------.00000"
    "00000.-------.00000"
    "00000.-------.00000"
    "00000.-------.00000"
    "00000.........00000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "00000........000000"
    "00000..mm.3..000000"
    "00000..mm.3..000000"
    "00000..CC.m..000000"
    "00000..CC.m..000000"
    "00000........000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "0000.........000000"
    "000...mmm.....00000"
    "000...mmm.33..00000"
    "000...CCC.mm..00000"
    "000...CCC....000000"
    "0000.........000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "000...0000000000000"
    "000..W.......000000"
    "000..WWWW.22..00000"
    "000..WWWW.22..00000"
    "000..8888.WW..00000"
    "000..8888.WW..00000"
    "000..........000000"
    "0000000000000000000"
    "0000000000000000000",
    "mmmmmmm..0000000000"
    "mmmmmmmm..000000000"
    "mmmmmmmmm.000000000"
    "mmmmmmmmm..00000000"
    "mmmmmmmmm..00000000"
    "CCCCCCCCC..00000000"
    "CCCCCCCCC..00000000"
    "CCCCCCCC..000000000"
    "CCCCCCCC..000000000"
    "CCCCCCC..0000000000",
    "0000000000000000000"
    "000...0000000000000"
    "000..m........00000"
    "000...........00000"
    "000....---.3..00000"
    "000..CCCC..m..00000"
    "000..CCCC.mm..00000"
    "000..........000000"
    "000..00000000000000"
    "0000000000000000000",
    "mmmmmmmmm.333333333"
    "mmmmmmmmm.333333333"
    "mmmmmmmmm.333333333"
    "mmmmmmmmm.333333333"
    "mmmmmmmmm.333333333"
    "CCCCCCCCC.mmmmmmmmm"
    "CCCCCCCCC.mmmmmmmmm"
    "CCCCCCCCC.mmmmmmmmm"
    "CCCCCCCCC.mmmmmmmmm"
    "CCCCCCCCC.mmmmmmmmm",
    "00000000000...00000"
    "000000.....-..00000"
    "000000.-----.....00"
    "000000.-----..mm.00"
    "000000.-----..mm.00"
    "000000.-----..CC.00"
    "0000000.......CC.00"
    "00000000000......00"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "000.....00000000000"
    "000.mm....000000000"
    "000.mm..3.000000000"
    "000.CC..m.000000000"
    "000.CC....000000000"
    "000....000000000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000...........0"
    "000.............-.0"
    "000.mmmmm.33333.-.0"
    "000.mmmmm.33333.-.0"
    "000.CCCCC.mmmmm.-.0"
    "000.CCCCC.mmmmm...0"
    "000.............000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "..................."
    ".mmmmmmmm.3333333.."
    ".mmmmmmmm.3333333.."
    ".mmmmmmmm.3333333.."
    ".CCCCCCCC.mmmmmmm.."
    ".CCCCCCCC.mmmmmmm.."
    ".CCCCCCCC.mmmmmmm.."
    "..................."
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "00000...00000000000"
    "00000..mm....000000"
    "00000..mm.3..000000"
    "00000..CC.m..000000"
    "00000..C.....000000"
    "000000.000000000000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000000000000000"
    "000.............000"
    "000..----.33333.000"
    "000..----.33333.000"
    "000..----.mmmmm.000"
    "000..----.mmmmm.000"
    "000.............000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "0000000...........0"
    "000.............-.0"
    "000.mmmmm.33333.-.0"
    "000.mmmmm.33333.-.0"
    "000.CCCCC.mmmmm.-.0"
    "000.CCCCC.mmmmm...0"
    "000.............000"
    "0000000000000000000"
    "0000000000000000000",
    "0000000000000000000"
    "000000000..00000000"
    "000....ppppp....000"
    "000..y......mmm.000"
    "000..yy..mmmmmm.000"
    "0000.yy..mmmmm..000"
    "0000.yy..mmmmm..000"
    "0000.....mmm....000"
    "000000.......000000"
    "0000000...000000000",
    "0000000000000000000"
    "0000000000000000000"
    "000.............000"
    "000..----.NNN...000"
    "000..----.NNN...000"
    "000..----.rrr...000"
    "000..----.rrr...000"
    "000.............000"
    "0000000000000000000"
    "0000000000000000000"};
static void letters(int scene) {
    char got[190 + 1];
    int cells = 0, wrong = 0, edges = 0;
    for (int y = H - 5; y > 0; y -= 8) {
        for (int x = 5; x < W; x += 5) {
            uint8_t *p = at(x, y);
            BOOL same = YES;
            for (int k = 0; k < 49; k++) {
                int u = x + k % 7 - 3, v = y + k / 7 - 3;
                if (u < 0 || v < 0 || u >= W || v >= H)
                    continue;
                uint8_t *q = at(u, v);
                for (int j = 0; j < 3; j++)
                    same &= abs(q[j] - p[j]) < 64;
            }
            char c = same ? letter[(p[0] + 42) / 85 * 16 + (p[1] + 42) / 85 * 4 + (p[2] + 42) / 85] : '.', m = measured[scene][cells];
            wrong += c != '.' && m != '.' && c != m;
            edges += (c == '.') != (m == '.');
            got[cells++] = c;
        }
    }
    printf("wrong %d, %s\n", wrong, edges <= 12 ? "edges in place" : "edges elsewhere");
    if (wrong || edges > 12)
        for (int k = 0; k < cells; k += 19)
            printf("  %.19s  %.19s\n", got + k, measured[scene] + k);
}
static void line(BOOL up, int c) {
    int n = up ? H : W;
    uint8_t *last = NULL;
    int from = 0;
    printf(up ? "   up:" : "   across:");
    for (int q = 0; q <= n; q++) {
        uint8_t *p = q < n ? (up ? at(c, q) : at(q, c)) : NULL;
        if (!p || !last || abs(p[0] - last[0]) > 3 || abs(p[1] - last[1]) > 3 || abs(p[2] - last[2]) > 3) {
            if (last)
                printf(" %d-%d #%x%x%x", from, q, (last[0] + 8) / 17, (last[1] + 8) / 17, (last[2] + 8) / 17);
            last = p;
            from = q;
        }
    }
    printf("\n");
}
static CATransition *transition(double begin, NSString *type, NSString *from) {
    CATransition *t = [CATransition animation];
    t.type = type;
    t.subtype = from;
    t.duration = 1;
    t.beginTime = begin;
    t.fillMode = kCAFillModeBoth;
    t.removedOnCompletion = NO;
    t.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    return t;
}
static const char *const changes[] = {
    "colour", "flipped superlayer", "own flip",      "from 0.2 to 0.6", "half opaque",   "scaled", "turned",
    "wider",  "new layer",          "sublayer gone", "sublayer new",    "after another", "shown",  "out of the superlayer",
    "moved",  "mask gone", "mask new"};
static void through(int k, NSString *type, NSString *from) {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *root = box(0, 0, W, H, 0, 0, 0), *l = box(30, 30, 40, 20, 1, 0, 0), *sub = box(0, 0, 10, 20, 1, 1, 1);
    if (k == 1)
        root.geometryFlipped = YES;
    if (k == 2)
        l.geometryFlipped = YES;
    if (k == 4)
        l.opacity = .5;
    if (k == 5)
        l.affineTransform = CGAffineTransformMakeScale(.5, 2);
    if (k == 6)
        l.affineTransform = CGAffineTransformMakeRotation(M_PI_2);
    if (k == 7)
        l.bounds = CGRectMake(0, 0, 20, 20);
    if (k != 8)
        [root addSublayer:l];
    if (k == 9 || k == 11)
        [l addSublayer:sub];
    if (k == 12)
        l.hidden = YES;
    if (k == 15)
        l.mask = box(0, 0, 20, 20, 1, 1, 1);
    [CATransaction commit];
    setup(root);
    [CATransaction flush];
    double t0 = CACurrentMediaTime();
    render(root, t0);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (k == 11) {
        l.backgroundColor = rgb(0, 1, 1);
        [l addAnimation:transition(t0, type, from) forKey:nil];
        [CATransaction commit];
        [CATransaction flush];
        render(root, t0 + .3);
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
    }
    l.backgroundColor = rgb(0, 0, 1);
    if (k == 7)
        l.bounds = CGRectMake(0, 0, 60, 20);
    if (k == 8)
        [root addSublayer:l];
    if (k == 9)
        [sub removeFromSuperlayer];
    if (k == 10)
        [l addSublayer:sub];
    if (k == 12)
        l.hidden = NO;
    if (k == 13)
        [l removeFromSuperlayer];
    if (k == 14)
        l.position = CGPointMake(70, 40);
    if (k == 15)
        l.mask = nil;
    if (k == 16)
        l.mask = box(0, 0, 20, 20, 1, 1, 1);
    CATransition *t = transition(t0 + 1, type, from);
    if (k == 3)
        t.startProgress = .2, t.endProgress = .6;
    [(k == 13 ? root : l) addAnimation:t forKey:nil];
    [CATransaction commit];
    [CATransaction flush];
    printf("== %s %s: %s\n", type.UTF8String, from.UTF8String, changes[k]);
    double at[] = {0, .15, .25, .4, .5, .75, 1};
    for (int i = 0; i < 7; i++) {
        if (k == 3 && (i == 1 || i == 3)) /* (between two pixels) */
            continue;
        render(root, t0 + 1 + at[i]);
        printf("%.2f\n", at[i]);
        line(NO, 40);
        line(YES, 50);
    }
}
int main(void) {
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge const void *)[CALayer class], &info);
        printf("%s\n", info.dli_fname);
        for (int k = 0; k < 29; k++) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            CALayer *root = make(k);
            [CATransaction commit];
            setup(root);
            [CATransaction flush];
            render(root, CACurrentMediaTime());
            printf("== %s\n", names[k]);
            letters(k);
        }
        for (NSString *type in @[ @"fade", @"moveIn", @"push", @"reveal", @"unknown" ])
            for (NSString *from in @[ @"fromLeft", @"fromRight", @"fromTop", @"fromBottom" ])
                through(0, type, from);
        for (int k = 1; k < 17; k++)
            through(k, k == 4 || k == 9 || k == 10 || k >= 12 ? @"fade" : @"push", k < 4 ? @"fromTop" : @"fromLeft");
        through(0, @"push", nil);
    }
    return 0;
}
