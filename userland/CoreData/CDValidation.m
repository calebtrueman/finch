// SPDX-License-Identifier: MIT OR Apache-2.0
// What a model says of its objects' values, checked before they are saved: what has to be there, how
// many there may be, the predicates of a property with their warnings, and deletes that a rule denies.
// Everything that is wrong is told at once.

#import "CDInternal.h"

static NSString *CDValidationMessage(NSInteger code) {
    switch (code) {
    case NSValidationMissingMandatoryPropertyError: return @"%{PROPERTY}@ is a required value.";
    case NSValidationRelationshipLacksMinimumCountError: return @"Too few items in %{PROPERTY}@.";
    case NSValidationRelationshipExceedsMaximumCountError: return @"Too many items in %{PROPERTY}@.";
    case NSValidationRelationshipDeniedDeleteError: return @"Items cannot be deleted from %{PROPERTY}@.";
    case NSValidationNumberTooLargeError: return @"%{PROPERTY}@ is too large.";
    case NSValidationNumberTooSmallError: return @"%{PROPERTY}@ is too small.";
    case NSValidationDateTooLateError: return @"%{PROPERTY}@ is too late.";
    case NSValidationDateTooSoonError: return @"%{PROPERTY}@ is too soon.";
    case NSValidationStringTooLongError: return @"%{PROPERTY}@ is too long.";
    case NSValidationStringTooShortError: return @"%{PROPERTY}@ is too short.";
    default: return @"%{PROPERTY}@ is invalid.";
    }
}

static NSError *CDValidationError(NSManagedObject *object, NSString *key, id value, NSInteger code, NSString *message, NSPredicate *predicate) {
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObjectsAndKeys:message ?: CDValidationMessage(code), NSLocalizedDescriptionKey,
        key, NSValidationKeyErrorKey, object, NSValidationObjectErrorKey, value ?: [NSNull null], NSValidationValueErrorKey, nil];
    if (predicate) [info setObject:predicate forKey:NSValidationPredicateErrorKey];
    if (code == NSValidationRelationshipDeniedDeleteError) [info setObject:[NSNumber numberWithBool:YES] forKey:@"NSValidationErrorShouldAttemptRecoveryKey"];
    return [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:info];
}

/* The one error, or one with all of them. */
static BOOL CDReturnErrors(NSArray<NSError *> *errors, NSError **error) {
    if (!errors.count) return YES;
    if (!error) return NO;
    NSMutableArray *all = [NSMutableArray array];
    for (NSError *each in errors) {
        if ([[each domain] isEqualToString:NSCocoaErrorDomain] && [each code] == NSValidationMultipleErrorsError) [all addObjectsFromArray:[[each userInfo] objectForKey:NSDetailedErrorsKey]];
        else [all addObject:each];
    }
    *error = all.count == 1 ? [all firstObject]
                            : [NSError errorWithDomain:NSCocoaErrorDomain code:NSValidationMultipleErrorsError
                                              userInfo:[NSDictionary dictionaryWithObjectsAndKeys:@"Multiple validation errors occurred.", NSLocalizedDescriptionKey, all, NSDetailedErrorsKey, nil]];
    return NO;
}

/* (a relationship that isn't loaded is only looked for if something is asked of it) */
static id CDValidatedValue(NSManagedObject *object, NSPropertyDescription *property) {
    if ([property isKindOfClass:[NSRelationshipDescription class]]) {
        NSRelationshipDescription *relationship = (NSRelationshipDescription *)property;
        if (!relationship.isToMany || relationship.minCount || relationship.maxCount || relationship.deleteRule == NSDenyDeleteRule) return CDObjectValue(object, property.name);
    }
    return [object primitiveValueForKey:property.name];
}

static void CDCheckProperty(NSManagedObject *object, NSPropertyDescription *property, id value, NSMutableArray *errors) {
    NSString *key = property.name;
    if ([property isKindOfClass:[NSRelationshipDescription class]] && [(NSRelationshipDescription *)property isToMany]) {
        NSRelationshipDescription *relationship = (NSRelationshipDescription *)property;
        NSUInteger count = [value count];
        if (!count && (property.optional || !relationship.minCount)) return;
        if (count < relationship.minCount) [errors addObject:CDValidationError(object, key, value, NSValidationRelationshipLacksMinimumCountError, nil, nil)];
        else if (relationship.maxCount && count > relationship.maxCount) [errors addObject:CDValidationError(object, key, value, NSValidationRelationshipExceedsMaximumCountError, nil, nil)];
        return;
    }
    if (!value) {
        if (!property.optional && !property.isTransient) [errors addObject:CDValidationError(object, key, nil, NSValidationMissingMandatoryPropertyError, nil, nil)];
        return;
    }
    NSArray *predicates = property.validationPredicates, *warnings = property.validationWarnings;
    for (NSUInteger i = 0; i < predicates.count; i++) {
        NSPredicate *predicate = [predicates objectAtIndex:i];
        if ([predicate evaluateWithObject:value]) continue;
        id warning = i < warnings.count ? [warnings objectAtIndex:i] : nil;
        BOOL isCode = [warning isKindOfClass:[NSNumber class]];
        NSInteger code = isCode ? [warning integerValue] : NSManagedObjectValidationError;
        BOOL tells = code == NSManagedObjectValidationError || code == NSValidationStringPatternMatchingError || code == NSValidationInvalidDateError;
        [errors addObject:CDValidationError(object, key, value, code, isCode ? nil : warning, tells ? predicate : nil)];
    }
}

BOOL CDValidateValue(NSManagedObject *object, id *value, NSString *key, NSError **error) {
    NSPropertyDescription *property = [object.entity.propertiesByName objectForKey:key];
    if (!property) return YES;
    if (*value == [NSNull null]) *value = nil;
    NSMutableArray *errors = [NSMutableArray array];
    CDCheckProperty(object, property, *value, errors);
    return CDReturnErrors(errors, error);
}

BOOL CDValidateObject(NSManagedObject *object, NSError **error) {
    NSMutableArray *errors = [NSMutableArray array];
    for (NSPropertyDescription *property in object.entity.properties) {
        if ([property isKindOfClass:[NSFetchedPropertyDescription class]]) continue;
        id value = CDValidatedValue(object, property), now = value;
        NSError *problem = nil;
        if (![object validateValue:&now forKey:property.name error:&problem]) {
            [errors addObject:problem ?: CDValidationError(object, property.name, value, NSManagedObjectValidationError, nil, nil)];
        } else if (now != value && ![now isEqual:value]) {
            [object setValue:now forKey:property.name]; /* (it may have made it right) */
        }
    }
    return CDReturnErrors(errors, error);
}

BOOL CDValidateDelete(NSManagedObject *object, NSError **error) {
    NSMutableArray *errors = [NSMutableArray array];
    for (NSRelationshipDescription *relationship in [object.entity.relationshipsByName allValues]) {
        if (relationship.deleteRule != NSDenyDeleteRule) continue;
        id value = CDValidatedValue(object, relationship);
        BOOL stays = NO;
        for (NSManagedObject *other in relationship.isToMany ? value : value ? [NSSet setWithObject:value] : nil) stays |= !other.isDeleted;
        if (stays) [errors addObject:CDValidationError(object, relationship.name, value, NSValidationRelationshipDeniedDeleteError, nil, nil)];
    }
    return CDReturnErrors(errors, error);
}

BOOL CDValidateContext(NSManagedObjectContext *context, NSError **error) {
    NSMutableArray *errors = [NSMutableArray array];
    NSError *problem = nil;
    for (NSManagedObject *object in context.deletedObjects) if (![object validateForDelete:&problem] && problem) [errors addObject:problem];
    for (NSManagedObject *object in context.insertedObjects) if (![object validateForInsert:&problem] && problem) [errors addObject:problem];
    for (NSManagedObject *object in context.updatedObjects) if (![object validateForUpdate:&problem] && problem) [errors addObject:problem];
    return CDReturnErrors(errors, error);
}

void CDCheckValueClass(NSPropertyDescription *property, id value) {
    if (!value || ![property isKindOfClass:[NSAttributeDescription class]]) return;
    NSString *name = [(NSAttributeDescription *)property attributeValueClassName];
    Class wanted = name.length ? NSClassFromString(name) : Nil;
    if (!wanted || [value isKindOfClass:wanted] || [(NSAttributeDescription *)property attributeType] == NSTransformableAttributeType) return;
    /* (any number does for a decimal one) */
    if ([(NSAttributeDescription *)property attributeType] == NSDecimalAttributeType && [value isKindOfClass:[NSNumber class]]) return;
    [NSException raise:NSInvalidArgumentException format:@"Unacceptable type of value for attribute: property = \"%@\"; desired type = %@; given type = %@; value = %@.",
                 property.name, name, NSStringFromClass([value class]), value];
}
