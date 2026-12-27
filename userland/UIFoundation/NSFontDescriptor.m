/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSFontDescriptor over CoreText. As on macOS, an NSFontDescriptor is a
 * CTFontDescriptor (bridged to NSCTFontDescriptor, a subclass of
 * UIFontDescriptor, a subclass of NSFontDescriptor), and its attribute keys
 * are CoreText's.
 */
#import "UIFoundationInternal.h"
#import <objc/runtime.h>

extern void _CFRuntimeBridgeTypeToClass(CFTypeID typeID, const void *cls);
extern CFTypeRef _CFTryRetain(CFTypeRef cf);
extern Boolean _CFIsDeallocating(CFTypeRef cf);

static NSString *const kCTMatrixKey = @"NSCTFontMatrixAttribute";
static NSString *const kDesignTraitKey = @"NSCTFontUIFontDesignTrait";

static NSFontDescriptor *
descriptor_with(NSDictionary *attributes)
{
    return [(NSFontDescriptor *)CTFontDescriptorCreateWithAttributes((CFDictionaryRef)(attributes ? attributes : @{}))
        autorelease];
}

/* [NSFontDescriptor alloc] gets this; -initWithFontAttributes: returns a CTFontDescriptor. */
@interface NSFontDescriptorPlaceholder : NSFontDescriptor
@end

@implementation NSFontDescriptor

+ (instancetype)allocWithZone:(struct _NSZone *)zone
{
    static NSFontDescriptorPlaceholder *placeholder;
    if (self == [NSFontDescriptor class] || self == [UIFontDescriptor class] || self == [NSCTFontDescriptor class]) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            placeholder = (NSFontDescriptorPlaceholder *)class_createInstance([NSFontDescriptorPlaceholder class], 0);
        });
        return placeholder;
    }
    return [super allocWithZone:zone];
}

+ (BOOL)supportsSecureCoding { return YES; }

+ (NSFontDescriptor *)fontDescriptorWithFontAttributes:(NSDictionary *)attributes
{
    return descriptor_with(attributes);
}

+ (NSFontDescriptor *)fontDescriptorWithName:(NSString *)fontName size:(CGFloat)size
{
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    if (fontName)
        a[NSFontNameAttribute] = fontName;
    a[NSFontSizeAttribute] = @(size);
    return descriptor_with(a);
}

/* The matrix attributes: AppKit's (an NSAffineTransform) and CoreText's (six doubles). */
static void
add_matrix(NSMutableDictionary *a, NSAffineTransform *matrix)
{
    if (!matrix)
        return;
    NSAffineTransformStruct t = matrix.transformStruct;
    CGAffineTransform m = CGAffineTransformMake(t.m11, t.m12, t.m21, t.m22, t.tX, t.tY);
    a[kCTMatrixKey] = [NSData dataWithBytes:&m length:sizeof m];
    a[NSFontMatrixAttribute] = [[matrix copy] autorelease];
}

+ (NSFontDescriptor *)fontDescriptorWithName:(NSString *)fontName matrix:(NSAffineTransform *)matrix
{
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    if (fontName)
        a[NSFontNameAttribute] = fontName;
    add_matrix(a, matrix);
    return descriptor_with(a);
}

+ (NSFontDescriptor *)preferredFontDescriptorForTextStyle:(NSFontTextStyle)style options:(NSDictionary *)options
{
    CGFloat size = 13, weight = 0;
    BOOL italic;
    if (!UIFTextStyleForUsage(style, &size, &weight, &italic))
        style = NSFontTextStyleBody;
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    a[@"NSCTFontSizeCategoryAttribute"] = @3;
    a[UIFUIUsageAttribute] = style;
    a[NSFontSizeAttribute] = @(size);
    if ([style isEqual:NSFontTextStyleHeadline])
        a[NSFontNameAttribute] = @".AppleSystemUIFaceHeadline";
    return descriptor_with(a);
}

- (CTFontDescriptorRef)_ctDescriptor { return (CTFontDescriptorRef)self; }

- (NSDictionary *)fontAttributes
{
    return [(NSDictionary *)CTFontDescriptorCopyAttributes(self._ctDescriptor) autorelease];
}

- (id)objectForKey:(NSFontDescriptorAttributeName)attribute
{
    return [(id)CTFontDescriptorCopyAttribute(self._ctDescriptor, (CFStringRef)attribute) autorelease];
}

- (NSString *)postscriptName
{
    id n = self.fontAttributes[NSFontNameAttribute];
    return [n isKindOfClass:[NSString class]] ? n : nil;
}

- (CGFloat)pointSize
{
    id s = self.fontAttributes[NSFontSizeAttribute];
    return [s respondsToSelector:@selector(doubleValue)] ? [s doubleValue] : 0;
}

- (NSAffineTransform *)matrix
{
    NSDictionary *a = self.fontAttributes;
    id m = a[NSFontMatrixAttribute];
    if ([m isKindOfClass:[NSAffineTransform class]])
        return m;
    NSData *d = a[kCTMatrixKey];
    if ([d isKindOfClass:[NSData class]] && d.length == sizeof(CGAffineTransform)) {
        CGAffineTransform t;
        memcpy(&t, d.bytes, sizeof t);
        NSAffineTransform *x = [NSAffineTransform transform];
        x.transformStruct = (NSAffineTransformStruct){t.a, t.b, t.c, t.d, t.tx, t.ty};
        return x;
    }
    return nil;
}

- (NSFontDescriptorSymbolicTraits)symbolicTraits
{
    NSDictionary *traits = [self objectForKey:NSFontTraitsAttribute];
    id value = [traits isKindOfClass:[NSDictionary class]] ? traits[NSFontSymbolicTrait] : nil;
    if ([value respondsToSelector:@selector(unsignedIntValue)])
        return (NSFontDescriptorSymbolicTraits)[value unsignedIntValue];
    NSString *usage = [self objectForKey:UIFUIUsageAttribute];
    if ([usage isEqualToString:@"CTFontDemiUsage"] || [usage isEqualToString:@"CTFontBoldUsage"] ||
        [usage isEqualToString:@"CTFontHeavyUsage"] || [usage isEqualToString:@"CTFontBlackUsage"] ||
        [usage isEqualToString:@"CTFontEmphasizedUsage"])
        return NSFontDescriptorTraitBold;
    CGFloat size, weight;
    BOOL italic;
    if (!UIFTextStyleForUsage(usage, &size, &weight, &italic))
        return 0;
    return (weight >= 0.3 ? NSFontDescriptorTraitBold : 0) | (italic ? NSFontDescriptorTraitItalic : 0) |
           ([usage hasPrefix:@"UICTFontTextStyleShort"] ? NSFontDescriptorTraitTightLeading : 0);
}

- (BOOL)requiresFontAssetRequest { return NO; }

- (NSFontDescriptor *)fontDescriptorByAddingAttributes:(NSDictionary *)attributes
{
    NSMutableDictionary *a = [[self.fontAttributes mutableCopy] autorelease];
    [a addEntriesFromDictionary:attributes];
    return descriptor_with(a);
}

- (NSFontDescriptor *)fontDescriptorWithSize:(CGFloat)newPointSize
{
    return [self fontDescriptorByAddingAttributes:@{NSFontSizeAttribute : @(newPointSize)}];
}

- (NSFontDescriptor *)fontDescriptorWithMatrix:(NSAffineTransform *)matrix
{
    NSMutableDictionary *a = [[self.fontAttributes mutableCopy] autorelease];
    add_matrix(a, matrix);
    return descriptor_with(a);
}

- (NSFontDescriptor *)fontDescriptorWithFace:(NSString *)newFace
{
    NSMutableDictionary *a = [[self.fontAttributes mutableCopy] autorelease];
    [a removeObjectForKey:NSFontNameAttribute];
    a[NSFontFaceAttribute] = newFace;
    return descriptor_with(a);
}

- (NSFontDescriptor *)fontDescriptorWithFamily:(NSString *)newFamily
{
    NSMutableDictionary *a = [[self.fontAttributes mutableCopy] autorelease];
    [a removeObjectForKey:NSFontNameAttribute];
    a[NSFontFamilyAttribute] = newFamily;
    return descriptor_with(a);
}

/* A text style's descriptor with other traits: they are in the usage's name, but for an italic the style has none of
 * by that name. */
static NSFontDescriptor *
text_style_with_traits(NSDictionary *attributes, NSFontDescriptorSymbolicTraits traits)
{
    static NSString *const prefix = @"UICTFontTextStyle";
    NSString *style = [attributes[UIFUIUsageAttribute] substringFromIndex:prefix.length];
    for (NSString *modifier in @[@"Short", @"Tall", @"Emphasized", @"Italic"])
        if ([style hasPrefix:modifier])
            style = [style substringFromIndex:modifier.length];
    BOOL bold = (traits & NSFontDescriptorTraitBold) != 0, italic = (traits & NSFontDescriptorTraitItalic) != 0;
    BOOL small = [style isEqual:@"Subhead"] || [style isEqual:@"Footnote"];
    NSString *lines = traits & NSFontDescriptorTraitTightLeading ? @"Short" : traits & NSFontDescriptorTraitLooseLeading && !small ? @"Tall" : @"";
    BOOL named = italic && ![style isEqual:@"Title0"] && !(small && bold) && !([style isEqual:@"Headline"] && [lines isEqual:@"Tall"]);
    NSString *face = [NSString stringWithFormat:@"%@%@%@%@", lines, bold ? @"Emphasized" : @"", named ? @"Italic" : @"", style];
    NSMutableDictionary *a = [[attributes mutableCopy] autorelease];
    NSDictionary *old = attributes[NSFontTraitsAttribute];
    NSString *design = [old isKindOfClass:[NSDictionary class]] ? old[kDesignTraitKey] : nil;
    NSMutableDictionary *t = [NSMutableDictionary dictionary];
    if (design && ![design isEqual:NSFontDescriptorSystemDesignDefault])
        t[kDesignTraitKey] = design;
    if (italic && !named)
        t[NSFontSymbolicTrait] = @(NSFontDescriptorTraitItalic);
    a[NSFontTraitsAttribute] = t.count ? t : nil;
    a[UIFUIUsageAttribute] = [prefix stringByAppendingString:face];
    a[NSFontNameAttribute] = [@".AppleSystemUIFace" stringByAppendingString:face];
    return descriptor_with(a);
}

- (NSFontDescriptor *)fontDescriptorWithSymbolicTraits:(NSFontDescriptorSymbolicTraits)symbolicTraits
{
    NSDictionary *attrs = self.fontAttributes;
    NSString *usage = attrs[UIFUIUsageAttribute];
    id size = attrs[NSFontSizeAttribute];
    CGFloat styleSize, styleWeight;
    BOOL styleItalic;
    if (UIFTextStyleForUsage(usage, &styleSize, &styleWeight, &styleItalic))
        return text_style_with_traits(attrs, symbolicTraits);
    if (usage) {
        /* Keep the system font's real bold and italic faces. */
        NSMutableDictionary *a = [NSMutableDictionary dictionary];
        if (symbolicTraits & NSFontDescriptorTraitBold) {
            a[UIFUIUsageAttribute] = @"CTFontEmphasizedUsage";
            a[NSFontNameAttribute] = @".AppleSystemUIFontEmphasized";
        } else {
            a[UIFUIUsageAttribute] = @"CTFontRegularUsage";
        }
        if (symbolicTraits & NSFontDescriptorTraitItalic) {
            a[NSFontNameAttribute] = (symbolicTraits & NSFontDescriptorTraitBold)
                ? @".AppleSystemUIFontEmphasizedItalic" : @".AppleSystemUIFontItalic";
            a[NSFontTraitsAttribute] = @{NSFontSymbolicTrait : @(symbolicTraits)};
        }
        if (size)
            a[NSFontSizeAttribute] = size;
        return descriptor_with(a);
    }
    if (!attrs[NSFontNameAttribute]) {
        NSMutableDictionary *a = [[attrs mutableCopy] autorelease];
        NSMutableDictionary *traits = [[attrs[NSFontTraitsAttribute] mutableCopy] autorelease];
        if (![traits isKindOfClass:[NSMutableDictionary class]])
            traits = [NSMutableDictionary dictionary];
        if (traits[kDesignTraitKey]) {
            if ([traits[kDesignTraitKey] isEqual:NSFontDescriptorSystemDesignRounded] &&
                (symbolicTraits & NSFontDescriptorTraitItalic))
                return nil; /* Open Runde has no italic face. */
            BOOL wasBold = [traits[NSFontSymbolicTrait] unsignedIntValue] & NSFontDescriptorTraitBold;
            if (symbolicTraits & NSFontDescriptorTraitBold) {
                if ([traits[NSFontWeightTrait] doubleValue] < NSFontWeightBold)
                    traits[NSFontWeightTrait] = @(NSFontWeightBold);
            } else if (wasBold) {
                traits[NSFontWeightTrait] = @(NSFontWeightRegular);
            }
        }
        traits[NSFontSymbolicTrait] = @(symbolicTraits);
        a[NSFontTraitsAttribute] = traits;
        return descriptor_with(a);
    }
    /* A named font: its family's face with these traits, if it has one. */
    CTFontRef f = CTFontCreateWithFontDescriptor(self._ctDescriptor, 0, NULL);
    if (!f)
        return nil;
    CTFontSymbolicTraits mask = kCTFontTraitBold | kCTFontTraitItalic | kCTFontTraitCondensed | kCTFontTraitExpanded;
    CTFontRef t = CTFontCreateCopyWithSymbolicTraits(f, 0, NULL, (CTFontSymbolicTraits)symbolicTraits, mask);
    CFRelease(f);
    if (!t)
        return nil;
    CTFontSymbolicTraits got = CTFontGetSymbolicTraits(t);
    NSString *ps = [(NSString *)CTFontCopyPostScriptName(t) autorelease];
    CFRelease(t);
    if ((got & mask & symbolicTraits) != (mask & symbolicTraits))
        return nil;
    NSMutableDictionary *a = [NSMutableDictionary dictionaryWithObject:ps forKey:NSFontNameAttribute];
    if (size)
        a[NSFontSizeAttribute] = size;
    return descriptor_with(a);
}

- (instancetype)fontDescriptorWithDesign:(NSFontDescriptorSystemDesign)design
{
    /* A system font can change designs again after its first change. */
    NSDictionary *attrs = self.fontAttributes;
    NSString *usage = attrs[UIFUIUsageAttribute];
    NSDictionary *oldTraits = attrs[NSFontTraitsAttribute];
    BOOL hasDesign = [oldTraits isKindOfClass:[NSDictionary class]] && oldTraits[kDesignTraitKey];
    if ((!usage && !hasDesign) || !design)
        return nil;
    CGFloat styleSize, styleWeight;
    BOOL styleItalic;
    if (UIFTextStyleForUsage(usage, &styleSize, &styleWeight, &styleItalic)) {
        /* a text style stays one in another design */
        NSMutableDictionary *a = [[attrs mutableCopy] autorelease];
        [a removeObjectForKey:NSFontNameAttribute];
        a[NSFontTraitsAttribute] = @{kDesignTraitKey : design};
        return descriptor_with(a);
    }
    NSFont *f = [NSFont fontWithDescriptor:self size:self.pointSize];
    if (!f || ([design isEqual:NSFontDescriptorSystemDesignRounded] &&
               (CTFontGetSymbolicTraits((CTFontRef)f) & kCTFontTraitItalic)))
        return nil;
    NSDictionary *fontTraits = [(NSDictionary *)CTFontCopyTraits((CTFontRef)f) autorelease];
    NSMutableDictionary *traits = [NSMutableDictionary dictionary];
    traits[NSFontWidthTrait] = fontTraits[NSFontWidthTrait] ? fontTraits[NSFontWidthTrait] : @0;
    traits[NSFontSlantTrait] = fontTraits[NSFontSlantTrait] ? fontTraits[NSFontSlantTrait] : @0;
    traits[NSFontSymbolicTrait] = @(kCTFontTraitUIOptimized | (CTFontGetSymbolicTraits((CTFontRef)f) & kCTFontTraitBold));
    traits[kDesignTraitKey] = design;
    traits[NSFontWeightTrait] = fontTraits[NSFontWeightTrait] ? fontTraits[NSFontWeightTrait] : @0;
    NSMutableDictionary *a = [NSMutableDictionary dictionaryWithObject:traits forKey:NSFontTraitsAttribute];
    if (attrs[NSFontSizeAttribute])
        a[NSFontSizeAttribute] = attrs[NSFontSizeAttribute];
    return descriptor_with(a);
}

/* What a descriptor matches: the installed font it resolves to, if that
 * font has the family, face and name the descriptor asks for. */
- (NSFontDescriptor *)matchingFontDescriptorWithMandatoryKeys:(NSSet *)mandatoryKeys
{
    NSDictionary *attrs = self.fontAttributes;
    NSString *usage = attrs[UIFUIUsageAttribute];
    CTFontRef f = usage ? (CTFontRef)[UIFSystemFontForUsage(usage, 0) retain]
                        : CTFontCreateWithFontDescriptor(self._ctDescriptor, 0, NULL);
    if (!f)
        return nil;
    NSString *ps = [(NSString *)CTFontCopyPostScriptName(f) autorelease];
    NSString *family = [(NSString *)CTFontCopyFamilyName(f) autorelease];
    NSString *face = [(NSString *)CTFontCopyName(f, kCTFontStyleNameKey) autorelease];
    BOOL ok = YES;
    NSString *want = attrs[NSFontFamilyAttribute];
    if (want && [want caseInsensitiveCompare:family] != NSOrderedSame)
        ok = NO;
    want = attrs[NSFontFaceAttribute];
    if (want && face && [want caseInsensitiveCompare:face] != NSOrderedSame)
        ok = NO;
    want = attrs[NSFontNameAttribute];
    if (want && !usage && ![NSFont fontWithName:want size:12])
        ok = NO;
    if (ok && attrs[NSFontTraitsAttribute]) {
        NSNumber *sym = attrs[NSFontTraitsAttribute][NSFontSymbolicTrait];
        CTFontSymbolicTraits w = sym.unsignedIntValue & (kCTFontTraitBold | kCTFontTraitItalic);
        if (w && (CTFontGetSymbolicTraits(f) & w) != w)
            ok = NO;
    }
    CFRelease(f);
    if (!ok || !ps)
        return nil;
    return descriptor_with(@{NSFontNameAttribute : ps});
}

- (NSArray *)matchingFontDescriptorsWithMandatoryKeys:(NSSet *)mandatoryKeys
{
    NSFontDescriptor *d = [self matchingFontDescriptorWithMandatoryKeys:mandatoryKeys];
    return d ? @[ d ] : @[];
}

#pragma mark Copying, coding, equality, description

- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
- (Class)classForCoder { return [NSFontDescriptor class]; }
- (Class)classForKeyedArchiver { return [NSFontDescriptor class]; }
- (id)replacementObjectForKeyedArchiver:(NSKeyedArchiver *)archiver { return self; }

- (void)encodeWithCoder:(NSCoder *)coder
{
    NSMutableDictionary *a = [[self.fontAttributes mutableCopy] autorelease];
    [a removeObjectForKey:kCTMatrixKey];
    if (coder.allowsKeyedCoding) {
        [coder encodeObject:a forKey:@"NSFontDescriptorAttributes"];
        [coder encodeInteger:(NSInteger)0x80000000u forKey:@"NSFontDescriptorOptions"];
    } else {
        [coder encodeObject:a];
    }
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSDictionary *a;
    if (coder.allowsKeyedCoding) {
        NSSet *classes = [NSSet setWithObjects:[NSDictionary class], [NSArray class], [NSString class], [NSNumber class],
                                               [NSData class], [NSAffineTransform class], [NSCharacterSet class], nil];
        a = [coder decodeObjectOfClasses:classes forKey:@"NSFontDescriptorAttributes"];
    } else {
        a = [coder decodeObject];
    }
    NSMutableDictionary *m = [[a mutableCopy] autorelease];
    if ([m[NSFontMatrixAttribute] isKindOfClass:[NSAffineTransform class]])
        add_matrix(m, m[NSFontMatrixAttribute]);
    NSFontDescriptor *d = descriptor_with(m);
    if (d != self)
        [self release];
    return [d retain];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"%s <%p> = %@", object_getClassName(self), self, self.fontAttributes];
}

@end

@implementation NSFontDescriptorPlaceholder
- (instancetype)retain { return self; }
- (oneway void)release { }
- (instancetype)autorelease { return self; }
- (NSUInteger)retainCount { return NSUIntegerMax; }
- (void)dealloc { }
- (instancetype)init { return (id)[descriptor_with(nil) retain]; }
- (instancetype)initWithFontAttributes:(NSDictionary *)attributes { return (id)[descriptor_with(attributes) retain]; }
@end

@implementation UIFontDescriptor
@end

/* CTFontDescriptor's class. Memory, equality and hashing are CoreFoundation's. */
@implementation NSCTFontDescriptor

+ (void)load
{
    _CFRuntimeBridgeTypeToClass(CTFontDescriptorGetTypeID(), (const void *)self);
}

- (instancetype)retain { return (id)CFRetain((CFTypeRef)self); }
- (oneway void)release { CFRelease((CFTypeRef)self); }
- (NSUInteger)retainCount { return (NSUInteger)CFGetRetainCount((CFTypeRef)self); }
- (BOOL)_tryRetain { return _CFTryRetain((CFTypeRef)self) != NULL; }
- (BOOL)_isDeallocating { return _CFIsDeallocating((CFTypeRef)self); }
- (BOOL)allowsWeakReference { return !_CFIsDeallocating((CFTypeRef)self); }
- (BOOL)retainWeakReference { return _CFTryRetain((CFTypeRef)self) != NULL; }
- (CFTypeID)_cfTypeID { return CFGetTypeID((CFTypeRef)self); }
- (void)dealloc { }
- (NSUInteger)hash { return (NSUInteger)CFHash((CFTypeRef)self); }
- (BOOL)isEqual:(id)other
{
    if (other == self)
        return YES;
    if (![other isKindOfClass:[NSCTFontDescriptor class]])
        return NO;
    return CFEqual((CFTypeRef)self, (CFTypeRef)other);
}

@end

@interface NSMutableFontDescriptor : NSFontDescriptor
@end
@implementation NSMutableFontDescriptor
@end
