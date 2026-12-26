/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSTreeNode: a node of a tree, holding an object; its children are nodes too. A node
 * added under another leaves the parent it had, as Apple's does; a node with no
 * children is a leaf. NSTreeController's nodes are a subclass (NSTreeController.m).
 */
#import <AppKit/AppKit.h>
#import "NSTreeNode_Finch.h"

@implementation NSTreeNode {
    id _representedObject;
    NSTreeNode *_parent; /* (not retained: the parent holds its children) */
    NSMutableArray *_children;
}

+ (instancetype)treeNodeWithRepresentedObject:(id)modelObject
{
    return [[[self alloc] initWithRepresentedObject:modelObject] autorelease];
}

- (instancetype)initWithRepresentedObject:(id)modelObject
{
    if ((self = [super init]))
        _representedObject = [modelObject retain];
    return self;
}

- (instancetype)init
{
    return [self initWithRepresentedObject:nil];
}

- (void)dealloc
{
    for (NSTreeNode *c in _children)
        c->_parent = nil;
    [_children release];
    [_representedObject release];
    [super dealloc];
}

- (id)representedObject { return _representedObject; }
- (NSTreeNode *)parentNode { return _parent; }
- (BOOL)isLeaf { return [[self childNodes] count] == 0; }

#pragma mark Children

- (NSMutableArray *)_finchChildStorage { return _children; }

/* (the stored array itself, as Apple's: it changes with the node) */
- (NSArray *)childNodes
{
    if (!_children)
        _children = [[NSMutableArray alloc] init];
    return [[_children retain] autorelease];
}

- (NSMutableArray *)mutableChildNodes
{
    return [self mutableArrayValueForKey:@"childNodes"];
}

- (NSUInteger)countOfChildNodes { return [[self childNodes] count]; }
- (id)objectInChildNodesAtIndex:(NSUInteger)index { return [[self childNodes] objectAtIndex:index]; }

/* (an index past the end raises, as an array's; the node leaves another parent it had,
   which notifies it, but added again to its own it's there twice) */
- (void)_finchInsertChild:(NSTreeNode *)child atIndex:(NSUInteger)index
{
    if (!_children)
        _children = [[NSMutableArray alloc] init];
    if (!child || index > [_children count]) /* (raises, before anything moved) */
        [_children insertObject:child atIndex:index];
    [child retain];
    NSTreeNode *old = child->_parent;
    if (old && old != self) {
        NSUInteger at = [old->_children indexOfObjectIdenticalTo:child];
        if (at != NSNotFound)
            [[old mutableChildNodes] removeObjectAtIndex:at];
    }
    [_children insertObject:child atIndex:index];
    child->_parent = self;
    [child release];
}

- (void)_finchRemoveChildAtIndex:(NSUInteger)index
{
    NSTreeNode *child = [_children objectAtIndex:index];
    if (child->_parent == self)
        child->_parent = nil;
    [_children removeObjectAtIndex:index];
}

- (void)_finchSetChildren:(NSArray *)children
{
    NSArray *keep = [[children copy] autorelease];
    for (NSTreeNode *c in _children)
        if (![keep containsObject:c])
            c->_parent = nil;
    for (NSTreeNode *c in keep)
        if (c->_parent && c->_parent != self) {
            NSUInteger at = [c->_parent->_children indexOfObjectIdenticalTo:c];
            if (at != NSNotFound)
                [c->_parent _finchRemoveChildAtIndex:at];
        }
    [_children release];
    _children = [keep count] ? [keep mutableCopy] : nil;
    for (NSTreeNode *c in _children)
        c->_parent = self;
}

- (void)insertObject:(NSTreeNode *)node inChildNodesAtIndex:(NSUInteger)index { [self _finchInsertChild:node atIndex:index]; }
- (void)removeObjectFromChildNodesAtIndex:(NSUInteger)index { [self _finchRemoveChildAtIndex:index]; }

#pragma mark Paths and sorting

- (NSIndexPath *)indexPath
{
    NSMutableArray *indexes = [NSMutableArray array];
    for (NSTreeNode *n = self; n->_parent; n = n->_parent)
        [indexes insertObject:@([n->_parent->_children indexOfObjectIdenticalTo:n]) atIndex:0];
    NSUInteger count = [indexes count], *buf = malloc((count ?: 1) * sizeof *buf);
    for (NSUInteger i = 0; i < count; i++)
        buf[i] = [indexes[i] unsignedIntegerValue];
    NSIndexPath *p = [NSIndexPath indexPathWithIndexes:buf length:count];
    free(buf);
    return p;
}

- (NSTreeNode *)descendantNodeAtIndexPath:(NSIndexPath *)indexPath
{
    NSTreeNode *n = [indexPath length] ? self : nil;
    for (NSUInteger i = 0; n && i < [indexPath length]; i++) {
        NSArray *kids = [n childNodes];
        NSUInteger at = [indexPath indexAtPosition:i];
        n = at < [kids count] ? kids[at] : nil;
    }
    return n;
}

/* (the descriptors' keys are the represented objects') */
static NSArray *
node_descriptors(NSArray *sortDescriptors)
{
    NSMutableArray *out = [NSMutableArray array];
    for (NSSortDescriptor *d in sortDescriptors) {
        NSString *key = d.key ? [@"representedObject." stringByAppendingString:d.key] : @"representedObject";
        NSSortDescriptor *n = d.comparator && !d.selector
                                  ? [NSSortDescriptor sortDescriptorWithKey:key ascending:d.ascending comparator:d.comparator]
                                  : [NSSortDescriptor sortDescriptorWithKey:key ascending:d.ascending selector:d.selector];
        [out addObject:n];
    }
    return out;
}

NSArray *FinchTreeNodeSortDescriptors(NSArray *sortDescriptors) { return node_descriptors(sortDescriptors); }

- (void)sortWithSortDescriptors:(NSArray<NSSortDescriptor *> *)sortDescriptors recursively:(BOOL)recursively
{
    NSArray *kids = [self childNodes];
    if ([sortDescriptors count] && [kids count] > 1) {
        [self willChangeValueForKey:@"childNodes"];
        [self _finchSetChildren:[kids sortedArrayUsingDescriptors:node_descriptors(sortDescriptors)]];
        [self didChangeValueForKey:@"childNodes"];
    }
    if (recursively)
        for (NSTreeNode *c in [self childNodes])
            [c sortWithSortDescriptors:sortDescriptors recursively:YES];
}

/* As Apple's: the node, then its children by index (with returns, not newlines). */
- (NSString *)description
{
    NSMutableString *s = [NSMutableString stringWithFormat:@"<%@: %p>, child nodes {", [self class], self];
    NSArray *kids = [self childNodes];
    for (NSUInteger i = 0; i < [kids count]; i++)
        [s appendFormat:@"\r\t%lu:%@", (unsigned long)i, kids[i]];
    [s appendString:[kids count] ? @"\r}" : @"}"];
    return s;
}

@end
