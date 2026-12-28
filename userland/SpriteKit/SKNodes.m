/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The nodes that draw: sprites, shapes and labels; and effects, crops, cameras. */
#import "SK_Finch.h"

SKRGBA SKRGBAFromColor(NSColor *color)
{
	color = [color colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
	if (color == nil) return (SKRGBA){ 0, 0, 0, 0 };
	return (SKRGBA){ color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent };
}

NSColor *SKColorFromRGBA(SKRGBA c) { return [NSColor colorWithDeviceRed:c.r green:c.g blue:c.b alpha:c.a]; }

static float clamp01(double v) { return v < 0 ? 0 : v > 1 ? 1 : v; }

void SKEncodeRGBA(NSCoder *c, SKRGBA v, NSString *key)
{
	[c encodeObject:@(v.r) forKey:[key stringByAppendingString:@"R"]];
	[c encodeObject:@(v.g) forKey:[key stringByAppendingString:@"G"]];
	[c encodeObject:@(v.b) forKey:[key stringByAppendingString:@"B"]];
	[c encodeObject:@(v.a) forKey:[key stringByAppendingString:@"A"]];
}

double SKDecodeNumber(NSCoder *c, NSString *key, double otherwise)
{
	if (![c containsValueForKey:key]) return otherwise;
	@try {
		id v = [c decodeObjectOfClass:NSNumber.class forKey:key];
		if (v) return [v doubleValue];
	} @catch (NSException *e) {
	}
	return [c decodeDoubleForKey:key];
}

SKRGBA SKDecodeRGBA(NSCoder *c, NSString *key, SKRGBA otherwise)
{
	return (SKRGBA){ SKDecodeNumber(c, [key stringByAppendingString:@"R"], otherwise.r), SKDecodeNumber(c, [key stringByAppendingString:@"G"], otherwise.g),
		SKDecodeNumber(c, [key stringByAppendingString:@"B"], otherwise.b), SKDecodeNumber(c, [key stringByAppendingString:@"A"], otherwise.a) };
}

SKRGBA SKMixed(SKRGBA c, float f) { return (SKRGBA){ 1 + (c.r - 1) * f, 1 + (c.g - 1) * f, 1 + (c.b - 1) * f, 1 + (c.a - 1) * f }; }

/* --- sprites --- */

@implementation SKSpriteNode
@dynamic shader, attributeValues, lightingBitMask, shadowCastBitMask, shadowedBitMask, normalTexture;
@synthesize texture = _texture, centerRect = _centerRect, colorBlendFactor = _colorBlendFactor, blendMode = _blendMode, anchorPoint = _anchorPoint, warpGeometry = _warpGeometry, subdivisionLevels = _subdivisionLevels;

+ (instancetype)spriteNodeWithTexture:(SKTexture *)texture { return [[self alloc] initWithTexture:texture]; }
+ (instancetype)spriteNodeWithImageNamed:(NSString *)name { return [[self alloc] initWithImageNamed:name]; }
+ (instancetype)spriteNodeWithColor:(NSColor *)color size:(CGSize)size { return [[self alloc] initWithColor:color size:size]; }
+ (instancetype)spriteNodeWithTexture:(SKTexture *)texture size:(CGSize)size { return [[self alloc] initWithTexture:texture color:NSColor.whiteColor size:size]; }

- (void)_defaults
{
	_centerRect = CGRectMake(0, 0, 1, 1);
	_anchorPoint = CGPointMake(0.5, 0.5);
	_subdivisionLevels = 2;
}

- (instancetype)init
{
	if ((self = [self initWithTexture:nil color:NSColor.whiteColor size:CGSizeZero])) _rgba.a = 0;
	return self;
}

- (instancetype)initWithTexture:(SKTexture *)texture color:(NSColor *)color size:(CGSize)size
{
	if (!(size.width >= 0 && size.height >= 0)) [NSException raise:NSInvalidArgumentException format:@"Invalid size specified: %@", SKPointText(CGPointMake(size.width, size.height))];
	if ((self = [super init])) {
		[self _defaults];
		_texture = texture;
		_rgba = SKRGBAFromColor(color);
		_base = CGSizeMake((float)size.width, (float)size.height);
	}
	return self;
}

- (instancetype)initWithTexture:(SKTexture *)texture { return [self initWithTexture:texture color:NSColor.whiteColor size:texture.size]; }
- (instancetype)initWithImageNamed:(NSString *)name { return [self initWithTexture:[SKTexture textureWithImageNamed:name]]; }
- (instancetype)initWithColor:(NSColor *)color size:(CGSize)size { return [self initWithTexture:nil color:color size:size]; }

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	SKEncodeRGBA(c, _rgba, @"_baseColor");
	[c encodeObject:@(_colorBlendFactor) forKey:@"_colorMix"];
	[c encodeObject:@(_blendMode) forKey:@"_blendMode"];
	[c encodeObject:_texture forKey:@"_texture"];
	[c encodeObject:[NSValue valueWithRect:_centerRect] forKey:@"_centerRect"];
	[c encodeObject:[NSValue valueWithPoint:_anchorPoint] forKey:@"_anchorPoint"];
	[c encodeObject:[NSValue valueWithRect:NSMakeRect(0, 0, _base.width, _base.height)] forKey:@"_bounds"];
	[c encodeObject:_warpGeometry forKey:@"_warpGeometry"];
	[c encodeObject:@(_subdivisionLevels) forKey:@"_subdivisionLevels"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		[self _defaults];
		_warpGeometry = [c decodeObjectOfClass:SKWarpGeometryGrid.class forKey:@"_warpGeometry"];
		_subdivisionLevels = SKDecodeNumber(c, @"_subdivisionLevels", 2);
		_rgba = SKDecodeRGBA(c, @"_baseColor", (SKRGBA){ 1, 1, 1, 1 });
		_colorBlendFactor = SKDecodeNumber(c, @"_colorMix", 0);
		_blendMode = SKDecodeNumber(c, @"_blendMode", 0);
		_texture = [c decodeObjectOfClass:SKTexture.class forKey:@"_texture"];
		_centerRect = SKDecodeRect(c, @"_centerRect", _centerRect);
		_anchorPoint = SKDecodePoint(c, @"_anchorPoint", _anchorPoint);
		_base = SKDecodeRect(c, @"_bounds", CGRectZero).size;
	}
	return self;
}

- (void)_copyFrom:(SKSpriteNode *)n
{
	[super _copyFrom:n];
	_texture = n->_texture;
	_rgba = n->_rgba;
	_base = n->_base;
	_warpGeometry = [n->_warpGeometry copy];
	_subdivisionLevels = n->_subdivisionLevels;
	_centerRect = n->_centerRect;
	_colorBlendFactor = n->_colorBlendFactor;
	_blendMode = n->_blendMode;
	_anchorPoint = n->_anchorPoint;
}

- (NSColor *)color { return SKColorFromRGBA(_rgba); }
- (void)setColor:(NSColor *)color { _rgba = SKRGBAFromColor(color); }
- (void)_setRGBA:(SKRGBA)rgba { _rgba = rgba; }
- (void)setSubdivisionLevels:(NSInteger)levels { _subdivisionLevels = (uint32_t)levels; } /* (as macOS keeps it) */
- (void)setColorBlendFactor:(CGFloat)f { _colorBlendFactor = clamp01(f); }
- (void)setAnchorPoint:(CGPoint)p { _anchorPoint = CGPointMake((float)p.x, (float)p.y); }
- (CGSize)size { return CGSizeMake(_base.width * fabsf(_scale.x), _base.height * fabsf(_scale.y)); }
- (void)setSize:(CGSize)size { _base = CGSizeMake((float)size.width, (float)size.height); }

- (void)scaleToSize:(CGSize)size
{
	if (_base.width != 0) self.xScale = size.width / _base.width;
	if (_base.height != 0) self.yScale = size.height / _base.height;
}

- (CGRect)_content
{
	CGRect r = CGRectMake(-_anchorPoint.x * _base.width, -_anchorPoint.y * _base.height, _base.width, _base.height);
	if (_warpGeometry) {
		CGRect w = [(SKWarpGeometryGrid *)_warpGeometry _bounds];
		r = CGRectMake(r.origin.x + w.origin.x * r.size.width, r.origin.y + w.origin.y * r.size.height, w.size.width * r.size.width, w.size.height * r.size.height);
	}
	return CGRectStandardize(r);
}

- (BOOL)isEqualToNode:(SKSpriteNode *)n
{
	return [super isEqualToNode:n] && CGSizeEqualToSize(n->_base, _base) && n->_rgba.r == _rgba.r && n->_rgba.g == _rgba.g && n->_rgba.b == _rgba.b && n->_rgba.a == _rgba.a &&
	    n->_colorBlendFactor == _colorBlendFactor && n->_blendMode == _blendMode && CGPointEqualToPoint(n->_anchorPoint, _anchorPoint) && n->_texture == _texture;
}

- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	if (_base.width == 0 || _base.height == 0) return;
	CGRect r = CGRectMake(-_anchorPoint.x * _base.width, -_anchorPoint.y * _base.height, _base.width, _base.height);
	SKRGBA c = _texture ? SKMixed(_rgba, _colorBlendFactor) : _rgba;
	if (c.a <= 0 && _blendMode == SKBlendModeAlpha) return;
	double xs[4] = { 0, 0, 1, 1 }, ys[4] = { 0, 0, 1, 1 }, us[4] = { 0, 0, 1, 1 }, vs[4] = { 0, 0, 1, 1 };
	int columns = 1, rows = 1;
	if (_texture && _warpGeometry == nil && !CGRectEqualToRect(_centerRect, CGRectMake(0, 0, 1, 1))) {
		/* nine parts: the outer ones keep the size they have in the texture, in the parent's points */
		CGSize natural = _texture.size;
		double w = fabs(_base.width * _scale.x), h = fabs(_base.height * _scale.y);
		double left = CGRectGetMinX(_centerRect) * natural.width, right = (1 - CGRectGetMaxX(_centerRect)) * natural.width;
		double bottom = CGRectGetMinY(_centerRect) * natural.height, top = (1 - CGRectGetMaxY(_centerRect)) * natural.height;
		if (w > 0 && h > 0) {
			double fx = left + right > w ? w / (left + right) : 1, fy = bottom + top > h ? h / (bottom + top) : 1;
			columns = rows = 3;
			xs[1] = left * fx / w, xs[2] = 1 - right * fx / w, xs[3] = 1;
			ys[1] = bottom * fy / h, ys[2] = 1 - top * fy / h, ys[3] = 1;
			us[1] = CGRectGetMinX(_centerRect), us[2] = CGRectGetMaxX(_centerRect), us[3] = 1;
			vs[1] = CGRectGetMinY(_centerRect), vs[2] = CGRectGetMaxY(_centerRect), vs[3] = 1;
		}
	}
	if (columns == 1) xs[1] = ys[1] = us[1] = vs[1] = 1;
	CGRect whole = _texture ? _texture->_rect : CGRectZero;
	NSData *mesh = [(SKWarpGeometryGrid *)_warpGeometry _meshWithLevels:_subdivisionLevels];
	for (int j = 0; j < rows; j++)
		for (int i = 0; i < columns; i++) {
			double w = xs[i + 1] - xs[i], h = ys[j + 1] - ys[j];
			if (w <= 0 || h <= 0) continue;
			SKDrawItem *item = [drawing add:SKDrawQuad z:z];
			CGAffineTransform unit = { w * r.size.width, 0, 0, h * r.size.height, r.origin.x + xs[i] * r.size.width, r.origin.y + ys[j] * r.size.height };
			item->transform = CGAffineTransformConcat(unit, t);
			item->texture = _texture;
			item->part = CGRectMake(whole.origin.x + us[i] * whole.size.width, whole.origin.y + vs[j] * whole.size.height, (us[i + 1] - us[i]) * whole.size.width, (vs[j + 1] - vs[j]) * whole.size.height);
			item->color = c;
			item->alpha = alpha;
			item->blend = _blendMode;
			item->mesh = mesh;
		}
}

- (NSString *)description
{
	CGSize s = self.size;
	return [NSString stringWithFormat:@"<SKSpriteNode> name:'%@' texture:[%@] position:%@ scale:{%.2f, %.2f} size:%@ anchor:%@ rotation:%.2f", _name, _texture ? _texture.description : @"'nil'",
	    SKPointText(self.position), _scale.x, _scale.y, SKPointText(CGPointMake(s.width, s.height)), SKPointText(_anchorPoint), _zRotation];
}
@end

/* --- shapes --- */

@implementation SKShapeNode {
	CGPathRef _path;
	SKRGBA _stroke, _fill;
}
@dynamic fillShader, strokeShader, attributeValues, fillTexture, strokeTexture;
@synthesize blendMode = _blendMode, antialiased = _antialiased, lineWidth = _lineWidth, glowWidth = _glowWidth, lineCap = _lineCap, lineJoin = _lineJoin, miterLimit = _miterLimit;

- (void)_defaults
{
	_stroke = (SKRGBA){ 1, 1, 1, 1 };
	_lineWidth = 1;
	_lineJoin = kCGLineJoinBevel;
	_miterLimit = 0.5;
	_antialiased = YES;
}

- (instancetype)init
{
	if ((self = [super init])) [self _defaults];
	return self;
}

- (void)dealloc { CGPathRelease(_path); }

+ (instancetype)_nodeTaking:(CGPathRef CF_CONSUMED)path
{
	SKShapeNode *n = [[self alloc] init];
	n->_path = path;
	return n;
}

+ (instancetype)shapeNodeWithPath:(CGPathRef)path { return [self _nodeTaking:CGPathCreateCopy(path)]; }

+ (instancetype)shapeNodeWithPath:(CGPathRef)path centered:(BOOL)centered
{
	if (!centered || path == NULL) return [self shapeNodeWithPath:path];
	CGRect r = CGPathGetBoundingBox(path);
	CGAffineTransform t = CGAffineTransformMakeTranslation(-CGRectGetMidX(r), -CGRectGetMidY(r));
	return [self _nodeTaking:CGPathCreateCopyByTransformingPath(path, &t)];
}

static CGRect around(CGSize s) { return CGRectMake(-s.width / 2, -s.height / 2, s.width, s.height); }

+ (instancetype)shapeNodeWithRect:(CGRect)rect { return [self _nodeTaking:CGPathCreateWithRect(rect, NULL)]; }
+ (instancetype)shapeNodeWithRectOfSize:(CGSize)size { return [self shapeNodeWithRect:around(size)]; }

+ (instancetype)shapeNodeWithRect:(CGRect)rect cornerRadius:(CGFloat)radius
{
	radius = MIN(radius, MIN(rect.size.width, rect.size.height) / 2);
	return [self _nodeTaking:CGPathCreateWithRoundedRect(rect, MAX(radius, 0), MAX(radius, 0), NULL)];
}

+ (instancetype)shapeNodeWithRectOfSize:(CGSize)size cornerRadius:(CGFloat)radius { return [self shapeNodeWithRect:around(size) cornerRadius:radius]; }
+ (instancetype)shapeNodeWithCircleOfRadius:(CGFloat)radius { return [self shapeNodeWithEllipseInRect:CGRectMake(-radius, -radius, 2 * radius, 2 * radius)]; }
+ (instancetype)shapeNodeWithEllipseInRect:(CGRect)rect { return [self _nodeTaking:CGPathCreateWithEllipseInRect(rect, NULL)]; }
+ (instancetype)shapeNodeWithEllipseOfSize:(CGSize)size { return [self shapeNodeWithEllipseInRect:around(size)]; }

+ (instancetype)shapeNodeWithPoints:(CGPoint *)points count:(size_t)count
{
	CGMutablePathRef path = CGPathCreateMutable();
	if (count) CGPathAddLines(path, NULL, points, count);
	return [self _nodeTaking:path];
}

/* A curve through the points (Catmull-Rom). */
+ (instancetype)shapeNodeWithSplinePoints:(CGPoint *)p count:(size_t)count
{
	CGMutablePathRef path = CGPathCreateMutable();
	if (count) CGPathMoveToPoint(path, NULL, p[0].x, p[0].y);
	for (size_t i = 0; i + 1 < count; i++) {
		CGPoint a = p[i ? i - 1 : 0], b = p[i], c = p[i + 1], d = p[i + 2 < count ? i + 2 : count - 1];
		CGPathAddCurveToPoint(path, NULL, b.x + (c.x - a.x) / 6, b.y + (c.y - a.y) / 6, c.x - (d.x - b.x) / 6, c.y - (d.y - b.y) / 6, c.x, c.y);
	}
	return [self _nodeTaking:path];
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	SKEncodeRGBA(c, _stroke, @"_strokeColor");
	SKEncodeRGBA(c, _fill, @"_fillColor");
	[c encodeObject:@(_lineWidth) forKey:@"_lineWidth"];
	[c encodeObject:@(_glowWidth) forKey:@"_smoothWidth"];
	[c encodeObject:@(_antialiased) forKey:@"_smoothStroke"];
	[c encodeInt:_lineCap forKey:@"_lineCap"];
	[c encodeInt:_lineJoin forKey:@"_lineJoin"];
	[c encodeFloat:_miterLimit forKey:@"_miterLimit"];
	[c encodeInteger:_blendMode forKey:@"_blendMode"];
	SKEncodePath(c, _path);
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		[self _defaults];
		_stroke = SKDecodeRGBA(c, @"_strokeColor", _stroke);
		_fill = SKDecodeRGBA(c, @"_fillColor", _fill);
		_lineWidth = SKDecodeNumber(c, @"_lineWidth", 1);
		_glowWidth = SKDecodeNumber(c, @"_smoothWidth", 0);
		_antialiased = SKDecodeNumber(c, @"_smoothStroke", 1) != 0;
		_lineCap = SKDecodeNumber(c, @"_lineCap", 0);
		_lineJoin = SKDecodeNumber(c, @"_lineJoin", kCGLineJoinBevel);
		_miterLimit = SKDecodeNumber(c, @"_miterLimit", 0.5);
		_blendMode = SKDecodeNumber(c, @"_blendMode", 0);
		_path = SKDecodePath(c);
	}
	return self;
}

- (void)_copyFrom:(SKShapeNode *)n
{
	[super _copyFrom:n];
	self.path = n->_path;
	_stroke = n->_stroke;
	_fill = n->_fill;
	_blendMode = n->_blendMode;
	_antialiased = n->_antialiased;
	_lineWidth = n->_lineWidth;
	_glowWidth = n->_glowWidth;
	_lineCap = n->_lineCap;
	_lineJoin = n->_lineJoin;
	_miterLimit = n->_miterLimit;
}

- (CGPathRef)path { return _path; }
- (void)setPath:(CGPathRef)path
{
	CGPathRef copy = path ? CGPathCreateCopy(path) : NULL;
	CGPathRelease(_path);
	_path = copy;
}
- (NSColor *)strokeColor { return SKColorFromRGBA(_stroke); }
- (void)setStrokeColor:(NSColor *)c { _stroke = SKRGBAFromColor(c); }
- (NSColor *)fillColor { return SKColorFromRGBA(_fill); }
- (void)setFillColor:(NSColor *)c { _fill = SKRGBAFromColor(c); }

- (CGFloat)lineLength
{
	if (_path == NULL) return 0;
	__block double length = 0;
	__block CGPoint at = { 0, 0 }, start = { 0, 0 };
	CGPathApplyWithBlock(_path, ^(const CGPathElement *e) {
		const CGPoint *p = e->points;
		CGPoint from = at;
		switch (e->type) {
		case kCGPathElementMoveToPoint: at = start = p[0]; break;
		case kCGPathElementAddLineToPoint: length += hypot(p[0].x - at.x, p[0].y - at.y); at = p[0]; break;
		case kCGPathElementCloseSubpath: length += hypot(start.x - at.x, start.y - at.y); at = start; break;
		default:
			for (int i = 1; i <= 64; i++) {
				double t = i / 64.0, u = 1 - t;
				CGPoint q;
				if (e->type == kCGPathElementAddQuadCurveToPoint)
					q = CGPointMake(u * u * from.x + 2 * u * t * p[0].x + t * t * p[1].x, u * u * from.y + 2 * u * t * p[0].y + t * t * p[1].y);
				else
					q = CGPointMake(u * u * u * from.x + 3 * u * u * t * p[0].x + 3 * u * t * t * p[1].x + t * t * t * p[2].x, u * u * u * from.y + 3 * u * u * t * p[0].y + 3 * u * t * t * p[1].y + t * t * t * p[2].y);
				length += hypot(q.x - at.x, q.y - at.y);
				at = q;
			}
		}
	});
	return length;
}

/* (macOS leaves 1.2 points more on each side of a smooth line) */
- (CGRect)_content
{
	if (_path == NULL || CGPathIsEmpty(_path)) return CGRectNull;
	CGRect r = CGPathGetPathBoundingBox(_path);
	if (_stroke.a > 0 && _lineWidth > 0) {
		CGPathRef line = CGPathCreateCopyByStrokingPath(_path, NULL, _lineWidth + (_antialiased ? 2.4 : 0) + 2 * _glowWidth, _lineCap, _lineJoin, MAX(_miterLimit, 1));
		if (line) {
			CGRect whole = CGPathGetPathBoundingBox(line);
			if (!CGRectIsNull(whole)) r = CGRectUnion(r, whole);
			CGPathRelease(line);
		}
	}
	return r;
}

- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	CGRect r = [self _content];
	if (CGRectIsNull(r)) return;
	SKRGBA stroke = _stroke, fill = _fill;
	double width = _lineWidth, glow = _glowWidth, miter = _miterLimit;
	BOOL smooth = _antialiased;
	CGLineCap cap = _lineCap;
	CGLineJoin join = _lineJoin;
	id path = (__bridge id)_path;
	SKDrawItem *item = [drawing add:SKDrawPicture z:z];
	item->bounds = CGRectApplyAffineTransform(r, t);
	item->alpha = alpha;
	item->blend = _blendMode;
	item->draw = ^(CGContextRef c) {
		CGContextSetShouldAntialias(c, smooth);
		CGContextConcatCTM(c, t);
		if (fill.a > 0) {
			CGContextSetRGBFillColor(c, fill.r, fill.g, fill.b, fill.a);
			CGContextAddPath(c, (__bridge CGPathRef)path);
			CGContextFillPath(c);
		}
		if (stroke.a > 0 && width > 0) {
			CGContextSetLineCap(c, cap);
			CGContextSetLineJoin(c, join);
			CGContextSetMiterLimit(c, miter);
			int steps = glow > 0 ? 8 : 0;
			for (int i = 0; i < steps; i++) {
				CGContextSetRGBStrokeColor(c, stroke.r, stroke.g, stroke.b, stroke.a / steps);
				CGContextSetLineWidth(c, width + 2 * glow * (steps - i) / steps);
				CGContextAddPath(c, (__bridge CGPathRef)path);
				CGContextStrokePath(c);
			}
			CGContextSetRGBStrokeColor(c, stroke.r, stroke.g, stroke.b, stroke.a);
			CGContextSetLineWidth(c, width);
			CGContextAddPath(c, (__bridge CGPathRef)path);
			CGContextStrokePath(c);
		}
	};
}

- (NSString *)description { return [NSString stringWithFormat:@"<SKShapeNode> name:'%@' accumulatedFrame:%@", _name, SKRectText([self calculateAccumulatedFrame])]; }
@end

/* --- labels --- */

@implementation SKLabelNode {
	SKRGBA _fontRGBA, _rgba;
	NSAttributedString *_shown; /* what is drawn, until something changes */
	CGRect _bounds;
	BOOL _known;
}
@synthesize verticalAlignmentMode = _verticalAlignmentMode, horizontalAlignmentMode = _horizontalAlignmentMode, numberOfLines = _numberOfLines, lineBreakMode = _lineBreakMode,
            preferredMaxLayoutWidth = _preferredMaxLayoutWidth, fontName = _fontName, text = _text, attributedText = _attributedText, fontSize = _fontSize, colorBlendFactor = _colorBlendFactor, blendMode = _blendMode;

- (void)_defaults
{
	_fontName = @"HelveticaNeue-UltraLight";
	_fontSize = 32;
	_fontRGBA = _rgba = (SKRGBA){ 1, 1, 1, 1 };
	_numberOfLines = 1;
	_lineBreakMode = NSLineBreakByTruncatingTail;
}

- (instancetype)init
{
	if ((self = [super init])) [self _defaults];
	return self;
}

- (instancetype)initWithFontNamed:(NSString *)name
{
	if ((self = [self init])) _fontName = [name copy];
	return self;
}

+ (instancetype)labelNodeWithFontNamed:(NSString *)name { return [[self alloc] initWithFontNamed:name]; }

+ (instancetype)labelNodeWithText:(NSString *)text
{
	SKLabelNode *n = [self node];
	n.text = text;
	return n;
}

+ (instancetype)labelNodeWithAttributedText:(NSAttributedString *)text
{
	SKLabelNode *n = [self node];
	n.attributedText = text;
	return n;
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_text forKey:@"_text"];
	[c encodeObject:_attributedText forKey:@"_attributedText"];
	[c encodeObject:_fontName forKey:@"_fontName"];
	[c encodeFloat:_fontSize forKey:@"_fontSize"];
	[c encodeFloat:_fontRGBA.r forKey:@"_fontColorR"];
	[c encodeFloat:_fontRGBA.g forKey:@"_fontColorG"];
	[c encodeFloat:_fontRGBA.b forKey:@"_fontColorB"];
	[c encodeFloat:_fontRGBA.a forKey:@"_fontColorA"];
	[c encodeFloat:_rgba.r forKey:@"_colorR"];
	[c encodeFloat:_rgba.g forKey:@"_colorG"];
	[c encodeFloat:_rgba.b forKey:@"_colorB"];
	[c encodeFloat:_rgba.a forKey:@"_colorA"];
	[c encodeFloat:_colorBlendFactor forKey:@"_labelColorBlend"];
	[c encodeInteger:_blendMode forKey:@"_labelBlendMode"];
	[c encodeObject:@(_horizontalAlignmentMode) forKey:@"_horizontalAlignmentMode"];
	[c encodeObject:@(_verticalAlignmentMode) forKey:@"_verticalAlignmentMode"];
	[c encodeObject:@(_numberOfLines) forKey:@"_numberOfLines"];
	[c encodeObject:@(_preferredMaxLayoutWidth) forKey:@"_preferredMaxLayoutWidth"];
	[c encodeInteger:_lineBreakMode forKey:@"_lineBreakMode"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		[self _defaults];
		_text = [[c decodeObjectOfClass:NSString.class forKey:@"_text"] copy];
		_attributedText = [[c decodeObjectOfClass:NSAttributedString.class forKey:@"_attributedText"] copy];
		_fontName = [[c decodeObjectOfClass:NSString.class forKey:@"_fontName"] copy];
		_fontSize = SKDecodeNumber(c, @"_fontSize", 32);
		_fontRGBA = SKDecodeRGBA(c, @"_fontColor", _fontRGBA);
		_rgba = SKDecodeRGBA(c, @"_color", _rgba);
		_colorBlendFactor = SKDecodeNumber(c, @"_labelColorBlend", 0);
		_blendMode = SKDecodeNumber(c, @"_labelBlendMode", 0);
		_horizontalAlignmentMode = SKDecodeNumber(c, @"_horizontalAlignmentMode", 0);
		_verticalAlignmentMode = SKDecodeNumber(c, @"_verticalAlignmentMode", 0);
		_numberOfLines = SKDecodeNumber(c, @"_numberOfLines", 1);
		_preferredMaxLayoutWidth = SKDecodeNumber(c, @"_preferredMaxLayoutWidth", 0);
		_lineBreakMode = SKDecodeNumber(c, @"_lineBreakMode", NSLineBreakByTruncatingTail);
	}
	return self;
}

- (void)_copyFrom:(SKLabelNode *)n
{
	[super _copyFrom:n];
	_text = n->_text;
	_attributedText = n->_attributedText;
	_fontName = n->_fontName;
	_fontSize = n->_fontSize;
	_fontRGBA = n->_fontRGBA;
	_rgba = n->_rgba;
	_colorBlendFactor = n->_colorBlendFactor;
	_blendMode = n->_blendMode;
	_horizontalAlignmentMode = n->_horizontalAlignmentMode;
	_verticalAlignmentMode = n->_verticalAlignmentMode;
	_numberOfLines = n->_numberOfLines;
	_preferredMaxLayoutWidth = n->_preferredMaxLayoutWidth;
	_lineBreakMode = n->_lineBreakMode;
	_known = NO;
}

- (void)setText:(NSString *)v { if (v != _text && ![v isEqualToString:_text]) { _text = [v copy]; _known = NO; } }
- (void)setAttributedText:(NSAttributedString *)v { _attributedText = [v copy]; _known = NO; }
- (void)setFontName:(NSString *)v { _fontName = [v copy]; _known = NO; }
- (void)setFontSize:(CGFloat)v { _fontSize = v; _known = NO; }
- (void)setNumberOfLines:(NSInteger)v { _numberOfLines = v; _known = NO; }
- (void)setLineBreakMode:(NSLineBreakMode)v { _lineBreakMode = v; _known = NO; }
- (void)setPreferredMaxLayoutWidth:(CGFloat)v { _preferredMaxLayoutWidth = v; _known = NO; }
- (void)setHorizontalAlignmentMode:(SKLabelHorizontalAlignmentMode)v { _horizontalAlignmentMode = v; _known = NO; }
- (void)setVerticalAlignmentMode:(SKLabelVerticalAlignmentMode)v { _verticalAlignmentMode = v; _known = NO; }
- (NSColor *)fontColor { return SKColorFromRGBA(_fontRGBA); }
- (void)setFontColor:(NSColor *)c { _fontRGBA = SKRGBAFromColor(c); _known = NO; }
- (NSColor *)color { return SKColorFromRGBA(_rgba); }
- (void)setColor:(NSColor *)c { _rgba = SKRGBAFromColor(c); _known = NO; }
- (void)setColorBlendFactor:(CGFloat)f { _colorBlendFactor = clamp01(f); _known = NO; }

- (BOOL)_isOneLine { return _numberOfLines == 1; }

static CTFrameRef copyFrame(NSAttributedString *text, CGRect r)
{
	CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)text);
	CGPathRef path = CGPathCreateWithRect(r, NULL);
	CTFrameRef frame = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), path, NULL);
	CGPathRelease(path);
	CFRelease(setter);
	return frame;
}

/* The text and where it is, in the node's coordinates. */
- (void)_layOut
{
	if (_known) return;
	_known = YES;
	NSMutableAttributedString *s;
	if (_attributedText) {
		s = [_attributedText mutableCopy];
	} else {
		NSFont *font = _fontName ? [NSFont fontWithName:_fontName size:_fontSize] : nil;
		if (font == nil && _fontName) NSLog(@"SKLabelNode: \"%@\" font not found.", _fontName);
		SKRGBA m = SKMixed(_rgba, _colorBlendFactor), f = _fontRGBA;
		NSColor *color = [NSColor colorWithSRGBRed:f.r * m.r green:f.g * m.g blue:f.b * m.b alpha:f.a * m.a];
		s = [[NSMutableAttributedString alloc] initWithString:_text ?: @"" attributes:@{ NSFontAttributeName : font ?: [NSFont fontWithName:@"Helvetica" size:_fontSize] ?: [NSFont systemFontOfSize:_fontSize], NSForegroundColorAttributeName : color }];
	}
	CGRect ink;
	if ([self _isOneLine]) {
		[s.mutableString replaceOccurrencesOfString:@"\n" withString:@"" options:0 range:NSMakeRange(0, s.length)];
		CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)s);
		ink = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
		CFRelease(line);
		if (CGRectIsNull(ink) || CGRectIsEmpty(ink)) ink = CGRectZero;
		ink = CGRectIntegral(ink);
	} else {
		if (_lineBreakMode == NSLineBreakByCharWrapping && s.length) {
			NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
			style.lineBreakMode = NSLineBreakByCharWrapping;
			[s addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(0, s.length)];
		}
		CGSize most = CGSizeMake(_preferredMaxLayoutWidth > 0 ? _preferredMaxLayoutWidth : 1e5, 1e5);
		if (_numberOfLines > 0 && _preferredMaxLayoutWidth > 0 && s.length) {
			/* macOS's have one line more than was asked for, if there is so much, and as many as there are without a width;
			 * the rest is left out, without an ellipsis */
			CTFrameRef frame = copyFrame(s, (CGRect){ { 0, 0 }, most });
			NSArray *lines = (__bridge NSArray *)CTFrameGetLines(frame);
			if ((NSInteger)lines.count > _numberOfLines + 1) {
				CFRange last = CTLineGetStringRange((__bridge CTLineRef)lines[_numberOfLines]);
				[s deleteCharactersInRange:NSMakeRange(last.location + last.length, s.length - last.location - last.length)];
			}
			CFRelease(frame);
		}
		CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)s);
		CGSize size = s.length ? CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, 0), NULL, most, NULL) : CGSizeZero;
		CFRelease(setter);
		ink = CGRectMake(0, 0, ceil(size.width), ceil(size.height));
	}
	/* macOS's has two points to spare in each direction */
	double w = ink.size.width + 2, h = ink.size.height + 2, x = 0, y = ink.origin.y;
	if (_horizontalAlignmentMode == SKLabelHorizontalAlignmentModeCenter) x = -floor(w / 2);
	if (_horizontalAlignmentMode == SKLabelHorizontalAlignmentModeRight) x = -w;
	if (_verticalAlignmentMode == SKLabelVerticalAlignmentModeCenter) y = -floor(h / 2);
	if (_verticalAlignmentMode == SKLabelVerticalAlignmentModeTop) y = -h;
	if (_verticalAlignmentMode == SKLabelVerticalAlignmentModeBottom) y = 0;
	_bounds = CGRectMake(x, y, w, h);
	_shown = s;
}

- (CGRect)_content
{
	[self _layOut];
	return _bounds;
}

- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	[self _layOut];
	if (_shown.length == 0) return;
	NSAttributedString *text = _shown;
	CGRect r = _bounds;
	BOOL one = [self _isOneLine];
	SKDrawItem *item = [drawing add:SKDrawPicture z:z];
	item->bounds = CGRectApplyAffineTransform(r, t);
	item->alpha = alpha;
	item->blend = _blendMode;
	item->draw = ^(CGContextRef c) {
		CGContextConcatCTM(c, t);
		if (one) {
			CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
			CGRect ink = CGRectIntegral(CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds));
			CGContextSetTextMatrix(c, CGAffineTransformIdentity);
			CGContextSetTextPosition(c, r.origin.x + 1 - ink.origin.x, r.origin.y + 1 - ink.origin.y);
			CTLineDraw(line, c);
			CFRelease(line);
			return;
		}
		/* (a little more room, so that no line is broken by what was rounded) */
		CTFrameRef frame = copyFrame(text, CGRectMake(r.origin.x + 1, r.origin.y - 1, r.size.width, r.size.height));
		CGContextSetTextMatrix(c, CGAffineTransformIdentity);
		CTFrameDraw(frame, c);
		CFRelease(frame);
	};
}

- (NSString *)description
{
	return [NSString stringWithFormat:@"<SKLabelNode> name:'%@' text:'%@' fontName:'%@' position:%@", _name, _attributedText.string ?: _text, _fontName, SKPointText(self.position)];
}
@end

/* --- effects and crops --- */

@implementation SKEffectNode
@dynamic shader, attributeValues;
@synthesize warpGeometry = _warpGeometry, subdivisionLevels = _subdivisionLevels;
@synthesize filter = _filter, shouldCenterFilter = _shouldCenterFilter, shouldEnableEffects = _shouldEnableEffects, shouldRasterize = _shouldRasterize, blendMode = _blendMode;

- (instancetype)init
{
	if ((self = [super init])) {
		_shouldEnableEffects = _shouldCenterFilter = YES;
		_subdivisionLevels = 2;
	}
	return self;
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_filter forKey:@"_filter"];
	[c encodeObject:@(_shouldCenterFilter) forKey:@"_shouldCenterFilter"];
	[c encodeObject:@(_shouldEnableEffects) forKey:@"_shouldEnableEffects"];
	[c encodeObject:@(_shouldRasterize) forKey:@"_shouldRasterize"];
	[c encodeObject:_warpGeometry forKey:@"_warpGeometry"];
	[c encodeObject:@(_subdivisionLevels) forKey:@"_subdivisionLevels"];
	[c encodeObject:@(_blendMode) forKey:@"_blendMode"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) {
		_filter = [c decodeObjectOfClass:CIFilter.class forKey:@"_filter"];
		_shouldCenterFilter = SKDecodeNumber(c, @"_shouldCenterFilter", 1) != 0;
		_shouldEnableEffects = SKDecodeNumber(c, @"_shouldEnableEffects", 1) != 0;
		_shouldRasterize = SKDecodeNumber(c, @"_shouldRasterize", 0) != 0;
		_warpGeometry = [c decodeObjectOfClass:SKWarpGeometryGrid.class forKey:@"_warpGeometry"];
		_subdivisionLevels = SKDecodeNumber(c, @"_subdivisionLevels", 2);
		_blendMode = SKDecodeNumber(c, @"_blendMode", 0);
	}
	return self;
}

- (void)_copyFrom:(SKEffectNode *)n
{
	[super _copyFrom:n];
	_filter = [n->_filter copy];
	_shouldCenterFilter = n->_shouldCenterFilter;
	_shouldEnableEffects = n->_shouldEnableEffects;
	_shouldRasterize = n->_shouldRasterize;
	_warpGeometry = [n->_warpGeometry copy];
	_subdivisionLevels = n->_subdivisionLevels;
	_blendMode = n->_blendMode;
}

- (void)setSubdivisionLevels:(NSInteger)levels { _subdivisionLevels = (uint32_t)levels; } /* (as macOS keeps it) */
- (BOOL)_drawsChildren { return _shouldEnableEffects; }

- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	if (!_shouldEnableEffects || _children.count == 0) return;
	SKDrawItem *item = [drawing add:SKDrawGroup z:z];
	item->group = [[SKDrawing alloc] init];
	item->group->scale = drawing->scale;
	for (SKNode *child in _children) [item->group addNode:child transform:t alpha:1 z:0];
	item->bounds = CGRectNull;
	CGRect all = CGRectNull;
	for (SKNode *child in _children) {
		CGRect r = [child calculateAccumulatedFrame];
		if (CGRectIsEmpty(r)) continue;
		all = CGRectUnion(all, r);
		item->bounds = CGRectUnion(item->bounds, CGRectApplyAffineTransform(r, t));
	}
	if (_warpGeometry && !CGRectIsEmpty(all)) {
		item->mesh = [(SKWarpGeometryGrid *)_warpGeometry _meshWithLevels:_subdivisionLevels];
		item->transform = CGAffineTransformConcat(CGAffineTransformMake(all.size.width, 0, 0, all.size.height, all.origin.x, all.origin.y), t);
	}
	item->alpha = alpha;
	item->blend = _blendMode;
	item->filter = _filter;
}

- (NSString *)description
{
	return [NSString stringWithFormat:@"<SKEffectNode> name:'%@' shouldEnableEffects:'%@' filter:'%@' position:%@ accumulatedFrame:%@", _name, _shouldEnableEffects ? @"YES" : @"NO", _filter ? _filter.name : @"nil",
	    SKPointText(self.position), SKRectText([self calculateAccumulatedFrame])];
}
@end

@implementation SKCropNode
@synthesize maskNode = _maskNode;

- (void)encodeWithCoder:(NSCoder *)c
{
	[super encodeWithCoder:c];
	[c encodeObject:_maskNode forKey:@"_mask"];
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [super initWithCoder:c])) _maskNode = [c decodeObjectOfClass:SKNode.class forKey:@"_mask"];
	return self;
}

- (void)_copyFrom:(SKCropNode *)n
{
	[super _copyFrom:n];
	_maskNode = [n->_maskNode copy];
}

- (void)_update:(double)time speed:(float)speed paused:(BOOL)paused
{
	[super _update:time speed:speed paused:paused];
	[_maskNode _update:time speed:speed * _speed paused:paused || _paused];
}

- (BOOL)_drawsChildren { return _maskNode != nil; }

- (void)_addTo:(SKDrawing *)drawing transform:(CGAffineTransform)t alpha:(float)alpha z:(double)z
{
	if (_maskNode == nil || _children.count == 0) return;
	SKDrawItem *item = [drawing add:SKDrawGroup z:z];
	item->group = [[SKDrawing alloc] init];
	item->mask = [[SKDrawing alloc] init];
	item->group->scale = item->mask->scale = drawing->scale;
	for (SKNode *child in _children) [item->group addNode:child transform:t alpha:1 z:0];
	[item->mask addNode:_maskNode transform:t alpha:1 z:0];
	item->bounds = CGRectApplyAffineTransform([_maskNode calculateAccumulatedFrame], t);
	item->alpha = alpha;
}
@end

@implementation SKCameraNode
- (BOOL)containsNode:(SKNode *)node
{
	SKScene *scene = self.scene;
	if (scene == nil || node.scene != scene) return NO;
	CGSize size = scene.size;
	CGPoint a = scene.anchorPoint;
	/* what the camera sees, in its own coordinates */
	CGRect seen = CGRectMake(-a.x * size.width, -a.y * size.height, size.width, size.height);
	CGRect r = [node calculateAccumulatedFrame];
	if (node.parent) r = CGRectApplyAffineTransform(r, [node.parent _worldTransform]);
	r = CGRectApplyAffineTransform(r, CGAffineTransformInvert([self _worldTransform]));
	return CGRectIntersectsRect(seen, r);
}

static void collect(SKCameraNode *camera, SKNode *node, NSMutableSet *set)
{
	for (SKNode *child in node.children) {
		if (child != camera && !CGRectIsEmpty([child _content]) && [camera containsNode:child]) [set addObject:child];
		collect(camera, child, set);
	}
}

- (NSSet<SKNode *> *)containedNodeSet
{
	NSMutableSet *set = [NSMutableSet set];
	if (self.scene) collect(self, self.scene, set);
	return set;
}
@end
