/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Textures, and ones that change. (Atlases: SKAtlas.m) */
#import "SK_Finch.h"
#import <ImageIO/ImageIO.h>

@implementation _SKPixels
+ (instancetype)pixelsWithWidth:(int)width height:(int)height
{
	if (width < 1 || height < 1 || width > 32768 || height > 32768) return nil;
	_SKPixels *p = [[self alloc] init];
	p->data = calloc((size_t)width * height, 4);
	if (p->data == NULL) return nil;
	p->width = width;
	p->height = height;
	return p;
}

- (void)dealloc { free(data); }

- (CGContextRef)createContext
{
	CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGContextRef c = CGBitmapContextCreate(data, width, height, 8, (size_t)width * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
	CGColorSpaceRelease(space);
	return c;
}

+ (instancetype)pixelsWithImage:(CGImageRef)image
{
	_SKPixels *p = [self pixelsWithWidth:(int)CGImageGetWidth(image) height:(int)CGImageGetHeight(image)];
	if (p == nil) return nil;
	CGContextRef c = [p createContext];
	CGContextSetBlendMode(c, kCGBlendModeCopy);
	CGContextDrawImage(c, CGRectMake(0, 0, p->width, p->height), image);
	CGContextRelease(c);
	return p;
}

- (CGImageRef)copyImage
{
	NSData *copy = [NSData dataWithBytes:data length:(size_t)width * height * 4];
	CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)copy);
	CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
	CGImageRef image = CGImageCreate(width, height, 8, 32, (size_t)width * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, provider, NULL, YES, kCGRenderingIntentDefault);
	CGColorSpaceRelease(space);
	CGDataProviderRelease(provider);
	return image;
}
@end

@implementation _SKSource
- (instancetype)init
{
	if ((self = [super init])) filtering = SKTextureFilteringLinear;
	return self;
}
@end

@implementation SKTexture
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)init
{
	if ((self = [super init])) {
		_rect = CGRectMake(0, 0, 1, 1);
		_source = [_SKSource new];
		_cropScale = CGPointMake(1, 1);
	}
	return self;
}

- (instancetype)_initWithPixels:(_SKPixels *)pixels size:(CGSize)size
{
	if ((self = [self init])) {
		_pixels = pixels;
		_size = size;
	}
	return self;
}

- (_SKPixels *)_pixels { return _pixels; }

/* What macOS shows for a picture that isn't there: white with a red cross, 128 by 128 with a clear edge. */
static _SKPixels *missing(void)
{
	static _SKPixels *p;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		p = [_SKPixels pixelsWithWidth:128 height:128];
		CGContextRef c = [p createContext];
		CGContextSetRGBFillColor(c, 1, 1, 1, 1);
		CGContextClipToRect(c, CGRectMake(2, 2, 124, 124));
		CGContextFillRect(c, CGRectMake(0, 0, 128, 128));
		CGContextSetRGBStrokeColor(c, 0.9, 0.13, 0, 1);
		CGContextSetLineWidth(c, 17);
		CGContextMoveToPoint(c, 0, 0);
		CGContextAddLineToPoint(c, 128, 128);
		CGContextMoveToPoint(c, 0, 128);
		CGContextAddLineToPoint(c, 128, 0);
		CGContextStrokePath(c);
		CGContextRelease(c);
	});
	return p;
}

- (void)_loadImage:(NSImage *)image
{
	NSRect r = { NSZeroPoint, image.size };
	double scale = 1; /* the most detailed representation */
	for (NSImageRep *rep in image.representations)
		if (rep.pixelsWide > 0 && r.size.width > 0) scale = MAX(scale, rep.pixelsWide / r.size.width);
	CGImageRef cg = [image CGImageForProposedRect:&r context:nil hints:@{ NSImageHintCTM : ({ NSAffineTransform *t = [NSAffineTransform transform]; [t scaleBy:scale]; t; }) }];
	_pixels = cg ? [_SKPixels pixelsWithImage:cg] : nil;
	_size = image.size;
}

+ (instancetype)_missing
{
	SKTexture *t = [[self alloc] _initWithPixels:missing() size:CGSizeMake(128, 128)];
	t->_imageName = @"MissingResource.png";
	return t;
}

/* From the app's asset catalog, then a file in the app, then its packed atlases. */
+ (instancetype)textureWithImageNamed:(NSString *)name
{
	static NSMapTable<NSString *, _SKSource *> *sources; /* one of each, while it is used */
	static dispatch_once_t once;
	dispatch_once(&once, ^{ sources = [NSMapTable strongToWeakObjectsMapTable]; });
	SKTexture *t = SKCatalogTexture(name);
	if (t) return t;
	t = [[self alloc] init];
	t->_imageName = [name copy];
	@synchronized(sources) {
		_SKSource *source = name ? [sources objectForKey:name] : nil;
		if (source) {
			t->_source = source;
			t->_pixels = source->pixels;
			t->_size = source->size;
			return t;
		}
		NSImage *image = name.length ? ([NSImage imageNamed:name] ?: (name.isAbsolutePath ? [[NSImage alloc] initWithContentsOfFile:name] : nil)) : nil;
		if (image) [t _loadImage:image];
		if (t->_pixels) {
			t->_source->pixels = t->_pixels;
			t->_source->size = t->_size;
			[sources setObject:t->_source forKey:name];
			return t;
		}
	}
	SKTexture *of = SKPackedTexture(name);
	if (of) return of;
	NSLog(@"SKTexture: Error loading image resource: \"%@\"", name);
	t->_pixels = missing();
	t->_size = CGSizeMake(128, 128);
	return t;
}

+ (instancetype)textureWithImage:(NSImage *)image
{
	SKTexture *t = [[self alloc] init];
	t->_isData = YES;
	[t _loadImage:image];
	return t;
}

+ (instancetype)textureWithCGImage:(CGImageRef)image
{
	SKTexture *t = [[self alloc] _initWithPixels:image ? [_SKPixels pixelsWithImage:image] : nil size:CGSizeMake(CGImageGetWidth(image), CGImageGetHeight(image))];
	t->_isData = YES;
	return t;
}

/* A part of the whole picture, also when the texture is itself a part of it; and of the whole
 * sheet, when it is a picture of an atlas. */
+ (instancetype)textureWithRect:(CGRect)rect inTexture:(SKTexture *)texture
{
	SKTexture *t = [[self alloc] init];
	BOOL sheet = !CGRectIsEmpty(texture->_shown);
	t->_pixels = sheet ? texture->_source->pixels : texture->_pixels;
	t->_size = sheet ? texture->_source->size : texture->_size;
	t->_imageName = texture->_imageName;
	t->_atlasName = texture->_atlasName;
	t->_label = texture->_label ?: (texture->_isData ? @"(null)" : nil);
	t->_isData = texture->_isData;
	t->_isPart = YES;
	t->_source = texture->_source;
	t->_rect = rect;
	return t;
}

+ (instancetype)_textureWithData:(NSData *)data size:(CGSize)size row:(size_t)row flipped:(BOOL)flipped
{
	int w = (int)size.width, h = (int)size.height;
	_SKPixels *p = [_SKPixels pixelsWithWidth:w height:h];
	SKTexture *t = [[self alloc] _initWithPixels:p size:size];
	t->_isData = YES;
	for (int y = 0; p && y < h; y++) {
		size_t from = (size_t)y * row, to = (size_t)(flipped ? y : h - 1 - y) * w * 4;
		if (from + (size_t)w * 4 > data.length) break;
		memcpy(p->data + to, (const uint8_t *)data.bytes + from, (size_t)w * 4);
	}
	return t;
}

+ (instancetype)textureWithData:(NSData *)data size:(CGSize)size { return [self _textureWithData:data size:size row:(size_t)size.width * 4 flipped:NO]; }
+ (instancetype)textureWithData:(NSData *)data size:(CGSize)size flipped:(BOOL)flipped { return [self _textureWithData:data size:size row:(size_t)size.width * 4 flipped:flipped]; }

+ (instancetype)textureWithData:(NSData *)data size:(CGSize)size rowLength:(unsigned)length alignment:(unsigned)alignment
{
	size_t row = (length ?: (size_t)size.width) * 4;
	if (alignment > 1) row = (row + alignment - 1) / alignment * alignment;
	return [self _textureWithData:data size:size row:row flipped:NO];
}

/* The whole picture or sheet, whichever part this is. */
- (SKTexture *)_whole
{
	SKTexture *whole = [SKTexture textureWithRect:CGRectMake(0, 0, 1, 1) inTexture:self];
	if (CGRectIsEmpty(_shown)) whole->_pixels = [self _pixels];
	return whole;
}

/* For quick looks (the Swift overlay asks for it by this name). */
- (NSData *)_copyImageData
{
	CGImageRef image = [[self _whole] CGImage];
	if (image == NULL) return nil;
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
	CGImageRelease(image);
	return rep.TIFFRepresentation;
}

- (instancetype)textureByApplyingCIFilter:(CIFilter *)filter
{
	SKTexture *whole = [self _whole];
	CGImageRef image = [whole CGImage];
	if (image == NULL) return self;
	CIImage *in = [CIImage imageWithCGImage:image];
	CIFilter *f = [filter copy];
	[f setValue:in forKey:kCIInputImageKey];
	CIImage *out = f.outputImage;
	CGImageRef made = out ? [[CIContext context] createCGImage:out fromRect:in.extent] : NULL;
	SKTexture *t = [[SKTexture alloc] _initWithPixels:[_SKPixels pixelsWithImage:made ?: image] size:whole.size];
	t->_isData = YES;
	t->_label = [NSString stringWithFormat:@"<%@(%@)>", filter.name, _source->name.lastPathComponent ?: (_isData ? @"(null)" : _imageName)];
	t->_source->filtering = _source->filtering;
	CGImageRelease(made);
	CGImageRelease(image);
	return t;
}

- (id)copyWithZone:(NSZone *)zone
{
	SKTexture *t = [[self.class allocWithZone:zone] init];
	t->_pixels = _pixels;
	t->_size = _size;
	t->_rect = _rect;
	t->_imageName = _imageName;
	t->_atlasName = _atlasName;
	t->_isData = _isData;
	t->_isPart = _isPart;
	t->_label = _label;
	t->_source = _source;
	t->_usesMipmaps = _usesMipmaps;
	t->_shown = _shown;
	t->_cropOffset = _cropOffset;
	t->_cropScale = _cropScale;
	t->_turned = _turned;
	return t;
}

/* A picture of an atlas is archived as the sheet, where it is on it, and both their names. */
- (void)encodeWithCoder:(NSCoder *)c
{
	_SKPixels *p = _source->name ? _source->pixels : CGRectIsEmpty(_shown) ? [self _pixels] : _source->pixels;
	[c encodeObject:_isData ? nil : _source->name ?: _imageName forKey:@"_imgName"];
	[c encodeObject:_atlasName forKey:@"_originalAtlasName"];
	[c encodeObject:_source->name ? _imageName : nil forKey:@"_subTextureName"];
	[c encodeBool:_isData forKey:@"_isData"];
	[c encodeBool:_source->name != nil forKey:@"_isPath"];
	[c encodeBool:_turned forKey:@"_isRotated"];
	[c encodeBool:!CGRectIsEmpty(_shown) && _source->name == nil forKey:@"_isFlipped"];
	[c encodeInteger:self.filteringMode forKey:@"_filteringMode"];
	[c encodeObject:[NSValue valueWithRect:self.textureRect] forKey:@"_textRect"];
	[c encodeObject:[NSValue valueWithSize:p == _source->pixels && p ? _source->size : _size] forKey:@"_size"];
	[c encodeObject:[NSValue valueWithSize:p ? NSMakeSize(p->width, p->height) : NSZeroSize] forKey:@"_pixelSize"];
	[c encodeObject:[NSValue valueWithPoint:_cropOffset] forKey:@"_cropOffset"];
	[c encodeObject:[NSValue valueWithPoint:_cropScale] forKey:@"_cropScale"];
	if (_isData && p) {
		CGImageRef image = [p copyImage];
		NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
		CGImageRelease(image);
		[c encodeObject:rep.TIFFRepresentation forKey:@"_imageData"];
	}
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [self init])) {
		NSString *name = [[c decodeObjectOfClass:NSString.class forKey:@"_imgName"] copy];
		NSString *atlas = [[c decodeObjectOfClass:NSString.class forKey:@"_originalAtlasName"] copy];
		NSString *sub = [[c decodeObjectOfClass:NSString.class forKey:@"_subTextureName"] copy];
		NSData *data = [c decodeObjectOfClass:NSData.class forKey:@"_imageData"];
		NSBitmapImageRep *rep = data ? [NSBitmapImageRep imageRepWithData:data] : nil;
		SKTexture *t;
		if (rep.CGImage) {
			t = [[SKTexture alloc] _initWithPixels:[_SKPixels pixelsWithImage:rep.CGImage] size:CGSizeZero];
			t->_size = SKDecodeSize(c, @"_size", CGSizeMake(rep.pixelsWide, rep.pixelsHigh));
			t->_imageName = name;
			t->_isData = [c decodeBoolForKey:@"_isData"];
		} else
			t = atlas && sub ? [[SKTextureAtlas atlasNamed:atlas] textureNamed:sub] : [SKTexture textureWithImageNamed:name ?: @""];
		CGRect r = SKDecodeRect(c, @"_textRect", CGRectZero), whole = t.textureRect;
		BOOL same = fabs(r.origin.x - whole.origin.x) + fabs(r.origin.y - whole.origin.y) + fabs(r.size.width - whole.size.width) + fabs(r.size.height - whole.size.height) < 1e-5;
		/* (the sheet may have been packed anew since: then it is the picture that counts) */
		if (!CGRectIsEmpty(r) && !same && sub == nil) t = [SKTexture textureWithRect:r inTexture:t];
		_pixels = t->_pixels;
		_size = t->_size;
		_rect = t->_rect;
		_imageName = t->_imageName;
		_atlasName = t->_atlasName;
		_label = t->_label;
		_isData = t->_isData;
		_isPart = t->_isPart;
		_source = t->_source;
		_shown = t->_shown;
		_cropOffset = t->_cropOffset;
		_cropScale = t->_cropScale;
		_turned = t->_turned;
		if ([c containsValueForKey:@"_filteringMode"]) _source->filtering = [c decodeIntegerForKey:@"_filteringMode"];
	}
	return self;
}

- (CGRect)textureRect { return CGRectIsEmpty(_shown) ? _rect : _shown; }
- (CGSize)size { return CGSizeMake(_size.width * _rect.size.width, _size.height * _rect.size.height); }
- (SKTextureFilteringMode)filteringMode { return _source->filtering; }
- (void)setFilteringMode:(SKTextureFilteringMode)m { _source->filtering = m; }
- (BOOL)usesMipmaps { return _usesMipmaps; }
- (void)setUsesMipmaps:(BOOL)m { _usesMipmaps = m; }

- (CGImageRef)CGImage
{
	_SKPixels *p = [self _pixels];
	if (p == nil) return NULL;
	CGImageRef whole = [p copyImage];
	if (CGRectEqualToRect(_rect, CGRectMake(0, 0, 1, 1))) return whole;
	CGRect r = CGRectMake(round(_rect.origin.x * p->width), round((1 - CGRectGetMaxY(_rect)) * p->height), round(_rect.size.width * p->width), round(_rect.size.height * p->height));
	CGImageRef part = CGImageCreateWithImageInRect(whole, r);
	CGImageRelease(whole);
	return part;
}

/* (they are loaded as they are made) */
- (void)preloadWithCompletionHandler:(void (^)(void))handler
{
	if (handler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
}

+ (void)preloadTextures:(NSArray<SKTexture *> *)textures withCompletionHandler:(void (^)(void))handler
{
	if (handler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
}

- (NSString *)description
{
	_SKPixels *p = [self _pixels];
	return [NSString stringWithFormat:@"<%@> '%@' (%d x %d)", self.class, _label ?: (_isData || _imageName == nil ? @"<data>" : _imageName),
	                                  (int)round((p ? p->width : 0) * _rect.size.width), (int)round((p ? p->height : 0) * _rect.size.height)];
}
@end

@implementation SKMutableTexture {
	NSMutableData *_bytes; /* the first row the lowest */
	BOOL _changed;
}
+ (instancetype)mutableTextureWithSize:(CGSize)size { return [[self alloc] initWithSize:size]; }
- (instancetype)initWithSize:(CGSize)size { return [self initWithSize:size pixelFormat:kCVPixelFormatType_32RGBA]; }

/* Four bytes a pixel, red first. Of the other formats macOS takes, none is here yet. */
- (instancetype)initWithSize:(CGSize)size pixelFormat:(int)format
{
	if (format != kCVPixelFormatType_32RGBA) {
		NSLog(@"SKMutableTexture: Finch doesn't have pixel format %d", format);
		return nil;
	}
	_SKPixels *p = [_SKPixels pixelsWithWidth:(int)size.width height:(int)size.height];
	if (p == nil) return nil;
	if ((self = [super _initWithPixels:p size:size])) {
		_isData = YES;
		_bytes = [NSMutableData dataWithLength:(size_t)p->width * p->height * 4];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone
{
	SKMutableTexture *t = [super copyWithZone:zone];
	t->_pixels = [_SKPixels pixelsWithWidth:_pixels->width height:_pixels->height];
	t->_bytes = [_bytes mutableCopy];
	t->_changed = YES;
	return t;
}

- (void)modifyPixelDataWithBlock:(void (^)(void *, size_t))block
{
	block(_bytes.mutableBytes, _bytes.length);
	_changed = YES;
}

- (_SKPixels *)_pixels
{
	if (_changed) {
		_changed = NO;
		_SKPixels *p = [_SKPixels pixelsWithWidth:_pixels->width height:_pixels->height]; /* (the old ones may be in use) */
		size_t row = (size_t)p->width * 4;
		for (int y = 0; y < p->height; y++) memcpy(p->data + (size_t)(p->height - 1 - y) * row, (const uint8_t *)_bytes.bytes + (size_t)y * row, row);
		_pixels = p;
	}
	return _pixels;
}
@end
