// SPDX-License-Identifier: MIT OR Apache-2.0
//
// CoreGraphics' Objective-C classes. None has a public header; the interfaces here are the ones the
// Objective-C runtime reports for Apple's.
//
//   CGVirtualDisplay…   displays without hardware, which remote-desktop apps create. The descriptor,
//                       mode and settings are plain values. Finch's window server can't add a display
//                       yet, so -[CGVirtualDisplay initWithDescriptor:] returns nil, as Apple's does
//                       when the server refuses.
//   CGBitmapFormat      a bitmap context's layout, archived to send with its pixels.
//   CGRemotePDF…        PDF pages drawn by a separate process. Finch has no such service, so the
//                       proxies can't be made.
//
// CoreGraphics doesn't link Foundation: only CoreFoundation's classes are referenced.

#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <objc/runtime.h>

// MARK: Virtual displays

@interface CGVirtualDisplayMode : NSObject {
    unsigned _width, _height;
    double _refreshRate;
    unsigned _transferFunction;
}
@property(readonly, nonatomic) unsigned width, height;
@property(readonly, nonatomic) double refreshRate;
@property(nonatomic) unsigned transferFunction;
@end

@implementation CGVirtualDisplayMode
@synthesize width = _width, height = _height, refreshRate = _refreshRate, transferFunction = _transferFunction;

- (instancetype)initWithWidth:(unsigned)width height:(unsigned)height refreshRate:(double)refreshRate {
    return [self initWithWidth:width height:height refreshRate:refreshRate transferFunction:0];
}
- (instancetype)initWithWidth:(unsigned)width
                       height:(unsigned)height
                  refreshRate:(double)refreshRate
             transferFunction:(unsigned)transferFunction {
    if ((self = [super init])) {
        _width = width;
        _height = height;
        _refreshRate = refreshRate;
        _transferFunction = transferFunction;
    }
    return self;
}
@end

@interface CGVirtualDisplaySettings : NSObject {
    NSArray *_modes;
    unsigned _hiDPI, _rotation;
    double _refreshDeadline;
    BOOL _isReference;
}
@property(retain, nonatomic) NSArray *modes;
@property(nonatomic) unsigned hiDPI, rotation;
@property(nonatomic) double refreshDeadline;
@property(nonatomic) BOOL isReference;
@end

@implementation CGVirtualDisplaySettings
@synthesize modes = _modes, hiDPI = _hiDPI, rotation = _rotation;
@synthesize refreshDeadline = _refreshDeadline, isReference = _isReference;

- (instancetype)init {
    if ((self = [super init]))
        _hiDPI = 2;
    return self;
}
- (void)dealloc {
    [_modes release];
    [super dealloc];
}
@end

@interface CGVirtualDisplayDescriptor : NSObject {
    NSString *_name;
    CGSize _sizeInMillimeters;
    unsigned _maxPixelsWide, _maxPixelsHigh;
    dispatch_queue_t _queue;
    void (^_terminationHandler)(id, id);
    NSMutableDictionary *_displayInfo;
}
@property(readonly, nonatomic) NSDictionary *displayInfo;
@property(nonatomic) unsigned vendorID, productID, serialNumber, serialNum;
@property(retain, nonatomic) NSString *name;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned maxPixelsWide, maxPixelsHigh;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property(retain, nonatomic) dispatch_queue_t queue, dispatchQueue;
@property(copy, nonatomic) void (^terminationHandler)(id, id);
@end

@implementation CGVirtualDisplayDescriptor
@synthesize name = _name, sizeInMillimeters = _sizeInMillimeters;
@synthesize maxPixelsWide = _maxPixelsWide, maxPixelsHigh = _maxPixelsHigh;
@synthesize queue = _queue, terminationHandler = _terminationHandler;

// The identity and the colour primaries (sRGB's until set) live in the dictionary the window server gets.
- (instancetype)init {
    if ((self = [super init])) {
        _displayInfo = [[NSMutableDictionary alloc] init];
        self.redPrimary = CGPointMake(0.64, 0.33);
        self.greenPrimary = CGPointMake(0.3, 0.6);
        self.bluePrimary = CGPointMake(0.15, 0.06);
        self.whitePoint = CGPointMake(0.312727, 0.329023);
    }
    return self;
}
- (void)dealloc {
    [_name release];
    [_queue release];
    [_terminationHandler release];
    [_displayInfo release];
    [super dealloc];
}

- (NSDictionary *)displayInfo {
    return _displayInfo;
}
- (void)setDisplayInfoValue:(id)value forKey:(NSString *)key {
    if (value)
        [_displayInfo setObject:value forKey:key];
    else
        [_displayInfo removeObjectForKey:key];
}

- (void)setNumber:(CFNumberType)type value:(const void *)value forKey:(NSString *)key {
    CFNumberRef n = CFNumberCreate(NULL, type, value);
    [self setDisplayInfoValue:(id)n forKey:key];
    CFRelease(n);
}
- (unsigned)unsignedForKey:(NSString *)key {
    CFNumberRef n = (CFNumberRef)[_displayInfo objectForKey:key];
    long long v = 0;
    if (n && CFGetTypeID(n) == CFNumberGetTypeID())
        CFNumberGetValue(n, kCFNumberLongLongType, &v);
    return (unsigned)v;
}
- (CGFloat)floatForKey:(NSString *)key {
    CFNumberRef n = (CFNumberRef)[_displayInfo objectForKey:key];
    CGFloat v = 0;
    if (n && CFGetTypeID(n) == CFNumberGetTypeID())
        CFNumberGetValue(n, kCFNumberCGFloatType, &v);
    return v;
}

#define FINCH_UNSIGNED(getter, setter, key)                                                                            \
    -(unsigned)getter {                                                                                                \
        return [self unsignedForKey:key];                                                                              \
    }                                                                                                                  \
    -(void)setter : (unsigned)value {                                                                                  \
        long long v = value;                                                                                           \
        [self setNumber:kCFNumberLongLongType value:&v forKey:key];                                                    \
    }
FINCH_UNSIGNED(vendorID, setVendorID, @"DisplayVendorID")
FINCH_UNSIGNED(productID, setProductID, @"DisplayProductID")
FINCH_UNSIGNED(serialNumber, setSerialNumber, @"DisplaySerialNumber")
FINCH_UNSIGNED(serialNum, setSerialNum, @"DisplaySerialNumber")

#define FINCH_POINT(getter, setter, key)                                                                               \
    -(CGPoint)getter {                                                                                                 \
        return CGPointMake([self floatForKey:key @"X"], [self floatForKey:key @"Y"]);                                  \
    }                                                                                                                  \
    -(void)setter : (CGPoint)p {                                                                                       \
        [self setNumber:kCFNumberCGFloatType value:&p.x forKey:key @"X"];                                              \
        [self setNumber:kCFNumberCGFloatType value:&p.y forKey:key @"Y"];                                              \
    }
FINCH_POINT(redPrimary, setRedPrimary, @"DisplayRedPoint")
FINCH_POINT(greenPrimary, setGreenPrimary, @"DisplayGreenPoint")
FINCH_POINT(bluePrimary, setBluePrimary, @"DisplayBluePoint")
FINCH_POINT(whitePoint, setWhitePoint, @"DisplayWhitePoint")

- (dispatch_queue_t)dispatchQueue {
    return self.queue;
}
- (void)setDispatchQueue:(dispatch_queue_t)queue {
    self.queue = queue;
}
@end

@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) unsigned vendorID, productID, serialNumber, serialNum;
@property(readonly, nonatomic) NSString *name;
@property(readonly, nonatomic) CGSize sizeInMillimeters;
@property(readonly, nonatomic) unsigned maxPixelsWide, maxPixelsHigh;
@property(readonly, nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property(readonly, nonatomic) dispatch_queue_t queue;
@property(readonly, copy, nonatomic) void (^terminationHandler)(id, id);
@property(readonly, nonatomic) unsigned displayID, hiDPI, rotation;
@property(readonly, nonatomic) NSArray *modes;
@end

// No instance ever exists on Finch, so the accessors have nothing to read.
@implementation CGVirtualDisplay
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor {
    static dispatch_once_t once;
    (void)descriptor;
    dispatch_once(&once, ^{
        CFShow(CFSTR("CoreGraphics: virtual displays aren't supported by Finch's window server"));
    });
    [self release];
    return nil;
}
- (instancetype)init {
    return [self initWithDescriptor:nil];
}
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings {
    (void)settings;
    return NO;
}
- (unsigned)vendorID { return 0; }
- (unsigned)productID { return 0; }
- (unsigned)serialNumber { return 0; }
- (unsigned)serialNum { return 0; }
- (NSString *)name { return nil; }
- (CGSize)sizeInMillimeters { return CGSizeZero; }
- (unsigned)maxPixelsWide { return 0; }
- (unsigned)maxPixelsHigh { return 0; }
- (CGPoint)redPrimary { return CGPointZero; }
- (CGPoint)greenPrimary { return CGPointZero; }
- (CGPoint)bluePrimary { return CGPointZero; }
- (CGPoint)whitePoint { return CGPointZero; }
- (dispatch_queue_t)queue { return nil; }
- (void (^)(id, id))terminationHandler { return nil; }
- (unsigned)displayID { return kCGNullDirectDisplay; }
- (unsigned)hiDPI { return 0; }
- (unsigned)rotation { return 0; }
- (NSArray *)modes { return nil; }
@end

// MARK: Bitmap formats

// Colour spaces archived as a number. The others are archived by name, or as their ICC profile.
static const struct {
    int code;
    const CFStringRef *name;
} colorSpaceCodes[] = {
    {7, &kCGColorSpaceDisplayP3},
    {14, &kCGColorSpaceAdobeRGB1998},
    {15, &kCGColorSpaceSRGB},
    {17, &kCGColorSpaceLinearSRGB},
};
#define COLOR_SPACE_CODES (sizeof colorSpaceCodes / sizeof *colorSpaceCodes)

@interface CGBitmapFormat : NSObject <NSSecureCoding> {
    CGBitmapInfo _bitmapInfo;
    size_t _width, _height, _bitsPerComponent, _bitsPerPixel, _bytesPerRow;
    CGColorSpaceRef _colorSpace;
}
@property size_t width, height, bitsPerComponent, bitsPerPixel, bytesPerRow;
@property CGBitmapInfo bitmapInfo;
@property(retain) __attribute__((NSObject)) CGColorSpaceRef colorSpace;
@end

@implementation CGBitmapFormat
@synthesize width = _width, height = _height, bitsPerComponent = _bitsPerComponent, bitsPerPixel = _bitsPerPixel;
@synthesize bytesPerRow = _bytesPerRow, bitmapInfo = _bitmapInfo, colorSpace = _colorSpace;

+ (BOOL)supportsSecureCoding {
    return YES;
}

- (instancetype)initWithBitmapContext:(CGContextRef)context {
    if ((self = [super init])) {
        _width = CGBitmapContextGetWidth(context);
        _height = CGBitmapContextGetHeight(context);
        _bitsPerComponent = CGBitmapContextGetBitsPerComponent(context);
        _bitsPerPixel = CGBitmapContextGetBitsPerPixel(context);
        _bytesPerRow = CGBitmapContextGetBytesPerRow(context);
        _bitmapInfo = CGBitmapContextGetBitmapInfo(context);
        _colorSpace = CGColorSpaceRetain(CGBitmapContextGetColorSpace(context));
    }
    return self;
}
- (void)dealloc {
    CGColorSpaceRelease(_colorSpace);
    [super dealloc];
}

- (void)encodeColorSpaceWithCoder:(NSCoder *)coder {
    CFStringRef name = CGColorSpaceCopyName(_colorSpace);
    if (name && CFEqual(name, CFSTR("kCGColorSpaceDeviceRGB"))) {  // archived as sRGB, as Apple does
        CFRelease(name);
        name = CFRetain(kCGColorSpaceSRGB);
    }
    if (name) {
        CFTypeRef value = CFRetain(name);
        for (size_t i = 0; i < COLOR_SPACE_CODES; i++)
            if (CFEqual(name, *colorSpaceCodes[i].name)) {
                CFRelease(value);
                value = CFNumberCreate(NULL, kCFNumberIntType, &colorSpaceCodes[i].code);
            }
        [coder encodeObject:(id)value forKey:@"cs"];
        CFRelease(value);
        CFRelease(name);
        return;
    }
    CFDataRef profile = CGColorSpaceCopyICCData(_colorSpace);
    if (profile) {
        [coder encodeObject:(id)profile forKey:@"cs"];
        CFRelease(profile);
    }
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:(NSInteger)_width forKey:@"w"];
    [coder encodeInteger:(NSInteger)_height forKey:@"h"];
    [coder encodeInteger:(NSInteger)_bitsPerComponent forKey:@"bpc"];
    [coder encodeInteger:(NSInteger)_bitsPerPixel forKey:@"bpp"];
    [coder encodeInteger:(NSInteger)_bytesPerRow forKey:@"bpr"];
    [coder encodeInteger:_bitmapInfo forKey:@"bmi"];
    if (_colorSpace)
        [self encodeColorSpaceWithCoder:coder];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    if (!(self = [super init]))
        return nil;
    _width = (size_t)[coder decodeIntegerForKey:@"w"];
    _height = (size_t)[coder decodeIntegerForKey:@"h"];
    _bitsPerComponent = (size_t)[coder decodeIntegerForKey:@"bpc"];
    _bitsPerPixel = (size_t)[coder decodeIntegerForKey:@"bpp"];
    _bytesPerRow = (size_t)[coder decodeIntegerForKey:@"bpr"];
    _bitmapInfo = (CGBitmapInfo)[coder decodeIntegerForKey:@"bmi"];
    NSSet *classes = [NSSet setWithObjects:objc_getClass("NSNumber"), objc_getClass("NSString"), [NSData class], nil];
    CFTypeRef cs = (CFTypeRef)[coder decodeObjectOfClasses:classes forKey:@"cs"];
    if (cs && CFGetTypeID(cs) == CFNumberGetTypeID()) {
        int code = 0;
        CFNumberGetValue(cs, kCFNumberIntType, &code);
        for (size_t i = 0; i < COLOR_SPACE_CODES; i++)
            if (code == colorSpaceCodes[i].code)
                _colorSpace = CGColorSpaceCreateWithName(*colorSpaceCodes[i].name);
    } else if (cs && CFGetTypeID(cs) == CFStringGetTypeID()) {
        _colorSpace = CGColorSpaceCreateWithName(cs);
    } else if (cs) {
        _colorSpace = CGColorSpaceCreateWithICCData(cs);
    }
    return self;
}

// The image of `data` in this layout; NULL when there's too little of it.
- (CGImageRef)createImageWithData:(NSData *)data CF_RETURNS_RETAINED {
    if (!data || _height == 0 || CFDataGetLength((CFDataRef)data) / _height < _bytesPerRow)
        return NULL;
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((CFDataRef)data);
    CGImageRef image = CGImageCreate(_width, _height, _bitsPerComponent, _bitsPerPixel, _bytesPerRow, _colorSpace,
                                     _bitmapInfo, provider, NULL, true, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return image;
}
@end

// MARK: Remote PDF

// The proxies wrap objects vended by Apple's PDF drawing service. Finch has none: connecting to it fails
// with a POSIX "not supported" error, and the page and document proxies have nothing to wrap.
static void unsupported(CFErrorRef *error) {
    if (error)
        *error = (CFErrorRef)[(id)CFErrorCreate(NULL, kCFErrorDomainPOSIX, ENOTSUP, NULL) autorelease];
}

@interface CGRemotePDFServiceProxy : NSObject
@end
@implementation CGRemotePDFServiceProxy
- (instancetype)init {
    [self release];
    return nil;
}
- (instancetype)initWithCGPDFServiceConnection:(CFErrorRef *)error {
    unsupported(error);
    return [self init];
}
- (instancetype)initWithConnection:(id)connection error:(CFErrorRef *)error {
    (void)connection;
    return [self initWithCGPDFServiceConnection:error];
}
- (instancetype)initWithLoopbackListener:(id)listener error:(CFErrorRef *)error {
    (void)listener;
    return [self initWithCGPDFServiceConnection:error];
}
@end

@interface CGRemotePDFPageProxy : NSObject
@end
@implementation CGRemotePDFPageProxy
- (instancetype)init {
    [self release];
    return nil;
}
- (instancetype)initWithRemotePage:(id)page {
    (void)page;
    return [self init];
}
@end

@interface CGRemotePDFDocumentProxy : NSObject
@end
@implementation CGRemotePDFDocumentProxy
- (instancetype)init {
    [self release];
    return nil;
}
- (instancetype)initWithRemoteDocument:(id)document {
    (void)document;
    return [self init];
}
@end
