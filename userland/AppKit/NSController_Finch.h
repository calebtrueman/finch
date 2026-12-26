/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the controllers (NSController.m), the tree controller (NSTreeController.m) and
 * their Core Data side (NSManagedProxy.m) share.
 */
#ifndef NSCONTROLLER_FINCH_H
#define NSCONTROLLER_FINCH_H

#import "NSKeyValueBinding_Finch.h"
#import <CoreData/CoreData.h>

/* A controller's Core Data configuration, archived under "_NSManagedProxy" as Apple's:
   the context, the entity's name and the fetch predicate. It makes the fetch requests,
   the new objects, and tells the controller when the context's objects change. */
FINCH_PRIVATE @interface _NSManagedProxy : NSObject <NSCoding> {
@public
    NSObjectController *_controller; /* not retained */
}
@property (nonatomic, retain) NSManagedObjectContext *managedObjectContext;
@property (nonatomic, copy) NSString *entityName;
@property (nonatomic, copy) NSPredicate *fetchPredicate;
/* (both raise when there's no context, or no such entity) */
- (NSManagedObjectContext *)_finchContext;
- (NSManagedObjectModel *)_finchModel;
- (NSEntityDescription *)_finchEntity;
- (BOOL)_finchEntityUsable:(NSEntityDescription *)entity;
- (NSFetchRequest *)_finchRequestWithSortDescriptors:(NSArray *)descriptors limit:(NSUInteger)limit;
/* Those of the descriptors a store can sort by, up to the first it can't. */
- (NSArray *)_finchUsableSortDescriptors:(NSArray *)descriptors;
- (id)_finchNewObjectOfEntity:(NSEntityDescription *)entity;
/* The objects a fetch gave, or an array of them that makes each when asked for. */
- (NSArray *)_finchObjectsFromFetch:(NSArray *)results;
@end

@interface NSObjectController (FinchShared)
- (id)_finchStoredContent;
- (void)_finchStoreContent:(id)content;
- (void)_finchObjectsChanged;
- (BOOL)_finchContentIsBound;
/* Entity mode: an entity name, or a nib made for one. */
- (BOOL)_finchIsManaged;
- (BOOL)_finchCanModifyManagedContent;
- (_NSManagedProxy *)_finchManagedProxy;
/* Whether removing objects deletes them from the context too: always for a controller's
   own content, for bound content by NSDeletesObjectsOnRemoveBindingsOption. */
- (BOOL)_finchDeletesRemovedObjects;
- (void)_finchDeleteObjects:(NSArray *)objects;
/* The context's objects that match changed: into the content, out of it, or refreshed. */
- (void)_finchMatchingInserted:(NSSet *)inserted deleted:(NSSet *)deleted refreshed:(NSSet *)refreshed;
- (void)_finchPostAllChanged;
- (BOOL)_finchFollowsContext;
- (NSArray *)_finchPrefetchKeyPaths;
- (NSArray *)_finchEditableKeys;
- (_NSManagedProxy *)_finchManagedProxyIfAny;
- (BOOL)_finchHasFetched;
- (void)_finchSetHasFetched;
- (void)_finchSetFetched:(NSArray *)objects merge:(BOOL)merge;
- (void)_finchFollowContext:(BOOL)on;
- (void)_finchContextChanged:(NSNotification *)note;
- (void)_finchStoresChanged:(NSNotification *)note;
- (BOOL)_finchHoldsCollection; /* (an array or tree controller) */
@end

/* The objects of a collection as an array (one object is an array of it). */
FINCH_PRIVATE NSArray *FinchContentArray(id content);
/* Adds and removes objects of a set or ordered set relationship as `change` does to an array. */
FINCH_PRIVATE void FinchMutateRelationship(id object, NSString *keyPath, id value, void (^change)(NSMutableArray *objects));

#endif
