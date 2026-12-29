/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Settings (docs/design/FIELDWORK.md, "Settings"): what its parts share.
 *
 *   main.m        the app: its window, its menus, and the links that open a pane
 *   Parts.m       the list of panes, and the form a pane is laid out in
 *   Appearance.m  Day and Night, the style, and motion       (SkyLight, AppKit, HIServices)
 *   Keyboard.m    layouts                                     (Text Input Sources, the window server)
 *   Sound.m       devices, volume                             (the audio server)
 *   Apps.m        which app opens what                        (Launch Services)
 *
 * A pane keeps nothing: it shows what the service that owns a setting says, asks that service for a change, and
 * hears of changes made elsewhere.
 */
#import <Cocoa/Cocoa.h>

#pragma mark Parts.m

/* A column of rows, a name and its control each. */
@interface Form : NSView
- (void)heading:(NSString *)text;
/* The control's own size, or the form's width with `wide`. */
- (void)row:(NSString *)name control:(NSView *)control wide:(BOOL)wide;
- (NSTextField *)note:(NSString *)text;          /* below the control before it */
- (void)settle;                                   /* when all rows are there; again if a note has changed */
@end

@interface PaneTable : NSTableView
@end

/* Around a list: the ring that says it has the keyboard. */
@interface ListFrame : NSView
- (instancetype)initWithFrame:(NSRect)frame list:(NSTableView *)list back:(NSColor *)back border:(BOOL)border;
@end

NSFont *technical_font(CGFloat size);
NSPopUpButton *popup(NSString *says, id target, SEL action);

#pragma mark Panes

@interface Pane : NSObject
@property (readonly) NSString *key, *name, *symbol;
@property (readonly) Form *form;                  /* made when it's first shown */
- (void)fill:(Form *)form;
- (void)refresh;                                  /* what the system says now */
@end

@interface AppearancePane : Pane
@end
@interface KeyboardPane : Pane
@end
@interface SoundPane : Pane
@end
@interface AppsPane : Pane
@end
