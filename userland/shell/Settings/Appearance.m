/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Day and Night (SkyLight), the style AppKit draws in, and Reduce Motion (HIServices). */
#import "Settings.h"
#include <notify.h>

/* SkyLight's and HIServices', private there as on macOS */
bool SLSGetAppearanceThemeLegacy(void);
void SLSSetAppearanceThemeLegacy(bool dark);
Boolean AXInterfaceGetReduceMotionEnabled(void);
void AXInterfaceSetReduceMotionEnabled(Boolean on);

@implementation AppearancePane {
    NSSegmentedControl *_look;
    NSPopUpButton *_style;
    NSButton *_motion;
}

- (NSString *)key { return @"appearance"; }
- (NSString *)name { return @"Appearance"; }
- (NSString *)symbol { return @"sun.max"; }

- (void)fill:(Form *)f
{
    _look = [NSSegmentedControl segmentedControlWithLabels:@[ @"Day", @"Night" ] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(setLook:)];
    _look.segmentStyle = NSSegmentStyleRounded;
    for (NSInteger i = 0; i < 2; i++) {
        [_look setImage:[NSImage imageWithSystemSymbolName:i ? @"moon" : @"sun.max" accessibilityDescription:nil] forSegment:i];
        [_look setImageScaling:NSImageScaleProportionallyDown forSegment:i];
        [_look setWidth:104 forSegment:i];
    }
    [_look sizeToFit];
    [_look setAccessibilityLabel:@"Look"];
    [f heading:@"Day and Night"];
    [f row:@"Look" control:_look wide:NO];
    [f note:@"Apps that are open change at once."];

    _style = popup(@"Style", self, @selector(setStyle:));
    [f heading:@"Style"];
    [f row:@"Apps are drawn in" control:_style wide:NO];
    [f note:@"An app takes on another style when it’s next opened. Classic is for apps whose own drawing expects macOS’s plain colours and sizes."];

    _motion = [NSButton checkboxWithTitle:@"Reduce motion" target:self action:@selector(setMotion:)];
    [f heading:@"Motion"];
    [f row:@"" control:_motion wide:NO];
    [f note:@"What moves only to show where it went is shown there at once."];

    int token;
    __weak AppearancePane *me = self;
    notify_register_dispatch("org.finch.appearance", &token, dispatch_get_main_queue(), ^(int t) { [me refresh]; });
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(refresh)
                                                           name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
}

/* The themes there are: Finch's and the user's (docs/design/FIELDWORK.md, "Themes"), and Classic, which is none. */
static NSArray<NSString *> *
styles(void)
{
    NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSetWithObject:@"Fieldwork"];
    NSString *own = [[NSBundle bundleForClass:NSColor.class].resourcePath stringByAppendingPathComponent:@"Themes"];
    for (NSString *folder in @[ own ?: @"", [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Themes"] ])
        for (NSString *file in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
            if ([file.pathExtension isEqualToString:@"plist"])
                [names addObject:file.stringByDeletingPathExtension];
    [names addObject:@"Classic"];
    return names.array;
}

static const CFStringRef kStyle = CFSTR("FinchTheme");

- (void)refresh
{
    _look.selectedSegment = SLSGetAppearanceThemeLegacy();
    CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    id now = CFBridgingRelease(CFPreferencesCopyValue(kStyle, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    [_style removeAllItems];
    [_style addItemsWithTitles:styles()];
    NSInteger is = 0; /* (Fieldwork, also when nothing is chosen) */
    for (NSMenuItem *i in _style.itemArray)
        if ([now isKindOfClass:NSString.class] && [i.title caseInsensitiveCompare:now] == NSOrderedSame)
            is = [_style indexOfItem:i];
    [_style selectItemAtIndex:is];
    _motion.state = AXInterfaceGetReduceMotionEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
}

- (void)setLook:(id)sender { SLSSetAppearanceThemeLegacy(_look.selectedSegment == 1); }

- (void)setStyle:(id)sender
{
    NSString *name = _style.titleOfSelectedItem;
    CFPreferencesSetValue(kStyle, [name isEqualToString:@"Fieldwork"] ? NULL : (__bridge CFStringRef)name, kCFPreferencesAnyApplication,
                          kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    if (!CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
        NSBeep();
    [self refresh];
}

- (void)setMotion:(id)sender { AXInterfaceSetReduceMotionEnabled(_motion.state == NSControlStateValueOn); }

@end
