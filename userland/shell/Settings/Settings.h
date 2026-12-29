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
 *   Network.m     services, addresses, names                  (System.m)
 *   Accounts.m    the people who use the computer             (System.m)
 *   System.m      what belongs to the computer: configd's settings, accounts, and tools run as its administrator
 *                 (settings-test has its own in place of it)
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
NSTextField *field(NSString *says, id delegate);

#pragma mark System.m

/* A network service, as it's set and as it is. */
@interface Service : NSObject
@property (copy) NSString *name;
@property BOOL on;
@property (copy) NSString *method;                /* configd's: DHCP, Manual, or another */
@property (copy) NSString *address, *mask, *router; /* those set by hand; otherwise those the network gave */
@property (copy) NSArray<NSString *> *servers, *domains;       /* set by hand */
@property (copy) NSArray<NSString *> *givenServers, *givenDomains;
@property BOOL connected;
@end

NSArray<Service *> *network_services(void);       /* in the order they are used */
NSString *computer_name(void);
void watch_network(void (^changed)(void));        /* on the main thread */

/* Runs a tool of the system's as an administrator, once for each list of arguments, and asks for the password when
   it has to. Afterwards, on the main thread: nil, or what went wrong (empty when the question was cancelled). */
void as_administrator(NSString *tool, NSArray<NSArray<NSString *> *> *runs, NSData *input, void (^done)(NSString *wrong));

@interface Person : NSObject
@property (copy) NSString *name, *full;
@property BOOL administrator, me;
@end

NSArray<Person *> *people(void);
/* What was asked for wasn't done: `wrong` says why. Or it was, but not all that belongs to it: `but` says what. */
typedef void (^Answer)(NSString *wrong, NSString *but);
/* One's own, with one's password. */
void change_full_name(NSString *full, NSString *password, Answer done);
void change_password(NSString *old, NSString *password, Answer done);
void add_person(Person *p, NSString *password, Answer done);

#pragma mark Panes

@interface Pane : NSObject
@property (readonly) NSString *key, *name, *symbol;
@property (readonly) Form *form;                  /* made when it's first shown */
@property (readonly) NSView *foot;                /* what stays in sight below it, if anything does */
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
@interface NetworkPane : Pane
@end
@interface AccountsPane : Pane
@end
