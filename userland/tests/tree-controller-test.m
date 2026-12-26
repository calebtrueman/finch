/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSTreeController in full: what it posts and in what order for content, selection,
 * insertion, removal, moves and sorting; changes made to the model; leaf and count key
 * paths; the add and remove actions; bindings; archiving. And NSTreeNode's
 * mutableChildNodes. Compared with Apple's.
 *
 * Apple's also posts arrangedObjects when an empty node's children are first asked for:
 * those posts, which end a list, are left out, and all of them while the model changes.
 */
#import "controller-support.h"

@interface Item : NSObject
@property (copy) NSString *name;
@property (strong) NSMutableArray *kids;
@property BOOL leaf;
@property NSInteger count;
@end

@implementation Item
- (instancetype)init
{
    if ((self = [super init])) {
        _name = @"new";
        _kids = [NSMutableArray array];
    }
    return self;
}
@end

static Item *
item(NSString *name, NSArray *kids)
{
    Item *i = [Item new];
    i.name = name;
    i.kids = [NSMutableArray arrayWithArray:kids];
    i.count = kids.count;
    return i;
}

/* b(b2 b1(b1x)) a(a1) c */
static NSMutableArray *
forest(void)
{
    return [NSMutableArray arrayWithObjects:item(@"b", @[ item(@"b2", @[]), item(@"b1", @[ item(@"b1x", @[]) ]) ]), item(@"a", @[ item(@"a1", @[]) ]),
                                            item(@"c", @[]), nil];
}

@interface Holder : NSObject
@property (strong) NSMutableArray *items;
@property (strong) NSArray *paths, *sorts;
@end
@implementation Holder
@end

static NSTreeController *tc;
static KeyLog *keylog;

static void
fresh(BOOL sorted)
{
    tc = [NSTreeController new];
    tc.objectClass = [Item class];
    tc.childrenKeyPath = @"kids";
    if (sorted)
        tc.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES] ];
    tc.content = forest();
    (void)tree_string(tc.arrangedObjects);
    keylog = [KeyLog new];
    [keylog watch:tc keys:@[ @"content", @"arrangedObjects", @"selectionIndexPaths", @"selectionIndexPath", @"selectedObjects", @"selectedNodes",
                             @"selection", @"canAdd", @"canInsert", @"canRemove", @"canAddChild", @"canInsertChild", @"editable",
                             @"sortDescriptors", @"childrenKeyPath", @"countKeyPath", @"leafKeyPath" ]];
}

static void
state(NSString *label)
{
    NSString *posted = keylog.take;
    while ([posted hasSuffix:@",arrangedObjects"])
        posted = [posted substringToIndex:posted.length - 16];
    out(@"%@: %@", label, posted);
    if (!tc.childrenKeyPath) {
        out(@"   no tree, selected %@", paths_string(tc.selectionIndexPaths));
        return;
    }
    out(@"   %@ selected %@ %@ can %d%d%d%d%d", tree_string(tc.arrangedObjects), paths_string(tc.selectionIndexPaths),
        names(tc.selectedObjects), tc.canAdd, tc.canInsert, tc.canRemove, tc.canAddChild, tc.canInsertChild);
    [keylog take];
}

#define step(expression) do { expression; state(@ #expression); } while (0)

static void
nodes(void)
{
    out(@"nodes");
    NSTreeNode * (^node)(id) = ^(id o) { return [NSTreeNode treeNodeWithRepresentedObject:o]; };
    NSString * (^kids)(NSTreeNode *) = ^(NSTreeNode *n) { return [[n.childNodes valueForKey:@"representedObject"] componentsJoinedByString:@","]; };
    NSTreeNode *r = node(@"r");
    KeyLog *k = [KeyLog new];
    [k watch:r keys:@[ @"childNodes" ]];
    NSMutableArray *m = r.mutableChildNodes;
    [m addObjectsFromArray:@[ node(@"b"), node(@"a") ]];
    out(@"  added %@: %@", kids(r), k.take);
    [m replaceObjectAtIndex:0 withObject:node(@"y")];
    out(@"  replaced %@: %@", kids(r), k.take);
    [m setArray:@[ node(@"p"), node(@"q") ]];
    out(@"  set %@: %@", kids(r), k.take);
    [m exchangeObjectAtIndex:0 withObjectAtIndex:1];
    out(@"  exchanged %@: %@", kids(r), k.take);
    [m insertObject:r.childNodes[1] atIndex:0];
    out(@"  its own again %@: %@ %@", kids(r), k.take, path_string(r.childNodes[2].indexPath));
    [m removeAllObjects];
    out(@"  removed %@: %@ leaf %d", kids(r), k.take, r.isLeaf);
    NSTreeNode *z = node(@"z"), *w = node(@"w"), *v = node(@"v");
    [m addObjectsFromArray:@[ z, w ]];
    [z.mutableChildNodes addObject:v];
    [k take];
    [z.mutableChildNodes addObject:w];
    out(@"  moved under z %@ %@: %@ parent %d", kids(r), kids(z), k.take, w.parentNode == z);
    [r sortWithSortDescriptors:@[] recursively:YES];
    [z sortWithSortDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"self" ascending:YES] ] recursively:NO];
    out(@"  sorted %@: %@", kids(z), k.take);
    out(@"  no path %@ %@ past %@", [r descendantNodeAtIndexPath:[NSIndexPath new]], [r descendantNodeAtIndexPath:nil],
        [r descendantNodeAtIndexPath:path(@"5")]);
    out(@"  %@", scrubbed(r.description));
    [r removeObserver:k forKeyPath:@"childNodes"];
}

static void
operations(BOOL sorted)
{
    out(@"operations, %@", sorted ? @"sorted" : @"unsorted");
    fresh(sorted);
    state(@"start");
    step([tc setSelectionIndexPaths:paths(@"0.1 1 1 9.9")]);
    step([tc addSelectionIndexPaths:paths(@"2")]);
    step([tc removeSelectionIndexPaths:paths(@"1")]);
    step([tc setSelectionIndexPath:path(@"0.0")]);
    step([tc setSelectionIndexPath:path(@"0.0")]);
    step([tc insertObject:item(@"m", @[]) atArrangedObjectIndexPath:path(@"1")]);
    step([tc insertObject:item(@"n", @[]) atArrangedObjectIndexPath:path(@"0.1")]);
    step([tc insertObject:item(@"o", @[]) atArrangedObjectIndexPath:path(@"2.0")]);
    out(@"   model %@ %@", names(tc.content), names([[tc.content objectAtIndex:0] kids]));
    step([tc insertObjects:(@[ item(@"p", @[]), item(@"q", @[]) ]) atArrangedObjectIndexPaths:paths(@"0 1.0")]);
    step([tc removeObjectAtArrangedObjectIndexPath:path(@"0")]);
    step([tc setSelectionIndexPath:path(@"0.1")]);
    step([tc removeObjectAtArrangedObjectIndexPath:path(@"0.1")]);
    step([tc removeObjectsAtArrangedObjectIndexPaths:paths(@"0.0 1")]);
    step([tc removeObjectsAtArrangedObjectIndexPaths:@[]]);
    step([tc setSelectionIndexPaths:@[]]);
    step([tc removeObjectAtArrangedObjectIndexPath:path(@"0")]);
    step([tc rearrangeObjects]);

    fresh(sorted);
    [tc setSelectionIndexPath:path(@"1.0")];
    [keylog take];
    step([tc moveNode:[tc.arrangedObjects descendantNodeAtIndexPath:path(@"1.0")] toIndexPath:path(@"0.1")]);
    step([tc moveNode:[tc.arrangedObjects descendantNodeAtIndexPath:path(@"0")] toIndexPath:path(@"2")]);
    step([tc moveNodes:[[tc.arrangedObjects childNodes] copy] toIndexPath:path(@"0")]);
    step([tc moveNode:[tc.arrangedObjects descendantNodeAtIndexPath:path(@"0")] toIndexPath:path(@"9.0")]);
    out(@"   model %@", names(tc.content));
    step(tc.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO] ]);
    step(tc.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO] ]);
    step(tc.sortDescriptors = nil);
}

static void
settings(void)
{
    out(@"settings");
    fresh(NO);
    step(tc.editable = NO);
    step(tc.editable = YES);
    step(tc.selectsInsertedObjects = NO);
    step([tc insertObject:item(@"i", @[]) atArrangedObjectIndexPath:path(@"1")]);
    step(tc.avoidsEmptySelection = NO);
    step([tc removeObjectAtArrangedObjectIndexPath:path(@"1")]);
    step(tc.content = [NSMutableArray array]);
    step(tc.content = nil);
    step(tc.content = item(@"solo", @[]));
    step(tc.content = [NSSet setWithObject:item(@"s", @[])]);
    out(@"   content is an array %d", [tc.content isKindOfClass:[NSArray class]]);
    tc.avoidsEmptySelection = YES;
    step(tc.childrenKeyPath = @"");
    out(@"   content %@ key %@", tc.content, tc.childrenKeyPath);
    step(tc.childrenKeyPath = @"kids");
    tc.content = forest();
    [tc setSelectionIndexPath:path(@"1.0")];
    tc.preservesSelection = NO;
    [keylog take];
    step([tc rearrangeObjects]);

    NSTreeController *n = [NSTreeController new];
    out(@"new: %d%d%d%d content %@ paths %@ object paths %@", n.avoidsEmptySelection, n.preservesSelection, n.selectsInsertedObjects,
        n.alwaysUsesMultipleValuesMarker, n.content, paths_string(n.selectionIndexPaths), path_string(n.selectionIndexPath));
    attempt(@"arrangedObjects", [n arrangedObjects]);
    attempt(@"canAddChild", (void)[n canAddChild]);
    out(@"bindings %@", [[n.exposedBindings sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","]);
    out(@"%@", scrubbed(n.description));
}

static void
exceptions(void)
{
    out(@"exceptions");
    fresh(NO);
    attempt(@"nil object", [tc insertObject:nil atArrangedObjectIndexPath:path(@"0")]);
    fresh(NO);
    attempt(@"nil path", [tc insertObject:item(@"x", @[]) atArrangedObjectIndexPath:nil]);
    fresh(NO);
    attempt(@"few paths", [tc insertObjects:(@[ item(@"x", @[]), item(@"y", @[]) ]) atArrangedObjectIndexPaths:paths(@"0")]);
    fresh(NO);
    attempt(@"remove nothing there", [tc removeObjectAtArrangedObjectIndexPath:path(@"55")]);
    fresh(NO);
    attempt(@"remove nil", [tc removeObjectAtArrangedObjectIndexPath:nil]);
    attempt(@"removeObject:", [tc removeObject:[tc.content firstObject]]);
    fresh(NO);
    [[tc.content objectAtIndex:2] setKids:nil];
    attempt(@"nil children", [tc insertObject:item(@"x", @[]) atArrangedObjectIndexPath:path(@"2.0")]);
}

static void
actions(void)
{
    out(@"actions");
    fresh(NO);
    [tc setSelectionIndexPath:path(@"0.1")];
    [keylog take];
    step([tc add:nil]);
    turn_run_loop();
    state(@"add:");
    [tc setSelectionIndexPath:path(@"0.1")];
    [tc insert:nil];
    turn_run_loop();
    state(@"insert:");
    [tc setSelectionIndexPath:path(@"0.1")];
    [tc addChild:nil];
    turn_run_loop();
    state(@"addChild:");
    [tc setSelectionIndexPath:path(@"0.0")];
    [tc insertChild:nil];
    turn_run_loop();
    state(@"insertChild:");
    step([tc remove:nil]);
    [tc setSelectionIndexPaths:@[]];
    [tc addChild:nil];
    turn_run_loop();
    state(@"addChild:, none selected");
    tc.editable = NO;
    [keylog take];
    step([tc remove:nil]);
}

static void
model_changes(void)
{
    out(@"changes of the model");
    fresh(NO);
    NSArray *f = tc.content;
    [tc setSelectionIndexPath:path(@"0.1")];
    [keylog take];
    NSTreeNode *kept = [tc.arrangedObjects descendantNodeAtIndexPath:path(@"0.1")];
    [keylog ignore:@"arrangedObjects"];
    [[f[0] mutableArrayValueForKey:@"kids"] insertObject:item(@"z", @[]) atIndex:0];
    state(@"inserted");
    out(@"   same node %d", [tc.arrangedObjects descendantNodeAtIndexPath:path(@"0.2")] == kept);
    [tc setSelectionIndexPath:path(@"0.2")];
    [keylog take];
    [[f[0] mutableArrayValueForKey:@"kids"] removeObjectAtIndex:2];
    state(@"removed, selected");

    fresh(NO);
    tc.leafKeyPath = @"leaf";
    f = tc.content;
    [tc setSelectionIndexPath:path(@"1")];
    (void)tree_string(tc.arrangedObjects);
    [keylog take];
    step([f[0] setLeaf:YES]);
    step([tc setSelectionIndexPath:path(@"0")]);
    out(@"   leaf %d", [[tc.arrangedObjects childNodes][0] isLeaf]);
    step([f[0] setLeaf:NO]);

    fresh(NO);
    tc.countKeyPath = @"count";
    state(@"count key");
    f = tc.content;
    step([f[0] setCount:1]);
    step([f[0] setCount:0]);
    out(@"   leaf %d", [[tc.arrangedObjects childNodes][0] isLeaf]);
}

static void
bindings(void)
{
    out(@"bindings");
    fresh(NO);
    tc.content = nil;
    [keylog take];
    Holder *h = [Holder new];
    h.items = forest();
    step([tc bind:@"contentArray" toObject:h withKeyPath:@"items" options:nil]);
    step([tc insertObject:item(@"i", @[]) atArrangedObjectIndexPath:path(@"1")]);
    out(@"   bound %@", names(h.items));
    step([tc removeObjectAtArrangedObjectIndexPath:path(@"0")]);
    out(@"   bound %@", names(h.items));
    step([tc moveNode:[tc.arrangedObjects childNodes][0] toIndexPath:path(@"2")]);
    out(@"   bound %@", names(h.items));
    step([[h mutableArrayValueForKey:@"items"] addObject:item(@"o", @[])]);
    step([tc bind:@"selectionIndexPaths" toObject:h withKeyPath:@"paths" options:nil]);
    step([tc setSelectionIndexPaths:paths(@"1 0")]);
    out(@"   bound %@", paths_string(h.paths));
    step(h.paths = paths(@"2"));
    h.sorts = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES] ];
    [tc bind:@"sortDescriptors" toObject:h withKeyPath:@"sorts" options:nil];
    [keylog take];
    state(@"sorted by the binding");
    step(tc.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO] ]);
    out(@"   bound %d", [h.sorts.firstObject ascending]);
    step([tc unbind:@"contentArray"]);
    [tc unbind:@"selectionIndexPaths"];
    [tc unbind:@"sortDescriptors"];
}

static void
archiving(void)
{
    out(@"archiving");
    NSTreeController *t = [NSTreeController new];
    t.childrenKeyPath = @"kids";
    t.countKeyPath = @"count";
    t.leafKeyPath = @"leaf";
    t.objectClass = [Item class];
    t.avoidsEmptySelection = NO;
    t.alwaysUsesMultipleValuesMarker = YES;
    t.entityName = @"Thing";
    t.fetchPredicate = [NSPredicate predicateWithFormat:@"a.b CONTAINS[c] 'x' OR NOT c = 1"];
    NSData *d = [NSKeyedArchiver archivedDataWithRootObject:t];
    NSDictionary *p = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL];
    out(@"  keys %@", [[[p[@"$objects"][1] allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","]);
    t = [NSKeyedUnarchiver unarchiveObjectWithData:d];
    out(@"  back %@ %@ %@ %@ %d%d%d%d entity %@ where %@", t.childrenKeyPath, t.countKeyPath, t.leafKeyPath, t.objectClass, t.avoidsEmptySelection,
        t.preservesSelection, t.selectsInsertedObjects, t.alwaysUsesMultipleValuesMarker, t.entityName, t.fetchPredicate);
}

int
main(void)
{
    @autoreleasepool {
        print_image();
        [NSApplication sharedApplication];
        nodes();
        operations(NO);
        operations(YES);
        settings();
        exceptions();
        actions();
        model_changes();
        bindings();
        archiving();
    }
    return 0;
}
