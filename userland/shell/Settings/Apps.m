/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Which app opens what, as Launch Services has it for the user. */
#import "Settings.h"

@implementation AppsPane {
    NSMutableArray<NSPopUpButton *> *_choices;
}

- (NSString *)key { return @"apps"; }
- (NSString *)name { return @"Default Apps"; }
- (NSString *)symbol { return @"square.grid.2x2"; }

/* What people think of as one kind: its links' schemes and its files' types, the one it's known by first. */
static NSArray<NSArray *> *
kinds(void)
{
    return @[ @[ @"Web pages", @[ @"http", @"https" ], @[ @"public.html", @"public.xhtml" ] ],
              @[ @"Mail", @[ @"mailto" ], @[] ],
              @[ @"Text", @[], @[ @"public.plain-text", @"public.utf8-plain-text" ] ],
              @[ @"PDF", @[], @[ @"com.adobe.pdf" ] ],
              @[ @"Pictures", @[], @[ @"public.png", @"public.jpeg", @"public.tiff", @"com.compuserve.gif", @"public.heic", @"org.webmproject.webp" ] ],
              @[ @"Music", @[], @[ @"public.mp3", @"public.mpeg-4-audio", @"com.apple.m4a-audio", @"public.aiff-audio", @"com.microsoft.waveform-audio", @"org.xiph.flac" ] ],
              @[ @"Films", @[], @[ @"public.mpeg-4", @"com.apple.quicktime-movie", @"com.apple.m4v-video" ] ] ];
}

static NSString *
opener(NSString *what, BOOL link)
{
    return CFBridgingRelease(link ? LSCopyDefaultHandlerForURLScheme((__bridge CFStringRef)what)
                                  : LSCopyDefaultRoleHandlerForContentType((__bridge CFStringRef)what, kLSRolesAll));
}

static NSArray<NSString *> *
openers(NSString *what, BOOL link)
{
    return CFBridgingRelease(link ? LSCopyAllHandlersForURLScheme((__bridge CFStringRef)what)
                                  : LSCopyAllRoleHandlersForContentType((__bridge CFStringRef)what, kLSRolesAll)) ?: @[];
}

static BOOL
has(NSArray<NSString *> *ids, NSString *identifier)
{
    for (NSString *i in ids)
        if ([i caseInsensitiveCompare:identifier] == NSOrderedSame)
            return YES;
    return NO;
}

- (void)fill:(Form *)f
{
    _choices = [NSMutableArray array];
    [f heading:@"What opens"];
    for (NSArray *k in kinds()) {
        NSPopUpButton *p = popup(k[0], self, @selector(choose:));
        [_choices addObject:p];
        [f row:k[0] control:p wide:NO];
    }
    [f note:@"For one file or for a kind that isn’t here, choose the app in Files, with Get Info."];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:NSApplicationDidBecomeActiveNotification object:nil];
}

- (void)refresh
{
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    for (NSUInteger i = 0; i < _choices.count; i++) {
        NSArray *k = kinds()[i];
        NSPopUpButton *p = _choices[i];
        BOOL link = [k[1] count] > 0;
        NSString *first = link ? k[1][0] : k[2][0], *now = opener(first, link);
        NSMutableArray<NSURL *> *apps = [NSMutableArray array];
        for (NSString *identifier in openers(first, link)) {
            NSURL *u = [ws URLForApplicationWithBundleIdentifier:identifier];
            if (u)
                [apps addObject:u];
        }
        [apps sortUsingComparator:^(NSURL *a, NSURL *b) { return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent]; }];
        [p removeAllItems];
        for (NSURL *u in apps) {
            NSString *identifier = [NSBundle bundleWithURL:u].bundleIdentifier;
            NSMenuItem *m = [p.menu addItemWithTitle:[NSFileManager.defaultManager displayNameAtPath:u.path].stringByDeletingPathExtension action:nil keyEquivalent:@""];
            m.representedObject = identifier;
            m.image = [ws iconForFile:u.path];
            m.image.size = NSMakeSize(16, 16);
            if (now && [identifier caseInsensitiveCompare:now] == NSOrderedSame)
                [p selectItem:m];
        }
        p.enabled = apps.count > 0;
        if (!apps.count)
            [p addItemWithTitle:@"No app opens these"];
    }
}

/* All of the kind that the app can open; the rest stays with what has it. */
- (void)choose:(NSPopUpButton *)p
{
    NSArray *k = kinds()[[_choices indexOfObject:p]];
    NSString *app = p.selectedItem.representedObject;
    BOOL failed = !app;
    for (NSString *scheme in k[1])
        if (app && has(openers(scheme, YES), app))
            failed |= LSSetDefaultHandlerForURLScheme((__bridge CFStringRef)scheme, (__bridge CFStringRef)app) != noErr;
    for (NSString *type in k[2])
        if (app && has(openers(type, NO), app))
            failed |= LSSetDefaultRoleHandlerForContentType((__bridge CFStringRef)type, kLSRolesAll, (__bridge CFStringRef)app) != noErr;
    if (failed)
        NSBeep();
    [self refresh];
}

@end
