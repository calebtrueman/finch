/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A browser bound to a tree controller: the bindings it has, its columns and cells
 * without a delegate, the selection both ways by index path (a click tells the
 * controller, selecting by program doesn't), insertion, removal, sorting and changed
 * values, paths, and unbinding. Compared with Apple's.
 */
#import "controller-support.h"

static NSMutableDictionary *
item(NSString *name, NSArray *kids)
{
    return [@{ @"name" : name, @"kids" : [kids mutableCopy] ?: [NSMutableArray array] } mutableCopy];
}

static NSTreeController *tc;
static NSBrowser *browser;
static BOOL children = YES; /* show the column of the selected branch's children */

/* The columns' cells: > a branch, * selected. */
static void
show(NSString *label)
{
    NSMutableString *s = [NSMutableString string];
    for (NSInteger c = 0; c <= browser.selectedColumn + children && c <= browser.lastColumn; c++) {
        NSMutableArray *cells = [NSMutableArray array];
        for (NSInteger r = 0; r < [browser matrixInColumn:c].numberOfRows; r++) {
            NSBrowserCell *cell = [browser loadedCellAtRow:r column:c];
            [cells addObject:[NSString stringWithFormat:@"%@%@%@%@", cell.stringValue, cell.isLeaf ? @"" : @">", cell.state ? @"*" : @"",
                                                        [cell.representedObject isKindOfClass:[NSTreeNode class]] ? @"" : @"?"]];
        }
        if (cells.count)
            [s appendFormat:@" |%@", [cells componentsJoinedByString:@" "]];
    }
    out(@"%@:%@", label, s);
    out(@"   path '%@' selected %@ of %@ cell %@ controller's %@", browser.path, path_string(browser.selectionIndexPath),
        paths_string(browser.selectionIndexPaths), [browser.selectedCell stringValue], paths_string(tc.selectionIndexPaths));
}

static void
click(NSInteger row, NSInteger column)
{
    NSMatrix *m = [browser matrixInColumn:column];
    [m selectCellAtRow:row column:0];
    [m sendAction];
}

static void
run(BOOL values, BOOL selection)
{
    out(@"content%@%@", values ? @", contentValues" : @"", selection ? @", selectionIndexPaths" : @"");
    tc = [NSTreeController new];
    tc.childrenKeyPath = @"kids";
    tc.objectClass = [NSMutableDictionary class];
    tc.content = [@[ item(@"a", @[ item(@"a1", @[ item(@"a11", nil) ]), item(@"a2", nil) ]), item(@"b", @[ item(@"b1", nil) ]), item(@"c", nil) ] mutableCopy];
    tc.selectionIndexPath = nil;
    browser = [[NSBrowser alloc] initWithFrame:NSMakeRect(0, 0, 400, 200)];
    browser.allowsMultipleSelection = YES;
    [browser bind:NSContentBinding toObject:tc withKeyPath:@"arrangedObjects" options:nil];
    if (values)
        [browser bind:NSContentValuesBinding toObject:tc withKeyPath:@"arrangedObjects.name" options:nil];
    if (selection)
        [browser bind:NSSelectionIndexPathsBinding toObject:tc withKeyPath:@"selectionIndexPaths" options:nil];
    out(@"  loaded %d delegate %@", browser.isLoaded, browser.delegate);
    show(@"bound");
    [browser selectRow:0 inColumn:0];
    show(@"row 0");
    [browser selectRow:0 inColumn:1];
    show(@"row 0 in column 1");
    tc.selectionIndexPath = path(@"0.1");
    show(@"the controller selects 0.1");
    click(1, 0);
    show(@"click on row 1");
    click(0, 1);
    show(@"click on row 0 in column 1");
    [browser selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, 2)] inColumn:0];
    show(@"rows 0 and 1");
    if (!selection) {
        [browser selectRow:2 inColumn:0];
        children = NO; /* (Apple's leaves it out when the row is another one after an insertion) */
    }
    [tc insertObject:item(@"z", nil) atArrangedObjectIndexPath:path(@"0")];
    show(@"inserted at 0");
    [tc insertObject:item(@"y", nil) atArrangedObjectIndexPath:path(@"1.0")];
    show(@"inserted at 1.0");
    [[[tc.arrangedObjects childNodes][0] representedObject] setValue:@"zz" forKey:@"name"];
    show(@"renamed");
    [tc removeObjectAtArrangedObjectIndexPath:path(@"0")];
    show(@"removed 0");
    children = YES;
    tc.selectionIndexPaths = nil;
    show(@"the controller selects nothing");
    out(@"  setPath: %d", [browser setPath:@"/b/b1"]);
    show(@"/b/b1");
    out(@"  setPath: %d", [browser setPath:@"/b/b7"]);
    if (selection) {
        tc.selectionIndexPath = path(@"2");
        tc.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO] ];
        show(@"sorted");
        [browser unbind:NSContentBinding];
        show(@"unbound");
    }
    [browser unbind:NSContentValuesBinding];
    [browser unbind:NSSelectionIndexPathsBinding];
    [browser unbind:NSContentBinding];
}

int
main(void)
{
    @autoreleasepool {
        print_image();
        [NSApplication sharedApplication];
        NSBrowser *b = [[NSBrowser alloc] initWithFrame:NSMakeRect(0, 0, 400, 200)];
        for (NSString *name in [b.exposedBindings sortedArrayUsingSelector:@selector(compare:)])
            out(@"  %@ %@", name, [b valueClassForBinding:name]);
        run(YES, YES);
        run(YES, NO);
        run(NO, YES);
    }
    return 0;
}
