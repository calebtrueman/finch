/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSAppearance: the named appearances. Dark ones (the system's with
 * AppleInterfaceStyle Dark, or an app's or view's own) draw in the theme's
 * Night values (FinchTheme.m); Classic has light values only.
 */
#import "FinchTheme.h"
#import "NSView_Finch.h"

NSAppearanceName const NSAppearanceNameAqua = @"NSAppearanceNameAqua";
NSAppearanceName const NSAppearanceNameDarkAqua = @"NSAppearanceNameDarkAqua";
NSAppearanceName const NSAppearanceNameLightContent = @"NSAppearanceNameLightContent";
NSAppearanceName const NSAppearanceNameVibrantDark = @"NSAppearanceNameVibrantDark";
NSAppearanceName const NSAppearanceNameVibrantLight = @"NSAppearanceNameVibrantLight";
NSAppearanceName const NSAppearanceNameAccessibilityHighContrastAqua = @"NSAppearanceNameAccessibilityAqua";
NSAppearanceName const NSAppearanceNameAccessibilityHighContrastDarkAqua = @"NSAppearanceNameAccessibilityDarkAqua";
NSAppearanceName const NSAppearanceNameAccessibilityHighContrastVibrantLight =
    @"NSAppearanceNameAccessibilityVibrantLight";
NSAppearanceName const NSAppearanceNameAccessibilityHighContrastVibrantDark =
    @"NSAppearanceNameAccessibilityVibrantDark";

@implementation NSAppearance {
    NSAppearanceName _name;
}

static NSAppearance *current;

static BOOL
known(NSAppearanceName name)
{
    return [name isEqualToString:NSAppearanceNameAqua] || [name isEqualToString:NSAppearanceNameDarkAqua] ||
           [name isEqualToString:NSAppearanceNameVibrantDark] || [name isEqualToString:NSAppearanceNameVibrantLight] ||
           [name isEqualToString:NSAppearanceNameAccessibilityHighContrastAqua] ||
           [name isEqualToString:NSAppearanceNameAccessibilityHighContrastDarkAqua] ||
           [name isEqualToString:NSAppearanceNameAccessibilityHighContrastVibrantLight] ||
           [name isEqualToString:NSAppearanceNameAccessibilityHighContrastVibrantDark];
}

+ (NSAppearance *)appearanceNamed:(NSAppearanceName)name
{
    /* Light content is Aqua; the high-contrast names are their plain ones while high contrast is off. */
    if ([name isEqualToString:NSAppearanceNameLightContent] ||
        [name isEqualToString:NSAppearanceNameAccessibilityHighContrastAqua])
        name = NSAppearanceNameAqua;
    else if ([name isEqualToString:NSAppearanceNameAccessibilityHighContrastDarkAqua])
        name = NSAppearanceNameDarkAqua;
    else if ([name isEqualToString:NSAppearanceNameAccessibilityHighContrastVibrantLight])
        name = NSAppearanceNameVibrantLight;
    else if ([name isEqualToString:NSAppearanceNameAccessibilityHighContrastVibrantDark])
        name = NSAppearanceNameVibrantDark;
    if (!known(name))
        return nil;
    static NSMutableDictionary *cache;
    if (!cache)
        cache = [[NSMutableDictionary alloc] init];
    NSAppearance *a = cache[name];
    if (!a) {
        a = [[[self alloc] initWithAppearanceNamed:name bundle:nil] autorelease];
        if (a)
            cache[name] = a;
    }
    return a;
}

- (instancetype)initWithAppearanceNamed:(NSAppearanceName)name bundle:(NSBundle *)bundle
{
    self = [super init];
    if (self)
        _name = [name copy];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSString *name = [coder decodeObjectForKey:@"NSAppearanceName"];
    if (!known(name)) {
        [self release];
        return [[NSAppearance appearanceNamed:NSAppearanceNameAqua] retain];
    }
    return [self initWithAppearanceNamed:name bundle:nil];
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_name forKey:@"NSAppearanceName"];
}

+ (BOOL)supportsSecureCoding { return YES; }

- (void)dealloc
{
    [_name release];
    [super dealloc];
}

- (NSAppearanceName)name { return _name; }

- (BOOL)allowsVibrancy
{
    return [_name hasPrefix:@"NSAppearanceNameVibrant"] || [_name hasPrefix:@"NSAppearanceNameAccessibilityVibrant"];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p> %@", [self class], self, _name];
}

+ (NSAppearance *)currentAppearance
{
    return [self currentDrawingAppearance];
}

+ (void)setCurrentAppearance:(NSAppearance *)appearance
{
    [current autorelease];
    current = [appearance retain];
}

/* WebKit draws web pages between these two: a page gets the standard system colours, black on
   white, whatever the theme (userland/WebKit/patches). They nest, thread by thread. A dark page
   keeps the theme's Night values: Finch has no other dark ones. */
static _Thread_local int standard_colors;
+ (void)_finchBeginStandardColors { standard_colors++; }
+ (void)_finchEndStandardColors { standard_colors--; }

BOOL
FinchStandardColorsWanted(void)
{
    return standard_colors > 0 && !FinchThemeIsNight();
}

+ (NSAppearance *)currentDrawingAppearance
{
    return current ?: (NSApp ? [NSApp effectiveAppearance] : [self appearanceNamed:NSAppearanceNameAqua]);
}

- (void)performAsCurrentDrawingAppearance:(void (NS_NOESCAPE ^)(void))block
{
    NSAppearance *saved = [current retain];
    [NSAppearance setCurrentAppearance:self];
    @try {
        block();
    } @finally {
        [NSAppearance setCurrentAppearance:saved];
        [saved release];
    }
}

/* As Apple's: the appearance itself, then what it falls back to (a high-contrast
   appearance to its plain one, a vibrant one to Aqua or Dark Aqua); nothing else. */
- (NSAppearanceName)bestMatchFromAppearancesWithNames:(NSArray<NSAppearanceName> *)names
{
    NSDictionary *fallback = @{
        NSAppearanceNameAccessibilityHighContrastAqua : NSAppearanceNameAqua,
        NSAppearanceNameAccessibilityHighContrastDarkAqua : NSAppearanceNameDarkAqua,
        NSAppearanceNameAccessibilityHighContrastVibrantLight : NSAppearanceNameVibrantLight,
        NSAppearanceNameAccessibilityHighContrastVibrantDark : NSAppearanceNameVibrantDark,
        NSAppearanceNameVibrantLight : NSAppearanceNameAqua,
        NSAppearanceNameVibrantDark : NSAppearanceNameDarkAqua,
    };
    for (NSAppearanceName n = _name; n; n = fallback[n])
        if ([names containsObject:n])
            return n;
    return nil;
}

@end
