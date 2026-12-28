/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The list of what to draw, and drawing it on the CPU. */
#import "SK_Finch.h"
#import <CoreImage/CoreImage.h>

@implementation SKDrawItem
@end

@implementation SKDrawing
- (instancetype)init
{
	if ((self = [super init])) {
		items = [NSMutableArray array];
		scale = 1;
	}
	return self;
}

- (SKDrawItem *)add:(SKDrawKind)kind z:(double)z
{
	SKDrawItem *i = [[SKDrawItem alloc] init];
	i->kind = kind;
	i->z = z;
	i->order = items.count;
	i->alpha = 1;
	[items addObject:i];
	return i;
}

- (void)addNode:(SKNode *)node transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	if (node->_hidden || node->_alpha <= 0) return;
	t = CGAffineTransformConcat([node _transform], t);
	alpha *= node->_alpha;
	z += node->_zPosition;
	[node _addTo:self transform:t alpha:alpha z:z];
	for (SKEmitterNode *e in node->_emitters)
		if (e->_parent) [e _addParticlesTo:self transform:t alpha:alpha z:z];
	if ([node _drawsChildren]) return;
	for (SKNode *child in node->_children) [self addNode:child transform:t alpha:alpha z:z];
}

- (void)sort
{
	[items sortUsingComparator:^(SKDrawItem *a, SKDrawItem *b) {
		if (a->z != b->z) return a->z < b->z ? NSOrderedAscending : NSOrderedDescending;
		return a->order < b->order ? NSOrderedAscending : NSOrderedDescending;
	}];
}

static inline simd_float4 load(const uint8_t *p) { return simd_make_float4(p[0], p[1], p[2], p[3]) * (1 / 255.0f); }

/* What a node gives is cut off to 8 bits before it is blended, as on macOS (a half is 127); the rest is rounded. */
static inline simd_float4 cut(simd_float4 c) { return __builtin_elementwise_floor(simd_clamp(c, 0.0f, 1.0f) * 255 + 0.01f) * (1 / 255.0f); }

static inline void store(uint8_t *p, simd_float4 c)
{
	c = simd_clamp(c, 0.0f, 1.0f) * 255 + 0.5f;
	p[0] = (uint8_t)c.x, p[1] = (uint8_t)c.y, p[2] = (uint8_t)c.z, p[3] = (uint8_t)c.w;
}

/* s on d, both premultiplied */
static inline simd_float4 blended(simd_float4 s, simd_float4 d, SKBlendMode mode)
{
	simd_float4 r;
	switch (mode) {
	case SKBlendModeAdd: return s + d;
	case SKBlendModeSubtract: r = d - s * s.w; r.w = d.w; return r;
	case SKBlendModeMultiply: r = s * d; r.w = s.w; return r;
	case SKBlendModeMultiplyX2: r = 2 * s * d; r.w = s.w; return r;
	case SKBlendModeScreen: return s + d * (1 - s);
	case SKBlendModeReplace: return s;
	case SKBlendModeMultiplyAlpha: r = s * d + d * (1 - s.w); r.w = s.w + d.w * (1 - s.w); return r;
	default: return s + d * (1 - s.w);
	}
}

static inline simd_float4 texel(const _SKPixels *p, int x, int y)
{
	x = x < 0 ? 0 : x >= p->width ? p->width - 1 : x;
	y = y < 0 ? 0 : y >= p->height ? p->height - 1 : y;
	return load(p->data + ((size_t)y * p->width + x) * 4);
}

static void inBands(int from, int to, size_t width, void (^rows)(int from, int to))
{
	int count = to - from;
	if (count <= 0) return;
	size_t bands = MIN((size_t)count, (size_t)count * width / 16384 + 1);
	if (bands > 8) bands = 8;
	if (bands < 2) {
		rows(from, to);
		return;
	}
	dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t i) { rows(from + (int)(count * i / bands), from + (int)(count * (i + 1) / bands)); });
}

/* The colour of a texture at a place in its pixels. */
static inline simd_float4 seen(const _SKPixels *texture, double tx, double ty, BOOL linear)
{
	if (!linear) return texel(texture, (int)floor(tx), (int)floor(ty));
	tx -= 0.5, ty -= 0.5;
	double fx = floor(tx), fy = floor(ty);
	int ix = (int)fx, iy = (int)fy;
	float ax = tx - fx, ay = ty - fy;
	return simd_mix(simd_mix(texel(texture, ix, iy), texel(texture, ix + 1, iy), (simd_float4)ax), simd_mix(texel(texture, ix, iy + 1), texel(texture, ix + 1, iy + 1), (simd_float4)ax), (simd_float4)ay);
}

/* The triangles of a mesh, in rows from `from` up to `to`. `m` puts them into the target's pixels, `s` what
 * they show into the source's. A pixel on the line between two belongs to one of them: corners are
 * rounded to 256ths of a pixel, so that sums are exact. */
static void triangles(NSData *mesh, CGAffineTransform m, CGAffineTransform s, _SKPixels *source, BOOL linear, simd_float4 color, SKBlendMode mode, _SKPixels *target, int from, int to)
{
	const SKMeshPoint *p = mesh.bytes;
	for (size_t left = mesh.length / sizeof *p; left >= 3; left -= 3, p += 3) {
		int64_t x[3], y[3];
		CGPoint q[3];
		BOOL good = YES;
		for (int i = 0; i < 3; i++) {
			CGPoint at = CGPointApplyAffineTransform(CGPointMake(p[i].to.x, p[i].to.y), m);
			q[i] = CGPointApplyAffineTransform(CGPointMake(p[i].from.x, p[i].from.y), s);
			good = good && fabs(at.x) < 1e6 && fabs(at.y) < 1e6 && fabs(q[i].x) < 1e8 && fabs(q[i].y) < 1e8;
			if (good) x[i] = llround(at.x * 256), y[i] = llround(at.y * 256);
		}
		if (!good) continue;
		int64_t area = (x[1] - x[0]) * (y[2] - y[0]) - (y[1] - y[0]) * (x[2] - x[0]);
		if (area == 0) continue;
		if (area < 0) {
			int64_t v = x[1]; x[1] = x[2]; x[2] = v;
			v = y[1]; y[1] = y[2]; y[2] = v;
			CGPoint w = q[1]; q[1] = q[2]; q[2] = w;
			area = -area;
		}
		int x0 = (int)MAX(0, MIN(MIN(x[0], x[1]), x[2]) >> 8), x1 = (int)MIN(target->width - 1, MAX(MAX(x[0], x[1]), x[2]) >> 8);
		int y0 = (int)MAX(from, MIN(MIN(y[0], y[1]), y[2]) >> 8), y1 = (int)MIN(to - 1, MAX(MAX(y[0], y[1]), y[2]) >> 8);
		for (int py = y0; py <= y1; py++) {
			uint8_t *out = target->data + ((size_t)py * target->width + x0) * 4;
			for (int px = x0; px <= x1; px++, out += 4) {
				int64_t cx = (int64_t)px * 256 + 128, cy = (int64_t)py * 256 + 128, e[3];
				BOOL in = YES;
				for (int i = 0; i < 3 && in; i++) {
					int a = (i + 1) % 3, b = (i + 2) % 3;
					int64_t dx = x[b] - x[a], dy = y[b] - y[a];
					e[i] = dx * (cy - y[a]) - dy * (cx - x[a]);
					in = e[i] > 0 || (e[i] == 0 && (dy < 0 || (dy == 0 && dx > 0)));
				}
				if (!in) continue;
				simd_float4 c = color;
				if (source) {
					double k0 = (double)e[0] / area, k1 = (double)e[1] / area, k2 = 1 - k0 - k1;
					c *= seen(source, k0 * q[0].x + k1 * q[1].x + k2 * q[2].x, k0 * q[0].y + k1 * q[1].y + k2 * q[2].y, linear);
				}
				store(out, blended(cut(c), load(out), mode));
			}
		}
	}
}

/* The rows of a quad from `from` up to `to`. */
static void quad(SKDrawItem *item, _SKPixels *texture, _SKPixels *target, CGAffineTransform t, int from, int to)
{
	CGAffineTransform m = CGAffineTransformConcat(item->transform, t);
	double det = m.a * m.d - m.b * m.c;
	if (!isfinite(det) || fabs(det) < 1e-9) return;
	CGRect box = CGRectApplyAffineTransform(CGRectMake(0, 0, 1, 1), m);
	int x0 = (int)MAX(0, floor(CGRectGetMinX(box))), x1 = (int)MIN(target->width, ceil(CGRectGetMaxX(box)));
	int y0 = (int)MAX(from, floor(CGRectGetMinY(box))), y1 = (int)MIN(to, ceil(CGRectGetMaxY(box)));
	if (item->mesh == nil && (x0 >= x1 || y0 >= y1)) return;
	CGAffineTransform back = CGAffineTransformInvert(m);
	BOOL turned = fabs(m.b) + fabs(m.c) > 1e-3 && fabs(m.a) + fabs(m.d) > 1e-3;
	/* pixels in a unit of u and v, for the edges of what is turned */
	double perU = fabs(det) / hypot(m.c, m.d), perV = fabs(det) / hypot(m.a, m.b);
	if (item->texture && texture == nil) return;
	BOOL linear = item->texture.filteringMode == SKTextureFilteringLinear;
	SKRGBA c = item->color;
	float a = simd_clamp(item->alpha, 0.0f, 1.0f);
	simd_float4 color = simd_make_float4(c.r * c.a, c.g * c.a, c.b * c.a, c.a) * a;
	CGRect part = item->part;
	SKBlendMode mode = item->blend;
	if (item->mesh) {
		CGAffineTransform s = CGAffineTransformIdentity;
		if (texture) s = CGAffineTransformMake(part.size.width * texture->width, 0, 0, -part.size.height * texture->height, part.origin.x * texture->width, (1 - part.origin.y) * texture->height);
		triangles(item->mesh, m, s, texture, linear, color, mode, target, from, to);
		return;
	}
	uint8_t *data = target->data;
	size_t width = target->width;
	for (int y = y0; y < y1; y++) {
		double u = back.a * (x0 + 0.5) + back.c * (y + 0.5) + back.tx, v = back.b * (x0 + 0.5) + back.d * (y + 0.5) + back.ty;
		uint8_t *p = data + ((size_t)y * width + x0) * 4;
		for (int x = x0; x < x1; x++, p += 4, u += back.a, v += back.b) {
			float cover = 1;
			if (turned) {
				double e = MIN(MIN(u, 1 - u) * perU, MIN(v, 1 - v) * perV) + 0.5;
				if (e <= 0) continue;
				if (e < 1) cover = e;
			} else if (u < -1e-9 || u >= 1 - 1e-9 || v < -1e-9 || v >= 1 - 1e-9) {
				continue;
			}
			simd_float4 s = color;
			if (texture) {
				double tx = (part.origin.x + u * part.size.width) * texture->width, ty = (1 - part.origin.y - v * part.size.height) * texture->height;
				s *= seen(texture, tx, ty, linear);
			}
			simd_float4 d = load(p), r = blended(cut(s), d, mode);
			store(p, cover < 1 ? d + (r - d) * cover : r);
		}
	}
}

/* Pixels on others, with an offset. */
static void put(_SKPixels *from, int ox, int oy, _SKPixels *target, float alpha, SKBlendMode mode)
{
	int x0 = MAX(0, ox), x1 = MIN(target->width, ox + from->width);
	if (x0 >= x1) return;
	alpha = simd_clamp(alpha, 0.0f, 1.0f);
	inBands(MAX(0, oy), MIN(target->height, oy + from->height), x1 - x0, ^(int a, int b) {
		for (int y = a; y < b; y++) {
			const uint8_t *s = from->data + ((size_t)(y - oy) * from->width + x0 - ox) * 4;
			uint8_t *d = target->data + ((size_t)y * target->width + x0) * 4;
			for (int x = x0; x < x1; x++, s += 4, d += 4)
				if (s[3] || s[0] || s[1] || s[2]) store(d, blended(cut(load(s) * alpha), load(d), mode));
		}
	});
}

/* The pixels that a rect of points covers. */
static BOOL covered(CGRect r, CGAffineTransform t, _SKPixels *target, double more, int *x, int *y, int *w, int *h)
{
	if (CGRectIsNull(r) || CGRectIsInfinite(r)) return NO;
	r = CGRectInset(CGRectApplyAffineTransform(r, t), -more, -more);
	double x0 = MAX(0, floor(r.origin.x)), y0 = MAX(0, floor(r.origin.y)), x1 = MIN(target->width, ceil(CGRectGetMaxX(r))), y1 = MIN(target->height, ceil(CGRectGetMaxY(r)));
	if (!(x0 < x1 && y0 < y1)) return NO;
	*x = (int)x0, *y = (int)y0, *w = (int)(x1 - x0), *h = (int)(y1 - y0);
	return YES;
}

static void picture(SKDrawItem *item, _SKPixels *target, CGAffineTransform t)
{
	int x, y, w, h;
	if (!covered(item->bounds, t, target, 1, &x, &y, &w, &h)) return;
	_SKPixels *own = [_SKPixels pixelsWithWidth:w height:h];
	CGContextRef c = [own createContext];
	if (c == NULL) return;
	CGContextTranslateCTM(c, 0, h);
	CGContextScaleCTM(c, 1, -1);
	CGContextTranslateCTM(c, -x, -y);
	CGContextConcatCTM(c, t);
	item->draw(c);
	CGContextRelease(c);
	put(own, x, y, target, item->alpha, item->blend);
}

static _SKPixels *filtered(_SKPixels *in, CIFilter *filter)
{
	CGImageRef image = [in copyImage];
	CIFilter *f = [filter copy];
	[f setValue:[CIImage imageWithCGImage:image] forKey:kCIInputImageKey];
	CGImageRelease(image);
	CIImage *out = f.outputImage;
	static CIContext *context;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ context = [CIContext context]; });
	CGImageRef made = out ? [context createCGImage:out fromRect:CGRectMake(0, 0, in->width, in->height)] : NULL;
	if (made == NULL) return in;
	_SKPixels *p = [_SKPixels pixelsWithImage:made];
	CGImageRelease(made);
	return p;
}

static void group(SKDrawItem *item, _SKPixels *target, CGAffineTransform t)
{
	int x, y, w, h;
	if (item->mesh) {
		/* all of it, seen or not: a warp may bring any part into view */
		CGRect r = CGRectIntegral(CGRectInset(CGRectApplyAffineTransform(item->bounds, t), -1, -1));
		if (!(r.size.width <= 16384 && r.size.height <= 16384)) return;
		_SKPixels *own = [_SKPixels pixelsWithWidth:(int)r.size.width height:(int)r.size.height];
		if (own == nil) return;
		CGAffineTransform move = CGAffineTransformMakeTranslation(-r.origin.x, -r.origin.y);
		[item->group renderInto:own transform:CGAffineTransformConcat(t, move)];
		if (item->filter) own = filtered(own, item->filter);
		CGAffineTransform m = CGAffineTransformConcat(item->transform, t);
		simd_float4 color = (simd_float4)simd_clamp(item->alpha, 0.0f, 1.0f);
		triangles(item->mesh, m, CGAffineTransformConcat(m, move), own, YES, color, item->blend, target, 0, target->height);
		return;
	}
	/* (a filter may draw outside of what it gets) */
	if (item->filter) x = y = 0, w = target->width, h = target->height;
	else if (!covered(item->bounds, t, target, 1, &x, &y, &w, &h)) return;
	_SKPixels *own = [_SKPixels pixelsWithWidth:w height:h];
	if (own == nil) return;
	CGAffineTransform moved = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(-x, -y));
	[item->group renderInto:own transform:moved];
	if (item->mask) {
		_SKPixels *mask = [_SKPixels pixelsWithWidth:w height:h];
		[item->mask renderInto:mask transform:moved];
		/* what the mask covers by a twentieth or more is shown whole */
		for (size_t i = 0; i < (size_t)w * h; i++)
			if (mask->data[i * 4 + 3] < 13) memset(own->data + i * 4, 0, 4);
	}
	if (item->filter) own = filtered(own, item->filter);
	put(own, x, y, target, item->alpha, item->blend);
}

- (void)renderInto:(_SKPixels *)target transform:(CGAffineTransform)t
{
	[self sort];
	NSUInteger count = items.count;
	for (NSUInteger i = 0; i < count; i++) {
		SKDrawItem *item = items[i];
		switch (item->kind) {
		case SKDrawQuad: {
			/* all the quads up to the next thing of another kind, by several threads: each has some rows */
			NSUInteger end = i + 1;
			while (end < count && items[end]->kind == SKDrawQuad) end++;
			NSMutableArray *textures = [NSMutableArray array];
			for (NSUInteger j = i; j < end; j++) [textures addObject:[items[j]->texture _pixels] ?: (id)NSNull.null];
			NSArray<SKDrawItem *> *all = items;
			size_t bands = MAX(1, MIN(16, target->height / 32));
			dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
				for (NSUInteger j = i; j < end; j++) {
					id texture = textures[j - i];
					quad(all[j], texture == NSNull.null ? nil : texture, target, t, (int)(target->height * band / bands), (int)(target->height * (band + 1) / bands));
				}
			});
			i = end - 1;
			break;
		}
		case SKDrawPicture: picture(item, target, t); break;
		case SKDrawGroup: group(item, target, t); break;
		}
	}
}
@end
