/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* One line asked for in a sheet, completed with Tab: the way to a folder, and an item's tags. */
#import "Files.h"
#include <sys/stat.h>

@interface LineSheet : NSWindowController <NSTextFieldDelegate>
@end

@implementation LineSheet {
    NSTextField *_field, *_hint;
    NSString *(^_complete)(NSString *, NSArray<NSString *> **);
    NSString *(^_done)(NSString *);
}

/* `complete` gives a text as far as it can only go on in one way, and the names it could go on to;
   `done` nil, or what is wrong with it. */
- (instancetype)initWithTitle:(NSString *)title button:(NSString *)button text:(NSString *)text hint:(NSString *)hint
                     complete:(NSString * (^)(NSString *, NSArray<NSString *> **))complete done:(NSString * (^)(NSString *))done
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 440, 132) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:w]))
        return nil;
    w.releasedWhenClosed = NO;
    _complete = [complete copy];
    _done = [done copy];
    NSTextField *what = [NSTextField labelWithString:title];
    what.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    what.frame = NSMakeRect(20, 98, 400, 18);
    _field = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 68, 400, 24)];
    _field.stringValue = text;
    _field.delegate = self;
    _field.usesSingleLineMode = YES;
    [_field setAccessibilityLabel:title];
    _hint = plain_label(hint);
    _hint.font = technical_font(10);
    _hint.textColor = NSColor.secondaryLabelColor;
    _hint.frame = NSMakeRect(20, 47, 400, 15);
    NSButton *go = [NSButton buttonWithTitle:button target:self action:@selector(go:)];
    go.keyEquivalent = @"\r";
    go.frame = NSMakeRect(332, 10, 92, 28);
    NSButton *no = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    no.keyEquivalent = @"\033";
    no.frame = NSMakeRect(236, 10, 92, 28);
    for (NSView *v in @[ what, _field, _hint, no, go ])
        [w.contentView addSubview:v];
    w.initialFirstResponder = _field;
    return self;
}

- (void)showOn:(NSWindow *)parent
{
    [parent beginSheet:self.window completionHandler:^(NSModalResponse r) { [self.window orderOut:nil]; }]; /* (which keeps this until then) */
    [self.window makeFirstResponder:_field];
    _field.currentEditor.selectedRange = NSMakeRange(_field.stringValue.length, 0);
}

- (void)end { [self.window.sheetParent endSheet:self.window]; }
- (void)cancel:(id)sender { [self end]; }

- (void)go:(id)sender
{
    NSString *wrong = _done(_field.stringValue);
    if (!wrong) {
        [self end];
        return;
    }
    NSBeep();
    _hint.stringValue = wrong;
    _hint.textColor = NSColor.systemRedColor;
    [self.window makeFirstResponder:_field];
    _field.currentEditor.selectedRange = NSMakeRange(_field.stringValue.length, 0);
}

- (void)controlTextDidChange:(NSNotification *)n
{
    NSArray<NSString *> *names = @[];
    _complete(_field.stringValue, &names);
    _hint.textColor = NSColor.secondaryLabelColor;
    _hint.stringValue = [names componentsJoinedByString:@"   "];
}

- (BOOL)control:(NSControl *)c textView:(NSTextView *)t doCommandBySelector:(SEL)command
{
    if (command != @selector(insertTab:))
        return NO;
    NSString *more = _complete(_field.stringValue, NULL);
    if (more.length <= _field.stringValue.length)
        return NO; /* (nothing to add: on to the buttons) */
    [t insertText:more replacementRange:NSMakeRange(0, t.string.length)];
    return YES;
}

@end

/* As far as all names that begin with `part` go the same way, or `part`. */
static NSString *
common(NSArray<NSString *> *names, NSString *part)
{
    NSString *all = names.firstObject;
    for (NSString *n in names)
        all = [all commonPrefixWithString:n options:NSCaseInsensitiveSearch];
    return all.length > part.length || (names.count == 1 && all) ? all : part;
}

static NSArray<NSString *> *
beginning(NSArray<NSString *> *names, NSString *part)
{
    return [[names filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *n, NSDictionary *d) {
                       return !part.length || [n rangeOfString:part options:NSCaseInsensitiveSearch | NSAnchoredSearch].length > 0;
                   }]] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

#pragma mark - Go to Folder

NSURL *
place_named(NSString *text, NSURL *from)
{
    NSString *s = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([s hasPrefix:@"file:"])
        s = [NSURL URLWithString:s].path ?: s;
    s = s.stringByExpandingTildeInPath;
    if (!s.length)
        return nil;
    if (!s.absolutePath)
        s = [from.path stringByAppendingPathComponent:s];
    return [NSURL fileURLWithPath:s.stringByStandardizingPath];
}

/* The folders a path could go on to. */
static NSString *
complete_path(NSString *text, NSURL *from, NSArray<NSString *> **names)
{
    NSRange slash = [text rangeOfString:@"/" options:NSBackwardsSearch];
    NSString *before = slash.length ? [text substringToIndex:NSMaxRange(slash)] : @"", *part = [text substringFromIndex:before.length];
    NSURL *in = before.length ? place_named(before, from) : from;
    if (!text.length || [part hasPrefix:@"~"] || !in)
        return text;
    NSMutableArray *folders = [NSMutableArray array];
    for (NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:in includingPropertiesForKeys:nil
                                                                    options:[part hasPrefix:@"."] ? 0 : NSDirectoryEnumerationSkipsHiddenFiles error:NULL]) {
        struct stat st;
        if (stat(u.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode))
            [folders addObject:u.lastPathComponent];
    }
    NSArray *found = beginning(folders, part);
    if (names)
        *names = found.count > 12 ? [found subarrayWithRange:NSMakeRange(0, 12)] : found;
    NSString *more = common(found, part);
    return [NSString stringWithFormat:@"%@%@%@", before, more, found.count == 1 ? @"/" : @""];
}

void
ask_for_folder(NSWindow *window, NSURL *from, void (^go)(NSURL *place))
{
    LineSheet *s = [[LineSheet alloc] initWithTitle:@"Go to Folder" button:@"Go" text:@"" hint:@"A PATH, FROM / OR ~ OR THIS FOLDER. TAB COMPLETES IT."
        complete:^NSString *(NSString *text, NSArray<NSString *> **names) { return complete_path(text, from, names); }
        done:^NSString *(NSString *text) {
            NSURL *u = place_named(text, from);
            if (!u || ![NSFileManager.defaultManager fileExistsAtPath:u.path])
                return u ? @"NOTHING IS THERE." : @"A PATH IS NEEDED.";
            dispatch_async(dispatch_get_main_queue(), ^{ go(u); });
            return nil;
        }];
    [s showOn:window];
}

#pragma mark - Tags

NSArray<NSString *> *
tags_in(NSString *text)
{
    NSMutableArray *tags = [NSMutableArray array];
    for (NSString *t in [text componentsSeparatedByString:@","]) {
        NSString *s = [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (s.length && !has_tag(tags, s))
            [tags addObject:s];
    }
    return tags;
}

void
ask_for_tags(NSWindow *window, NSArray<NSString *> *now, void (^done)(NSArray<NSString *> *tags))
{
    NSString *text = [now componentsJoinedByString:@", "];
    LineSheet *s = [[LineSheet alloc] initWithTitle:@"Tags" button:@"Set" text:text hint:@"NAMES WITH COMMAS BETWEEN THEM. TAB COMPLETES ONE."
        complete:^NSString *(NSString *t, NSArray<NSString *> **names) {
            NSRange comma = [t rangeOfString:@"," options:NSBackwardsSearch];
            NSString *part = [comma.length ? [t substringFromIndex:NSMaxRange(comma)] : t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            NSArray *found = part.length ? beginning(known_tags(), part) : @[];
            if (names)
                *names = found;
            return [[t substringToIndex:t.length - part.length] stringByAppendingString:found.count ? common(found, part) : part];
        }
        done:^NSString *(NSString *t) {
            done(tags_in(t));
            return nil;
        }];
    [s showOn:window];
}
