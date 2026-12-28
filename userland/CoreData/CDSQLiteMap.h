/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How a model is laid out in an SQLite store, as macOS lays it out: a table for each root entity
 * with its subentities' columns, a column for each attribute (a composite's leaves each have
 * one) and to-one relationship, and a table for each many-to-many relationship.
 */
#import "CDInternal.h"

typedef enum { CDColumnAttribute, CDColumnToOne, CDColumnEntity, CDColumnOrder } CDColumnKind;

@interface CDColumn : NSObject {
@public
    CDColumnKind kind;
    NSString *name;
    NSString *type;
    NSString *key;       /* the property's name; "place.city" for a composite's leaf; "Owner>name" for a
                            to-many relationship without an inverse, whose column is in the other table;
                            with "#ent" or "#fok" for the entity and order beside a relationship */
    NSString *property;  /* the property it is of, nil for another entity's */
    NSArray *path;       /* the keys within a composite's value */
    NSAttributeDescription *attribute;
    NSRelationshipDescription *relationship;
}
- (BOOL)isExternal; /* long data is kept in files of its own */
@end

@interface CDJoin : NSObject {
@public
    NSString *table;
    NSString *ownerColumn, *otherColumn;       /* the owner's keys, and those of what it is related to */
    NSString *ownerOrder, *otherOrder;         /* the owners' order in the other, the others' in the owner; or nil */
    NSString *ownerEntity, *relationship, *otherEntity, *inverse;
    BOOL reflexive;
}
@end

@interface CDEntityMap : NSObject {
@public
    NSEntityDescription *entity;
    NSInteger entityID;
    NSString *table;
    CDEntityMap *root;           /* not retained */
    NSArray *columns;            /* inherited ones first, in the order of history's bits */
    NSDictionary *byKey;
    NSDictionary *joins;         /* relationship → CDJoin */
    NSArray *toMany;             /* the relationships without a column, in the order of history's bits */
    NSArray *preserved;          /* the attributes whose values history keeps when an object is deleted */
}
- (CDColumn *)columnForKey:(NSString *)key;
- (NSData *)bitsForProperties:(NSSet *)names;
- (NSSet *)propertiesForBits:(NSData *)bits;
@end

@interface CDStoreMap : NSObject {
@public
    NSDictionary *byName;        /* entity's name → CDEntityMap */
    NSDictionary *byID;
    NSArray *entities;           /* CDEntityMaps in the order of their ids */
    NSArray *joins;
}
+ (CDStoreMap *)mapForModel:(NSManagedObjectModel *)model configuration:(NSString *)configuration ids:(NSDictionary *)ids tables:(NSSet *)existing;
- (NSArray *)tableStatements;
- (NSArray *)indexStatements;
- (NSUInteger)tombstoneCount;
@end

NSString *CDQuote(NSString *value);
