/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Where the keyboard goes: which views Tab stops at, what a window focuses when it first shows, and what a field says
   as its editing ends by each key; compared with Apple's. */
#import <AppKit/AppKit.h>
#include <dlfcn.h>

static void key_views(void) {
    printf("full %d\n", NSApp.isFullKeyboardAccessEnabled);
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(300, 300, 300, 200)
                                              styleMask:NSWindowStyleMaskTitled
                                                backing:2
                                                  defer:NO];
    for (NSString *n in @[
             @"NSView",
             @"NSControl",
             @"NSButton",
             @"NSTextField",
             @"NSSecureTextField",
             @"NSSearchField",
             @"NSTokenField",
             @"NSComboBox",
             @"NSPopUpButton",
             @"NSSlider",
             @"NSStepper",
             @"NSSegmentedControl",
             @"NSDatePicker",
             @"NSColorWell",
             @"NSImageView",
             @"NSTableView",
             @"NSOutlineView",
             @"NSCollectionView",
             @"NSBrowser",
             @"NSTextView",
             @"NSText",
             @"NSMatrix",
             @"NSPathControl",
             @"NSLevelIndicator",
             @"NSTabView",
             @"NSScrollView",
             @"NSSplitView",
             @"NSRuleEditor",
             @"NSPredicateEditor",
             @"NSBox",
             @"NSProgressIndicator",
             @"NSSwitch",
             @"NSClipView",
             @"NSScroller",
             @"NSForm",
             @"NSComboButton",
             @"NSStackView",
             @"NSGridView",
             @"NSVisualEffectView"
         ]) {
        NSView *v = [[NSClassFromString(n) alloc] initWithFrame:NSMakeRect(0, 0, 100, 40)];
        BOOL a0 = v.canBecomeKeyView;
        [w.contentView addSubview:v];
        printf("%s accepts %d key %d loose %d", n.UTF8String, v.acceptsFirstResponder, v.canBecomeKeyView, a0);
        if ([v isKindOfClass:[NSControl class]]) {
            ((NSControl *)v).enabled = NO;
            printf(" disabled %d %d", v.acceptsFirstResponder, v.canBecomeKeyView);
            ((NSControl *)v).refusesFirstResponder = YES;
            ((NSControl *)v).enabled = YES;
            printf(" refuses %d %d", v.acceptsFirstResponder, v.canBecomeKeyView);
            ((NSControl *)v).refusesFirstResponder = NO;
        }
        if ([v isKindOfClass:[NSTextField class]]) {
            ((NSTextField *)v).editable = NO;
            printf(" uneditable %d %d", v.acceptsFirstResponder, v.canBecomeKeyView);
            ((NSTextField *)v).selectable = NO;
            printf(" unselectable %d %d", v.acceptsFirstResponder, v.canBecomeKeyView);
        }
        v.hidden = YES;
        printf(" hidden %d %d\n", v.acceptsFirstResponder, v.canBecomeKeyView);
        [v removeFromSuperview];
    }
    NSTableView *t = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 9, 9)];
    [w.contentView addSubview:t];
    [t addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"x"]];
    printf("column, no rows %d\n", t.canBecomeKeyView);
}

@interface V : NSView
@end
@implementation V
- (BOOL)acceptsFirstResponder {
    return YES;
}
@end
@interface T : NSTableView <NSTableViewDataSource>
@end
@implementation T
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {
    return 3;
}
@end

static void first_focus(void) {

    NSArray *names = @[
        @"custom",
        @"custom+field",
        @"table",
        @"table+field",
        @"slider",
        @"popup",
        @"checkbox+field",
        @"selectable label",
        @"label+field",
        @"disabled field+field",
        @"uneditable tv",
        @"textview+field above",
        @"search",
        @"combo",
        @"hidden field+field",
        @"nested field",
        @"two row",
        @"datepicker",
        @"initial set",
        @"initial set to button",
        @"secure",
        @"tokens",
        @"stepper",
        @"outline",
        @"segmented",
        @"already first",
        @"chain",
        @"field in tab",
        @"noncontent size0"
    ];
    for (NSUInteger k = 0; k < names.count; k++) {
        NSString *n = names[k];
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(300, 300, 300, 200)
                                                  styleMask:NSWindowStyleMaskTitled
                                                    backing:2
                                                      defer:NO];
        w.alphaValue = .01;
        w.releasedWhenClosed = NO;
        NSView *c = w.contentView;
        NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 20, 100, 24)];
        f.identifier = @"field";
        NSTextField *g = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 100, 100, 24)];
        g.identifier = @"field2";
        void (^add)(NSView *, NSString *) = ^(NSView *v, NSString *i) {
          v.identifier = i;
          [c addSubview:v];
        };
        NSRect r = NSMakeRect(20, 100, 120, 40);
        if ([n isEqual:@"custom"] || [n isEqual:@"custom+field"])
            add([[V alloc] initWithFrame:r], @"custom");
        if ([n hasPrefix:@"table"]) {
            T *t = [[T alloc] initWithFrame:r];
            [t addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"a"]];
            t.dataSource = t;
            add(t, @"table");
        }
        if ([n isEqual:@"outline"]) {
            NSScrollView *s = [[NSScrollView alloc] initWithFrame:r];
            NSOutlineView *o = [[NSOutlineView alloc] initWithFrame:r];
            o.identifier = @"outline";
            s.documentView = o;
            add(s, @"scroll");
        }
        if ([n isEqual:@"slider"])
            add([[NSSlider alloc] initWithFrame:r], @"slider");
        if ([n isEqual:@"popup"])
            add([[NSPopUpButton alloc] initWithFrame:r], @"popup");
        if ([n isEqual:@"stepper"])
            add([[NSStepper alloc] initWithFrame:r], @"stepper");
        if ([n isEqual:@"segmented"])
            add([[NSSegmentedControl alloc] initWithFrame:r], @"segmented");
        if ([n isEqual:@"checkbox+field"])
            add([NSButton checkboxWithTitle:@"x" target:nil action:nil], @"check");
        if ([n isEqual:@"selectable label"]) {
            NSTextField *l = [NSTextField labelWithString:@"hello"];
            l.selectable = YES;
            add(l, @"label");
        }
        if ([n isEqual:@"label+field"])
            add([NSTextField labelWithString:@"hello"], @"label");
        if ([n isEqual:@"disabled field+field"]) {
            g.enabled = NO;
            add(g, @"disabled");
        }
        if ([n isEqual:@"hidden field+field"]) {
            g.hidden = YES;
            add(g, @"hidden");
        }
        if ([n isEqual:@"uneditable tv"] || [n hasPrefix:@"textview"]) {
            NSTextView *t = [[NSTextView alloc] initWithFrame:r];
            t.editable = [n hasPrefix:@"textview"];
            add(t, @"tv");
        }
        if ([n isEqual:@"search"])
            add([[NSSearchField alloc] initWithFrame:r], @"search");
        if ([n isEqual:@"combo"])
            add([[NSComboBox alloc] initWithFrame:r], @"combo");
        if ([n isEqual:@"datepicker"])
            add([[NSDatePicker alloc] initWithFrame:r], @"date");
        if ([n isEqual:@"secure"])
            add([[NSSecureTextField alloc] initWithFrame:r], @"secure");
        if ([n isEqual:@"tokens"])
            add([[NSTokenField alloc] initWithFrame:r], @"tokens");
        if ([n isEqual:@"nested field"]) {
            NSView *x = [[NSView alloc] initWithFrame:r];
            [x addSubview:g];
            g.frame = NSMakeRect(0, 0, 80, 24);
            add(x, @"box");
            add(f, @"field");
        }
        if ([n isEqual:@"two row"]) {
            g.frame = NSMakeRect(150, 20, 80, 24);
            add(g, @"right");
            add(f, @"left");
        }
        if ([n hasPrefix:@"initial set"]) {
            add(f, @"field");
            add(g, @"field2");
            NSButton *b = [NSButton buttonWithTitle:@"b" target:nil action:nil];
            add(b, @"button");
            w.initialFirstResponder = [n hasSuffix:@"button"] ? (id)b : (id)f;
        }
        if ([n isEqual:@"already first"]) {
            V *v = [[V alloc] initWithFrame:r];
            add(v, @"custom");
            add(f, @"field");
            [w makeFirstResponder:v];
        }
        if ([n isEqual:@"chain"]) {
            add(f, @"field");
            add(g, @"field2");
            c.nextKeyView = f;
        }
        if ([n isEqual:@"field in tab"]) {
            NSTabView *t = [[NSTabView alloc] initWithFrame:c.bounds];
            NSTabViewItem *i = [[NSTabViewItem alloc] initWithIdentifier:@"1"];
            i.label = @"One";
            [i.view addSubview:g];
            [t addTabViewItem:i];
            add(t, @"tab");
        }
        if ([n hasSuffix:@"+field"] || [n hasSuffix:@"above"])
            add(f, @"field");
        [w makeKeyAndOrderFront:nil];
        id q = w.firstResponder;
        if ([q isKindOfClass:[NSText class]] && [q isFieldEditor])
            q = [q delegate];
        NSView *i = w.initialFirstResponder;
        printf("%s: %s %s initial %s next %s\n", n.UTF8String, NSStringFromClass([q class]).UTF8String,
               [q respondsToSelector:@selector(identifier)] ? [(NSString *)[q identifier] UTF8String] : "-",
               i.identifier.UTF8String ?: NSStringFromClass([i class]).UTF8String, ((NSView *)f.nextValidKeyView).identifier.UTF8String);
        [w orderOut:nil];
    }
}

@interface D : NSObject <NSTextFieldDelegate>
@end
@implementation D
- (void)controlTextDidBeginEditing:(NSNotification *)n {
    printf("  begin\n");
}
- (void)controlTextDidEndEditing:(NSNotification *)n {
    printf("  end movement %s\n", [[n.userInfo[@"NSTextMovement"] description] UTF8String]);
}
- (BOOL)control:(NSControl *)c textShouldEndEditing:(NSText *)t {
    printf("  should end\n");
    return YES;
}
- (BOOL)control:(NSControl *)c textShouldBeginEditing:(NSText *)t {
    printf("  should begin\n");
    return YES;
}
- (void)act:(id)s {
    printf("  action\n");
}
@end

static void editing_ends(void) {
    D *d = [D new];
    for (int k = 0; k < 2; k++) {
        printf("sends on end %d\n", k);
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(300, 300, 300, 200)
                                                  styleMask:NSWindowStyleMaskTitled
                                                    backing:2
                                                      defer:NO];
        w.alphaValue = .01;
        w.releasedWhenClosed = NO;
        NSTextField *a = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 20, 100, 24)];
        [w.contentView addSubview:a];
        a.delegate = d;
        a.target = d;
        a.action = @selector(act:);
        [a.cell setSendsActionOnEndEditing:k];
        SEL cmds[] = { @selector(insertNewline:), @selector(insertTab:), @selector(insertBacktab:), @selector(cancelOperation:) };
        for (int c = 0; c < 5; c++)
            for (int t = 0; t < 2; t++) {
                printf("cmd %s typed %d\n", c < 4 ? sel_getName(cmds[c]) : "resign", t);
                [w makeFirstResponder:a];
                NSTextView *e = (NSTextView *)a.currentEditor;
                if (t)
                    [e insertText:@"x" replacementRange:NSMakeRange(NSNotFound, 0)];
                if (c < 4)
                    [e doCommandBySelector:cmds[c]];
                else
                    [w makeFirstResponder:nil];
                NSText *n = a.currentEditor;
                printf("  editor %d sel %s first %d\n", n != nil, NSStringFromRange(n.selectedRange).UTF8String, w.firstResponder == (id)w);
                [w makeFirstResponder:nil];
            }
    }
}

/* Keys whose characters AppKit gives other than the layout. */
static void
key_characters(void)
{
    printf("-- keys\n");
    for (int i = 0; i < 4; i++)
        for (int m = 0; m < 4; m++) {
            CGEventRef e = CGEventCreateKeyboardEvent(NULL, (CGKeyCode)(int[]){48, 51, 36, 53}[i], true);
            CGEventSetFlags(e, (m & 1 ? kCGEventFlagMaskShift : 0) | (m & 2 ? kCGEventFlagMaskCommand : 0));
            NSEvent *n = [NSEvent eventWithCGEvent:e];
            printf("  %d with%s%s: %x %x\n", n.keyCode, m & 1 ? " Shift" : "", m & 2 ? " Command" : "", [n.characters characterAtIndex:0],
                   [n.charactersIgnoringModifiers characterAtIndex:0]);
            CFRelease(e);
        }
}

@interface Canceller : NSObject
@end
@implementation Canceller
- (void)no:(id)sender { printf("  the button\n"); }
- (void)cancelOperation:(id)sender { printf("  the delegate\n"); }
@end

/* Escape in a field is the button's whose key it is. */
static void
escape(void)
{
    printf("-- Escape in a field; NSWindow has cancelOperation: %d\n", [NSWindow instancesRespondToSelector:@selector(cancelOperation:)]);
    Canceller *c = [Canceller new];
    for (int i = 0; i < 4; i++) {
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 300, 200) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO;
        w.alphaValue = 0;
        [w orderFront:nil];
        NSTextField *f = i & 1 ? [NSSecureTextField new] : [NSTextField new];
        f.frame = NSMakeRect(10, 10, 100, 24);
        [w.contentView addSubview:f];
        if (i < 2) {
            NSButton *b = [NSButton buttonWithTitle:@"Cancel" target:c action:@selector(no:)];
            b.keyEquivalent = @"\e";
            [w.contentView addSubview:b];
        } else
            w.delegate = (id)c;
        [w makeFirstResponder:f];
        [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil
                                    characters:@"\e" charactersIgnoringModifiers:@"\e" isARepeat:NO keyCode:53]];
        [w orderOut:nil];
        printf("  %d done\n", i);
    }
}

int main(void) {
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge const void *)[NSView class], &info);
        printf("%s\n", info.dli_fname);
        [NSApplication sharedApplication];
        key_views();
        first_focus();
        editing_ends();
        key_characters();
        escape();
    }
    return 0;
}
