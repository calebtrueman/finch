/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Pop-up buttons whose items come through their menu, as many apps add them (diff Apple's run and Finch's). */
#import <AppKit/AppKit.h>

static NSPopUpButton *p;

@interface Target : NSObject
@end
@implementation Target
- (void)hit:(id)sender { printf("  the button's action, selected %d\n", (int)[sender indexOfSelectedItem]); }
- (void)own:(NSMenuItem *)item { printf("  the item's own action, selected %d\n", (int)p.indexOfSelectedItem); }
@end

static void
show(const char *when)
{
    printf("%s: selected %d, title '%s'\n", when, (int)p.indexOfSelectedItem, p.title.UTF8String);
    for (NSMenuItem *i in p.itemArray)
        printf("  '%s' %s to %s, state %d\n", i.title.UTF8String, i.action ? sel_getName(i.action) : "nothing",
               !i.target ? "nil" : i.target == p.cell ? "the cell" : "another", (int)i.state);
}

static NSMenuItem *
item(NSString *title, SEL action)
{
    return [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
}

int
main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        Target *t = [Target new];
        for (int down = 0; down < 2; down++) {
            printf("-- %s\n", down ? "pull-down" : "pop-up");
            p = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 100, 26) pullsDown:down];
            p.target = t;
            p.action = @selector(hit:);
            [p.menu addItem:item(@"a", nil)];
            show("the first, straight in the menu");
            [p addItemWithTitle:@"b"];
            [p.menu addItemWithTitle:@"c" action:nil keyEquivalent:@""];
            [p.menu addItemWithTitle:@"own" action:@selector(own:) keyEquivalent:@""].target = t;
            NSMenuItem *aimed = item(@"aimed", nil);
            aimed.target = t;
            [p.menu addItem:aimed];
            NSMenuItem *sub = item(@"sub", nil);
            sub.submenu = [NSMenu new];
            [p.menu addItem:sub];
            show("more");
            for (int i = 0; i < 5; i++) {
                printf("choosing %d\n", i);
                [p.menu performActionForItemAtIndex:i];
            }
            show("all chosen");
            [p.menu removeItem:aimed];
            show("the selected one is taken out of the menu");
            [p.menu removeAllItems];
            show("all are");
            [p.menu addItem:item(@"again", nil)];
            show("another is put in");
            NSMenu *m = [NSMenu new];
            [m addItem:item(@"x", nil)];
            [m addItem:item(@"y", nil)];
            p.menu = m;
            show("another menu");
            [m performActionForItemAtIndex:1];
            show("its second chosen");
        }
    }
    return 0;
}
