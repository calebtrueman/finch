/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-coreimage-filters-test: the picture each of Core Image's filters makes of the same
 * small images. Every case's extent is printed, and its pixels, on a grid, are held against
 * the ones measured on macOS (coreimage-filters-test.inc, 8-bit sRGB): renderers round
 * differently, so what's printed is whether they agree within the case's tolerance.
 *
 *   finch-coreimage-filters-test               all cases, on Apple's Core Image or Finch's
 *   finch-coreimage-filters-test --record      the .inc file, on macOS
 *   finch-coreimage-filters-test --worst       how far each case is from it
 *   finch-coreimage-filters-test --dump DIR    each case's pixels, as floats
 */
#import <CoreImage/CoreImage.h>
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>

enum { COLUMNS = 8, ROWS = 8 };

typedef struct {
	const char *name;    /* the filter, a space, and what tells the case from the filter's others */
	const char *inputs;  /* key=value, ... : V vector, C color, S string, H styled string, D data, J, K colour cubes, A, B, M, O, P, Q, R, W, X images, or a number */
	int tolerance;       /* 0: 3 of 255 */
	double linear;       /* not 0: values times this, without the sRGB curve (for filters that make data) */
} Case;

static const Case cases[] = {
#include "coreimage-filters-cases.inc"
};

static const struct {
	const char *name, *extent, *pixels;
} measured[] = {
#include "coreimage-filters-test.inc"
};

/* --- the pictures --- */

enum { W = 64, H = 48 };

static CIImage *
image_sized(int w, int h, void (^pixel)(int x, int y, int *rgba), double dx, double dy)
{
	uint8_t *b = calloc(w * h, 4);
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++) {
			int c[4] = { 0, 0, 0, 255 };
			pixel(x, y, c);
			for (int i = 0; i < 4; i++)
				b[(y * w + x) * 4 + i] = (uint8_t)(c[i] < 0 ? 0 : c[i] > 255 ? 255 : c[i]);
		}
	CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CIImage *made = [CIImage imageWithBitmapData:[NSData dataWithBytesNoCopy:b length:w * h * 4] bytesPerRow:w * 4
	                                        size:CGSizeMake(w, h)
	                                      format:kCIFormatRGBA8
	                                  colorSpace:srgb];
	CGColorSpaceRelease(srgb);
	return [made imageByApplyingTransform:CGAffineTransformMakeTranslation(dx, dy)];
}

static CIImage *
image(void (^pixel)(int x, int y, int *rgba), double dx, double dy)
{
	return image_sized(W, H, pixel, dx, dy);
}

static CIImage *
picture(unichar which)
{
	switch (which) {
	case 'A': /* slopes, with a disc and a bar on them */
		return image(^(int x, int y, int *c) {
		  c[0] = 30 + x * 3, c[1] = 220 - y * 4, c[2] = 60 + (x + y) * 1;
		  if ((x - 20) * (x - 20) + (y - 16) * (y - 16) < 100)
			  c[0] = 240, c[1] = 200, c[2] = 40;
		  if (x >= 40 && x < 48 && y >= 8 && y < 40)
			  c[0] = 20, c[1] = 40, c[2] = 160;
		}, 10, 5);
	case 'B': /* bands the other way about */
		return image(^(int x, int y, int *c) { c[0] = 200 - x * 2, c[1] = 40 + y * 4, c[2] = (x / 8 + y / 8) % 2 ? 230 : 90; }, 10, 5);
	case 'M': /* a grey mask: a soft disc */
		return image(^(int x, int y, int *c) { c[0] = c[1] = c[2] = 280 - ((x - 32) * (x - 32) + (y - 24) * (y - 24)) / 2; }, 10, 5);
	case 'R': /* a red mask with an edge */
		return image(^(int x, int y, int *c) { c[0] = (x - 28) * (x - 28) + (y - 24) * (y - 24) * 2 < 300 ? 255 : 0; }, 10, 5);
	case 'W': /* half transparent in places */
		return image(^(int x, int y, int *c) {
		  c[3] = x < 32 ? 255 : 128;
		  c[0] = (x * 4) * c[3] / 255, c[1] = (y * 5) * c[3] / 255, c[2] = 128 * c[3] / 255;
		}, 10, 5);
	case 'X': /* bands, narrower and taller */
		return image_sized(48, 72, ^(int x, int y, int *c) { c[0] = 40 + x * 4, c[1] = 230 - y * 2, c[2] = (x / 8 + y / 8) % 2 ? 60 : 200; }, 18, 2);
	case 'O': /* a picture at the origin, and a small mask that fits it */
		return [picture('A') imageByApplyingTransform:CGAffineTransformMakeTranslation(-10, -5)];
	case 'Q':
		return image_sized(16, 12, ^(int x, int y, int *c) { c[0] = c[1] = c[2] = (x - 5) * (x - 5) + (y - 4) * (y - 4) < 9 ? 250 : 30; }, 0, 0);
	case 'P': /* a palette, 4 x 1 */
		return [image(^(int x, int y, int *c) {
		  static const int p[4][3] = { { 220, 40, 40 }, { 40, 180, 60 }, { 50, 60, 200 }, { 240, 230, 200 } };
		  for (int i = 0; i < 3; i++)
			  c[i] = p[x % 4][i];
		}, 0, 0) imageByCroppingToRect:CGRectMake(0, 0, 4, 1)];
	}
	return nil;
}

static id
value(NSString *s)
{
	NSString *rest = s.length ? [s substringFromIndex:1] : @"";
	switch (s.length ? [s characterAtIndex:0] : 0) {
	case 'V':
		return [CIVector vectorWithString:rest];
	case 'C':
		return [CIColor colorWithString:rest];
	case 'S':
		return rest;
	case 'H':
		return [[NSAttributedString alloc] initWithString:rest attributes:@{ (id)kCTFontAttributeName: CFBridgingRelease(CTFontCreateWithName(CFSTR("Helvetica"), 20, NULL)) }];
	case 'K': /* two colour cubes, 2 x 2 x 2 */
	case 'J': {
		static const float k[8][4] = { { 0, 0.1f, 0.2f, 1 }, { 0.9f, 0.2f, 0, 1 }, { 0.1f, 0.7f, 0.1f, 1 }, { 1, 0.9f, 0.2f, 1 },
			                       { 0.2f, 0, 0.8f, 1 }, { 0.8f, 0.1f, 0.9f, 1 }, { 0, 0.8f, 1, 1 },    { 1, 1, 0.9f, 1 } };
		static float j[8][4];
		for (int i = 0; i < 8; i++)
			memcpy(j[7 - i], k[i], sizeof k[i]);
		return [NSData dataWithBytes:[s characterAtIndex:0] == 'K' ? k : (const float(*)[4])j length:sizeof k];
	}
	case 'D':
		return [rest dataUsingEncoding:NSUTF8StringEncoding];
	case 'T': {
		double v[6] = { 1, 0, 0, 1, 0, 0 };
		sscanf(rest.UTF8String, "%lf %lf %lf %lf %lf %lf", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]);
		CGAffineTransform t = CGAffineTransformMake(v[0], v[1], v[2], v[3], v[4], v[5]);
		return [NSValue valueWithBytes:&t objCType:@encode(CGAffineTransform)];
	}
	case 'A':
	case 'B':
	case 'M':
	case 'R':
	case 'W':
	case 'X':
	case 'O':
	case 'P':
	case 'Q':
		return picture([s characterAtIndex:0]);
	case 'L': { /* line segments, for the mesh */
		NSMutableArray *a = [NSMutableArray array];
		for (NSString *line in [rest componentsSeparatedByString:@"/"])
			[a addObject:[CIVector vectorWithString:line]];
		return a;
	}
	}
	return @(s.doubleValue);
}

/* --- a case --- */

static CIContext *context;

static NSString *
rect_string(CGRect r)
{
	if (CGRectIsInfinite(r))
		return @"infinite";
	if (CGRectIsNull(r))
		return @"null";
	return [NSString stringWithFormat:@"%g %g %g %g", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

static CIImage *
output(const Case *c)
{
	NSString *name = [@(c->name) componentsSeparatedByString:@" "][0];
	CIFilter *f = [CIFilter filterWithName:name];
	if (!f)
		return nil;
	NSDictionary *usual = @{ kCIInputImageKey: @"A", kCIInputBackgroundImageKey: @"B", kCIInputTargetImageKey: @"B", kCIInputMaskImageKey: @"M" };
	for (NSString *key in usual)
		if ([f.inputKeys containsObject:key])
			[f setValue:value(usual[key]) forKey:key];
	for (NSString *pair in [@(c->inputs) componentsSeparatedByString:@", "]) {
		NSRange eq = [pair rangeOfString:@"="];
		if (eq.length)
			[f setValue:value([pair substringFromIndex:eq.location + 1])
			     forKey:[@"input" stringByAppendingString:[pair substringToIndex:eq.location]]];
	}
	return f.outputImage;
}

/* What's drawn: the image, or as much as is near the picture. */
static CGRect
window(CIImage *o)
{
	return CGRectIntersection(CGRectIntegral(o.extent), CGRectMake(-26, -31, 136, 120));
}

static void
draw(const Case *c, CIImage *o, CGRect r, uint8_t *out)
{
	static CGColorSpaceRef srgb;
	if (!srgb)
		srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	size_t w = (size_t)r.size.width, h = (size_t)r.size.height;
	if (c->linear == 0) {
		[context render:o toBitmap:out rowBytes:(ptrdiff_t)w * 4 bounds:r format:kCIFormatRGBA8 colorSpace:srgb];
		return;
	}
	float *v = calloc(w * h, 16);
	[context render:o toBitmap:v rowBytes:(ptrdiff_t)w * 16 bounds:r format:kCIFormatRGBAf colorSpace:nil];
	for (size_t i = 0; i < w * h * 4; i++) {
		double x = v[i] * c->linear;
		out[i] = (uint8_t)(x < 0 ? 0 : x > 1 ? 255 : x * 255 + 0.5);
	}
	free(v);
}

static NSString *
grid(const uint8_t *b, size_t w, size_t h)
{
	NSMutableString *s = [NSMutableString string];
	for (size_t j = 0; j < ROWS && j < h; j++)
		for (size_t i = 0; i < COLUMNS && i < w; i++) {
			size_t x = w <= COLUMNS ? i : (2 * i + 1) * w / (2 * COLUMNS), y = h <= ROWS ? j : (2 * j + 1) * h / (2 * ROWS);
			const uint8_t *p = b + (y * w + x) * 4;
			[s appendFormat:@"%02x%02x%02x%02x", p[0], p[1], p[2], p[3]];
		}
	return s;
}

static int
distance(NSString *a, const char *b, size_t *at)
{
	const char *p = a.UTF8String;
	if (strlen(p) != strlen(b))
		return 999;
	int worst = 0;
	for (size_t i = 0; p[i]; i += 2) {
		unsigned x = 0, y = 0;
		sscanf(p + i, "%2x", &x);
		sscanf(b + i, "%2x", &y);
		if (abs((int)x - (int)y) > worst)
			worst = abs((int)x - (int)y), *at = i / 2;
	}
	return worst;
}

int
main(int argc, char **argv)
{
	NSString *mode = argc > 1 ? @(argv[1]) : @"", *only = nil;
	BOOL record = [mode isEqualToString:@"--record"], worst = [mode isEqualToString:@"--worst"], dump = [mode isEqualToString:@"--dump"];
	if (argc > 2 && !dump)
		only = @(argv[2]);
	if (argc > 3)
		only = @(argv[3]);
	Dl_info info;
	dladdr((__bridge void *)[CIImage class], &info);
	fprintf(record ? stderr : stdout, "CoreImage: %s\n", info.dli_fname);
	context = [CIContext contextWithOptions:nil];
	int agree = 0, all = 0;
	for (size_t i = 0; i < sizeof cases / sizeof *cases; i++)
		@autoreleasepool {
			const Case *c = &cases[i];
			if (only && ![@(c->name) hasPrefix:only])
				continue;
			all++;
			CIImage *o = output(c);
			if (!o) {
				if (!record)
					printf("%s: no image\n", c->name);
				continue;
			}
			CGRect r = window(o);
			NSString *extent = rect_string(o.extent), *pixels = @"";
			size_t w = CGRectIsEmpty(r) ? 0 : (size_t)r.size.width, h = CGRectIsEmpty(r) ? 0 : (size_t)r.size.height;
			if (w && h) {
				uint8_t *b = calloc(w * h, 4);
				draw(c, o, r, b);
				pixels = grid(b, w, h);
				free(b);
				if (dump) {
					float *v = calloc(w * h, 16);
					[context render:o toBitmap:v rowBytes:(ptrdiff_t)w * 16 bounds:r format:kCIFormatRGBAf colorSpace:nil];
					NSMutableData *d = [NSMutableData dataWithBytes:(double[]){ r.origin.x, r.origin.y, w, h } length:32];
					[d appendBytes:v length:w * h * 16];
					[d writeToFile:[NSString stringWithFormat:@"%s/%s.f", argv[2], c->name] atomically:NO];
					free(v);
				}
			}
			if (record) {
				printf("{\"%s\", \"%s\",\n\"%s\"},\n", c->name, extent.UTF8String, pixels.UTF8String);
				continue;
			}
			const char *expected = NULL, *where = "";
			for (size_t j = 0; j < sizeof measured / sizeof *measured; j++)
				if (measured[j].name && !strcmp(measured[j].name, c->name))
					expected = measured[j].pixels, where = measured[j].extent;
			size_t at = 0;
			int d = expected ? distance(pixels, expected, &at) : -1;
			BOOL same = expected && d <= (c->tolerance ?: 3);
			agree += same;
			if (worst)
				printf("%4d %s%s | %s%s%s\n", d, same ? "" : "* ", c->name, extent.UTF8String, strcmp(where, extent.UTF8String) ? " != " : "",
				       strcmp(where, extent.UTF8String) ? where : "");
			else
				printf("%s: [%s]%s\n", c->name, extent.UTF8String, same ? "" : !expected ? " not measured" : " DIFFERENT PIXELS");
		}
	if (!record)
		printf("%d of %d as measured\n", agree, all);
	return 0;
}
