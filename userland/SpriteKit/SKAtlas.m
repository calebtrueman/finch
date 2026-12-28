/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Texture atlases: the packed kind that Xcode makes (NAME.atlasc, sheets of pictures and a list
 * of what is where), and sprite atlases of the app's asset catalog. The pictures come off their
 * sheets here, each as it was before packing: its clear edges back, and upright.
 */
#import "SK_Finch.h"
#import <ImageIO/ImageIO.h>
#import "../CoreUI/CUICatalog.h"

/* One picture on a sheet. */
@interface _SKSprite : NSObject {
@public
	NSString *name, *file;
	_SKSource *sheet;
	CGRect on;      /* the sheet, in pixels from its top left corner, as it lies there */
	CGSize size;    /* of the whole picture, in pixels */
	CGPoint at;     /* where what is on the sheet begins, from the picture's top left corner */
	BOOL turned;    /* a quarter to the right, on the sheet */
	BOOL catalog;
}
@end

@implementation _SKSprite
- (SKTexture *)textureOf:(NSString *)atlas named:(NSString *)shown
{
	_SKPixels *from = sheet->pixels, *to = [_SKPixels pixelsWithWidth:(int)size.width height:(int)size.height];
	if (to == nil) return nil;
	int w = (int)(turned ? on.size.height : on.size.width), h = (int)(turned ? on.size.width : on.size.height);
	for (int y = 0; y < h; y++)
		for (int x = 0; x < w; x++) {
			int sx = (int)on.origin.x + (turned ? h - 1 - y : x), sy = (int)on.origin.y + (turned ? x : y);
			if (catalog) sy = from->height - 1 - sy; /* (kept upside down) */
			memcpy(to->data + 4 * ((size_t)((int)at.y + y) * to->width + (int)at.x + x), from->data + 4 * ((size_t)sy * from->width + sx), 4);
		}
	double scale = from->width / sheet->size.width;
	SKTexture *t = [[SKTexture alloc] _initWithPixels:to size:CGSizeMake(size.width / scale, size.height / scale)];
	t->_imageName = shown;
	t->_atlasName = catalog ? nil : atlas;
	t->_source = sheet;
	t->_turned = turned;
	double y = catalog ? on.origin.y : from->height - CGRectGetMaxY(on);
	t->_shown = CGRectMake(on.origin.x / from->width, y / from->height, on.size.width / from->width, on.size.height / from->height);
	if (w > 0 && h > 0) {
		t->_cropOffset = CGPointMake((at.x + w / 2.0 - size.width / 2) / w, (size.height / 2 - at.y - h / 2.0) / h);
		t->_cropScale = CGPointMake(w / size.width, h / size.height);
	}
	return t;
}
@end

static BOOL twice(void) { return NSScreen.mainScreen.backingScaleFactor > 1; }

/* NAME, NAME.atlas or NAME.atlasc: the name of the atlas. */
static NSString *atlasName(NSString *name)
{
	NSString *type = name.pathExtension;
	return [type isEqualToString:@"atlas"] || [type isEqualToString:@"atlasc"] ? name.stringByDeletingPathExtension : name;
}

/* --- .atlasc --- */

static BOOL within(CGRect r, double w, double h)
{
	return r.origin.x >= 0 && r.origin.y >= 0 && r.size.width >= 0 && r.size.height >= 0 && CGRectGetMaxX(r) <= w && CGRectGetMaxY(r) <= h;
}

static id ofClass(id value, Class class) { return [value isKindOfClass:class] ? value : nil; }

static NSArray<_SKSprite *> *readPacked(NSString *folder)
{
	NSString *list = [folder stringByAppendingPathComponent:[folder.lastPathComponent.stringByDeletingPathExtension stringByAppendingPathExtension:@"plist"]];
	NSData *data = [NSData dataWithContentsOfFile:list];
	NSDictionary *plist = data ? ofClass([NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL], NSDictionary.class) : nil;
	NSArray *sheets = ofClass(plist[@"images"], NSArray.class);
	if (sheets == nil) return nil;
	NSMutableArray *sprites = [NSMutableArray array];
	for (id entry in sheets) {
		NSDictionary *d = ofClass(entry, NSDictionary.class);
		NSString *file = ofClass(d[@"path"], NSString.class);
		if (file.length == 0 || ![file.lastPathComponent isEqualToString:file]) continue; /* (in the atlas, nowhere else) */
		NSString *path = [folder stringByAppendingPathComponent:file];
		CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
		CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
		if (source) CFRelease(source);
		_SKSource *sheet = [_SKSource new];
		sheet->pixels = image ? [_SKPixels pixelsWithImage:image] : nil;
		CGImageRelease(image);
		if (sheet->pixels == nil) continue;
		double scale = [file.stringByDeletingPathExtension hasSuffix:@"@2x"] ? 2 : 1;
		sheet->size = CGSizeMake(sheet->pixels->width / scale, sheet->pixels->height / scale);
		sheet->name = path;
		for (id one in ofClass(d[@"subimages"], NSArray.class)) {
			NSDictionary *s = ofClass(one, NSDictionary.class);
			NSString *name = ofClass(s[@"name"], NSString.class);
			_SKSprite *p = [_SKSprite new];
			p->sheet = sheet;
			p->file = path;
			p->turned = [ofClass(s[@"textureRotated"], NSNumber.class) boolValue];
			p->on = CGRectIntegral(NSRectFromString(ofClass(s[@"textureRect"], NSString.class) ?: @""));
			p->size = NSSizeFromString(ofClass(s[@"spriteSourceSize"], NSString.class) ?: @"");
			CGPoint low = NSPointFromString(ofClass(s[@"spriteOffset"], NSString.class) ?: @"");
			CGSize upright = p->turned ? CGSizeMake(p->on.size.height, p->on.size.width) : p->on.size;
			p->at = CGPointMake(floor(low.x), p->size.height - floor(low.y) - upright.height);
			if (name.length == 0 || !within(p->on, sheet->pixels->width, sheet->pixels->height) || !within((CGRect){ p->at, upright }, p->size.width, p->size.height)) continue;
			p->name = name;
			[sprites addObject:p];
			for (id alias in ofClass(s[@"aliases"], NSArray.class)) {
				if (![alias isKindOfClass:NSString.class]) continue;
				_SKSprite *q = [_SKSprite new];
				q->sheet = sheet, q->file = path, q->turned = p->turned, q->on = p->on, q->size = p->size, q->at = p->at;
				q->name = alias;
				[sprites addObject:q];
			}
		}
	}
	return sprites;
}

/* The app's packed atlases, read once. */
static NSArray<_SKSprite *> *packed(NSString *folder)
{
	static NSCache *cache;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ cache = [NSCache new]; });
	NSArray *sprites = [cache objectForKey:folder];
	if (sprites == nil && (sprites = readPacked(folder))) [cache setObject:sprites forKey:folder];
	return sprites;
}

/* With its type or without, and then the one for the screen, or the other if there is but one. */
static _SKSprite *spriteNamed(NSArray<_SKSprite *> *sprites, NSString *name)
{
	for (_SKSprite *s in sprites)
		if ([s->name isEqualToString:name]) return s;
	if ([@[ @"png", @"jpg", @"jpeg", @"tiff", @"tif" ] containsObject:name.pathExtension]) name = name.stringByDeletingPathExtension;
	for (int pass = 0; pass < 2; pass++) {
		NSString *stem = (pass == 0) == twice() ? [name stringByAppendingString:@"@2x"] : name;
		for (_SKSprite *s in sprites)
			if ([s->name.stringByDeletingPathExtension isEqualToString:stem]) return s;
	}
	return nil;
}

/* --- asset catalogs --- */

static CUICatalog *catalog(void)
{
	static CUICatalog *c;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ c = [CUICatalog defaultUICatalogForBundle:NSBundle.mainBundle]; });
	return c;
}

static _SKSprite *catalogSprite(NSString *name)
{
	if (name.length == 0) return nil;
	double scale = twice() ? 2 : 1;
	CUINamedImage *image = [catalog() imageWithName:name scaleFactor:scale];
	CGRect frame;
	CGImageRef sheet = [image isKindOfClass:CUINamedImage.class] ? [image _finchSpriteSheet:&frame] : NULL;
	if (sheet == NULL) return nil;
	static NSMapTable<id, _SKSource *> *sheets; /* one of each, while it is used */
	static dispatch_once_t once;
	dispatch_once(&once, ^{ sheets = [NSMapTable strongToWeakObjectsMapTable]; });
	_SKSprite *s = [_SKSprite new];
	@synchronized(sheets) {
		NSValue *key = [NSValue valueWithPointer:sheet]; /* (the catalog keeps its sheets) */
		s->sheet = [sheets objectForKey:key];
		if (s->sheet == nil) {
			_SKPixels *p = [_SKPixels pixelsWithImage:sheet];
			if (p == nil) return nil;
			/* Turned upside down, as macOS has them: a part of one is cut from there. */
			size_t row = (size_t)p->width * 4;
			NSMutableData *line = [NSMutableData dataWithLength:row];
			for (int y = 0; y < p->height / 2; y++) {
				uint8_t *a = p->data + (size_t)y * row, *b = p->data + (size_t)(p->height - 1 - y) * row;
				memcpy(line.mutableBytes, a, row);
				memcpy(a, b, row);
				memcpy(b, line.bytes, row);
			}
			s->sheet = [_SKSource new];
			s->sheet->pixels = p;
			s->sheet->size = CGSizeMake(p->width / image.scale, p->height / image.scale);
			[sheets setObject:s->sheet forKey:key];
		}
	}
	double height = s->sheet->pixels->height;
	s->on = CGRectMake(frame.origin.x, height - CGRectGetMaxY(frame), frame.size.width, frame.size.height);
	s->size = CGSizeMake(round(image.size.width * image.scale), round(image.size.height * image.scale));
	s->at = image.isAlphaCropped ? image.alphaCroppedRect.origin : CGPointZero;
	s->catalog = YES;
	s->name = image.name;
	return within(s->on, s->sheet->pixels->width, height) && within((CGRect){ s->at, frame.size }, s->size.width, s->size.height) ? s : nil;
}

SKTexture *SKCatalogTexture(NSString *name) { return [catalogSprite(name) textureOf:nil named:name]; }

SKTexture *SKPackedTexture(NSString *name)
{
	for (NSString *folder in [NSBundle.mainBundle pathsForResourcesOfType:@"atlasc" inDirectory:nil]) {
		_SKSprite *s = spriteNamed(packed(folder), name);
		if (s) return [s textureOf:folder.lastPathComponent.stringByDeletingPathExtension named:s->name];
	}
	return nil;
}

/* --- the class --- */

@implementation SKTextureAtlas {
	NSString *_name;
	NSArray<_SKSprite *> *_sprites;                     /* packed */
	NSArray<NSString *> *_names;                        /* a catalog's */
	NSMutableSet<_SKSource *> *_sheets;                 /* its sheets, kept with it */
	NSMutableDictionary<NSString *, SKTexture *> *_made; /* made at run time */
}
+ (BOOL)supportsSecureCoding { return YES; }

- (BOOL)_find:(NSString *)name
{
	_name = [atlasName(name ?: @"") copy];
	_names = _name.length ? [catalog() namedImageAtlasWithName:_name scaleFactor:twice() ? 2 : 1].imageNames : nil;
	if (_names || _name.length == 0) return _names != nil;
	NSString *folder = _name.isAbsolutePath ? [_name stringByAppendingPathExtension:@"atlasc"] : [NSBundle.mainBundle pathForResource:_name ofType:@"atlasc"];
	_sprites = folder ? packed(folder) : nil;
	return _sprites != nil;
}

/* The same atlas for the same name, for as long as somebody has it. */
+ (instancetype)atlasNamed:(NSString *)name
{
	static NSMapTable<NSString *, SKTextureAtlas *> *atlases;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ atlases = [NSMapTable strongToWeakObjectsMapTable]; });
	NSString *key = [name ?: @"" copy];
	@synchronized(atlases) {
		SKTextureAtlas *a = [atlases objectForKey:key];
		if (a) return a;
		a = [[self alloc] init];
		if ([a _find:name]) [atlases setObject:a forKey:key];
		else NSLog(@"Texture Atlas '%@' cannot be found.", name);
		return a;
	}
}

+ (instancetype)atlasWithDictionary:(NSDictionary<NSString *, id> *)properties
{
	SKTextureAtlas *a = [[self alloc] init];
	a->_made = [NSMutableDictionary dictionary];
	for (NSString *key in properties) {
		id v = properties[key];
		SKTexture *t = nil;
		if ([v isKindOfClass:NSImage.class]) t = [SKTexture textureWithImage:v];
		else if ([v isKindOfClass:NSString.class] || [v isKindOfClass:NSURL.class]) {
			NSImage *image = [[NSImage alloc] initWithContentsOfFile:[v isKindOfClass:NSURL.class] ? [v path] : v];
			if (image) t = [SKTexture textureWithImage:image];
		}
		if (t) a->_made[key] = t;
	}
	return a;
}

- (void)encodeWithCoder:(NSCoder *)c { [c encodeObject:_name forKey:@"_atlasName"]; }
- (instancetype)initWithCoder:(NSCoder *)c
{
	NSString *name = [c decodeObjectOfClass:NSString.class forKey:@"_atlasName"];
	if ((self = [super init]) && ![self _find:name]) NSLog(@"Texture Atlas '%@' cannot be found.", name);
	return self;
}

- (NSArray<NSString *> *)textureNames
{
	NSArray *names = _names ?: _made.allKeys;
	if (_sprites) {
		NSMutableArray *all = [NSMutableArray array];
		for (_SKSprite *s in _sprites) [all addObject:s->name];
		names = all;
	}
	return [names ?: @[] sortedArrayUsingSelector:@selector(compare:)];
}

- (SKTexture *)textureNamed:(NSString *)name
{
	SKTexture *t = nil;
	if (_names) {
		NSString *base = [_names containsObject:name] ? name : name.stringByDeletingPathExtension;
		_SKSprite *s = [_names containsObject:base] ? catalogSprite(base) : nil;
		if (s) {
			@synchronized(self) {
				if (_sheets == nil) _sheets = [NSMutableSet set];
				[_sheets addObject:s->sheet];
			}
			t = [s textureOf:nil named:base];
		} else if ([_names containsObject:base])
			t = [SKTexture textureWithImageNamed:base];
	} else if (_sprites) {
		_SKSprite *s = spriteNamed(_sprites, name);
		if (s) t = [s textureOf:_name named:s->name];
	} else {
		t = _made[name];
		for (NSString *type in @[ @"png", @"jpg", @"tiff" ])
			if (t == nil) t = _made[[name stringByAppendingPathExtension:type]];
	}
	return t ?: [SKTexture _missing];
}

- (NSData *)_copyImageData
{
	NSString *name = self.textureNames.firstObject;
	return name ? [[self textureNamed:name] _copyImageData] : nil;
}

/* (what an atlas has is read with it) */
- (void)preloadWithCompletionHandler:(void (^)(void))handler
{
	if (handler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
}

+ (void)preloadTextureAtlases:(NSArray<SKTextureAtlas *> *)atlases withCompletionHandler:(void (^)(void))handler
{
	if (handler) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
}

/* An atlas for each name, there or not. With a catalog in the app, its error tells of the names
 * that aren't in the catalog, .atlasc ones too. */
+ (void)preloadTextureAtlasesNamed:(NSArray<NSString *> *)names withCompletionHandler:(void (^)(NSError *, NSArray<SKTextureAtlas *> *))handler
{
	names = [names copy];
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
		NSMutableArray *found = [NSMutableArray array], *strange = [NSMutableArray array];
		for (NSString *name in names) {
			SKTextureAtlas *a = [SKTextureAtlas atlasNamed:name];
			[found addObject:a];
			if (a->_names == nil) [strange addObject:name];
		}
		NSError *error = catalog() && strange.count ? [NSError errorWithDomain:@"AssetCatalog" code:1 userInfo:@{ @"missing keys" : strange }] : nil;
		if (handler) handler(error, found);
	});
}

- (NSString *)description
{
	NSArray *names = self.textureNames;
	NSString *all = @"";
	if (names.count) {
		NSMutableArray *textures = [NSMutableArray array];
		for (NSString *name in names) [textures addObject:[self textureNamed:name]];
		all = [@":\n " stringByAppendingString:textures.description];
	}
	return [NSString stringWithFormat:@"<%@> '%@' %lu textures%@", self.class, _name, (unsigned long)names.count, all];
}
@end
