/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Files, the file manager (docs/design/FIELDWORK.md, "Files"): what its parts share.
 *
 *   main.m    the app: menus, opening and revealing for other apps
 *   Item.m    a file as it's shown, and what a folder holds
 *   Work.m    copying, moving, the Trash, and undoing them
 *   Browser.m a window on a folder
 *   Parts.m   the window's parts: lists that take keys, the path, the line for work
 *   Info.m    Get Info
 *   Ask.m     Go to Folder, and typing tags
 *   Desktop.m the window of what is on the desktop, and where it stands
 */
#import <Cocoa/Cocoa.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#pragma mark Item.m

@interface FileItem : NSObject
@property (readonly) NSURL *url;
@property (readonly) NSString *name;      /* as shown */
@property (readonly) NSString *kind;
@property (readonly) BOOL folder;         /* one that is gone into, so not a package */
@property (readonly) BOOL app;
@property (readonly) long long size;      /* -1: a folder's or package's, which isn't counted */
@property (readonly) NSDate *modified;
@property (readonly) NSString *where;     /* the folder it's in */
@property BOOL inText;                    /* a search found it by its text, not its name */
@property (readonly) NSImage *icon;
@property (readonly) NSArray<NSString *> *tags;
+ (instancetype)itemWithURL:(NSURL *)url;
@end

/* A name on the disk as people see it, and back (a slash is kept as a colon). */
NSString *shown_name(NSURL *url);
NSString *real_path(NSURL *url);
NSString *disk_name(NSString *shown);
NSString *shown_size(long long bytes);
NSString *shown_date(NSDate *date);

/* What a folder holds; hidden files too if asked. */
NSArray<FileItem *> *items_in(NSURL *folder, BOOL hidden, NSError **error);
/* Files below a folder whose names have a text in them, or that have it as a tag, and then those with it in their own
   text, some at a time, until `more` says no. (It's also asked with none, to know whether to go on.) */
void search_in(NSURL *folder, NSString *text, BOOL hidden, BOOL (^more)(NSArray<FileItem *> *found, BOOL done));
/* A folder's files counted: called some of the way too, until it says no. */
void count_in(NSURL *folder, BOOL (^counted)(long long bytes, long files, BOOL done));

/* Tags are names on an item, as macOS keeps them; seven have a colour. */
NSArray<NSString *> *tags_of(NSURL *url);
BOOL set_tags(NSURL *url, NSArray<NSString *> *tags, NSError **error);
BOOL has_tag(NSArray<NSString *> *tags, NSString *tag);
NSArray<NSString *> *known_tags(void);                   /* the seven, and others that have been given */
NSArray<NSString *> *given_tags(void);                   /* those among the places */
void forget_tag(NSString *tag);                          /* it isn't among them until it's given again */
NSImage *tag_dots(NSArray<NSString *> *tags);           /* a dot for each, three at most; nil without any */

extern NSNotificationName const TagsChanged;             /* by another window */

NSURL *trash_folder(void);
NSArray<NSURL *> *trash_folders(void);                   /* that, and the volumes' */
NSArray<NSURL *> *trash_items(void);                     /* all that is in them */
BOOL is_in_trash(NSURL *url);
NSArray<NSURL *> *volumes(void);
BOOL is_volume(NSURL *url);
NSURL *volume_of(NSURL *url);
BOOL same_file(NSURL *a, NSURL *b);

#pragma mark Work.m

typedef NS_ENUM(NSInteger, WorkKind) { WorkCopy, WorkMove, WorkTrash };
typedef NS_ENUM(NSInteger, WorkChoice) { WorkReplace, WorkKeepBoth, WorkSkip, WorkStop };

/* Something that has been done: what is at `to` was at `from` (nil: it was made). */
@interface Change : NSObject
@property (copy) NSURL *from, *to;
@property (copy) NSArray<NSString *> *was, *is;   /* only its tags are others: these before, those now */
+ (instancetype)from:(NSURL *)from to:(NSURL *)to;
+ (instancetype)tagsOf:(NSURL *)item from:(NSArray<NSString *> *)was to:(NSArray<NSString *> *)is;
@end

@interface Work : NSObject
@property (readonly) WorkKind kind;
@property (readonly) NSArray<Change *> *done;     /* once it has finished, in the order it happened */
@property (readonly) NSArray<NSURL *> *results;   /* where the items are now */
@property (readonly) NSArray<NSError *> *errors;
@property (readonly) NSString *title;             /* "Copying notes.txt" */
@property (readonly) double fraction;             /* below 0 while that isn't known */
@property (readonly) NSString *detail;            /* "12 MB OF 40 MB" */
@property (readonly) BOOL stopped;
/* A name is taken: called on the main thread, answers by `reply`. */
@property (copy) void (^ask)(NSURL *item, NSURL *taken, void (^reply)(WorkChoice choice, BOOL forAll));
@property (copy) void (^progress)(void);          /* on the main thread, now and then */
@property (copy) void (^finished)(void);          /* on the main thread */

/* Into a folder (a copy into the folder the item is in gets a name of its own). */
+ (Work *)kind:(WorkKind)kind items:(NSArray<NSURL *> *)items to:(NSURL *)folder;
/* To exact places. */
+ (Work *)moves:(NSArray<Change *> *)moves;
- (void)start;   /* after the work begun before it */
- (void)stop;
@end

/* What copies that were cut short, with the app, have left is taken away. */
void clear_unfinished(void);

/* Renames, or gives the error; for a change that is over at once. */
Change *rename_item(NSURL *item, NSString *shownName, NSError **error);
/* A new folder with a name nothing has. */
Change *new_folder(NSURL *in, NSError **error);
/* Where an item put in the Trash was, or nil. */
NSURL *put_back_place(NSURL *item);

/* What can be undone, over all windows. */
@interface History : NSObject
+ (History *)shared;
- (void)did:(NSString *)what changes:(NSArray<Change *> *)changes;
@property (readonly) NSString *undoName, *redoName;   /* nil: nothing */
/* The work that undoes or redoes the last; the caller starts it, and calls -settle: when it's finished. */
- (Work *)undoWork;
- (Work *)redoWork;
- (void)settle:(Work *)work;
@end

#pragma mark Parts.m

/* What the lists hand on. */
@protocol FileKeys <NSObject>
- (void)openSelected:(id)sender;
- (void)renameSelected:(id)sender;
- (void)previewSelected:(id)sender;
- (NSMenu *)menuForItem:(NSInteger)index;  /* -1: beside them */
@end

@interface FileTable : NSTableView
@property (weak) id<FileKeys> keys;
@end

@interface FileGrid : NSCollectionView
@property (weak) id<FileKeys> keys;
@property (readonly) NSInteger held;    /* the item the mouse was last pressed on, or -1 */
@end

/* A name with its icon, and its tags after it. */
@interface NameCell : NSTableCellView
@property (nonatomic) NSArray<NSString *> *tags;
@end

@interface PlaceTable : NSTableView
@property (copy) NSMenu *(^menuOfRow)(NSInteger row);
@end

/* Around a list: the ring that says it has the keyboard. */
@interface FocusFrame : NSView
- (instancetype)initWithFrame:(NSRect)frame list:(NSView *)list;  /* in a scroll view it makes */
@end

@interface GridItem : NSCollectionViewItem
@property (readonly) NSTextField *nameField;
@property (nonatomic) FileItem *item;
@end

/* The way to the folder, each part a button and a place to drop things. */
@interface PathBar : NSView
@property (nonatomic, copy) NSURL *folder;
@property (copy) void (^go)(NSURL *folder);
@property (copy) NSDragOperation (^dragged)(id<NSDraggingInfo> info, NSURL *folder, BOOL dropped);
@end

@interface WorkLine : NSView
@property (strong) Work *work;
- (void)refresh;
@end

NSFont *technical_font(CGFloat size);
NSTextField *plain_label(NSString *text);

#pragma mark Browser.m

@interface Browser : NSWindowController
+ (Browser *)open:(NSURL *)folder;                        /* a new window */
+ (void)reveal:(NSArray<NSURL *> *)items;
+ (void)show:(NSURL *)folder;                             /* the window on it, or a new one */
+ (void)showDesktop;                                      /* what is on the desktop, below all windows */
@property (readonly) NSURL *folder;
- (void)go:(NSURL *)folder;
- (void)goToFolder:(id)sender;
@end

/* The tags there are, each to be given or taken by -toggleTag:. */
void fill_tag_menu(NSMenu *menu);

/* What dragging or pasting files onto a folder would do, and doing it. */
NSDragOperation drop_operation(id<NSDraggingInfo> info, NSURL *folder);

#pragma mark Desktop.m

NSWindow *desktop_window(void);

@interface DesktopLayout : NSCollectionViewLayout
@property (nonatomic, copy) NSArray<NSString *> *names;   /* of the items, in order */
- (void)move:(NSIndexSet *)items held:(NSInteger)held to:(NSPoint)point;
- (void)renamed:(NSString *)from to:(NSString *)to;
- (void)arrange;                                          /* all in order again, from the top right */
@end

#pragma mark Info.m

void show_info(NSURL *item);

#pragma mark Ask.m

/* A path as it's typed: from / or ~, or from a folder. nil: nothing */
NSURL *place_named(NSString *text, NSURL *from);
void ask_for_folder(NSWindow *window, NSURL *from, void (^go)(NSURL *place));
NSArray<NSString *> *tags_in(NSString *text);
void ask_for_tags(NSWindow *window, NSArray<NSString *> *now, void (^done)(NSArray<NSString *> *tags));
