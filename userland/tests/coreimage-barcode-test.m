/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-coreimage-barcode-test: the codes Core Image's barcode filters draw, module by module. The
 * small ones are printed; every one's size and a checksum of its modules are. Run on Apple's and
 * Finch's Core Image and compared.
 */
#import <CoreImage/CoreImage.h>
#import <CoreImage/CIFilterBuiltins.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>

static void
show(NSString *what, CGImageRef image, BOOL picture)
{
	if (!image) {
		printf("%s: none\n", what.UTF8String);
		return;
	}
	size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
	uint8_t *b = calloc(w, h);
	CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
	CGContextRef c = CGBitmapContextCreate(b, w, h, 8, w, gray, (CGBitmapInfo)kCGImageAlphaNone);
	CGContextSetInterpolationQuality(c, kCGInterpolationNone);
	CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
	CGContextRelease(c);
	CGColorSpaceRelease(gray);
	uint32_t sum = 2166136261u;
	for (size_t i = 0; i < w * h; i++)
		sum = (sum ^ (b[i] < 128)) * 16777619u;
	printf("%s: %zux%zu %08x\n", what.UTF8String, w, h, sum);
	if (picture)
		for (size_t y = 0; y < h; y++) {
			for (size_t x = 0; x < w; x++)
				putchar(b[y * w + x] < 128 ? '#' : '.');
			putchar('\n');
		}
	free(b);
}

static CGImageRef
drawn(CIFilter *f)
{
	static CIContext *context;
	if (!context)
		context = [CIContext contextWithOptions:nil];
	CIImage *o = f.outputImage;
	return o ? [context createCGImage:o fromRect:o.extent] : NULL;
}

static NSData *
text(NSUInteger n, NSString *of)
{
	NSMutableString *s = [NSMutableString string];
	while (s.length < n)
		[s appendString:of];
	return [[s substringToIndex:n] dataUsingEncoding:NSISOLatin1StringEncoding];
}

static NSData *
latin(NSString *s)
{
	return [s dataUsingEncoding:NSISOLatin1StringEncoding];
}

static void
code(NSString *filter, NSData *message, NSDictionary *inputs, NSString *title, BOOL picture)
{
	CIFilter *f = [CIFilter filterWithName:filter];
	[f setValue:message forKey:@"inputMessage"];
	for (NSString *k in inputs)
		[f setValue:inputs[k] forKey:[@"input" stringByAppendingString:k]];
	CGImageRef made = drawn(f);
	show([NSString stringWithFormat:@"%@ %@", [filter stringByReplacingOccurrencesOfString:@"Generator" withString:@""], title], made, picture);
	CGImageRelease(made);
}

#include "coreimage-barcode-descriptors.inc"

/* The rounded codes: their sizes, and how dark they are in each eighth of them. */
static void
rounded(NSUInteger length, NSString *level, NSNumber *data, NSNumber *markers, double scale)
{
	CIFilter *f = [CIFilter filterWithName:@"CIRoundedQRCodeGenerator"];
	[f setValue:text(length, @"The quick brown fox, ") forKey:@"inputMessage"];
	[f setValue:level forKey:@"inputCorrectionLevel"];
	[f setValue:data forKey:@"inputRoundedData"];
	[f setValue:markers forKey:@"inputRoundedMarkers"];
	[f setValue:@(scale) forKey:@"inputScale"];
	CGImageRef image = drawn(f);
	size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
	uint8_t *b = calloc(w, h);
	CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
	CGContextRef c = CGBitmapContextCreate(b, w, h, 8, w, gray, (CGBitmapInfo)kCGImageAlphaNone);
	CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
	CGContextRelease(c);
	CGColorSpaceRelease(gray);
	CGImageRelease(image);
	printf("rounded %lu %s, data %s, markers %s, scale %g: %zux%zu\n", length, level.UTF8String, data.description.UTF8String, markers.description.UTF8String, scale, w, h);
	for (int j = 0; j < 8; j++)
		for (int i = 0; i < 8; i++) {
			double sum = 0;
			for (size_t y = h * j / 8; y < h * (j + 1) / 8; y++)
				for (size_t x = w * i / 8; x < w * (i + 1) / 8; x++)
					sum += b[y * w + x];
			printf("%s%.0f%s", i ? " " : "  ", sum / 2550, i == 7 ? "\n" : "");
		}
	free(b);
}

int
main(int argc, char **argv)
{
	(void)argc, (void)argv;
	Dl_info info;
	dladdr((__bridge void *)[CIImage class], &info);
	printf("CoreImage: %s\n", info.dli_fname);
	@autoreleasepool {
#include "coreimage-barcode-cases.inc"
		descriptors();
		for (NSString *level in @[ @"L", @"M", @"Q", @"H" ])
			for (NSNumber *length in @[ @5, @24, @70, @200, @400 ])
				rounded(length.unsignedIntegerValue, level, @YES, @2, 8);
		rounded(5, @"M", @NO, @NO, 16);
		rounded(24, @"H", @YES, @NO, 16);
		rounded(24, @"H", @NO, @1, 12.5);
		rounded(24, @"H", @YES, @3, 2);
	}
	return 0;
}
