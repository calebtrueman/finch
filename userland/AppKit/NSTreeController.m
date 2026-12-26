/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSTreeController: a tree of objects by their children, selected by index path.
 *
 * Its nodes (NSTreeControllerTreeNode) mirror the model. A node's children are made from
 * its object's (the children key path's value, sorted) when first asked for, and kept, so
 * a node stays the same object as the tree changes. The root's object is a dictionary that
 * holds the content under the children key path; arrangedObjects is a proxy of the root
 * (_NSControllerTreeProxy). Changing a node's children through -mutableChildNodes changes
 * the model as the controller's own methods do.
 *
 * As measured on macOS 26 (tree-test.m): an array is used as it is, not copied (one
 * object or a set becomes an array); the selection is kept as given, paths to nothing and
 * duplicates included; a rearrangement keeps the selected objects; a change of the model
 * keeps the selected paths but for a removed object's; inserting into a sorted tree puts
 * the node at the index and its object at the end of the model; a removed selection moves
 * to the object that took its place, or its parent; add:, insert:, addChild: and
 * insertChild: happen on the next turn of the run loop, remove: at once.
 *
 * Differences: Apple's also notifies arrangedObjects when an empty node's children are
 * first asked for, and doesn't for some changes of the model with nothing selected; and
 * after an insertion or removal raised, its nodes ignore later ones.
 */
#import "NSController_Finch.h"
#import "NSTreeNode_Finch.h"

@class NSTreeControllerTreeNode;

@interface NSTreeController ()
- (NSTreeControllerTreeNode *)_finchRoot;
- (void)_finchModelChangedOfNode:(NSTreeControllerTreeNode *)node keyPath:(NSString *)keyPath;
- (void)_finchMutateContent:(void (^)(NSMutableArray *objects))change;
@end

static char tree_model_context;

#pragma mark - Nodes

@interface NSTreeControllerTreeNode : NSTreeNode {
@public
    NSTreeController *_controller; /* (not retained) */
    NSString *_childrenKeyPath, *_countKeyPath, *_leafKeyPath; /* (the controller's for this node, while watching) */
    unsigned _built : 1, _building : 1, _watching : 1, _watchingChildren : 1;
    int _changing; /* this node is changing the model itself */
}
@end

enum { LEAF_YES = 0, LEAF_NO = 1, LEAF_UNKNOWN = -1 };

@implementation NSTreeControllerTreeNode

- (instancetype)initWithRepresentedObject:(id)object controller:(NSTreeController *)controller
{
    if (!object) {
        [self release];
        [NSException raise:NSInvalidArgumentException
                    format:@"Node at indexpath %@: represented object cannot be nil", [NSIndexPath indexPathWithIndexes:NULL length:0]];
    }
    if ((self = [super initWithRepresentedObject:object]))
        _controller = controller;
    return self;
}

- (BOOL)_finchIsRoot { return _controller && [_controller _finchRoot] == self; }

- (void)_finchWatch:(BOOL)on keyPath:(NSString *)keyPath
{
    id object = [self representedObject];
    if (!keyPath)
        return;
    if (on) {
        [object addObserver:self forKeyPath:keyPath options:0 context:&tree_model_context];
        return;
    }
    @try {
        [object removeObserver:self forKeyPath:keyPath context:&tree_model_context];
    } @catch (NSException *e) {
    }
}

/* Whether the leaf and count key paths say it's a leaf. */
- (int)_finchLeafState
{
    id object = [self representedObject];
    if (!object)
        return LEAF_YES;
    if (_countKeyPath && ![self _finchIsRoot])
        return [[object valueForKeyPath:_countKeyPath] unsignedIntegerValue] ? LEAF_NO : LEAF_YES;
    if (_leafKeyPath) {
        id v = [object valueForKeyPath:_leafKeyPath];
        return [v respondsToSelector:@selector(boolValue)] && [v boolValue] ? LEAF_YES : LEAF_NO;
    }
    return LEAF_UNKNOWN;
}

/* (the children of a node known to be no leaf are watched before they're asked for) */
- (void)_finchWatchChildren
{
    if (_watchingChildren || !_watching || !_childrenKeyPath || [self _finchIsRoot])
        return;
    int leaf = [self _finchLeafState];
    if (leaf == LEAF_YES || (!_built && leaf != LEAF_NO))
        return;
    [self _finchWatch:YES keyPath:_childrenKeyPath];
    _watchingChildren = 1;
}

- (void)_finchStartWatching
{
    if (_watching || !_controller)
        return;
    _watching = 1;
    _childrenKeyPath = [[_controller childrenKeyPathForNode:self] copy];
    _countKeyPath = [[_controller countKeyPathForNode:self] copy];
    _leafKeyPath = [[_controller leafKeyPathForNode:self] copy];
    if (![self _finchIsRoot]) {
        [self _finchWatch:YES keyPath:_leafKeyPath];
        [self _finchWatch:YES keyPath:_countKeyPath];
        [self _finchWatchChildren];
    }
    for (NSTreeControllerTreeNode *c in [self _finchChildStorage])
        [c _finchStartWatching];
}

/* (the subtree with it) */
- (void)_finchStopWatching
{
    if (!_watching)
        return;
    if (_controller && ![self _finchIsRoot]) {
        [self _finchWatch:NO keyPath:_leafKeyPath];
        [self _finchWatch:NO keyPath:_countKeyPath];
        if (_watchingChildren)
            [self _finchWatch:NO keyPath:_childrenKeyPath];
    }
    _watching = _watchingChildren = 0;
    [_childrenKeyPath release];
    [_countKeyPath release];
    [_leafKeyPath release];
    _childrenKeyPath = _countKeyPath = _leafKeyPath = nil;
    for (NSTreeControllerTreeNode *c in [self _finchChildStorage])
        [c _finchStopWatching];
}

/* The controller lets go of it: no longer part of its tree. */
- (void)_finchDetach
{
    [self _finchStopWatching];
    for (NSTreeControllerTreeNode *c in [self _finchChildStorage])
        [c _finchDetach];
    _controller = nil;
}

- (void)dealloc
{
    [self _finchStopWatching];
    [super dealloc];
}

/* The model's children for this node, as an array in their order here. */
- (NSArray *)_finchModelChildren
{
    if (!_childrenKeyPath)
        return @[];
    BOOL root = [self _finchIsRoot];
    if (!root && [self _finchLeafState] == LEAF_YES)
        return @[];
    id value = root ? [[self representedObject] objectForKey:_childrenKeyPath] : [[self representedObject] valueForKeyPath:_childrenKeyPath];
    NSArray *objects = [value isKindOfClass:[NSSet class]] ? [value allObjects]
                       : [value isKindOfClass:[NSOrderedSet class]] ? [value array]
                       : [value isKindOfClass:[NSArray class]] ? value
                                                               : @[];
    NSArray *descriptors = [_controller sortDescriptors];
    if ([descriptors count] && [objects count] > 1)
        objects = [objects sortedArrayUsingDescriptors:descriptors];
    if (_countKeyPath && !root) {
        NSUInteger count = [[[self representedObject] valueForKeyPath:_countKeyPath] unsignedIntegerValue];
        if (count < [objects count])
            objects = [objects subarrayWithRange:NSMakeRange(0, count)];
    }
    return objects;
}

/* The children made again from the model, keeping the nodes of objects still there. The
   index paths of nodes that went are taken out of `paths`. */
- (void)_finchUpdateRemovingFrom:(NSMutableArray *)paths
{
    _building = 1;
    NSArray *old = [[[self _finchChildStorage] copy] autorelease];
    NSArray *objects = [self _finchModelChildren];
    NSUInteger n = [old count], next = 0;
    BOOL *used = calloc(n ?: 1, sizeof *used);
    NSMutableArray *nodes = [NSMutableArray arrayWithCapacity:[objects count]];
    for (id object in objects) {
        NSTreeControllerTreeNode *node = nil;
        for (NSUInteger k = 0; k < n && !node; k++) { /* (from where the last one was: mostly the next) */
            NSUInteger i = (next + k) % n;
            id its = used[i] ? nil : [old[i] representedObject];
            if (its && (its == object || [its isEqual:object])) {
                node = old[i];
                used[i] = YES;
                next = i + 1;
            }
        }
        if (!node)
            node = [[[NSTreeControllerTreeNode alloc] initWithRepresentedObject:object controller:_controller] autorelease];
        else if (node->_built)
            [node _finchUpdateRemovingFrom:paths];
        [nodes addObject:node];
    }
    for (NSUInteger i = 0; i < n; i++)
        if (!used[i]) {
            [paths removeObject:[old[i] indexPath]];
            [(NSTreeControllerTreeNode *)old[i] _finchDetach];
        }
    free(used);
    [self _finchSetChildren:nodes];
    _built = 1;
    for (NSTreeControllerTreeNode *c in nodes)
        [c _finchStartWatching];
    [self _finchWatchChildren];
    _building = 0;
}

- (void)_finchBuild
{
    if (_built || _building || !_controller)
        return;
    [self _finchStartWatching];
    if (_childrenKeyPath)
        [self _finchUpdateRemovingFrom:nil];
}

- (NSArray *)childNodes
{
    [self _finchBuild];
    return [super childNodes];
}

- (BOOL)isLeaf
{
    if (!_controller)
        return [super isLeaf];
    [self _finchStartWatching];
    int leaf = [self _finchLeafState];
    if (leaf != LEAF_UNKNOWN)
        return leaf == LEAF_YES;
    if ([_controller _finchIsManaged] && ![self _finchIsRoot]) /* (without making the children's nodes) */
        return _childrenKeyPath ? [[[self representedObject] valueForKeyPath:_childrenKeyPath] count] == 0 : YES;
    return [super isLeaf];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    if (context != &tree_model_context) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    if (!_controller || _changing)
        return;
    _changing++;
    [[self retain] autorelease];
    [_controller _finchModelChangedOfNode:self keyPath:keyPath];
    _changing--;
}

#pragma mark Changing the children, and the model with them

/* Raises when nothing can go there: past the end, or into an object without children to
   add to (a nil array). */
- (void)_finchCheckInsertionAtIndex:(NSUInteger)index
{
    [self _finchBuild];
    if (index > [[self _finchChildStorage] count]) /* (raises) */
        [[NSMutableArray arrayWithArray:[self _finchChildStorage]] insertObject:self atIndex:index];
    if (![self _finchIsRoot] && ![[self representedObject] valueForKeyPath:_childrenKeyPath])
        [NSException raise:NSInternalInconsistencyException
                    format:@"*** -[NSKeyValueSlowMutableArray insertObject:atIndex:]: value for key %@ of object %p is nil", _childrenKeyPath,
                           [self representedObject]];
}

- (void)_finchMutateModel:(void (^)(NSMutableArray *objects))change
{
    _changing++;
    @try {
        if ([self _finchIsRoot]) {
            [_controller _finchMutateContent:change];
            return;
        }
        id object = [self representedObject], value = [object valueForKeyPath:_childrenKeyPath];
        if ([value isKindOfClass:[NSSet class]] || [value isKindOfClass:[NSOrderedSet class]])
            FinchMutateRelationship(object, _childrenKeyPath, value, change);
        else
            change([object mutableArrayValueForKeyPath:_childrenKeyPath]);
    } @finally {
        _changing--;
    }
}

- (void)insertObject:(NSTreeNode *)node inChildNodesAtIndex:(NSUInteger)index
{
    if (!node || !_controller || _changing) {
        [super insertObject:node inChildNodesAtIndex:index];
        return;
    }
    [self _finchCheckInsertionAtIndex:index];
    [[node retain] autorelease];
    id object = [node representedObject];
    BOOL sorted = [[_controller sortDescriptors] count] > 0;
    [self _finchMutateModel:^(NSMutableArray *objects) {
        if (sorted)
            [objects addObject:object];
        else
            [objects insertObject:object atIndex:MIN(index, [objects count])];
    }];
    NSTreeNode *from = [node parentNode];
    if (from && from != self) {
        NSUInteger was = [[from _finchChildStorage] indexOfObjectIdenticalTo:node];
        if (was != NSNotFound)
            [[from mutableChildNodes] removeObjectAtIndex:was];
    }
    /* (bound content may have come back with the object in it already: its node gives way) */
    NSArray *now = [self _finchChildStorage];
    if (index < [now count] && [now[index] representedObject] == object && now[index] != node) {
        [(NSTreeControllerTreeNode *)now[index] _finchDetach];
        [super removeObjectFromChildNodesAtIndex:index];
    }
    if (![self _finchIsRoot] && [self _finchLeafState] == LEAF_YES) /* (a leaf's children don't show) */
        return;
    [super insertObject:node inChildNodesAtIndex:index];
    if ([node isKindOfClass:[NSTreeControllerTreeNode class]]) {
        ((NSTreeControllerTreeNode *)node)->_controller = _controller;
        [(NSTreeControllerTreeNode *)node _finchStartWatching];
    }
    [self _finchWatchChildren];
}

- (void)removeObjectFromChildNodesAtIndex:(NSUInteger)index
{
    if (!_controller || _changing) {
        [super removeObjectFromChildNodesAtIndex:index];
        return;
    }
    [self _finchBuild];
    NSTreeControllerTreeNode *node = index < [[self _finchChildStorage] count] ? [self _finchChildStorage][index] : nil;
    if (!node) /* (Apple's gives the same range whatever the count) */
        [NSException raise:NSInvalidArgumentException format:@"index %lu out of range [0..1] for node %@", (unsigned long)index, self];
    [[node retain] autorelease];
    id object = [node representedObject];
    [self _finchMutateModel:^(NSMutableArray *objects) { [objects removeObjectIdenticalTo:object]; }];
    NSUInteger at = [[self _finchChildStorage] indexOfObjectIdenticalTo:node];
    if ([node isKindOfClass:[NSTreeControllerTreeNode class]])
        [node _finchStopWatching];
    if (at != NSNotFound)
        [super removeObjectFromChildNodesAtIndex:at];
}

/* (children not made yet are made sorted) */
- (void)sortWithSortDescriptors:(NSArray<NSSortDescriptor *> *)descriptors recursively:(BOOL)recursively
{
    if (_built || !_controller)
        [super sortWithSortDescriptors:descriptors recursively:recursively];
}

@end

#pragma mark - The arranged objects

/* arrangedObjects: the root node by another name, the same object as the root changes. */
@interface _NSControllerTreeProxy : NSTreeNode {
@public
    NSTreeController *_controller; /* (not retained) */
}
@end

@implementation _NSControllerTreeProxy

- (NSTreeControllerTreeNode *)_finchRoot { return [_controller _finchRoot]; }
- (NSMutableArray *)childNodes { return (NSMutableArray *)[[self _finchRoot] childNodes]; }
- (NSMutableArray *)mutableChildNodes { return [[self _finchRoot] mutableChildNodes]; }
- (NSUInteger)countOfChildNodes { return [[self childNodes] count]; }
- (NSUInteger)count { return [[self childNodes] count]; }
- (id)objectInChildNodesAtIndex:(NSUInteger)index { return [self childNodes][index]; }
- (id)representedObject { return [[self _finchRoot] representedObject]; }
- (NSTreeNode *)parentNode { return nil; }
- (NSIndexPath *)indexPath { return [[self _finchRoot] indexPath]; }
- (BOOL)isLeaf { return [[self _finchRoot] isLeaf]; }
- (NSTreeNode *)descendantNodeAtIndexPath:(NSIndexPath *)path { return [[self _finchRoot] descendantNodeAtIndexPath:path]; }
- (NSTreeNode *)nodeAtIndexPath:(NSIndexPath *)path { return [self descendantNodeAtIndexPath:path]; }
- (id)objectAtIndexPath:(NSIndexPath *)path { return [[self descendantNodeAtIndexPath:path] representedObject]; }
- (void)sortWithSortDescriptors:(NSArray<NSSortDescriptor *> *)descriptors recursively:(BOOL)recursively
{
    [[self _finchRoot] sortWithSortDescriptors:descriptors recursively:recursively];
}
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p>, child nodes {}", [self class], self]; }

@end

#pragma mark - The controller

/* What changes, for KVO: the arrangement, the selected objects, the selected paths. */
enum { TC_ARRANGED = 1, TC_OBJECTS = 2, TC_PATHS = 4, TC_ALL = 7 };

static NSArray *
change_keys(int mask)
{
    NSMutableArray *k = [NSMutableArray array];
    if (mask & TC_ARRANGED)
        [k addObject:@"arrangedObjects"];
    if (mask & TC_PATHS)
        [k addObjectsFromArray:@[ @"selectionIndexPaths", @"selectionIndexPath", @"canAddChild", @"canInsertChild", @"canRemove" ]];
    if (mask & TC_OBJECTS)
        [k addObject:@"selectedObjects"];
    if (mask & (TC_OBJECTS | TC_PATHS))
        [k addObjectsFromArray:@[ @"selectedNodes", @"selection" ]];
    if (mask & (TC_ARRANGED | TC_PATHS))
        [k addObjectsFromArray:@[ @"canSelectNext", @"canSelectPrevious" ]];
    return k;
}

static NSIndexPath *
path_by_adding(NSIndexPath *p, NSUInteger index)
{
    return [p length] ? [p indexPathByAddingIndex:index] : [NSIndexPath indexPathWithIndex:index];
}

static NSIndexPath *
parent_path(NSIndexPath *p)
{
    return [p length] > 1 ? [p indexPathByRemovingLastIndex] : nil;
}

static NSUInteger
last_index(NSIndexPath *p)
{
    return [p length] ? [p indexAtPosition:[p length] - 1] : NSNotFound;
}

@implementation NSTreeController {
    NSString *_childrenKeyPath, *_countKeyPath, *_leafKeyPath;
    NSArray *_sortDescriptors;
    NSArray *_selectionPaths; /* nil for none */
    NSTreeControllerTreeNode *_root;
    _NSControllerTreeProxy *_arranged;
    struct {
        unsigned avoidsEmpty : 1;
        unsigned preserves : 1;
        unsigned selectsInserted : 1;
        unsigned alwaysMultiple : 1;
        unsigned contentCameBack : 1; /* (bound content, while the controller changes it) */
        unsigned moving : 1;          /* (which the bound content's own notice doesn't disturb) */
    } _tc;
}

+ (BOOL)automaticallyNotifiesObserversForKey:(NSString *)key
{
    static NSSet *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [[NSSet alloc] initWithArray:@[ @"selectionIndexPaths", @"selectionIndexPath", @"selectedNodes", @"canAddChild", @"canInsertChild" ]];
    });
    return ![keys containsObject:key] && [super automaticallyNotifiesObserversForKey:key];
}

+ (NSArray *)_finchBuiltinBindings
{
    return @[
        NSEditableBinding, NSContentArrayBinding, NSContentArrayForMultipleSelectionBinding, NSContentSetBinding,
        NSManagedObjectContextBinding, NSSortDescriptorsBinding, NSSelectionIndexPathsBinding, NSContentObjectBinding
    ];
}

static void
set_defaults(NSTreeController *self)
{
    self->_tc.avoidsEmpty = self->_tc.preserves = self->_tc.selectsInserted = 1;
}

- (instancetype)initWithContent:(id)content
{
    if (!(self = [super initWithContent:nil]))
        return nil;
    set_defaults(self);
    if (content)
        [self setContent:content];
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if (!(self = [super initWithCoder:coder]))
        return nil;
    _tc.avoidsEmpty = [coder decodeBoolForKey:@"NSAvoidsEmptySelection"];
    _tc.preserves = [coder decodeBoolForKey:@"NSPreservesSelection"];
    _tc.selectsInserted = [coder decodeBoolForKey:@"NSSelectsInsertedObjects"];
    _tc.alwaysMultiple = [coder decodeBoolForKey:@"NSAlwaysUsesMultipleValuesMarker"];
    _sortDescriptors = [[coder decodeObjectForKey:@"NSSortDescriptors"] copy];
    [self setChildrenKeyPath:[coder decodeObjectForKey:@"NSTreeContentChildrenKey"]];
    [self setLeafKeyPath:[coder decodeObjectForKey:@"NSTreeContentLeafKey"]];
    [self setCountKeyPath:[coder decodeObjectForKey:@"NSTreeContentCountKey"]];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [super encodeWithCoder:coder];
    if (_tc.avoidsEmpty)
        [coder encodeBool:YES forKey:@"NSAvoidsEmptySelection"];
    if (_tc.preserves)
        [coder encodeBool:YES forKey:@"NSPreservesSelection"];
    if (_tc.selectsInserted)
        [coder encodeBool:YES forKey:@"NSSelectsInsertedObjects"];
    if (_tc.alwaysMultiple)
        [coder encodeBool:YES forKey:@"NSAlwaysUsesMultipleValuesMarker"];
    if (_sortDescriptors)
        [coder encodeObject:_sortDescriptors forKey:@"NSSortDescriptors"];
    if (_childrenKeyPath)
        [coder encodeObject:_childrenKeyPath forKey:@"NSTreeContentChildrenKey"];
    if (_leafKeyPath)
        [coder encodeObject:_leafKeyPath forKey:@"NSTreeContentLeafKey"];
    if (_countKeyPath)
        [coder encodeObject:_countKeyPath forKey:@"NSTreeContentCountKey"];
}

- (void)awakeFromNib
{
    [super awakeFromNib];
    if (!_childrenKeyPath)
        NSLog(@"Warning: %@ childrenKeyPath cannot be nil. To eliminate this log message, set the childrenKeyPath attribute in Interface Builder", self);
}

- (void)dealloc
{
    [_root _finchDetach];
    [_root release];
    _root = nil;
    if (_arranged)
        _arranged->_controller = nil;
    [_arranged release];
    [_childrenKeyPath release];
    [_countKeyPath release];
    [_leafKeyPath release];
    [_sortDescriptors release];
    [_selectionPaths release];
    [super dealloc];
}

#pragma mark Change notification

- (void)_finchWill:(int)mask
{
    for (NSString *k in [change_keys(mask) reverseObjectEnumerator])
        [self willChangeValueForKey:k];
}

- (void)_finchDid:(int)mask
{
    [self _finchObjectsChanged]; /* (the selection's proxy watches the objects there are now) */
    for (NSString *k in change_keys(mask))
        [self didChangeValueForKey:k];
}

- (void)_finchPostAllChanged
{
    [self _finchWill:TC_ALL];
    [self _finchDid:TC_ALL];
}

- (NSArray *)_finchProxyObjects { return [self selectedObjects]; }
- (BOOL)_finchAlwaysUsesMultipleValuesMarker { return _tc.alwaysMultiple; }

- (BOOL)_finchContentIsBound
{
    return FinchBindingFor(self, NSContentArrayBinding) || FinchBindingFor(self, NSContentSetBinding) || [super _finchContentIsBound];
}

- (BOOL)_finchRaiseWithoutChildrenKey
{
    if (!_childrenKeyPath)
        [NSException raise:NSInternalInconsistencyException format:@"%@ Cannot perform operation because childrenKeyPath is nil", self];
    return YES;
}

#pragma mark Keys and flags

- (NSString *)childrenKeyPath { return _childrenKeyPath; }
- (NSString *)countKeyPath { return _countKeyPath; }
- (NSString *)leafKeyPath { return _leafKeyPath; }

/* (a key path changes what the nodes are; an empty one is none) */
- (void)_finchSetKey:(NSString **)slot to:(NSString *)value
{
    if (*slot == value)
        return;
    [self discardEditing];
    [_root _finchStopWatching];
    [*slot release];
    *slot = [value length] ? [value copy] : nil;
    [self _finchPrepareTree];
}

- (void)setChildrenKeyPath:(NSString *)keyPath { [self _finchSetKey:&_childrenKeyPath to:keyPath]; }
- (void)setCountKeyPath:(NSString *)keyPath { [self _finchSetKey:&_countKeyPath to:keyPath]; }
- (void)setLeafKeyPath:(NSString *)keyPath { [self _finchSetKey:&_leafKeyPath to:keyPath]; }
- (NSString *)childrenKeyPathForNode:(NSTreeNode *)node { return _childrenKeyPath; }
- (NSString *)countKeyPathForNode:(NSTreeNode *)node { return _countKeyPath; }
- (NSString *)leafKeyPathForNode:(NSTreeNode *)node { return _leafKeyPath; }

- (BOOL)avoidsEmptySelection { return _tc.avoidsEmpty; }
- (void)setAvoidsEmptySelection:(BOOL)flag { _tc.avoidsEmpty = flag; }
- (BOOL)preservesSelection { return _tc.preserves; }
- (void)setPreservesSelection:(BOOL)flag { _tc.preserves = flag; }
- (BOOL)selectsInsertedObjects { return _tc.selectsInserted; }
- (void)setSelectsInsertedObjects:(BOOL)flag { _tc.selectsInserted = flag; }
- (BOOL)alwaysUsesMultipleValuesMarker { return _tc.alwaysMultiple; }
- (void)setAlwaysUsesMultipleValuesMarker:(BOOL)flag { _tc.alwaysMultiple = flag; }

- (NSArray *)_finchEditableKeys { return @[ @"canAdd", @"canRemove", @"canAddChild", @"canInsertChild", @"canInsert", @"editable" ]; }

#pragma mark The tree

- (NSTreeControllerTreeNode *)_finchRoot { return _root; }

- (id)arrangedObjects
{
    [self _finchRaiseWithoutChildrenKey];
    if (!_arranged) {
        _arranged = [[_NSControllerTreeProxy alloc] initWithRepresentedObject:nil];
        _arranged->_controller = self;
    }
    return _arranged;
}

- (NSTreeControllerTreeNode *)_finchNodeAtPath:(NSIndexPath *)path
{
    return path ? (NSTreeControllerTreeNode *)[_root descendantNodeAtIndexPath:path] : nil;
}

/* The selected objects, each as the objects from the root down to it. */
- (NSArray *)_finchSelectedLineages
{
    NSMutableArray *lineages = [NSMutableArray array];
    for (NSTreeNode *n in [self selectedNodes]) {
        NSMutableArray *lineage = [NSMutableArray array];
        for (; n && n != _root; n = [n parentNode])
            [lineage insertObject:[n representedObject] atIndex:0];
        [lineages addObject:lineage];
    }
    return lineages;
}

- (NSIndexPath *)_finchPathOfLineage:(NSArray *)lineage
{
    NSTreeNode *node = _root;
    for (id object in lineage) {
        NSTreeNode *found = nil;
        for (NSTreeNode *c in [node childNodes])
            if ([c representedObject] == object || [[c representedObject] isEqual:object]) {
                found = c;
                break;
            }
        if (!(node = found))
            return nil;
    }
    return node == _root ? nil : [node indexPath];
}

/* The tree made again from the content, keeping the nodes of objects still there; the
   selected objects stay selected (preservesSelection), else the first object is
   (avoidsEmptySelection). */
- (void)_finchPrepareTree
{
    [self _finchWill:TC_ALL];
    NSArray *lineages = nil;
    if (_root) {
        if (_tc.preserves && _childrenKeyPath && [[self content] count])
            lineages = [self _finchSelectedLineages];
        [_root _finchStopWatching];
        [[_root representedObject] removeAllObjects];
    } else {
        _root = [[NSTreeControllerTreeNode alloc] initWithRepresentedObject:[NSMutableDictionary dictionary] controller:self];
    }
    if (_childrenKeyPath) {
        if (![self _finchStoredContent])
            [self _finchStoreContent:[NSMutableArray array]];
        [[_root representedObject] setObject:[self _finchStoredContent] forKey:_childrenKeyPath];
        [_root _finchStartWatching];
        [_root _finchUpdateRemovingFrom:nil];
    }
    NSMutableArray *paths = [NSMutableArray array];
    for (NSArray *lineage in lineages) {
        NSIndexPath *p = [self _finchPathOfLineage:lineage];
        if (p)
            [paths addObject:p];
    }
    [self _finchSelect:paths avoidingEmpty:_tc.avoidsEmpty notifying:NO];
    [self _finchDid:TC_ALL];
}

- (void)rearrangeObjects
{
    [self discardEditing];
    [self _finchPrepareTree];
}

/* A node's object said its children, their count or being a leaf changed. */
- (void)_finchModelChangedOfNode:(NSTreeControllerTreeNode *)node keyPath:(NSString *)keyPath
{
    id object = [node representedObject];
    if ([self _finchIsManaged] && [object respondsToSelector:@selector(isFault)] && [object isFault])
        return;
    NSMutableArray *paths = [[_selectionPaths mutableCopy] autorelease];
    int leaf = [node _finchLeafState];
    BOOL leafChanged = [keyPath isEqualToString:node->_leafKeyPath];
    if (leafChanged && leaf == LEAF_YES && paths) {
        [node _finchUpdateRemovingFrom:paths];
    } else {
        [self _finchWill:TC_ARRANGED];
        if (node->_built)
            [node _finchUpdateRemovingFrom:paths];
        [self _finchDid:TC_ARRANGED];
    }
    if (node->_built && paths && !(leafChanged && leaf == LEAF_NO))
        [self setSelectionIndexPaths:paths];
}

- (NSArray *)sortDescriptors { return _sortDescriptors ?: @[]; }

- (void)setSortDescriptors:(NSArray *)descriptors
{
    if (_sortDescriptors == descriptors || (descriptors && [_sortDescriptors isEqualToArray:descriptors]))
        return;
    [self discardEditing];
    [self willChangeValueForKey:@"sortDescriptors"];
    [_sortDescriptors release];
    _sortDescriptors = [descriptors copy];
    if (_root) {
        NSArray *selected = [_selectionPaths count] ? [self selectedNodes] : nil;
        [self _finchWill:TC_ARRANGED];
        [_root sortWithSortDescriptors:_sortDescriptors ?: @[] recursively:YES];
        [self _finchDid:TC_ARRANGED];
        NSArray *paths = [selected valueForKey:@"indexPath"];
        if ([paths count] && ![paths isEqualToArray:_selectionPaths])
            [self _finchSelect:paths avoidingEmpty:NO notifying:YES];
    }
    [self didChangeValueForKey:@"sortDescriptors"];
    _FinchBinding *b = FinchBindingFor(self, NSSortDescriptorsBinding);
    if (b && !b->_pushing)
        [b push:_sortDescriptors];
}

#pragma mark Content

- (id)content
{
    if (!_childrenKeyPath)
        return nil;
    return _root ? [[[[_root representedObject] objectForKey:_childrenKeyPath] retain] autorelease] : [NSMutableArray array];
}

- (void)setContent:(id)content
{
    if (!content && [self _finchStoredContent] && ![[self _finchStoredContent] count])
        return;
    [self discardEditing];
    [self willChangeValueForKey:@"content"];
    if (![content isKindOfClass:[NSArray class]])
        content = !content                               ? [NSMutableArray array]
                  : [content isKindOfClass:[NSSet class]] ? [NSMutableArray arrayWithArray:[content allObjects]]
                                                          : [NSMutableArray arrayWithObject:content];
    [self _finchStoreContent:content];
    [self _finchPrepareTree];
    [self didChangeValueForKey:@"content"];
}

/* The content changed by the controller: in the bound object when it's bound (which says
   so in turn, setting the content), else in the array itself. */
- (void)_finchMutateContent:(void (^)(NSMutableArray *objects))change
{
    _FinchBinding *b = FinchBindingFor(self, NSContentArrayBinding) ?: FinchBindingFor(self, NSContentSetBinding);
    if (!b || !b->_observed) {
        change([self _finchStoredContent]);
        return;
    }
    _tc.contentCameBack = 0;
    id value = [b rawValue];
    if ([value isKindOfClass:[NSSet class]] || [value isKindOfClass:[NSOrderedSet class]])
        FinchMutateRelationship(b->_observed, b->_keyPath, value, change);
    else
        change([b->_observed mutableArrayValueForKeyPath:b->_keyPath]);
    if (!_tc.contentCameBack) {
        id now = [b rawValue];
        now = NSIsControllerMarker(now) || !now ? [NSMutableArray array] : [now isKindOfClass:[NSArray class]] ? now : FinchContentArray(now);
        [self _finchStoreContent:now];
        [[_root representedObject] setObject:now forKey:_childrenKeyPath];
    }
}

/* (each object is notified on its own; one whose parent isn't there goes to the root) */
- (void)insertObject:(id)object atArrangedObjectIndexPath:(NSIndexPath *)path
{
    [self _finchRaiseWithoutChildrenKey];
    [self discardEditing];
    NSArray *paths = @[ path ];
    NSTreeControllerTreeNode *parent = [self _finchNodeAtPath:parent_path(path)] ?: _root;
    NSTreeControllerTreeNode *node = [[[NSTreeControllerTreeNode alloc] initWithRepresentedObject:object controller:self] autorelease];
    [parent _finchCheckInsertionAtIndex:last_index(path)]; /* (raises before anything is notified) */
    [self _finchWill:TC_ALL];
    @try {
        [[parent mutableChildNodes] insertObject:node atIndex:last_index(path)];
        if (_tc.selectsInserted)
            [self _finchSelect:paths avoidingEmpty:NO notifying:NO];
    } @finally {
        [self _finchDid:TC_ALL];
    }
}

- (void)insertObjects:(NSArray *)objects atArrangedObjectIndexPaths:(NSArray<NSIndexPath *> *)paths
{
    for (NSUInteger i = 0; i < [objects count]; i++)
        [self insertObject:[objects objectAtIndex:i] atArrangedObjectIndexPath:[paths objectAtIndex:i]];
}

/* Where the selection goes when all of it was removed: to what took the first one's place. */
- (NSIndexPath *)_finchPathInPlaceOf:(NSIndexPath *)path
{
    NSIndexPath *up = parent_path(path);
    NSTreeNode *parent = up ? [self _finchNodeAtPath:up] : _root;
    NSUInteger count = [[parent childNodes] count];
    if (count)
        return path_by_adding(up, MIN(last_index(path), count - 1));
    return up;
}

- (void)removeObjectsAtArrangedObjectIndexPaths:(NSArray<NSIndexPath *> *)paths
{
    if (![paths count])
        return;
    [self _finchRaiseWithoutChildrenKey];
    [self discardEditing];
    paths = [[paths copy] autorelease];
    NSArray *was = [[_selectionPaths retain] autorelease]; /* (bound content coming back moves it) */
    [self _finchWill:TC_ALL];
    @try {
        NSMutableArray *deleted = [self _finchDeletesRemovedObjects] ? [NSMutableArray array] : nil;
        for (NSIndexPath *p in [paths reverseObjectEnumerator]) {
            NSTreeNode *node = [self _finchNodeAtPath:p], *parent = [node parentNode] ?: _root;
            if ([node representedObject])
                [deleted addObject:[node representedObject]];
            [[parent mutableChildNodes] removeObjectAtIndex:last_index(p)];
        }
        [self _finchDeleteObjects:deleted];
        if (was) {
            NSMutableArray *left = [[was mutableCopy] autorelease];
            [left removeObjectsInArray:paths];
            if ([left count]) {
                [self _finchSelect:left avoidingEmpty:_tc.avoidsEmpty notifying:NO];
            } else if (![[_root childNodes] count]) {
                [self _finchSelect:nil avoidingEmpty:NO notifying:NO];
            } else if (_tc.avoidsEmpty) {
                NSIndexPath *p = [self _finchPathInPlaceOf:paths[0]];
                [self _finchSelect:p ? @[ p ] : nil avoidingEmpty:YES notifying:NO];
            }
        }
    } @finally {
        [self _finchDid:TC_ALL];
    }
}

- (void)removeObjectAtArrangedObjectIndexPath:(NSIndexPath *)path
{
    [self removeObjectsAtArrangedObjectIndexPaths:[NSArray arrayWithObject:path]];
}

/* The nodes leave their parents and go, in order, to the index path's parent from its
   last index on. The selection follows its nodes. */
- (void)moveNodes:(NSArray<NSTreeNode *> *)nodes toIndexPath:(NSIndexPath *)path
{
    [self _finchWill:TC_ARRANGED | TC_PATHS];
    _tc.moving = 1;
    @try {
        NSArray *selected = [self selectedNodes];
        NSTreeControllerTreeNode *target = parent_path(path) ? [self _finchNodeAtPath:parent_path(path)] : _root;
        NSUInteger at = [path length] ? last_index(path) : [[_root childNodes] count];
        for (NSTreeNode *node in target ? nodes : nil) {
            NSMutableArray *children = [target mutableChildNodes];
            [[node retain] autorelease];
            NSUInteger was = [node parentNode] == target ? [[target childNodes] indexOfObjectIdenticalTo:node] : NSNotFound;
            if (was == at) /* (there already; the next one goes to the same index, as Apple's) */
                continue;
            if (was != NSNotFound) {
                if (was < at)
                    at--;
                [children removeObjectAtIndex:was];
            }
            [children insertObject:node atIndex:at++];
        }
        [self _finchSelect:[selected valueForKey:@"indexPath"] avoidingEmpty:NO notifying:NO];
    } @finally {
        _tc.moving = 0;
        [self _finchDid:TC_ARRANGED | TC_PATHS];
    }
}

- (void)moveNode:(NSTreeNode *)node toIndexPath:(NSIndexPath *)path
{
    [self moveNodes:node ? @[ node ] : @[] toIndexPath:path];
}

#pragma mark Selection

- (NSArray<NSIndexPath *> *)selectionIndexPaths { return [[_selectionPaths retain] autorelease] ?: @[]; }
- (NSIndexPath *)selectionIndexPath { return [_selectionPaths firstObject]; }

- (NSArray<NSTreeNode *> *)selectedNodes
{
    NSMutableArray *nodes = [NSMutableArray array];
    for (NSIndexPath *p in _selectionPaths) {
        NSTreeNode *n = [self _finchNodeAtPath:p];
        if (n)
            [nodes addObject:n];
    }
    return nodes;
}

- (NSArray *)selectedObjects { return [[self selectedNodes] valueForKey:@"representedObject"]; }

/* (the paths are kept as given; nothing happens, or is posted, when there were none
   and are none) */
- (BOOL)_finchSelect:(NSArray *)paths avoidingEmpty:(BOOL)avoid notifying:(BOOL)notify
{
    if (![paths count] && avoid && [[_root childNodes] count])
        paths = @[ [NSIndexPath indexPathWithIndex:0] ];
    if (![paths count] && !_selectionPaths)
        return YES;
    if (![self commitEditing])
        return NO;
    if (notify)
        [self _finchWill:TC_OBJECTS | TC_PATHS];
    NSArray *old = _selectionPaths;
    _selectionPaths = [paths count] ? [paths copy] : nil;
    [old release];
    if (notify)
        [self _finchDid:TC_OBJECTS | TC_PATHS];
    _FinchBinding *b = FinchBindingFor(self, NSSelectionIndexPathsBinding);
    if (b && !b->_pushing)
        [b push:[self selectionIndexPaths]];
    return YES;
}

- (BOOL)setSelectionIndexPaths:(NSArray<NSIndexPath *> *)paths { return [self _finchSelect:paths avoidingEmpty:NO notifying:YES]; }
- (BOOL)setSelectionIndexPath:(NSIndexPath *)path { return [self setSelectionIndexPaths:path ? @[ path ] : @[]]; }

- (BOOL)addSelectionIndexPaths:(NSArray<NSIndexPath *> *)paths
{
    return [self setSelectionIndexPaths:[[self selectionIndexPaths] arrayByAddingObjectsFromArray:paths ?: @[]]];
}

- (BOOL)removeSelectionIndexPaths:(NSArray<NSIndexPath *> *)paths
{
    NSMutableArray *left = [[[self selectionIndexPaths] mutableCopy] autorelease];
    [left removeObjectsInArray:paths ?: @[]];
    return [self setSelectionIndexPaths:left];
}

#pragma mark Adding and removing

/* (a count key path makes the tree read-only: the controller can't change the count) */
- (BOOL)_finchCanChange { return !_countKeyPath && [self _finchCanModifyManagedContent] && [self isEditable]; }
- (BOOL)canAdd { return [self _finchCanChange]; }
- (BOOL)canInsert { return [self _finchCanChange]; }
- (BOOL)canRemove { return [self _finchCanChange] && [_selectionPaths count] > 0; }
- (BOOL)canAddChild { return [self canInsertChild]; }

/* (with a leaf key path, only under a node that isn't one, whether editable or not) */
- (BOOL)canInsertChild
{
    if (![self _finchCanModifyManagedContent])
        return NO;
    NSTreeNode *node = [[self arrangedObjects] descendantNodeAtIndexPath:[self selectionIndexPath] ?: [NSIndexPath indexPathWithIndex:0]];
    if ([self leafKeyPathForNode:node])
        return node && ![node isLeaf];
    return ![self countKeyPathForNode:node] && [self isEditable];
}

/* The end of the selected object's siblings, or of its children. */
- (NSIndexPath *)_finchPathForAdding:(BOOL)child
{
    NSIndexPath *p = [self selectionIndexPath];
    if (!child)
        p = parent_path(p);
    NSTreeNode *parent = p ? [self _finchNodeAtPath:p] : _root;
    return path_by_adding(p, [[parent childNodes] count]);
}

- (void)addObject:(id)object { [self insertObject:object atArrangedObjectIndexPath:[self _finchPathForAdding:NO]]; }

- (void)removeObject:(id)object
{
    [NSException raise:NSInvalidArgumentException format:@"%@ does not implement removeObject:", [self className]];
}

/* The entity of the objects that go at a level of the tree: the selected object's own for
   a sibling; for a child, what the children relationship leads to. */
- (NSEntityDescription *)_finchEntityForNewChild:(BOOL)child
{
    id object = [[self _finchNodeAtPath:[self selectionIndexPath] ?: [NSIndexPath indexPathWithIndex:0]] representedObject];
    if (![object respondsToSelector:@selector(entity)])
        return [[self _finchManagedProxy] _finchEntity];
    NSEntityDescription *entity = [(NSManagedObject *)object entity];
    if (child)
        for (NSString *key in [_childrenKeyPath componentsSeparatedByString:@"."])
            entity = [[[entity relationshipsByName] objectForKey:key] destinationEntity];
    return entity ?: [[self _finchManagedProxy] _finchEntity];
}

- (id)newObject
{
    if (![self _finchIsManaged])
        return [super newObject];
    return [[self _finchManagedProxy] _finchNewObjectOfEntity:[self _finchEntityForNewChild:NO]];
}

- (id)newChildObject
{
    if (![self _finchIsManaged])
        return [super newObject];
    return [[self _finchManagedProxy] _finchNewObjectOfEntity:[self _finchEntityForNewChild:YES]];
}

- (void)_finchDeferredAdd
{
    if (![self canAdd])
        return;
    id o = [[self newObject] autorelease];
    [self addObject:o];
}

- (void)_finchDeferredInsert
{
    if (![self canInsert])
        return;
    id o = [[self newObject] autorelease];
    [self insertObject:o atArrangedObjectIndexPath:[self selectionIndexPath] ?: [NSIndexPath indexPathWithIndex:0]];
}

- (void)_finchDeferredAddChild
{
    if (![self canAddChild])
        return;
    id o = [[self newChildObject] autorelease];
    [self insertObject:o atArrangedObjectIndexPath:[self _finchPathForAdding:YES]];
}

- (void)_finchDeferredInsertChild
{
    if (![self canInsertChild])
        return;
    id o = [[self newChildObject] autorelease];
    [self insertObject:o atArrangedObjectIndexPath:path_by_adding([self selectionIndexPath], 0)];
}

- (void)_finchLater:(SEL)action allowed:(BOOL)allowed
{
    if (allowed && [self commitEditing])
        [self performSelector:action withObject:nil afterDelay:0];
}

- (IBAction)add:(id)sender { [self _finchLater:@selector(_finchDeferredAdd) allowed:[self canAdd]]; }
- (IBAction)insert:(id)sender { [self _finchLater:@selector(_finchDeferredInsert) allowed:[self canInsert]]; }
- (IBAction)addChild:(id)sender { [self _finchLater:@selector(_finchDeferredAddChild) allowed:[self canAddChild]]; }
- (IBAction)insertChild:(id)sender { [self _finchLater:@selector(_finchDeferredInsertChild) allowed:[self canInsertChild]]; }

- (IBAction)remove:(id)sender
{
    if ([self canRemove])
        [self removeObjectsAtArrangedObjectIndexPaths:[self selectionIndexPaths]];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item
{
    SEL a = [item action];
    if (a == @selector(insert:))
        return [self canInsert];
    if (a == @selector(addChild:))
        return [self canAddChild];
    if (a == @selector(insertChild:))
        return [self canInsertChild];
    return [super validateUserInterfaceItem:item];
}

#pragma mark Core Data

- (void)prepareContent
{
    if ([self _finchIsManaged]) {
        [super prepareContent];
        return;
    }
    id o = [[self newObject] autorelease];
    [self setContent:[NSMutableArray arrayWithObject:o]];
}

- (NSFetchRequest *)defaultFetchRequest { return [[self _finchManagedProxy] _finchRequestWithSortDescriptors:nil limit:0]; }
- (NSArray *)_finchPrefetchKeyPaths { return _childrenKeyPath ? @[ _childrenKeyPath ] : nil; }

- (void)_finchSetFetched:(NSArray *)objects merge:(BOOL)merge
{
    if (merge)
        [self _finchMatchingInserted:[NSSet setWithArray:objects] deleted:nil refreshed:nil];
    else
        [self setContent:[self usesLazyFetching] ? objects : [NSMutableArray arrayWithArray:objects]];
}

- (BOOL)_finchHoldsCollection { return YES; }

#pragma mark Bindings

- (BOOL)_finchHandlesBinding:(NSString *)binding
{
    return [@[ NSContentArrayBinding, NSContentSetBinding, NSSelectionIndexPathsBinding, NSSortDescriptorsBinding ] containsObject:binding] ||
           [super _finchHandlesBinding:binding];
}

- (Class)_finchValueClassForBinding:(NSString *)binding
{
    if ([binding isEqualToString:NSSelectionIndexPathsBinding] || [binding isEqualToString:NSSortDescriptorsBinding])
        return [NSArray class];
    return [super _finchValueClassForBinding:binding];
}

- (NSDictionary *)_finchDefaultOptionsForBinding:(NSString *)binding
{
    NSDictionary *options = [super _finchDefaultOptionsForBinding:binding];
    if (![binding isEqualToString:NSSelectionIndexPathsBinding] && ![binding isEqualToString:NSSortDescriptorsBinding])
        return options;
    NSMutableDictionary *d = [[options mutableCopy] autorelease];
    d[NSAlwaysPresentsApplicationModalAlertsBindingOption] = @NO;
    d[NSValidatesImmediatelyBindingOption] = @NO;
    return d;
}

- (void)_finchBindingChanged:(_FinchBinding *)b
{
    NSString *name = b->_name;
    int kind;
    id v = [b valueWithKind:&kind];
    if (NSIsControllerMarker(v))
        v = nil;
    if ([@[ NSContentArrayBinding, NSContentSetBinding, NSContentObjectBinding ] containsObject:name]) {
        if (_tc.moving)
            return;
        _tc.contentCameBack = 1;
        [self setContent:v];
        return;
    }
    if ([name isEqualToString:NSSelectionIndexPathsBinding]) {
        b->_pushing = YES;
        [self setSelectionIndexPaths:[v isKindOfClass:[NSArray class]] ? v : @[]];
        b->_pushing = NO;
        return;
    }
    if ([name isEqualToString:NSSortDescriptorsBinding]) {
        b->_pushing = YES;
        [self setSortDescriptors:[v isKindOfClass:[NSArray class]] ? v : nil];
        b->_pushing = NO;
        return;
    }
    [super _finchBindingChanged:b];
}

@end
