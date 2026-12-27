/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Textures, ones that change, and atlases (folders of pictures in the app). */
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

@implementation SKTexture
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)init
{
	if ((self = [super init])) {
		_rect = CGRectMake(0, 0, 1, 1);
		_filteringMode = SKTextureFilteringLinear;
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

/* What macOS shows for a picture that isn't there: white with a red cross, 128 by 128. */
static _SKPixels *missing(void)
{
	static _SKPixels *p;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		p = [_SKPixels pixelsWithWidth:128 height:128];
		CGContextRef c = [p createContext];
		CGContextSetRGBFillColor(c, 1, 1, 1, 1);
		CGContextFillRect(c, CGRectMake(0, 0, 128, 128));
		CGContextSetRGBStrokeColor(c, 1, 0, 0, 1);
		CGContextSetLineWidth(c, 12);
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

static NSMutableDictionary<NSString *, NSImage *> *atlasImages(NSString *name, BOOL *found);

+ (instancetype)textureWithImageNamed:(NSString *)name
{
	SKTexture *t = [[self alloc] init];
	t->_imageName = [name copy];
	NSImage *image = name.length ? ([NSImage imageNamed:name] ?: (name.isAbsolutePath ? [[NSImage alloc] initWithContentsOfFile:name] : nil)) : nil;
	if (image == nil)
		/* a picture of an atlas can be asked for by its name alone */
		for (NSString *path in [NSBundle.mainBundle pathsForResourcesOfType:@"atlas" inDirectory:nil]) {
			NSString *atlas = path.lastPathComponent.stringByDeletingPathExtension;
			image = atlasImages(atlas, NULL)[name] ?: atlasImages(atlas, NULL)[[name stringByAppendingPathExtension:@"png"]];
			if (image) break;
		}
	if (image) [t _loadImage:image];
	if (t->_pixels == nil) {
		NSLog(@"SKTexture: Error loading image resource: \"%@\"", name);
		t->_pixels = missing();
		t->_size = CGSizeMake(128, 128);
	}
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

+ (instancetype)textureWithRect:(CGRect)rect inTexture:(SKTexture *)texture
{
	SKTexture *t = [[self alloc] init];
	t->_pixels = texture->_pixels;
	t->_size = texture->_size;
	t->_imageName = texture->_imageName;
	t->_atlasName = texture->_atlasName;
	t->_isData = texture->_isData;
	t->_isPart = YES;
	t->_filteringMode = texture->_filteringMode;
	CGRect r = texture->_rect;
	t->_rect = CGRectMake(r.origin.x + rect.origin.x * r.size.width, r.origin.y + rect.origin.y * r.size.height, rect.size.width * r.size.width, rect.size.height * r.size.height);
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

- (instancetype)textureByApplyingCIFilter:(CIFilter *)filter
{
	CGImageRef image = [self CGImage];
	if (image == NULL) return self;
	CIImage *in = [CIImage imageWithCGImage:image];
	CIFilter *f = [filter copy];
	[f setValue:in forKey:kCIInputImageKey];
	CIImage *out = f.outputImage;
	CGImageRef made = out ? [[CIContext context] createCGImage:out fromRect:in.extent] : NULL;
	SKTexture *t = [[SKTexture alloc] _initWithPixels:[_SKPixels pixelsWithImage:made ?: image] size:self.size];
	t->_isData = YES;
	t->_filteringMode = _filteringMode;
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
	t->_filteringMode = _filteringMode;
	t->_usesMipmaps = _usesMipmaps;
	return t;
}

- (void)encodeWithCoder:(NSCoder *)c
{
	[c encodeObject:_isData ? nil : _imageName forKey:@"_imgName"];
	[c encodeObject:_atlasName forKey:@"_originalAtlasName"];
	[c encodeBool:_isData forKey:@"_isData"];
	[c encodeInteger:_filteringMode forKey:@"_filteringMode"];
	[c encodeObject:[NSValue valueWithRect:_rect] forKey:@"_textRect"];
	[c encodeObject:[NSValue valueWithSize:_size] forKey:@"_size"];
	[c encodeObject:[NSValue valueWithSize:_pixels ? NSMakeSize(_pixels->width, _pixels->height) : NSZeroSize] forKey:@"_pixelSize"];
	[c encodeObject:[NSValue valueWithPoint:NSZeroPoint] forKey:@"_cropOffset"];
	[c encodeObject:[NSValue valueWithPoint:NSMakePoint(1, 1)] forKey:@"_cropScale"];
	if (_isData && _pixels) {
		CGImageRef image = [_pixels copyImage];
		NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
		CGImageRelease(image);
		[c encodeObject:rep.TIFFRepresentation forKey:@"_imageData"];
	}
}

- (instancetype)initWithCoder:(NSCoder *)c
{
	if ((self = [self init])) {
		_imageName = [[c decodeObjectOfClass:NSString.class forKey:@"_imgName"] copy];
		_atlasName = [[c decodeObjectOfClass:NSString.class forKey:@"_originalAtlasName"] copy];
		_isData = [c decodeBoolForKey:@"_isData"];
		NSData *data = [c decodeObjectOfClass:NSData.class forKey:@"_imageData"];
		NSBitmapImageRep *rep = data ? [NSBitmapImageRep imageRepWithData:data] : nil;
		if (rep.CGImage) {
			_pixels = [_SKPixels pixelsWithImage:rep.CGImage];
			_size = SKDecodeSize(c, @"_size", CGSizeMake(_pixels->width, _pixels->height));
		} else {
			SKTexture *t = _atlasName && _imageName ? [[SKTextureAtlas atlasNamed:_atlasName] textureNamed:_imageName] : [SKTexture textureWithImageNamed:_imageName ?: @""];
			_pixels = t->_pixels;
			_size = t->_size;
		}
		if ([c containsValueForKey:@"_filteringMode"]) _filteringMode = [c decodeIntegerForKey:@"_filteringMode"];
		CGRect r = SKDecodeRect(c, @"_textRect", CGRectZero);
		if (!CGRectIsEmpty(r)) _rect = r;
	}
	return self;
}

- (CGRect)textureRect { return _rect; }
- (CGSize)size { return CGSizeMake(_size.width * _rect.size.width, _size.height * _rect.size.height); }
- (SKTextureFilteringMode)filteringMode { return _filteringMode; }
- (void)setFilteringMode:(SKTextureFilteringMode)m { _filteringMode = m; }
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
	CGSize s = self.size;
	_SKPixels *p = [self _pixels];
	NSString *size = [NSString stringWithFormat:@"(%d x %d)", (int)round((p ? p->width : 0) * _rect.size.width), (int)round((p ? p->height : 0) * _rect.size.height)];
	if (_isData || _imageName == nil) return [NSString stringWithFormat:@"<%@> '<data>' %@", self.class, size];
	return [NSString stringWithFormat:@"<%@> '%@' %@", self.class, _imageName, size];
	(void)s;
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

/* --- atlases --- */

/* An atlas is a folder NAME.atlas of pictures. (The packed kind that Xcode makes of one, .atlasc, isn't read yet.) */
static NSMutableDictionary<NSString *, NSImage *> *atlasImages(NSString *name, BOOL *found)
{
	static NSCache *cache;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ cache = [NSCache new]; });
	NSString *base = [name.pathExtension isEqualToString:@"atlas"] ? name.stringByDeletingPathExtension : name;
	NSMutableDictionary *images = [cache objectForKey:base ?: @""];
	if (images == nil) {
		NSString *folder = base.length ? (base.isAbsolutePath ? [base stringByAppendingPathExtension:@"atlas"] : [NSBundle.mainBundle pathForResource:base ofType:@"atlas"]) : nil;
		NSArray *files = folder ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] : nil;
		if (files) images = [NSMutableDictionary dictionary];
		for (NSString *file in [files sortedArrayUsingSelector:@selector(compare:)]) {
			/* one name for a picture and its double: x.png and x@2x.png */
			NSString *stem = file.stringByDeletingPathExtension;
			BOOL doubled = [stem hasSuffix:@"@2x"];
			if (doubled) stem = [stem substringToIndex:stem.length - 3];
			NSImage *image = [[NSImage alloc] initWithContentsOfFile:[folder stringByAppendingPathComponent:file]];
			if (image == nil) continue;
			NSString *key = [stem stringByAppendingPathExtension:file.pathExtension];
			NSImage *there = images[key];
			if (there) for (NSImageRep *rep in image.representations) [there addRepresentation:rep];
			else images[key] = image;
		}
		if (images) [cache setObject:images forKey:base];
	}
	if (found) *found = images != nil;
	return images;
}

@implementation SKTextureAtlas {
	NSString *_name;
	NSMutableDictionary<NSString *, SKTexture *> *_textures;
}
+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)_initWithName:(NSString *)name
{
	if ((self = [super init])) {
		_name = [name copy];
		_textures = [NSMutableDictionary dictionary];
		BOOL found;
		NSDictionary<NSString *, NSImage *> *images = atlasImages(name, &found);
		if (!found) NSLog(@"Texture Atlas '%@' cannot be found.", name);
		for (NSString *key in images) {
			SKTexture *t = [SKTexture textureWithImage:images[key]];
			t->_isData = NO;
			t->_imageName = key;
			t->_atlasName = _name;
			_textures[key] = t;
		}
	}
	return self;
}

+ (instancetype)atlasNamed:(NSString *)name { return [[self alloc] _initWithName:name]; }

+ (instancetype)atlasWithDictionary:(NSDictionary<NSString *, id> *)properties
{
	SKTextureAtlas *a = [[self alloc] init];
	a->_textures = [NSMutableDictionary dictionary];
	for (NSString *key in properties) {
		id v = properties[key];
		SKTexture *t = nil;
		if ([v isKindOfClass:NSImage.class]) t = [SKTexture textureWithImage:v];
		else if ([v isKindOfClass:NSString.class] || [v isKindOfClass:NSURL.class]) {
			NSImage *image = [[NSImage alloc] initWithContentsOfFile:[v isKindOfClass:NSURL.class] ? [v path] : v];
			if (image) t = [SKTexture textureWithImage:image];
		}
		if (t) a->_textures[key] = t;
	}
	return a;
}

- (void)encodeWithCoder:(NSCoder *)c { [c encodeObject:_name forKey:@"_atlasName"]; }
- (instancetype)initWithCoder:(NSCoder *)c { return [self _initWithName:[c decodeObjectOfClass:NSString.class forKey:@"_atlasName"]]; }

- (NSArray<NSString *> *)textureNames { return [_textures.allKeys sortedArrayUsingSelector:@selector(compare:)]; }

- (SKTexture *)textureNamed:(NSString *)name
{
	SKTexture *t = _textures[name];
	for (NSString *type in @[ @"png", @"jpg", @"tiff" ])
		if (t == nil) t = _textures[[name stringByAppendingPathExtension:type]];
	return t ?: [SKTexture textureWithImageNamed:name];
}

- (void)preloadWithCompletionHandler:(void (^)(void))handler
{
	if (handler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
}

+ (void)preloadTextureAtlases:(NSArray<SKTextureAtlas *> *)atlases withCompletionHandler:(void (^)(void))handler
{
	if (handler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
}

+ (void)preloadTextureAtlasesNamed:(NSArray<NSString *> *)names withCompletionHandler:(void (^)(NSError *, NSArray<SKTextureAtlas *> *))handler
{
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
		NSMutableArray *found = [NSMutableArray array];
		NSError *error = nil;
		for (NSString *name in names) {
			BOOL there;
			atlasImages(name, &there);
			if (there) [found addObject:[SKTextureAtlas atlasNamed:name]];
			else error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError userInfo:@{ NSFilePathErrorKey : name }];
		}
		if (handler) handler(error, found);
	});
}

- (NSString *)description { return [NSString stringWithFormat:@"<%@> '%@' %lu textures", self.class, _name, (unsigned long)_textures.count]; }
@end
