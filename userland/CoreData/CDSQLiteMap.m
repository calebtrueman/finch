/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#import "CDSQLiteMap.h"

NSString *CDQuote(NSString *value) {
    return [NSString stringWithFormat:@"\"%@\"", [value stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
}

@implementation CDColumn
- (BOOL)isExternal {
    return kind == CDColumnAttribute && attribute.attributeType == NSBinaryDataAttributeType && attribute.allowsExternalBinaryDataStorage;
}
- (void)dealloc {
    [name release]; [type release]; [key release]; [property release]; [path release]; [attribute release]; [relationship release];
    [super dealloc];
}
@end

@implementation CDJoin
- (void)dealloc {
    [table release]; [ownerColumn release]; [otherColumn release]; [ownerOrder release]; [otherOrder release];
    [ownerEntity release]; [relationship release]; [otherEntity release]; [inverse release];
    [super dealloc];
}
@end

@implementation CDEntityMap
- (void)dealloc {
    [entity release]; [table release]; [columns release]; [byKey release]; [joins release]; [toMany release]; [preserved release];
    [super dealloc];
}
- (CDColumn *)columnForKey:(NSString *)key { return [byKey objectForKey:key]; }
- (NSData *)bitsForProperties:(NSSet *)names {
    NSUInteger count = columns.count + toMany.count;
    NSMutableData *bits = [NSMutableData dataWithLength:(count + 7) / 8];
    unsigned char *bytes = [bits mutableBytes];
    NSUInteger bit = 0;
    for (CDColumn *column in columns) {
        /* (a relationship without an inverse has its column in the other's table, told by its key) */
        if ([names containsObject:column->property ?: column->key]) bytes[bit / 8] |= 0x80 >> (bit % 8);
        bit++;
    }
    for (NSString *name in toMany) {
        if ([names containsObject:name]) bytes[bit / 8] |= 0x80 >> (bit % 8);
        bit++;
    }
    return bits;
}
- (NSSet *)propertiesForBits:(NSData *)bits {
    NSMutableSet *set = [NSMutableSet set];
    NSDictionary *properties = entity.propertiesByName;
    const unsigned char *bytes = [bits bytes];
    NSUInteger bit = 0, length = bits.length;
    for (CDColumn *column in columns) {
        if (bit / 8 < length && (bytes[bit / 8] & (0x80 >> (bit % 8))) && column->property) {
            /* (a composite is told by its elements) */
            id property = column->path ? column->attribute : [properties objectForKey:column->property];
            if (property) [set addObject:property];
        }
        bit++;
    }
    for (NSString *name in toMany) {
        if (bit / 8 < length && (bytes[bit / 8] & (0x80 >> (bit % 8))) && [properties objectForKey:name]) [set addObject:[properties objectForKey:name]];
        bit++;
    }
    return set;
}
@end

static NSString *CDColumnType(NSAttributeDescription *attribute) {
    switch (attribute.attributeType) {
        case NSInteger16AttributeType:
        case NSInteger32AttributeType:
        case NSInteger64AttributeType:
        case NSBooleanAttributeType: return @"INTEGER";
        case NSFloatAttributeType:
        case NSDoubleAttributeType: return @"FLOAT";
        case NSDecimalAttributeType: return @"DECIMAL";
        case NSDateAttributeType: return @"TIMESTAMP";
        case NSUUIDAttributeType:
        case NSBinaryDataAttributeType:
        case NSTransformableAttributeType: return @"BLOB";
        default: return @"VARCHAR";
    }
}

/* A table's columns are in the order of their types. */
static int CDColumnRank(CDColumn *column) {
    if (column->kind != CDColumnAttribute) return 0;
    switch (column->attribute.attributeType) {
        case NSInteger16AttributeType:
        case NSInteger32AttributeType:
        case NSInteger64AttributeType:
        case NSBooleanAttributeType: return 0;
        case NSDoubleAttributeType:
        case NSFloatAttributeType: return 1;
        case NSDateAttributeType: return 2;
        case NSDecimalAttributeType: return 3;
        case NSStringAttributeType: return 4;
        case NSUUIDAttributeType: return 5;
        case NSURIAttributeType: return 6;
        case NSTransformableAttributeType: return 7;
        default: return 8;
    }
}

static NSString *CDUniqueName(NSMutableSet *used, NSString *base) {
    NSString *name = base;
    for (int i = 1; [used containsObject:name]; i++) name = [NSString stringWithFormat:@"%@%d", base, i];
    [used addObject:name];
    return name;
}

static CDColumn *CDMakeColumn(CDColumnKind kind, NSMutableSet *used, NSString *base, NSString *type, NSString *key, NSString *property) {
    CDColumn *column = [[[CDColumn alloc] init] autorelease];
    column->kind = kind;
    column->name = [CDUniqueName(used, base) copy];
    column->type = [type copy];
    column->key = [key copy];
    column->property = [property copy];
    return column;
}

static NSArray *CDSortedByName(NSArray *things) {
    return [things sortedArrayUsingComparator:^NSComparisonResult(id a, id b) { return [[a name] compare:[b name] options:NSLiteralSearch]; }];
}

static BOOL CDDeclares(NSEntityDescription *entity, NSPropertyDescription *property) {
    return ![entity.superentity.propertiesByName objectForKey:property.name];
}

static void CDAddLeaves(NSAttributeDescription *attribute, NSString *property, NSArray *path, NSMutableSet *used, NSMutableArray *columns) {
    if ([attribute isKindOfClass:[NSCompositeAttributeDescription class]]) {
        for (NSAttributeDescription *element in CDSortedByName([(NSCompositeAttributeDescription *)attribute elements]))
            CDAddLeaves(element, property, [path arrayByAddingObject:element.name], used, columns);
        return;
    }
    NSString *key = path.count ? [property stringByAppendingFormat:@".%@", [path componentsJoinedByString:@"."]] : property;
    CDColumn *column = CDMakeColumn(CDColumnAttribute, used, [@"Z" stringByAppendingString:[attribute.name uppercaseString]], CDColumnType(attribute), key, property);
    column->path = path.count ? [path copy] : nil;
    column->attribute = [attribute retain];
    [columns addObject:column];
}

@implementation CDStoreMap
- (void)dealloc {
    [byName release]; [byID release]; [entities release]; [joins release];
    [super dealloc];
}

static void CDAddEntities(NSArray *list, NSSet *allowed, NSMutableArray *into, CDEntityMap *root, NSDictionary *ids, NSInteger *next) {
    for (NSEntityDescription *entity in CDSortedByName(list)) {
        CDEntityMap *map = nil;
        if (!allowed || [allowed containsObject:entity.name]) {
            map = [[[CDEntityMap alloc] init] autorelease];
            map->entity = [entity retain];
            NSNumber *known = [ids objectForKey:entity.name];
            map->entityID = known ? [known integerValue] : (*next)++;
            map->root = root ?: map;
            map->table = [[@"Z" stringByAppendingString:[map->root->entity.name uppercaseString]] copy];
            [into addObject:map];
        }
        CDAddEntities(entity.subentities, allowed, into, root ?: map, ids, next);
    }
}

+ (CDStoreMap *)mapForModel:(NSManagedObjectModel *)model configuration:(NSString *)configuration ids:(NSDictionary *)ids tables:(NSSet *)existing {
    CDStoreMap *map = [[[CDStoreMap alloc] init] autorelease];
    NSSet *allowed = nil;
    NSArray *configured = configuration.length && ![configuration isEqualToString:@"PF_DEFAULT_CONFIGURATION_NAME"] ? [model entitiesForConfiguration:configuration] : nil;
    if (configured) allowed = [NSSet setWithArray:[configured valueForKey:@"name"]];
    NSMutableArray *roots = [NSMutableArray array], *maps = [NSMutableArray array];
    for (NSEntityDescription *entity in model.entities) if (!entity.superentity) [roots addObject:entity];
    NSInteger next = 1;
    for (NSNumber *number in [ids allValues]) if ([number integerValue] < 16000) next = MAX(next, [number integerValue] + 1);
    CDAddEntities(roots, allowed, maps, nil, ids, &next);
    NSMutableDictionary *names = [NSMutableDictionary dictionary], *numbers = [NSMutableDictionary dictionary];
    for (CDEntityMap *entity in maps) {
        [names setObject:entity forKey:entity->entity.name];
        [numbers setObject:entity forKey:[NSNumber numberWithInteger:entity->entityID]];
    }
    map->entities = [maps copy];
    map->byName = [names copy];
    map->byID = [numbers copy];

    /* Each entity's own columns: first its relationships', the entities and orders beside them, then its attributes'. */
    NSMutableDictionary *used = [NSMutableDictionary dictionary], *own = [NSMutableDictionary dictionary];
    for (CDEntityMap *entity in maps) {
        NSString *name = entity->entity.name;
        NSMutableSet *taken = [used objectForKey:entity->table];
        if (!taken) {
            taken = [NSMutableSet setWithObjects:@"Z_PK", @"Z_ENT", @"Z_OPT", nil];
            [used setObject:taken forKey:entity->table];
        }
        NSMutableArray *keys = [NSMutableArray array], *kinds = [NSMutableArray array], *orders = [NSMutableArray array], *attributes = [NSMutableArray array];
        NSMutableArray *toOne = [NSMutableArray array];
        for (NSRelationshipDescription *relationship in CDSortedByName([entity->entity.relationshipsByName allValues]))
            if (!relationship.isToMany && !relationship.isTransient && CDDeclares(entity->entity, relationship)) [toOne addObject:relationship];
        /* (to-many relationships to this entity without an inverse are in columns of its table) */
        for (CDEntityMap *owner in maps)
            for (NSRelationshipDescription *relationship in CDSortedByName([owner->entity.relationshipsByName allValues]))
                if (relationship.isToMany && !relationship.isTransient && !relationship.inverseRelationship && CDDeclares(owner->entity, relationship) &&
                    [relationship.destinationEntity.name isEqualToString:name])
                    [toOne addObject:relationship];
        for (NSRelationshipDescription *relationship in toOne) {
            BOOL hidden = relationship.isToMany;
            CDEntityMap *owner = hidden ? [names objectForKey:relationship.entity.name] : nil;
            NSString *upper = [relationship.name uppercaseString];
            NSString *base = hidden ? [NSString stringWithFormat:@"Z%ld%@", (long)(owner ? owner->entityID : 0), upper] : [@"Z" stringByAppendingString:upper];
            NSString *key = hidden ? [NSString stringWithFormat:@"%@>%@", relationship.entity.name, relationship.name] : relationship.name;
            NSString *property = hidden ? nil : relationship.name;
            CDColumn *column = CDMakeColumn(CDColumnToOne, taken, base, @"INTEGER", key, property);
            column->relationship = [relationship retain];
            [keys addObject:column];
            NSEntityDescription *other = hidden ? relationship.entity : relationship.destinationEntity;
            CDEntityMap *target = [names objectForKey:other.name];
            if (other.subentities.count && target) {
                column = CDMakeColumn(CDColumnEntity, taken, [NSString stringWithFormat:@"Z%ld_%@", (long)target->entityID, upper], @"INTEGER",
                                      [key stringByAppendingString:@"#ent"], property);
                column->relationship = [relationship retain];
                [kinds addObject:column];
            }
            if (hidden ? relationship.isOrdered : relationship.inverseRelationship.isToMany && relationship.inverseRelationship.isOrdered) {
                column = CDMakeColumn(CDColumnOrder, taken, [@"Z_FOK_" stringByAppendingString:hidden ? [base substringFromIndex:1] : upper], @"INTEGER",
                                      [key stringByAppendingString:@"#fok"], property);
                column->relationship = [relationship retain];
                [orders addObject:column];
            }
        }
        for (NSAttributeDescription *attribute in CDSortedByName([entity->entity.attributesByName allValues]))
            if (!attribute.isTransient && CDDeclares(entity->entity, attribute)) CDAddLeaves(attribute, attribute.name, [NSArray array], taken, attributes);
        [own setObject:[NSArray arrayWithObjects:keys, kinds, orders, attributes, nil] forKey:name];
    }
    for (CDEntityMap *entity in maps) {
        NSMutableArray *chain = [NSMutableArray array], *columns = [NSMutableArray array];
        for (NSEntityDescription *each = entity->entity; each; each = each.superentity) if ([own objectForKey:each.name]) [chain insertObject:each.name atIndex:0];
        for (NSUInteger part = 0; part < 4; part++)
            for (NSString *each in chain) [columns addObjectsFromArray:[[own objectForKey:each] objectAtIndex:part]];
        entity->columns = [columns copy];
        NSMutableDictionary *byKey = [NSMutableDictionary dictionary];
        for (CDColumn *column in columns) [byKey setObject:column forKey:column->key];
        entity->byKey = [byKey copy];
        NSMutableArray *preserved = [NSMutableArray array];
        for (NSAttributeDescription *attribute in CDSortedByName([entity->entity.attributesByName allValues]))
            if (attribute.preservesValueInHistoryOnDeletion && !attribute.isTransient && ![attribute isKindOfClass:[NSCompositeAttributeDescription class]])
                [preserved addObject:attribute.name];
        entity->preserved = [preserved copy];
    }

    /* The tables of the many-to-many relationships: a root entity's first, then its subentities'. */
    NSMutableDictionary *joined = [NSMutableDictionary dictionary];
    NSMutableArray *joins = [NSMutableArray array];
    NSMutableArray *order = [NSMutableArray array];
    for (CDEntityMap *entity in maps) if (entity->root == entity) [order addObject:entity];
    for (CDEntityMap *entity in maps) if (entity->root != entity) [order addObject:entity];
    for (CDEntityMap *first in order)
        for (NSRelationshipDescription *each in [first->entity.relationshipsByName allValues]) {
            CDEntityMap *owner = first;
            NSRelationshipDescription *relationship = each;
            NSRelationshipDescription *inverse = relationship.inverseRelationship;
            CDEntityMap *other = [names objectForKey:relationship.destinationEntity.name];
            if (!relationship.isToMany || !inverse.isToMany || !other || relationship.isTransient || !CDDeclares(owner->entity, relationship)) continue;
            NSString *key = [NSString stringWithFormat:@"%@>%@", owner->entity.name, relationship.name];
            NSString *back = [NSString stringWithFormat:@"%@>%@", other->entity.name, inverse.name];
            if ([joined objectForKey:key] || [joined objectForKey:back]) continue;
            NSString *mine = [NSString stringWithFormat:@"%ld%@", (long)owner->entityID, [relationship.name uppercaseString]];
            NSString *theirs = [NSString stringWithFormat:@"%ld%@", (long)other->entityID, [inverse.name uppercaseString]];
            /* (a store that is there may have named it after the other side) */
            if (existing && ![existing containsObject:[@"Z_" stringByAppendingString:mine]] && [existing containsObject:[@"Z_" stringByAppendingString:theirs]]) {
                CDEntityMap *swapped = other; NSRelationshipDescription *turned = inverse; NSString *text = theirs;
                other = owner; owner = swapped; inverse = relationship; relationship = turned; theirs = mine; mine = text;
            }
            CDJoin *join = [[[CDJoin alloc] init] autorelease];
            join->table = [[@"Z_" stringByAppendingString:mine] copy];
            join->reflexive = relationship == inverse;
            join->ownerEntity = [owner->entity.name copy];
            join->relationship = [relationship.name copy];
            join->otherEntity = [other->entity.name copy];
            join->inverse = [inverse.name copy];
            NSString *ownerName = [NSString stringWithFormat:@"%ld%@", (long)owner->entityID, [inverse.name uppercaseString]];
            NSString *otherName = [NSString stringWithFormat:@"%ld%@", (long)other->entityID, [relationship.name uppercaseString]];
            join->ownerColumn = [[@"Z_" stringByAppendingString:ownerName] copy];
            join->otherColumn = join->reflexive ? [@"REFLEXIVE" copy] : [[@"Z_" stringByAppendingString:otherName] copy];
            if (inverse.isOrdered && !join->reflexive) join->ownerOrder = [[@"Z_FOK_" stringByAppendingString:ownerName] copy];
            if (relationship.isOrdered) join->otherOrder = [[@"Z_FOK_" stringByAppendingString:otherName] copy];
            [joins addObject:join];
            [joined setObject:join forKey:[NSString stringWithFormat:@"%@>%@", join->ownerEntity, join->relationship]];
            [joined setObject:join forKey:[NSString stringWithFormat:@"%@>%@", join->otherEntity, join->inverse]];
        }
    map->joins = [joins copy];
    for (CDEntityMap *entity in maps) {
        NSMutableDictionary *mine = [NSMutableDictionary dictionary];
        NSMutableArray *single = [NSMutableArray array], *many = [NSMutableArray array];
        for (NSRelationshipDescription *relationship in [entity->entity.relationshipsByName allValues]) {
            if (!relationship.isToMany || relationship.isTransient) continue;
            CDJoin *join = nil;
            for (NSEntityDescription *each = entity->entity; each && !join; each = each.superentity)
                join = [joined objectForKey:[NSString stringWithFormat:@"%@>%@", each.name, relationship.name]];
            if (join) [mine setObject:join forKey:relationship.name];
            [join ? many : single addObject:relationship.name];
        }
        [single addObjectsFromArray:many];
        entity->toMany = [single copy];
        entity->joins = [mine copy];
    }
    return map;
}

- (NSArray *)rootMaps {
    NSMutableArray *roots = [NSMutableArray array];
    for (CDEntityMap *entity in entities) if (entity->root == entity) [roots addObject:entity];
    return roots;
}

- (NSArray *)tableStatements {
    NSMutableArray *statements = [NSMutableArray array];
    for (CDEntityMap *root in [self rootMaps]) {
        NSMutableArray *columns = [NSMutableArray array], *orders = [NSMutableArray array], *hidden = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        for (CDEntityMap *entity in entities) {
            if (entity->root != root) continue;
            NSMutableArray *keys = [NSMutableArray array];
            for (CDColumn *column in entity->columns) {
                if ([seen containsObject:column->name]) continue;
                [seen addObject:column->name];
                if (!column->property) [hidden addObject:column];
                else if (column->kind == CDColumnOrder) [orders addObject:column];
                else [column->kind == CDColumnAttribute ? columns : keys addObject:column];
            }
            /* the entity a relationship leads to follows its key */
            for (CDColumn *column in keys) {
                if (column->kind != CDColumnToOne) continue;
                [columns addObject:column];
                CDColumn *kind = [entity->byKey objectForKey:[column->key stringByAppendingString:@"#ent"]];
                if (kind) [columns addObject:kind];
            }
        }
        /* the places in ordered relationships come after every entity's own, then the columns of
           relationships that only the other entity has */
        [columns addObjectsFromArray:orders];
        for (CDColumn *column in hidden) {
            if (column->kind != CDColumnToOne) continue;
            [columns addObject:column];
            for (NSString *suffix in @[@"#ent", @"#fok"])
                for (CDColumn *each in hidden) if ([each->key isEqualToString:[column->key stringByAppendingString:suffix]]) [columns addObject:each];
        }
        NSMutableString *sql = [NSMutableString stringWithFormat:@"CREATE TABLE %@ ( Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER", root->table];
        for (int rank = 0; rank <= 8; rank++)
            for (CDColumn *column in columns)
                if (CDColumnRank(column) == rank) [sql appendFormat:@", %@ %@", column->name, column->type];
        [sql appendString:@" )"];
        [statements addObject:sql];
    }
    for (CDJoin *join in joins) {
        NSMutableString *sql = [NSMutableString stringWithFormat:@"CREATE TABLE %@ ( %@ INTEGER, %@ INTEGER", join->table, join->ownerColumn, join->otherColumn];
        if (join->ownerOrder && join->otherOrder) [sql appendFormat:@", %@ INTEGER, %@ INTEGER", join->ownerOrder, join->otherOrder];
        else if (join->ownerOrder || join->otherOrder) [sql appendFormat:@", %@ INTEGER", join->ownerOrder ?: join->otherOrder];
        [sql appendFormat:@", PRIMARY KEY (%@, %@) )", join->ownerColumn, join->otherColumn];
        [statements addObject:sql];
    }
    return statements;
}

- (NSArray *)indexStatements {
    NSMutableArray *statements = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (CDEntityMap *entity in entities) {
        for (CDColumn *column in entity->columns) {
            BOOL indexed = column->kind == CDColumnToOne || (column->kind == CDColumnAttribute && !column->path && column->attribute.isIndexed);
            NSString *name = [NSString stringWithFormat:@"%@_%@_INDEX", entity->table, column->name];
            if (!indexed || [seen containsObject:name]) continue;
            [seen addObject:name];
            [statements addObject:[NSString stringWithFormat:@"CREATE INDEX %@ ON %@ (%@)", name, entity->table, column->name]];
        }
        if (entity->root == entity && entity->entity.subentities.count)
            [statements addObject:[NSString stringWithFormat:@"CREATE INDEX %@_Z_ENT_INDEX ON %@ (Z_ENT)", entity->table, entity->table]];
        for (NSFetchIndexDescription *index in entity->entity.indexes) {
            NSMutableArray *parts = [NSMutableArray array];
            for (NSFetchIndexElementDescription *element in index.elements) {
                CDColumn *column = [entity columnForKey:element.property.name];
                if (!column || element.collationType != NSFetchIndexElementTypeBinary) { parts = nil; break; }
                [parts addObject:[NSString stringWithFormat:@"%@ COLLATE BINARY %@", column->name, element.isAscending ? @"ASC" : @"DESC"]];
            }
            if (!parts.count) continue;
            NSString *name = [NSString stringWithFormat:@"Z_%@_%@", entity->entity.name, index.name];
            if ([seen containsObject:name]) continue;
            [seen addObject:name];
            [statements addObject:[NSString stringWithFormat:@"CREATE INDEX %@ ON %@ (%@)", CDQuote(name), entity->table, [parts componentsJoinedByString:@", "]]];
        }
        for (NSArray *constraint in entity->entity.uniquenessConstraints) {
            if ([entity->entity.superentity.uniquenessConstraints containsObject:constraint]) continue; // the parent's index is over the same table
            NSMutableArray *parts = [NSMutableArray array], *names = [NSMutableArray array];
            for (id key in constraint) {
                NSString *name = [key isKindOfClass:[NSString class]] ? key : [key name];
                CDColumn *column = [entity columnForKey:name];
                if (!column) { parts = nil; break; }
                [names addObject:name];
                [parts addObject:[column->name stringByAppendingString:@" COLLATE BINARY ASC"]];
            }
            if (!parts.count) continue;
            [statements addObject:[NSString stringWithFormat:@"CREATE UNIQUE INDEX %@ ON %@ (%@)",
                                   CDQuote([NSString stringWithFormat:@"Z_%@_UNIQUE_%@", entity->entity.name, [names componentsJoinedByString:@"_"]]),
                                   entity->table, [parts componentsJoinedByString:@", "]]];
        }
    }
    for (CDJoin *join in joins)
        [statements addObject:[NSString stringWithFormat:@"CREATE INDEX %@_%@_INDEX ON %@ (%@, %@)", join->table, join->otherColumn, join->table,
                               join->otherColumn, join->ownerColumn]];
    return statements;
}

- (NSUInteger)tombstoneCount {
    NSUInteger count = 0;
    for (CDEntityMap *entity in entities) count = MAX(count, entity->preserved.count);
    return count;
}
@end
