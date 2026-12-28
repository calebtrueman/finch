// SPDX-License-Identifier: MIT OR Apache-2.0
// A predicate may name objects by their identifiers, or by what they are in another context. To be
// evaluated on a context's objects it has to name that context's own.

#import "CDInternal.h"

static id CDOwnValue(id value, NSManagedObjectContext *context, BOOL asID) {
    if ([value isKindOfClass:[NSManagedObjectID class]]) return asID ? value : [context objectWithID:value];
    if ([value isKindOfClass:[NSManagedObject class]]) {
        NSManagedObjectID *objectID = [value objectID];
        if (asID) return objectID;
        return [value managedObjectContext] == context || objectID.isTemporaryID ? value : [context objectWithID:objectID];
    }
    BOOL isSet = [value isKindOfClass:[NSSet class]], isOrdered = [value isKindOfClass:[NSOrderedSet class]];
    if (!isSet && !isOrdered && ![value isKindOfClass:[NSArray class]]) return value;
    NSMutableArray *all = nil;
    NSUInteger index = 0;
    for (id item in value) {
        id own = CDOwnValue(item, context, asID);
        if (own != item && !all) {
            all = [NSMutableArray array];
            for (id before in value) { if (all.count == index) break; [all addObject:before]; }
        }
        [all addObject:own];
        index++;
    }
    if (!all) return value;
    return isSet ? (id)[NSSet setWithArray:all] : isOrdered ? (id)[NSOrderedSet orderedSetWithArray:all] : all;
}

static NSExpression *CDOwnExpression(NSExpression *expression, NSManagedObjectContext *context, BOOL asID);

static NSArray *CDOwnExpressions(NSArray *expressions, NSManagedObjectContext *context, BOOL asID) {
    NSMutableArray *all = [NSMutableArray array];
    BOOL changed = NO;
    for (id each in expressions) {
        id own = [each isKindOfClass:[NSExpression class]] ? CDOwnExpression(each, context, asID) : CDOwnValue(each, context, asID);
        changed |= own != each;
        [all addObject:own];
    }
    return changed ? all : expressions;
}

static NSExpression *CDOwnExpression(NSExpression *expression, NSManagedObjectContext *context, BOOL asID) {
    switch (expression.expressionType) {
    case NSConstantValueExpressionType: {
        id value = expression.constantValue, own = CDOwnValue(value, context, asID);
        return own == value ? expression : [NSExpression expressionForConstantValue:own];
    }
    case NSAggregateExpressionType: {
        id parts = expression.collection;
        if (![parts isKindOfClass:[NSArray class]]) return expression;
        NSArray *own = CDOwnExpressions(parts, context, asID);
        return own == parts ? expression : [NSExpression expressionForAggregate:own];
    }
    case NSFunctionExpressionType: {
        NSArray *arguments = CDOwnExpressions(expression.arguments, context, asID);
        NSExpression *operand = expression.operand, *target = operand ? CDOwnExpression(operand, context, asID) : nil;
        if (arguments == expression.arguments && target == operand) return expression;
        BOOL isBuiltIn = !operand || operand.expressionType == NSConstantValueExpressionType;
        return isBuiltIn ? [NSExpression expressionForFunction:expression.function arguments:arguments]
                         : [NSExpression expressionForFunction:target selectorName:expression.function arguments:arguments];
    }
    case NSSubqueryExpressionType: {
        NSPredicate *predicate = CDPredicateForContext(expression.predicate, context);
        id collection = expression.collection, own = [collection isKindOfClass:[NSExpression class]] ? CDOwnExpression(collection, context, NO) : collection;
        if (predicate == expression.predicate && own == collection) return expression;
        return [NSExpression expressionForSubquery:own usingIteratorVariable:expression.variable predicate:predicate];
    }
    case NSConditionalExpressionType: {
        NSPredicate *predicate = CDPredicateForContext(expression.predicate, context);
        NSExpression *yes = CDOwnExpression(expression.trueExpression, context, asID), *no = CDOwnExpression(expression.falseExpression, context, asID);
        if (predicate == expression.predicate && yes == expression.trueExpression && no == expression.falseExpression) return expression;
        return [NSExpression expressionForConditional:predicate trueExpression:yes falseExpression:no];
    }
    default: return expression;
    }
}

static BOOL CDAsksForID(NSExpression *expression) {
    return expression.expressionType == NSKeyPathExpressionType && [[[expression.keyPath componentsSeparatedByString:@"."] lastObject] isEqualToString:@"objectID"];
}

NSPredicate *CDPredicateForContext(NSPredicate *predicate, NSManagedObjectContext *context) {
    if ([predicate isKindOfClass:[NSCompoundPredicate class]]) {
        NSCompoundPredicate *compound = (NSCompoundPredicate *)predicate;
        NSMutableArray *parts = [NSMutableArray array];
        BOOL changed = NO;
        for (NSPredicate *part in compound.subpredicates) {
            NSPredicate *own = CDPredicateForContext(part, context);
            changed |= own != part;
            [parts addObject:own];
        }
        return changed ? [[[NSCompoundPredicate alloc] initWithType:compound.compoundPredicateType subpredicates:parts] autorelease] : predicate;
    }
    if (![predicate isKindOfClass:[NSComparisonPredicate class]]) return predicate;
    NSComparisonPredicate *comparison = (NSComparisonPredicate *)predicate;
    NSExpression *left = comparison.leftExpression, *right = comparison.rightExpression;
    BOOL asID = CDAsksForID(left) || CDAsksForID(right);
    NSExpression *ownLeft = CDOwnExpression(left, context, asID), *ownRight = CDOwnExpression(right, context, asID);
    if (ownLeft == left && ownRight == right) return predicate;
    if (comparison.customSelector) return [NSComparisonPredicate predicateWithLeftExpression:ownLeft rightExpression:ownRight customSelector:comparison.customSelector];
    return [NSComparisonPredicate predicateWithLeftExpression:ownLeft rightExpression:ownRight modifier:comparison.comparisonPredicateModifier
                                                         type:comparison.predicateOperatorType options:comparison.options];
}
