/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The barcode generators and the descriptors of codes. The codes themselves are made in
 * CIBarcodeCodes.c; here they get their margins and become images, a pixel per module and
 * sampled without smoothing, so that they stay sharp when they're enlarged.
 */
#import "CIKernels.h"
#include "CIBarcodeCodes.h"

/* Black modules on white with a margin around them, each repeated tall times upward; frees m. */
static CIImage *
image_of(Modules m, int margin, int tall)
{
    if (!m.m)
        return nil;
    size_t w = (size_t)(m.w + 2 * margin), h = (size_t)(m.h * tall + 2 * margin);
    NSMutableData *pixels = [NSMutableData dataWithLength:w * h * 4];
    uint8_t *to = pixels.mutableBytes;
    memset(to, 255, w * h * 4);
    for (size_t y = (size_t)margin; y < h - (size_t)margin; y++)
        for (int x = 0; x < m.w; x++)
            if (m.m[(y - (size_t)margin) / (size_t)tall * (size_t)m.w + (size_t)x])
                memset(to + (y * w + (size_t)(margin + x)) * 4, 0, 3);
    free(m.m);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CIImage *image = [CIImage imageWithBitmapData:pixels bytesPerRow:w * 4 size:CGSizeMake(w, h) format:kCIFormatRGBA8 colorSpace:space];
    CGColorSpaceRelease(space);
    return [image imageBySamplingNearest];
}

static NSData *
message(CIFilter *f)
{
    id v = [f valueForKey:@"inputMessage"];
    return [v isKindOfClass:[NSData class]] ? v : nil;
}

static int
whole(CIFilter *f, NSString *key, int otherwise)
{
    id v = [f valueForKey:key];
    return [v respondsToSelector:@selector(intValue)] ? [v intValue] : otherwise;
}

/* --- QR --- */

static Modules
qr_code(CIFilter *f)
{
    NSData *text = message(f);
    if (!text)
        return (Modules){0};
    static const char levels[] = "LMQH";
    NSString *said = [f valueForKey:@"inputCorrectionLevel"];
    const char *level = [said isKindOfClass:[NSString class]] && said.length == 1 ? strchr(levels, (int)[said characterAtIndex:0]) : NULL;
    if (!level || !*level)
        [NSException raise:@"CIQRCodeGenerator" format:@"CIQRCodeGenerator filter requires L, M, Q, or H for inputCorrectionLevel"];
    int version;
    uint8_t *codewords = qr_codewords(text.bytes, text.length, (int)(level - levels), &version);
    if (!codewords)
        return (Modules){0};
    Modules m = qr_modules(codewords, version, (int)(level - levels), -1);
    free(codewords);
    return m;
}

CIImage *
out_CIQRCodeGenerator(CIFilter *f)
{
    return image_of(qr_code(f), 1, 1);
}

/* The same code drawn with dots for modules and rounded rectangles for its markers. */

/* How much of a pixel at x, y from the middle of a rounded square it covers; all in pixels. */
static float
rounded(double x, double y, double half, double radius)
{
    double dx = fabs(x) - half + radius, dy = fabs(y) - half + radius;
    double out = hypot(fmax(dx, 0), fmax(dy, 0)) + fmin(fmax(dx, dy), 0) - radius;
    return clampf((float)(0.5 - out), 0, 1);
}

CIImage *
out_CIRoundedQRCodeGenerator(CIFilter *f)
{
    Modules code = qr_code(f);
    if (!code.m)
        return nil;
    NSData *dark = [NSData dataWithBytesNoCopy:code.m length:(NSUInteger)(code.w * code.h)];
    int n = code.w, version = (n - 17) / 4, markers = whole(f, @"inputRoundedMarkers", 1);
    BOOL dots = num(f, @"inputRoundedData") != 0;
    double scale = fmax(num(f, @"inputScale"), 8);
    /* the levels that can miss the middle leave room for a picture; how much is said doesn't matter */
    NSString *level = [f valueForKey:@"inputCorrectionLevel"];
    double share = version < 3 ? 0 : [level isEqualToString:@"Q"] ? 0.25 : [level isEqualToString:@"H"] ? 1.0 / 3 : 0;
    double least = ceil((n + 2) * (1 - share) / 2 - 1e-6) - 1, most = ceil((n + 2) * (1 + share) / 2 - 1e-6) - 2;
    double middle = share > 0 ? most - least : 0, centre = (least + most) / 2; /* from the left and from the bottom */
    float light[4], ink[4];
    col(f, @"inputColor0", light);
    col(f, @"inputColor1", ink);
    float l0 = light[0], l1 = light[1], l2 = light[2], l3 = light[3], i0 = ink[0], i1 = ink[1], i2 = ink[2], i3 = ink[3];
    NSMutableData *at = [NSMutableData data]; /* the small markers' middles */
    int marks = version >= 2 && version <= 13 && markers >= 2 ? version / 7 + 2 : 0, step = marks ? (version * 8 + marks * 3 + 5) / (marks * 4 - 4) * 2 : 0;
    for (int i = 0; i < marks; i++) {
        int place = i ? n - 7 - (marks - 1 - i) * step : 6;
        [at appendBytes:&place length:sizeof place];
    }
    return ci_generate(CGRectMake(0, 0, (n + 2) * scale, (n + 2) * scale), ^(double x, double up, float *out) {
      const uint8_t *m = dark.bytes;
      const int *places = at.bytes;
      double y = (n + 2) * scale - up, a = x / scale - 1, b = y / scale - 1; /* in modules, from the code's corner */
      float cover = 0;
      int c = (int)floor(a), r = n - 1 - (int)floor(up / scale - 1);
      if (c >= 0 && r >= 0 && c < n && r < n) {
          BOOL done = NO;
          /* the three finders */
          if (markers >= 1 && (c < 7 || r < 7) && (c < 7 || c >= n - 7) && (r < 7 || r >= n - 7)) {
              double dx = (a - (c < 7 ? 3.5 : n - 3.5)) * scale, dy = (b - (r < 7 ? 3.5 : n - 3.5)) * scale;
              cover = rounded(dx, dy, 3.5 * scale - 1, 1.5 * scale) - rounded(dx, dy, 2.5 * scale - 1, 0.75 * scale) + rounded(dx, dy, 1.5 * scale - 1, 0.5 * scale);
              done = YES;
          }
          for (int i = 0; i < marks && !done; i++)
              for (int j = 0; j < marks && !done; j++) {
                  if ((i == 0 && j == 0) || (i == 0 && j == marks - 1) || (i == marks - 1 && j == 0) || abs(c - places[i]) > 2 || abs(r - places[j]) > 2)
                      continue;
                  double dx = (a - places[i] - 0.5) * scale, dy = (b - places[j] - 0.5) * scale;
                  cover = rounded(dx, dy, 2.3 * scale - 1, 1.25 * scale) - rounded(dx, dy, 1.5 * scale - 1, 0.5 * scale) + rounded(dx, dy, 0.5 * scale, 0.25 * scale);
                  done = YES;
              }
          if (!done && m[r * n + c])
              cover = dots ? clampf((float)(0.5 * scale - hypot(a - c - 0.5, b - r - 0.5) * scale), 0, 1) : 1;
          if (middle) {
              double dx = (a - centre) * scale, dy = (n - b - centre) * scale;
              cover = fmaxf(fminf(cover, 1 - rounded(dx, dy, (middle / 2 + 1) * scale, 0.5 * scale)), rounded(dx, dy, middle / 2 * scale, 1.5 * scale));
          }
      }
      out[0] = mixf(l0, i0, cover), out[1] = mixf(l1, i1, cover), out[2] = mixf(l2, i2, cover), out[3] = mixf(l3, i3, cover);
    });
}

/* --- Aztec --- */

CIImage *
out_CIAztecCodeGenerator(CIFilter *f)
{
    NSData *text = message(f);
    int level = whole(f, @"inputCorrectionLevel", 23), layers = whole(f, @"inputLayers", 0), compact = whole(f, @"inputCompactStyle", -1);
    if (level < 5 || level > 95)
        [NSException raise:@"CIAztecCodeGenerator" format:@"CIAztecCodeGenerator filter requires nil or a number between 5 and 95 for inputCorrectionLevel"];
    if ([f valueForKey:@"inputLayers"] && (layers < 1 || layers > 32))
        [NSException raise:@"CIAztecCodeGenerator" format:@"CIAztecCodeGenerator filter requires nil or a number between 1 and 32 for inputLayers"];
    if ([f valueForKey:@"inputCompactStyle"] && compact != 0 && compact != 1)
        [NSException raise:@"CIAztecCodeGenerator" format:@"CIAztecCodeGenerator filter requires nil or @YES or @NO for inputCompactStyle"];
    if (!text.length)
        return nil;
    Aztec a = aztec_codewords(text.bytes, text.length, level, layers, compact);
    if (!a.payload) {
        NSLog(@"Unable to create barcode. %@", layers ? [NSString stringWithFormat:@"The message doesn't fit into the specified number of layers, %d.", layers] : @"The message is too large for an Aztec barcode.");
        return nil;
    }
    CIImage *image = image_of(aztec_modules(a.payload, a.size, a.compact, a.layers, a.words), 2, 1);
    free(a.payload);
    return image;
}

/* --- PDF417 --- */

/* An option when it's given: false when it's out of its range, which macOS logs. */
static BOOL
option(CIFilter *f, NSString *key, int least, int most, int *value)
{
    id v = [f valueForKey:key];
    if (!v)
        return YES;
    *value = [v intValue];
    if (*value >= least && *value <= most)
        return YES;
    NSLog(@"Unable to create barcode. Specified %@, %d, isn't from %d to %d.", key, *value, least, most);
    return NO;
}

CIImage *
out_CIPDF417BarcodeGenerator(CIFilter *f)
{
    NSData *text = message(f);
    if (!text.length)
        return nil;
    double aspect = num(f, @"inputPreferredAspectRatio");
    PDF417Options o = {
        .aspect = aspect > 0 ? aspect : 3,
        .level = -1,
        .compact = num(f, @"inputCompactStyle") != 0,
        .say_compaction = num(f, @"inputAlwaysSpecifyCompaction") != 0,
    };
    /* sizes are the image's, with its margins */
    int beside = (o.compact ? 35 : 69) + 2 * PDF417_MARGIN, above = 2 * PDF417_MARGIN;
    int narrowest = beside + 17, widest = beside + 30 * 17, lowest = above + 3 * PDF417_ROW, highest = above + 90 * PDF417_ROW;
    o.beside = beside;
    int least_wide = narrowest, most_wide = widest, least_high = lowest, most_high = highest, columns = 0, rows = 0;
    if (!option(f, @"inputCompactionMode", 0, 3, &o.compaction) || !option(f, @"inputCorrectionLevel", 0, 8, &o.level) || !option(f, @"inputDataColumns", 1, 30, &columns) ||
        !option(f, @"inputRows", 3, 90, &rows) || !option(f, @"inputMinWidth", narrowest, widest, &least_wide) || !option(f, @"inputMaxWidth", narrowest, widest, &most_wide) ||
        !option(f, @"inputMinHeight", lowest, highest, &least_high) || !option(f, @"inputMaxHeight", lowest, highest, &most_high))
        return nil;
    o.min_columns = columns ? columns : (least_wide - beside + 16) / 17, o.max_columns = columns ? columns : (most_wide - beside) / 17;
    o.min_rows = rows ? rows : (least_high - above + PDF417_ROW - 1) / PDF417_ROW, o.max_rows = rows ? rows : (most_high - above) / PDF417_ROW;
    uint16_t *codewords = pdf417_codewords(text.bytes, text.length, &o, &columns, &rows);
    if (!codewords) {
        NSLog(@"Unable to create barcode. It is not possible to encode a message this long with the recommended level of error correction");
        return nil;
    }
    CIImage *image = image_of(pdf417_modules(codewords, columns, rows, o.compact), PDF417_MARGIN, PDF417_ROW);
    free(codewords);
    return image;
}

/* --- Code 128 --- */

CIImage *
out_CICode128BarcodeGenerator(CIFilter *f)
{
    NSData *text = message(f);
    if (!text)
        return nil;
    if (!text.length) {
        NSLog(@"Unable to create barcode. The message must contain at least one character.");
        return nil;
    }
    Modules m = code128_modules(text.bytes, text.length);
    if (!m.m) {
        NSLog(@"Unable to create barcode. The message contains non-7bit ascii characters.");
        return nil;
    }
    long quiet = lround(num(f, @"inputQuietSpace")), height = lround(num(f, @"inputBarcodeHeight"));
    return image_of(m, (int)MIN(MAX(quiet, 0), 100), (int)MIN(MAX(height, 1), 500));
}

/* --- any code, from its descriptor --- */

static int
qr_level(NSInteger level)
{
    return level == CIQRCodeErrorCorrectionLevelL ? 0 : level == CIQRCodeErrorCorrectionLevelM ? 1 : level == CIQRCodeErrorCorrectionLevelQ ? 2 : level == CIQRCodeErrorCorrectionLevelH ? 3 : -1;
}

/* A descriptor's codewords, with nothing where it has too few. */
static NSData *
padded(NSData *d, size_t n)
{
    if (d.length >= n)
        return d;
    NSMutableData *all = [[d mutableCopy] autorelease];
    all.length = n;
    return all;
}

CIImage *
out_CIBarcodeGenerator(CIFilter *f)
{
    id d = [f valueForKey:@"inputBarcodeDescriptor"];
    if ([d isKindOfClass:[CIQRCodeDescriptor class]]) {
        CIQRCodeDescriptor *q = d;
        int level = qr_level(q.errorCorrectionLevel), version = (int)q.symbolVersion;
        NSData *payload = padded(q.errorCorrectedPayload, (size_t)qr_data_codewords(version, level));
        return image_of(qr_modules(payload.bytes, version, level, q.maskPattern & 7), 1, 1);
    }
    if ([d isKindOfClass:[CIAztecCodeDescriptor class]]) {
        CIAztecCodeDescriptor *a = d;
        int layers = (int)a.layerCount, words = (int)a.dataCodewordCount;
        if ((a.isCompact && layers > 4) || words >= aztec_capacity(a.isCompact, layers))
            return nil;
        return image_of(aztec_modules(a.errorCorrectedPayload.bytes, a.errorCorrectedPayload.length, a.isCompact, layers, words), 2, 1);
    }
    if ([d isKindOfClass:[CIPDF417CodeDescriptor class]]) {
        CIPDF417CodeDescriptor *p = d;
        const uint16_t *codewords = p.errorCorrectedPayload.bytes;
        if (p.errorCorrectedPayload.length < 2 || codewords[0] * 2u > p.errorCorrectedPayload.length)
            return nil;
        return image_of(pdf417_modules(codewords, (int)p.columnCount, (int)p.rowCount, p.isCompact), PDF417_MARGIN, PDF417_ROW);
    }
    return nil; /* macOS doesn't draw Data Matrix codes either */
}

/* --- the descriptors --- */

@implementation CIBarcodeDescriptor
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {}
- (instancetype)initWithCoder:(NSCoder *)coder { return [self init]; }
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
@end

#define PAYLOAD()                                                                                               \
    @synthesize errorCorrectedPayload;                                                                          \
    -(void)dealloc                                                                                              \
    {                                                                                                           \
        [errorCorrectedPayload release];                                                                        \
        [super dealloc];                                                                                        \
    }

static NSData *
payload_from(NSCoder *c)
{
    return [c decodeObjectOfClass:[NSData class] forKey:@"errorCorrectedPayload"];
}

@implementation CIQRCodeDescriptor
@synthesize symbolVersion, maskPattern, errorCorrectionLevel;
PAYLOAD()

+ (instancetype)descriptorWithPayload:(NSData *)payload symbolVersion:(NSInteger)version maskPattern:(uint8_t)mask errorCorrectionLevel:(CIQRCodeErrorCorrectionLevel)level
{
    return [[[self alloc] initWithPayload:payload symbolVersion:version maskPattern:mask errorCorrectionLevel:level] autorelease];
}

- (instancetype)initWithPayload:(NSData *)payload symbolVersion:(NSInteger)version maskPattern:(uint8_t)mask errorCorrectionLevel:(CIQRCodeErrorCorrectionLevel)level
{
    if (!payload || version < 1 || version > 40 || qr_level(level) < 0) {
        [self release];
        return nil;
    }
    if ((self = [super init])) {
        errorCorrectedPayload = [payload copy];
        symbolVersion = version;
        maskPattern = mask;
        errorCorrectionLevel = level;
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)c
{
    return [self initWithPayload:payload_from(c) symbolVersion:[c decodeIntegerForKey:@"symbolVersion"] maskPattern:(uint8_t)[c decodeIntForKey:@"maskPattern"] errorCorrectionLevel:[c decodeIntegerForKey:@"errorCorrectionLevel"]];
}

- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:errorCorrectedPayload forKey:@"errorCorrectedPayload"];
    [c encodeInteger:symbolVersion forKey:@"symbolVersion"];
    [c encodeInt:maskPattern forKey:@"maskPattern"];
    [c encodeInteger:errorCorrectionLevel forKey:@"errorCorrectionLevel"];
}

- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] initWithPayload:errorCorrectedPayload symbolVersion:symbolVersion maskPattern:maskPattern errorCorrectionLevel:errorCorrectionLevel]; }
@end

@implementation CIAztecCodeDescriptor
@synthesize isCompact, layerCount, dataCodewordCount;
PAYLOAD()

+ (instancetype)descriptorWithPayload:(NSData *)payload isCompact:(BOOL)compact layerCount:(NSInteger)layers dataCodewordCount:(NSInteger)words
{
    return [[[self alloc] initWithPayload:payload isCompact:compact layerCount:layers dataCodewordCount:words] autorelease];
}

- (instancetype)initWithPayload:(NSData *)payload isCompact:(BOOL)compact layerCount:(NSInteger)layers dataCodewordCount:(NSInteger)words
{
    if (!payload || layers < 1 || layers > 32 || words < 1 || words > 2048) {
        [self release];
        return nil;
    }
    if ((self = [super init])) {
        errorCorrectedPayload = [payload copy];
        isCompact = compact;
        layerCount = layers;
        dataCodewordCount = words;
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)c
{
    return [self initWithPayload:payload_from(c) isCompact:[c decodeBoolForKey:@"isCompact"] layerCount:[c decodeIntegerForKey:@"layerCount"] dataCodewordCount:[c decodeIntegerForKey:@"dataCodewordCount"]];
}

- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:errorCorrectedPayload forKey:@"errorCorrectedPayload"];
    [c encodeBool:isCompact forKey:@"isCompact"];
    [c encodeInteger:layerCount forKey:@"layerCount"];
    [c encodeInteger:dataCodewordCount forKey:@"dataCodewordCount"];
}

- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] initWithPayload:errorCorrectedPayload isCompact:isCompact layerCount:layerCount dataCodewordCount:dataCodewordCount]; }
@end

@implementation CIPDF417CodeDescriptor
@synthesize isCompact, rowCount, columnCount;
PAYLOAD()

+ (instancetype)descriptorWithPayload:(NSData *)payload isCompact:(BOOL)compact rowCount:(NSInteger)rows columnCount:(NSInteger)columns
{
    return [[[self alloc] initWithPayload:payload isCompact:compact rowCount:rows columnCount:columns] autorelease];
}

- (instancetype)initWithPayload:(NSData *)payload isCompact:(BOOL)compact rowCount:(NSInteger)rows columnCount:(NSInteger)columns
{
    if (!payload || rows < 3 || rows > 90 || columns < 1 || columns > 30) {
        [self release];
        return nil;
    }
    if ((self = [super init])) {
        errorCorrectedPayload = [payload copy];
        isCompact = compact;
        rowCount = rows;
        columnCount = columns;
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)c
{
    return [self initWithPayload:payload_from(c) isCompact:[c decodeBoolForKey:@"isCompact"] rowCount:[c decodeIntegerForKey:@"rowCount"] columnCount:[c decodeIntegerForKey:@"columnCount"]];
}

- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:errorCorrectedPayload forKey:@"errorCorrectedPayload"];
    [c encodeBool:isCompact forKey:@"isCompact"];
    [c encodeInteger:rowCount forKey:@"rowCount"];
    [c encodeInteger:columnCount forKey:@"columnCount"];
}

- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] initWithPayload:errorCorrectedPayload isCompact:isCompact rowCount:rowCount columnCount:columnCount]; }
@end

@implementation CIDataMatrixCodeDescriptor
@synthesize rowCount, columnCount, eccVersion;
PAYLOAD()

+ (instancetype)descriptorWithPayload:(NSData *)payload rowCount:(NSInteger)rows columnCount:(NSInteger)columns eccVersion:(CIDataMatrixCodeECCVersion)ecc
{
    return [[[self alloc] initWithPayload:payload rowCount:rows columnCount:columns eccVersion:ecc] autorelease];
}

- (instancetype)initWithPayload:(NSData *)payload rowCount:(NSInteger)rows columnCount:(NSInteger)columns eccVersion:(CIDataMatrixCodeECCVersion)ecc
{
    if (!payload) {
        [self release];
        return nil;
    }
    if ((self = [super init])) {
        errorCorrectedPayload = [payload copy];
        rowCount = rows;
        columnCount = columns;
        eccVersion = ecc;
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)c
{
    return [self initWithPayload:payload_from(c) rowCount:[c decodeIntegerForKey:@"rowCount"] columnCount:[c decodeIntegerForKey:@"columnCount"] eccVersion:[c decodeIntegerForKey:@"eccVersion"]];
}

- (void)encodeWithCoder:(NSCoder *)c
{
    [c encodeObject:errorCorrectedPayload forKey:@"errorCorrectedPayload"];
    [c encodeInteger:rowCount forKey:@"rowCount"];
    [c encodeInteger:columnCount forKey:@"columnCount"];
    [c encodeInteger:eccVersion forKey:@"eccVersion"];
}

- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] initWithPayload:errorCorrectedPayload rowCount:rowCount columnCount:columnCount eccVersion:eccVersion]; }
@end
