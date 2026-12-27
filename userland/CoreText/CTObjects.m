/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CoreText's other Objective-C classes, which AppKit, TextKit and SwiftUI use
 * and the SDK lists without a header: the glyph storage a typesetter writes
 * to (an abstract class; the text system's subclasses do the work), the
 * handlers for changes to a run's clusters, the frame drawn around a run of
 * text, and an emoji image with its sizes.
 */
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>

#define EXPORT __attribute__((visibility("default")))

#pragma mark - CTGlyphStorageInterface

/* Six arrays of `_glyphCount` entries, filled in by subclasses; the methods do nothing here, as Apple's. */
EXPORT
@interface CTGlyphStorageInterface : NSObject {
@public
    CFIndex _glyphCount;
    CGGlyph *_glyphs;
    CGSize *_advances;
    uint32_t *_props;
    CFIndex *_stringIndexes;
    CFIndex *_absorbedCounts;
    CGPoint *_origins;
}
@end

@implementation CTGlyphStorageInterface
- (struct __CTGlyphStorage *)createCopy:(CFRange)range { return NULL; }
- (void)insertGlyphs:(CFRange)range {}
- (void)moveGlyphsTo:(CFIndex)index from:(CFRange)range {}
- (void)setGlyphID:(CGGlyph)glyph forIndex:(CFIndex)index {}
- (void)setProps:(uint32_t)props forIndex:(CFIndex)index {}
- (void)setStringIndex:(CFIndex)stringIndex forIndex:(CFIndex)index {}
- (void)setAbsorbedCount:(CFIndex)count forIndex:(CFIndex)index {}
- (void)setAdvance:(CGSize)advance forIndex:(CFIndex)index {}
- (void)getCustomAdvance:(CGSize *)advance forIndex:(CFIndex)index {}
- (void)swapGlyph:(CFIndex)index withIndex:(CFIndex)other {}
- (void)initGlyphStack:(CFIndex)count {}
- (void)pushGlyph:(CFIndex)index {}
- (void)popGlyph:(CFIndex)index {}
- (void)disposeGlyphStack {}
@end

#pragma mark - CTRunMetricsDelegate

EXPORT
@interface CTRunMetricsDelegate : NSObject
@property (copy) id beginClusterModificationHandler;
@property (copy) id clusterModificationHandler;
@property (copy) id endClusterModificationHandler;
@end

@implementation CTRunMetricsDelegate
@end

#pragma mark - NSTextEncapsulation

EXPORT NSString *const NSTextEncapsulationAttributeName = @"NSTextEncapsulation";

/* A rounded rectangle, rectangle or capsule around text, outlined or filled: the attribute's value. */
EXPORT
@interface NSTextEncapsulation : NSObject <NSCopying, NSSecureCoding>
@property (nonatomic) NSUInteger scale;
@property (nonatomic) NSUInteger platterSize;
@property (nonatomic) NSUInteger shape;
@property (nonatomic) NSUInteger style;
@property (nonatomic) double lineWeight;
@property (nonatomic) double minimumWidth;
@property (nonatomic, copy) id color;
@end

@implementation NSTextEncapsulation

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithShape:(NSUInteger)shape
{
    if ((self = [super init]))
        _shape = shape;
    return self;
}

- (id)copyWithZone:(NSZone *)zone
{
    NSTextEncapsulation *copy = [[NSTextEncapsulation alloc] initWithShape:_shape];
    copy.scale = _scale;
    copy.platterSize = _platterSize;
    copy.style = _style;
    copy.lineWeight = _lineWeight;
    copy.minimumWidth = _minimumWidth;
    copy.color = _color;
    return copy;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    NSParameterAssert([coder allowsKeyedCoding]);
    [coder encodeInteger:(NSInteger)_scale forKey:@"Scale"];
    [coder encodeInteger:(NSInteger)_platterSize forKey:@"PlatterSize"];
    [coder encodeInteger:(NSInteger)_shape forKey:@"Shape"];
    [coder encodeInteger:(NSInteger)_style forKey:@"Style"];
    [coder encodeDouble:_lineWeight forKey:@"LineWeight"];
    [coder encodeDouble:_minimumWidth forKey:@"MinimumWidth"];
    [coder encodeObject:_color forKey:@"Color"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSParameterAssert([coder allowsKeyedCoding]);
    if ((self = [super init])) {
        _scale = (NSUInteger)[coder decodeIntegerForKey:@"Scale"];
        _platterSize = (NSUInteger)[coder decodeIntegerForKey:@"PlatterSize"];
        _shape = (NSUInteger)[coder decodeIntegerForKey:@"Shape"];
        _style = (NSUInteger)[coder decodeIntegerForKey:@"Style"];
        _lineWeight = [coder decodeDoubleForKey:@"LineWeight"];
        _minimumWidth = [coder decodeDoubleForKey:@"MinimumWidth"];
        /* (AppKit's class, which CoreText doesn't link) */
        Class color = NSClassFromString(@"NSColor");
        _color = color ? [[coder decodeObjectOfClass:color forKey:@"Color"] copy] : nil;
    }
    return self;
}

@end

#pragma mark - Emoji images

/* One size of an emoji image, with the space around it and where it came from ({IPTC} keys). */
EXPORT
@interface CTEmojiImageStrike : NSObject
@property (readonly) CGImageRef cgImage;
@property (readonly) CGSize alignmentInset;
@property (copy) NSDictionary *provenance;
@end

@implementation CTEmojiImageStrike

- (instancetype)initWithImage:(CGImageRef)image alignmentInset:(CGSize)inset provenanceInfo:(NSDictionary *)provenance
{
    if ((self = [super init])) {
        _cgImage = CGImageRetain(image);
        _alignmentInset = inset;
        _provenance = [provenance copy];
    }
    return self;
}

- (instancetype)initWithImage:(CGImageRef)image alignmentInset:(CGSize)inset
{
    return [self initWithImage:image alignmentInset:inset provenanceInfo:@{}];
}

- (instancetype)initWithImage:(CGImageRef)image imageProperties:(NSDictionary *)properties
{
    return [self initWithImage:image alignmentInset:CGSizeZero provenanceInfo:properties[@"{IPTC}"]];
}

- (void)dealloc { CGImageRelease(_cgImage); }

@end

EXPORT
@interface CTEmojiImageAsset : NSObject <NSCopying>
@property (copy) NSString *contentIdentifier;
@property (copy) NSString *shortDescription;
@property (copy) NSData *heicData;
@property (copy) NSArray<CTEmojiImageStrike *> *strikes;
@end

@implementation CTEmojiImageAsset

- (instancetype)initWithContentIdentifier:(NSString *)identifier shortDescription:(NSString *)description
                             strikeImages:(NSArray<CTEmojiImageStrike *> *)strikes
{
    NSAssert(identifier.length, @"Invalid identifier %@", identifier);
    NSAssert(description.length, @"Invalid description %@", description);
    NSAssert(strikes.count, @"Empty images");
    if (!identifier.length || !description.length || !strikes.count)
        return nil;
    if ((self = [super init])) {
        _contentIdentifier = [identifier copy];
        _shortDescription = [description copy];
        _strikes = [strikes copy];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone
{
    CTEmojiImageAsset *copy = [[[self class] alloc] init];
    copy.contentIdentifier = self.contentIdentifier;
    copy.shortDescription = self.shortDescription;
    copy.strikes = self.strikes;
    copy.heicData = self.heicData;
    return copy;
}

- (NSString *)preferredFilenameForData { return [NSString stringWithFormat:@"%@.heic", self.contentIdentifier]; }

- (NSDictionary *)_TIFFDictionaryWithEmojiInfoAndAlignmentInset:(CGSize)inset
{
    return @{@"DocumentName" : self.contentIdentifier, @"ImageDescription" : self.shortDescription,
             @"Software" : @"Apple TextKit", @"XPosition" : @(inset.width), @"YPosition" : @(inset.height)};
}

- (NSDictionary *)_IPTCDictionaryWithProvenanceInfo:(NSDictionary *)provenance
{
    NSString *credit = provenance[@"Credit"], *type = provenance[@"DigitalSourceType"];
    return credit && type ? @{@"Credit" : credit, @"DigitalSourceType" : type} : @{};
}

- (NSDictionary *)_attachmentProperties
{
    return @{@"{TIFF}" : [self _TIFFDictionaryWithEmojiInfoAndAlignmentInset:CGSizeZero]};
}

- (NSDictionary *)_imagePropertiesForImage:(CGImageRef)image withAlignmentInset:(CGSize)inset
                            provenanceInfo:(NSDictionary *)provenance
{
    return @{@"{Exif}" : @{@"ImageUniqueID" : self.contentIdentifier},
             @"{TIFF}" : [self _TIFFDictionaryWithEmojiInfoAndAlignmentInset:inset],
             @"{IPTC}" : [self _IPTCDictionaryWithProvenanceInfo:provenance]};
}

/* The strikes as a HEIC file, made once. (ImageIO is loaded when first needed; Finch's can't write HEIC, so there
 * the data stays nil, as when Apple's destination can't be made.) */
- (void)_finalizeImageData
{
    @synchronized(self) {
        if (self.heicData)
            return;
        void *io = dlopen("/System/Library/Frameworks/ImageIO.framework/ImageIO", RTLD_LAZY);
        __typeof__(&CGImageDestinationCreateWithData) create = io ? dlsym(io, "CGImageDestinationCreateWithData") : NULL;
        __typeof__(&CGImageDestinationSetProperties) set = io ? dlsym(io, "CGImageDestinationSetProperties") : NULL;
        __typeof__(&CGImageDestinationAddImage) add = io ? dlsym(io, "CGImageDestinationAddImage") : NULL;
        __typeof__(&CGImageDestinationFinalize) finalize = io ? dlsym(io, "CGImageDestinationFinalize") : NULL;
        if (!create || !set || !add || !finalize)
            return;
        NSMutableData *data = [NSMutableData data];
        CGImageDestinationRef d = create((__bridge CFMutableDataRef)data, CFSTR("public.heic"), self.strikes.count, NULL);
        if (!d)
            return;
        set(d, (__bridge CFDictionaryRef)[self _attachmentProperties]);
        for (CTEmojiImageStrike *strike in self.strikes)
            add(d, strike.cgImage, (__bridge CFDictionaryRef)[self _imagePropertiesForImage:strike.cgImage
                                                                          withAlignmentInset:strike.alignmentInset
                                                                              provenanceInfo:strike.provenance]);
        if (finalize(d))
            self.heicData = data;
        CFRelease(d);
    }
}

- (NSData *)imageData
{
    [self _finalizeImageData];
    return self.heicData;
}

@end
