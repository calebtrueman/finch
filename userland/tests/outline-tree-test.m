/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Outline views bound to a tree controller, cell- and view-based, through a column's
 * value or directly: the bindings and their options, what stays expanded and selected
 * as the controller inserts, removes, moves and sorts (and as the outline view sorts),
 * renamed objects, new content, unbinding. And a table view's bindings with their
 * columns' coming and going. Compared with Apple's.
 */
#import "controller-support.h"

static NSMutableDictionary *
item(NSString *name, NSArray *kids)
{
    return [@{ @"name" : name, @"kids" : [kids mutableCopy] ?: [NSMutableArray array] } mutableCopy];
}

@interface Views : NSObject <NSOutlineViewDelegate>
@end
@implementation Views
- (NSView *)outlineView:(NSOutlineView *)v viewForTableColumn:(NSTableColumn *)column item:(id)i
{
    NSTableCellView *cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 100, 17)];
    NSTextField *f = [NSTextField textFieldWithString:@""];
    cell.textField = f;
    [cell addSubview:f];
    [f bind:NSValueBinding toObject:cell withKeyPath:@"objectValue.name" options:nil];
    return cell;
}
@end

static NSTreeController *tc;
static NSOutlineView *ov;
static BOOL shows_names;

/* The rows as name/level: + expanded, > expandable, * selected; =text if it shows another. */
static void
state(NSString *label)
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSInteger r = 0; r < ov.numberOfRows; r++) {
        id i = [ov itemAtRow:r];
        NSString *name = name_of([i representedObject]), *text = name;
        if (ov.delegate)
            text = [[ov viewAtColumn:0 row:r makeIfNecessary:YES] textField].stringValue;
        else if (shows_names)
            text = [[ov preparedCellAtColumn:0 row:r] stringValue];
        [a addObject:[NSString stringWithFormat:@"%@%@/%ld%@%@", name, [text isEqual:name] ? @"" : [@"=" stringByAppendingString:text ?: @"nil"],
                                                (long)[ov levelForRow:r], [ov isItemExpanded:i] ? @"+" : [ov isExpandable:i] ? @">" : @"",
                                                [ov isRowSelected:r] ? @"*" : @""]];
    }
    out(@"%@: [%@] controller %@ sorts %@ / %@", label, [a componentsJoinedByString:@" "], paths_string(tc.selectionIndexPaths),
        [[ov.sortDescriptors valueForKey:@"key"] componentsJoinedByString:@","], [[tc.sortDescriptors valueForKey:@"key"] componentsJoinedByString:@","]);
}

static void
info(NSObject *object, NSArray *names, BOOL options)
{
    for (NSString *name in names) {
        NSDictionary *i = [object infoForBinding:name];
        out(@"  %@ -> %@", name, i[NSObservedKeyPathKey]);
        if (options)
            for (NSString *key in [[i[NSOptionsKey] allKeys] sortedArrayUsingSelector:@selector(compare:)])
                out(@"    %@ %@", key, i[NSOptionsKey][key]);
    }
}

static void
bound_outline(BOOL column, BOOL views)
{
    out(@"outline view, %@-based, %@", views ? @"view" : @"cell", column ? @"through its column" : @"bound itself");
    shows_names = column;
    tc = [NSTreeController new];
    tc.childrenKeyPath = @"kids";
    tc.objectClass = [NSMutableDictionary class];
    tc.content = [@[ item(@"b", @[ item(@"b1", @[ item(@"b11", nil) ]), item(@"b2", nil) ]), item(@"a", @[ item(@"a1", nil) ]), item(@"c", nil) ] mutableCopy];
    NSScrollView *sv = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 200, 400)];
    ov = [[NSOutlineView alloc] initWithFrame:NSMakeRect(0, 0, 200, 400)];
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"n"];
    [ov addTableColumn:c];
    ov.outlineTableColumn = c;
    ov.allowsMultipleSelection = YES;
    sv.documentView = ov;
    Views *delegate = [Views new];
    if (views)
        ov.delegate = delegate;
    NSArray *names = @[ NSContentBinding, NSSelectionIndexPathsBinding, NSSortDescriptorsBinding ];
    if (column)
        [c bind:NSValueBinding toObject:tc withKeyPath:@"arrangedObjects.name" options:nil];
    else
        for (NSString *name in names)
            [ov bind:name toObject:tc withKeyPath:name == NSContentBinding ? @"arrangedObjects" : name options:nil];
    info(ov, names, !views);
    out(@"  sort prototype %@", c.sortDescriptorPrototype);
    state(@"bound");
    [ov expandItem:[ov itemAtRow:0]];
    state(@"expanded b");
    [ov selectRowIndexes:[NSIndexSet indexSetWithIndex:1] byExtendingSelection:NO];
    state(@"selected b1");
    [ov collapseItem:[ov itemAtRow:0]];
    state(@"collapsed b");
    tc.selectionIndexPath = path(@"0.0.0");
    state(@"the controller selects 0.0.0");
    [tc insertObject:item(@"n", nil) atArrangedObjectIndexPath:path(@"0.1")];
    state(@"inserted at 0.1");
    [tc insertObject:item(@"m", nil) atArrangedObjectIndexPath:path(@"0")];
    state(@"inserted at 0");
    [tc removeObjectAtArrangedObjectIndexPath:path(@"1.0")];
    state(@"removed 1.0");
    [[tc.arrangedObjects descendantNodeAtIndexPath:path(@"0")].representedObject setValue:@"mm" forKey:@"name"];
    state(@"renamed");
    ov.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES] ];
    state(@"the outline view sorts");
    tc.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO] ];
    state(@"the controller sorts");
    tc.sortDescriptors = @[];
    /* (a view-based one of Apple's has lost its selection now) */
    [tc moveNode:[tc.arrangedObjects descendantNodeAtIndexPath:path(@"0")] toIndexPath:path(@"1.0")];
    state(@"moved into c");
    tc.selectionIndexPaths = paths(@"0 1");
    state(@"the controller selects two");
    [tc removeObjectsAtArrangedObjectIndexPaths:paths(@"0 1")];
    state(@"removed both");
    NSArray *content = tc.content;
    tc.content = nil;
    state(@"no content");
    tc.content = [content mutableCopy];
    state(@"content again");
    tc.content = [@[ item(@"x", @[ item(@"x1", nil) ]) ] mutableCopy];
    [ov expandItem:nil expandChildren:YES];
    state(@"other content, expanded");
    if (views) {
        NSTextField *f = [[ov viewAtColumn:0 row:0 makeIfNecessary:YES] textField];
        f.stringValue = @"edited";
        [f sendAction:f.action to:f.target];
        state(@"edited"); /* (not pushed: no edit began) */
    }
    if (column)
        [c unbind:NSValueBinding];
    [ov unbind:NSContentBinding];
    state(@"unbound");
    info(ov, names, NO);
    out(@"  sort prototype %@", c.sortDescriptorPrototype);
    [ov reloadData];
    state(@"reloaded");
}

static void
table(void)
{
    out(@"table view");
    NSArray *names = @[ NSContentBinding, NSSelectionIndexesBinding, NSSortDescriptorsBinding ];
    NSTableView *v = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
    for (NSObject *object in @[ v, [NSOutlineView new], [NSTableColumn new] ])
        for (NSString *name in [object.exposedBindings sortedArrayUsingSelector:@selector(compare:)])
            out(@"  %@ %@ %@", object.class, name, [object valueClassForBinding:name]);
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"n"], *d = [[NSTableColumn alloc] initWithIdentifier:@"m"];
    [v addTableColumn:c];
    [v addTableColumn:d];
    NSArrayController *a = [NSArrayController new];
    a.content = [@[ @{ @"n" : @"1" }, @{ @"n" : @"2" } ] mutableCopy];
    void (^rows)(NSString *) = ^(NSString *label) {
        out(@" %@: %ld rows, selected %ld, controller %ld", label, (long)v.numberOfRows, (long)v.selectedRow,
            a.selectionIndex == NSNotFound ? -1 : (long)a.selectionIndex);
    };
    [c bind:NSValueBinding toObject:a withKeyPath:@"arrangedObjects.n" options:nil];
    [d bind:NSValueBinding toObject:a withKeyPath:@"arrangedObjects.n" options:@{ NSCreatesSortDescriptorBindingOption : @NO }];
    rows(@"columns bound");
    info(v, names, YES);
    info(c, @[ NSValueBinding ], YES);
    out(@"  sort prototypes %@ %@", c.sortDescriptorPrototype, d.sortDescriptorPrototype);
    [c unbind:NSValueBinding];
    rows(@"one unbound");
    info(v, names, NO);
    [d unbind:NSValueBinding];
    rows(@"both unbound");
    info(v, names, NO);
    out(@"  sort prototypes %@ %@", c.sortDescriptorPrototype, d.sortDescriptorPrototype);
    [v reloadData];
    rows(@"reloaded");
    [v bind:NSContentBinding toObject:a withKeyPath:@"arrangedObjects" options:nil];
    [v bind:NSSelectionIndexesBinding toObject:a withKeyPath:@"selectionIndexes" options:nil];
    [c bind:NSValueBinding toObject:a withKeyPath:@"arrangedObjects.n" options:nil];
    [c unbind:NSValueBinding];
    rows(@"bound itself, a column bound and unbound");
    info(v, names, NO);
    [v unbind:NSContentBinding];
    rows(@"unbound");
    [v reloadData];
    rows(@"reloaded");
    [v unbind:NSSelectionIndexesBinding];
}

int
main(void)
{
    @autoreleasepool {
        print_image();
        [NSApplication sharedApplication];
        bound_outline(YES, NO);
        bound_outline(YES, YES);
        bound_outline(NO, NO);
        bound_outline(NO, YES);
        table();
    }
    return 0;
}
