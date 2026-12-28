/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * NSPredicate, NSComparisonPredicate, NSCompoundPredicate and NSExpression
 * (docs/design/FOUNDATION.md), against the SDK's headers, with Apple's
 * class names (NSTruePredicate, NSKeyPathExpression, ...).
 *
 * Format strings are parsed by recursive descent with Apple's precedence:
 * OR < AND < NOT < comparison; + - < * / < ** < unary minus < key paths and
 * subscripts. Keywords are case-insensitive; %@ %K %d %i %u %ld %lu %lld
 * %llu %f %s %c and %% take arguments. Descriptions are Apple's
 * (name == "Bob", (a AND b) OR c, age + (1 * 2), 0 - x, CAST(0.000000,
 * "NSDate"), sum:({1, 2, 3}), BLOCKPREDICATE(0x...)). Evaluation goes
 * through key-value coding.
 */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <math.h>

#include "Foundation_Finch.h"

/* MARK: - Expressions */

@interface NSExpression () {
@public
    id _value;                  /* constant; variable name; key path; function name; block; symbol */
    NSExpression *_operand;     /* function target; subquery collection; set left; conditional true */
    NSArray *_arguments;        /* function arguments; aggregate members */
    NSExpression *_right;       /* set right; conditional false */
    NSPredicate *_predicate;    /* subquery; conditional */
}
@end

/* Comparison options the header leaves out: [l], by locale, and [w], by word. */
#define LOCALE_OPTION ((NSComparisonPredicateOptions)0x08)
#define WORD_OPTION ((NSComparisonPredicateOptions)0x10)

/* (Apple's own numbers for two kinds the public enum leaves out) */
#define KEY_PATH_SPECIFIER_TYPE ((NSExpressionType)10)
#define SYMBOLIC_TYPE ((NSExpressionType)11)

#define EXPRESSION_CLASS(NAME) @interface NAME : NSExpression @end @implementation NAME @end
EXPRESSION_CLASS(NSConstantValueExpression)
EXPRESSION_CLASS(NSSelfExpression)
EXPRESSION_CLASS(NSVariableExpression)
EXPRESSION_CLASS(NSKeyPathExpression)
EXPRESSION_CLASS(NSFunctionExpression)
EXPRESSION_CLASS(NSAggregateExpression)
EXPRESSION_CLASS(NSSubqueryExpression)
EXPRESSION_CLASS(NSSetExpression)
EXPRESSION_CLASS(NSAnyKeyExpression)
EXPRESSION_CLASS(NSBlockExpression)
EXPRESSION_CLASS(NSTernaryExpression)
EXPRESSION_CLASS(NSSymbolicExpression)   /* FIRST, LAST, SIZE in subscripts */
EXPRESSION_CLASS(NSKeyPathSpecifierExpression) /* a key path's own path, in archives */
#undef EXPRESSION_CLASS
@interface _NSPredicateUtilities : NSObject @end /* the target of the built-in functions, in archives */
@implementation _NSPredicateUtilities @end

static Class
expression_class(NSExpressionType type)
{
    switch (type) {
    case NSConstantValueExpressionType: return [NSConstantValueExpression class];
    case NSEvaluatedObjectExpressionType: return [NSSelfExpression class];
    case NSVariableExpressionType: return [NSVariableExpression class];
    case NSKeyPathExpressionType: return [NSKeyPathExpression class];
    case NSFunctionExpressionType: return [NSFunctionExpression class];
    case NSAggregateExpressionType: return [NSAggregateExpression class];
    case NSSubqueryExpressionType: return [NSSubqueryExpression class];
    case NSUnionSetExpressionType: case NSIntersectSetExpressionType: case NSMinusSetExpressionType: return [NSSetExpression class];
    case NSAnyKeyExpressionType: return [NSAnyKeyExpression class];
    case NSBlockExpressionType: return [NSBlockExpression class];
    case NSConditionalExpressionType: return [NSTernaryExpression class];
    }
    return [NSExpression class];
}

static NSExpression *
make(NSExpressionType type)
{
    return [[[expression_class(type) alloc] initWithExpressionType:type] autorelease];
}

static NSExpression *
symbol(NSString *name)
{
    NSExpression *e = [[[NSSymbolicExpression alloc] initWithExpressionType:SYMBOLIC_TYPE] autorelease];
    e->_value = [name copy];
    return e;
}

static NSString *
quoted(NSString *s)
{
    NSMutableString *m = [NSMutableString stringWithString:@"\""];
    for (NSUInteger i = 0; i < [s length]; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '"' || c == '\\') [m appendString:@"\\"];
        [m appendFormat:@"%C", c];
    }
    [m appendString:@"\""];
    return m;
}

static NSString *
const_description(id v)
{
    if (!v || v == [NSNull null]) return @"nil";
    if ([v isKindOfClass:[NSString class]]) return quoted(v);
    if ([v isKindOfClass:[NSDate class]]) return [NSString stringWithFormat:@"CAST(%f, \"NSDate\")", [v timeIntervalSinceReferenceDate]];
    if ([v isKindOfClass:[NSArray class]] || [v isKindOfClass:[NSSet class]] || [v isKindOfClass:[NSOrderedSet class]]) {
        NSMutableArray *parts = [NSMutableArray array];
        for (id o in v) [parts addObject:const_description(o)];
        return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@", "]];
    }
    if ([v isKindOfClass:[NSDictionary class]]) {
        NSMutableArray *parts = [NSMutableArray array];
        NSArray *keys = [[v allKeys] sortedArrayUsingSelector:@selector(compare:)];
        for (id key in keys)
            [parts addObject:[NSString stringWithFormat:@"%@ = %@", const_description(key), const_description([v objectForKey:key])]];
        return [NSString stringWithFormat:@"{%@}", [parts componentsJoinedByString:@", "]];
    }
    return [v description];
}

static id evaluate_predicate(NSPredicate *p, id object, NSMutableDictionary *bindings);

@implementation NSExpression

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithExpressionType:(NSExpressionType)type
{
    if ([self class] == [NSExpression class]) {
        [self release];
        FinchRaise(NSInvalidArgumentException, "*** -predicateFormat cannot be sent to an abstract object of class NSExpression: Create a concrete instance!");
        return nil;
    }
    if ((self = [super init])) _expressionType = type;
    return self;
}

- (instancetype)init { return [self initWithExpressionType:NSConstantValueExpressionType]; }

- (void)dealloc
{
    [_value release];
    [_operand release];
    [_arguments release];
    [_right release];
    [_predicate release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone { return [self retain]; }

/* MARK: Archiving */

/* Apple's keys. A key path is a call of valueForKey: or valueForKeyPath: with the path as
   its one argument; the built-in functions' target is the class _NSPredicateUtilities;
   nil is a constant of the class "$null". */
static NSExpression *
key_path_specifier(NSString *path)
{
    NSExpression *e = [[[NSKeyPathSpecifierExpression alloc] initWithExpressionType:KEY_PATH_SPECIFIER_TYPE] autorelease];
    e->_value = [path copy];
    return e;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    if (_expressionType == NSBlockExpressionType)
        FinchRaise(NSInvalidArgumentException, "NSBlockExpression cannot be encoded or decoded");
    if ([self isKindOfClass:[NSSymbolicExpression class]]) {
        [coder encodeInteger:11 forKey:@"NSExpressionType"];
        [coder encodeObject:_value forKey:@"NSToken"];
        return;
    }
    if (_expressionType != NSKeyPathExpressionType || [self isKindOfClass:[NSKeyPathSpecifierExpression class]])
        [coder encodeInteger:_expressionType forKey:@"NSExpressionType"];
    if ([self isKindOfClass:[NSKeyPathSpecifierExpression class]]) {
        [coder encodeObject:_value forKey:@"NSKeyPath"];
        return;
    }
    switch (_expressionType) {
    case NSConstantValueExpressionType:
        if (!_value) [coder encodeObject:@"$null" forKey:@"NSConstantValueClassName"];
        else if (object_isClass(_value)) [coder encodeObject:NSStringFromClass(_value) forKey:@"NSConstantValueClassName"];
        else [coder encodeObject:_value forKey:@"NSConstantValue"];
        break;
    case NSVariableExpressionType: [coder encodeObject:_value forKey:@"NSVariable"]; break;
    case NSKeyPathExpressionType:
        [coder encodeInteger:NSKeyPathExpressionType forKey:@"NSExpressionType"];
        [coder encodeObject:[NSExpression expressionForEvaluatedObject] forKey:@"NSOperand"];
        [coder encodeObject:[_value rangeOfString:@"."].location == NSNotFound ? @"valueForKey:" : @"valueForKeyPath:" forKey:@"NSSelectorName"];
        [coder encodeObject:[NSMutableArray arrayWithObject:key_path_specifier(_value)] forKey:@"NSArguments"];
        break;
    case NSFunctionExpressionType:
        [coder encodeObject:_operand ?: [NSExpression expressionForConstantValue:[_NSPredicateUtilities class]] forKey:@"NSOperand"];
        [coder encodeObject:_value forKey:@"NSSelectorName"];
        if ([self isKindOfClass:[NSKeyPathExpression class]])
            [coder encodeObject:[NSMutableArray arrayWithObject:key_path_specifier(((NSExpression *)[_arguments firstObject])->_value)] forKey:@"NSArguments"];
        else
            [coder encodeObject:_arguments forKey:@"NSArguments"];
        break;
    case NSAggregateExpressionType: [coder encodeObject:_arguments forKey:@"NSCollection"]; break;
    case NSUnionSetExpressionType: case NSIntersectSetExpressionType: case NSMinusSetExpressionType:
        [coder encodeObject:_operand forKey:@"NSLeftExpression"];
        [coder encodeObject:_right forKey:@"NSRightExpression"];
        break;
    case NSSubqueryExpressionType:
        [coder encodeObject:_operand forKey:@"NSExpression"];
        [coder encodeObject:_value forKey:@"NSVariable"];
        [coder encodeObject:_predicate forKey:@"NSSubpredicate"];
        break;
    case NSConditionalExpressionType:
        [coder encodeObject:_predicate forKey:@"NSPredicate"];
        [coder encodeObject:_operand forKey:@"NSTrueExpression"];
        [coder encodeObject:_right forKey:@"NSFalseExpression"];
        break;
    default: break;
    }
}

- (id)_finchDecode:(NSCoder *)coder key:(NSString *)key class:(Class)cls
{
    id v = [coder decodeObjectOfClass:cls forKey:key];
    return [v isKindOfClass:cls] ? v : nil;
}

- (NSArray *)_finchDecodeExpressions:(NSCoder *)coder key:(NSString *)key
{
    NSArray *a = [coder decodeObjectOfClasses:[NSSet setWithObjects:[NSArray class], [NSExpression class], nil] forKey:key];
    if (![a isKindOfClass:[NSArray class]]) return nil;
    for (id e in a) if (![e isKindOfClass:[NSExpression class]]) return nil;
    return a;
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSExpressionType type = (NSExpressionType)[coder decodeIntegerForKey:@"NSExpressionType"];
    if (!(self = [super init])) return nil;
    _expressionType = type;
    Class text = [NSString class], expression = [NSExpression class];
    BOOL ok = YES;
    if ([self isKindOfClass:[NSSymbolicExpression class]]) {
        _expressionType = SYMBOLIC_TYPE;
        ok = (_value = [[self _finchDecode:coder key:@"NSToken" class:text] copy]) != nil;
    } else if ([self isKindOfClass:[NSKeyPathSpecifierExpression class]]) {
        ok = (_value = [[self _finchDecode:coder key:@"NSKeyPath" class:text] copy]) != nil;
    } else if ([self isKindOfClass:[NSConstantValueExpression class]]) {
        NSString *name = [self _finchDecode:coder key:@"NSConstantValueClassName" class:text];
        if (name) {
            /* (only the functions' own target is a class: any other name stays nil) */
            if ([name isEqualToString:@"_NSPredicateUtilities"]) _value = [[_NSPredicateUtilities class] retain];
        } else {
            _value = [[coder decodeObjectOfClasses:[NSSet setWithObjects:[NSArray class], [NSDictionary class], [NSSet class], [NSOrderedSet class],
                [NSString class], [NSNumber class], [NSDate class], [NSData class], [NSNull class], [NSUUID class], [NSURL class], nil]
                forKey:@"NSConstantValue"] retain];
        }
    } else if ([self isKindOfClass:[NSVariableExpression class]]) {
        ok = (_value = [[self _finchDecode:coder key:@"NSVariable" class:text] copy]) != nil;
    } else if ([self isKindOfClass:[NSKeyPathExpression class]]) {
        NSExpression *path = [[self _finchDecodeExpressions:coder key:@"NSArguments"] firstObject];
        NSExpression *target = [self _finchDecode:coder key:@"NSOperand" class:expression];
        if (![path->_value isKindOfClass:text] || !target) {
            ok = NO;
        } else if (target->_expressionType == NSEvaluatedObjectExpressionType) {
            _expressionType = NSKeyPathExpressionType;
            _value = [path->_value copy];
        } else {
            _expressionType = NSFunctionExpressionType;
            _value = @"valueForKeyPath:";
            _operand = [target retain];
            _arguments = [@[ key_path_specifier(path->_value) ] retain];
        }
    } else if ([self isKindOfClass:[NSFunctionExpression class]]) {
        NSExpression *target = [self _finchDecode:coder key:@"NSOperand" class:expression];
        if (target && !(target->_expressionType == NSConstantValueExpressionType && target->_value == [_NSPredicateUtilities class]))
            _operand = [target retain];
        _value = [[self _finchDecode:coder key:@"NSSelectorName" class:text] copy];
        _arguments = [[self _finchDecodeExpressions:coder key:@"NSArguments"] copy];
        ok = _value && target;
    } else if ([self isKindOfClass:[NSAggregateExpression class]]) {
        _arguments = [[self _finchDecodeExpressions:coder key:@"NSCollection"] copy];
        ok = _arguments != nil;
    } else if ([self isKindOfClass:[NSSetExpression class]]) {
        _operand = [[self _finchDecode:coder key:@"NSLeftExpression" class:expression] retain];
        _right = [[self _finchDecode:coder key:@"NSRightExpression" class:expression] retain];
        ok = _operand && _right;
    } else if ([self isKindOfClass:[NSSubqueryExpression class]]) {
        _operand = [[self _finchDecode:coder key:@"NSExpression" class:expression] retain];
        _value = [[self _finchDecode:coder key:@"NSVariable" class:text] copy];
        _predicate = [[self _finchDecode:coder key:@"NSSubpredicate" class:[NSPredicate class]] retain];
        ok = _operand && _value && _predicate;
    } else if ([self isKindOfClass:[NSTernaryExpression class]]) {
        _predicate = [[self _finchDecode:coder key:@"NSPredicate" class:[NSPredicate class]] retain];
        _operand = [[self _finchDecode:coder key:@"NSTrueExpression" class:expression] retain];
        _right = [[self _finchDecode:coder key:@"NSFalseExpression" class:expression] retain];
        ok = _predicate && _operand && _right;
    } else if ([self isKindOfClass:[NSSelfExpression class]]) {
        _expressionType = NSEvaluatedObjectExpressionType;
    } else if (![self isKindOfClass:[NSAnyKeyExpression class]]) {
        ok = NO;
    }
    if (!ok) {
        [self release];
        return nil;
    }
    return self;
}

- (void)allowEvaluation { }

/* SPI the conversion of Swift predicates calls (NSPredicateConversion.swift): the words of a
   subscript, a key path on its own, and that path of another expression's value, which is a
   key path expression of the function type, as Apple's. */
+ (NSExpression *)expressionForSymbolicString:(NSString *)string { return symbol(string); }
+ (NSExpression *)_newKeyPathExpressionForString:(NSString *)path NS_RETURNS_RETAINED { return [key_path_specifier(path) retain]; }

static NSExpression *
key_path_of(NSExpression *operand, NSExpression *path)
{
    NSExpression *e = [[[NSKeyPathExpression alloc] initWithExpressionType:NSFunctionExpressionType] autorelease];
    e->_value = @"valueForKeyPath:";
    e->_operand = [operand retain];
    e->_arguments = [@[ path ] retain];
    return e;
}

- (instancetype)initWithOperand:(NSExpression *)operand andKeyPath:(NSExpression *)path
{
    [self release];
    return [key_path_of(operand, path) retain];
}

+ (NSExpression *)expressionForConstantValue:(id)obj
{
    NSExpression *e = make(NSConstantValueExpressionType);
    e->_value = [obj retain];
    return e;
}

+ (NSExpression *)expressionForEvaluatedObject { return make(NSEvaluatedObjectExpressionType); }

+ (NSExpression *)expressionForVariable:(NSString *)string
{
    NSExpression *e = make(NSVariableExpressionType);
    e->_value = [string copy];
    return e;
}

+ (NSExpression *)expressionForKeyPath:(NSString *)keyPath
{
    NSExpression *e = make(NSKeyPathExpressionType);
    e->_value = [keyPath copy];
    return e;
}

+ (NSExpression *)expressionForFunction:(NSString *)name arguments:(NSArray *)parameters
{
    NSExpression *e = make(NSFunctionExpressionType);
    e->_value = [name copy];
    e->_arguments = [parameters copy];
    return e;
}

+ (NSExpression *)expressionForFunction:(NSExpression *)target selectorName:(NSString *)name arguments:(NSArray *)parameters
{
    NSExpression *e = make(NSFunctionExpressionType);
    e->_value = [name copy];
    e->_operand = [target retain];
    e->_arguments = [parameters copy];
    return e;
}

+ (NSExpression *)expressionForAggregate:(NSArray<NSExpression *> *)subexpressions
{
    NSExpression *e = make(NSAggregateExpressionType);
    e->_arguments = [subexpressions copy];
    return e;
}

static NSExpression *
set_expression(NSExpressionType type, NSExpression *left, NSExpression *right)
{
    NSExpression *e = make(type);
    e->_operand = [left retain];
    e->_right = [right retain];
    return e;
}

+ (NSExpression *)expressionForUnionSet:(NSExpression *)left with:(NSExpression *)right { return set_expression(NSUnionSetExpressionType, left, right); }
+ (NSExpression *)expressionForIntersectSet:(NSExpression *)left with:(NSExpression *)right { return set_expression(NSIntersectSetExpressionType, left, right); }
+ (NSExpression *)expressionForMinusSet:(NSExpression *)left with:(NSExpression *)right { return set_expression(NSMinusSetExpressionType, left, right); }

+ (NSExpression *)expressionForSubquery:(NSExpression *)expression usingIteratorVariable:(NSString *)variable predicate:(NSPredicate *)predicate
{
    NSExpression *e = make(NSSubqueryExpressionType);
    e->_operand = [expression retain];
    e->_value = [variable copy];
    e->_predicate = [predicate retain];
    return e;
}

+ (NSExpression *)expressionForAnyKey { return make(NSAnyKeyExpressionType); }

+ (NSExpression *)expressionForBlock:(id (^)(id, NSArray<NSExpression *> *, NSMutableDictionary *))block arguments:(NSArray<NSExpression *> *)arguments
{
    NSExpression *e = make(NSBlockExpressionType);
    e->_value = [block copy];
    e->_arguments = [arguments copy];
    return e;
}

+ (NSExpression *)expressionForConditional:(NSPredicate *)predicate trueExpression:(NSExpression *)trueExpression falseExpression:(NSExpression *)falseExpression
{
    NSExpression *e = make(NSConditionalExpressionType);
    e->_predicate = [predicate retain];
    e->_operand = [trueExpression retain];
    e->_right = [falseExpression retain];
    return e;
}

- (NSExpressionType)expressionType { return _expressionType; }
/* (an aggregate's is its collection, as Apple's) */
- (id)constantValue
{
    return _expressionType == NSConstantValueExpressionType || _expressionType == SYMBOLIC_TYPE ? _value : _expressionType == NSAggregateExpressionType ? _arguments : nil;
}
- (NSString *)keyPath
{
    /* (the path of another expression's value isn't this method's, and Apple's says so) */
    if (_expressionType == NSFunctionExpressionType && [self isKindOfClass:[NSKeyPathExpression class]])
        [NSException raise:NSInvalidArgumentException format:@"*** -keyPath only defined for abstract class.  Define -[NSKeyPathExpression keyPath]!"];
    return _expressionType == NSKeyPathExpressionType ? _value : nil;
}
- (NSString *)function { return _expressionType == NSFunctionExpressionType ? _value : nil; }
- (NSString *)variable { return _expressionType == NSVariableExpressionType || _expressionType == NSSubqueryExpressionType ? _value : nil; }
- (NSExpression *)operand { return _operand; }
- (NSArray *)arguments { return _arguments; }
- (id)collection { return _expressionType == NSAggregateExpressionType ? _arguments : _operand; }
- (NSPredicate *)predicate { return _predicate; }
- (NSExpression *)leftExpression { return _operand; }
- (NSExpression *)rightExpression { return _right; }
- (NSExpression *)trueExpression { return _operand; }
- (NSExpression *)falseExpression { return _right; }
- (id (^)(id, NSArray<NSExpression *> *, NSMutableDictionary *))expressionBlock { return _expressionType == NSBlockExpressionType ? _value : nil; }

/* MARK: Description */

static NSDictionary *
infix_operators(void)
{
    static NSDictionary *ops;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ops = [@{ @"add:to:": @"+", @"from:subtract:": @"-", @"multiply:by:": @"*", @"divide:by:": @"/", @"raise:toPower:": @"**" } retain];
    });
    return ops;
}

static BOOL
is_infix(NSExpression *e)
{
    return e->_expressionType == NSFunctionExpressionType && !e->_operand && [infix_operators() objectForKey:e->_value] && [e->_arguments count] == 2;
}

static NSString *
operand_description(NSExpression *e)
{
    return is_infix(e) ? [NSString stringWithFormat:@"(%@)", e] : [e description];
}

static NSString *
joined(NSArray *expressions)
{
    NSMutableArray *parts = [NSMutableArray array];
    for (NSExpression *a in expressions) [parts addObject:[a description]];
    return [parts componentsJoinedByString:@", "];
}

/* The words of the format language are written #word in a key path (but for the
   functions' names and newer operators', which Apple leaves out). */
static NSString *
key_path_description(NSString *path)
{
    static NSSet *words;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        words = [[NSSet alloc] initWithObjects:@"self", @"first", @"last", @"size", @"and", @"or", @"not", @"true", @"false", @"yes", @"no",
            @"nil", @"null", @"in", @"between", @"like", @"any", @"all", @"none", @"some", @"cast", @"function", @"subquery", @"beginswith",
            @"endswith", @"contains", @"matches", @"anykey", @"truepredicate", @"falsepredicate", @"union", @"minus", nil];
    });
    NSMutableArray *parts = [[[path componentsSeparatedByString:@"."] mutableCopy] autorelease];
    for (NSUInteger i = 0; i < [parts count]; i++)
        if ([words containsObject:[parts[i] lowercaseString]]) parts[i] = [@"#" stringByAppendingString:parts[i]];
    return [parts componentsJoinedByString:@"."];
}

- (NSString *)description
{
    if (_expressionType == SYMBOLIC_TYPE) return _value;
    if (_expressionType == KEY_PATH_SPECIFIER_TYPE) return key_path_description(_value);
    switch (_expressionType) {
    case NSConstantValueExpressionType: return const_description(_value);
    case NSEvaluatedObjectExpressionType: return @"SELF";
    case NSVariableExpressionType: return [@"$" stringByAppendingString:_value];
    case NSKeyPathExpressionType: return key_path_description(_value);
    case NSAnyKeyExpressionType: return @"ANYKEY";
    case NSAggregateExpressionType: return [NSString stringWithFormat:@"{%@}", joined(_arguments)];
    case NSUnionSetExpressionType: return [NSString stringWithFormat:@"%@ UNION %@", _operand, _right];
    case NSIntersectSetExpressionType: return [NSString stringWithFormat:@"%@ INTERSECT %@", _operand, _right];
    case NSMinusSetExpressionType: return [NSString stringWithFormat:@"%@ MINUS %@", _operand, _right];
    case NSSubqueryExpressionType: return [NSString stringWithFormat:@"SUBQUERY(%@, $%@, %@)", _operand, _value, [_predicate predicateFormat]];
    case NSConditionalExpressionType: return [NSString stringWithFormat:@"TERNARY(%@, %@, %@)", [_predicate predicateFormat], _operand, _right];
    case NSBlockExpressionType: return [NSString stringWithFormat:@"BLOCK(%p, %@)", _value, joined(_arguments)];
    case NSFunctionExpressionType: break;
    }
    NSString *f = _value;
    if (_operand) {
        if ([f isEqualToString:@"valueForKeyPath:"]) return [NSString stringWithFormat:@"%@.%@", _operand, [_arguments firstObject]];
        NSMutableString *s = [NSMutableString stringWithFormat:@"FUNCTION(%@, %@", _operand, quoted(f)];
        for (NSUInteger i = 0; i < [_arguments count]; i++) [s appendFormat:i ? @", %@" : @" , %@", _arguments[i]];
        [s appendString:@")"];
        return s;
    }
    if (is_infix(self))
        return [NSString stringWithFormat:@"%@ %@ %@", operand_description(_arguments[0]), [infix_operators() objectForKey:f], operand_description(_arguments[1])];
    if ([f isEqualToString:@"objectFrom:withIndex:"] && [_arguments count] == 2) return [NSString stringWithFormat:@"%@[%@]", _arguments[0], _arguments[1]];
    if ([f isEqualToString:@"castObject:toType:"] && [_arguments count] == 2) return [NSString stringWithFormat:@"CAST(%@, %@)", _arguments[0], _arguments[1]];
    return [NSString stringWithFormat:@"%@(%@)", f, joined(_arguments)];
}

- (NSString *)predicateFormat { return [self description]; }

- (BOOL)isEqual:(id)object
{
    if (object == self) return YES;
    if (![object isKindOfClass:[NSExpression class]]) return NO;
    NSExpression *o = object;
    if (o->_expressionType != _expressionType) return NO;
    if (_expressionType == NSConstantValueExpressionType) return o->_value == _value || [_value isEqual:o->_value];
    return [[self description] isEqualToString:[o description]];
}

- (NSUInteger)hash { return [[self description] hash]; }

/* MARK: Evaluation */

static NSArray *
as_array(id v)
{
    if (!v) return nil;
    if ([v isKindOfClass:[NSArray class]]) return v;
    if ([v isKindOfClass:[NSSet class]]) return [v allObjects];
    if ([v isKindOfClass:[NSOrderedSet class]]) return [v array];
    if ([v isKindOfClass:[NSDictionary class]]) return [v allValues];
    return nil;
}

static NSDecimalNumber *
as_decimal(id v)
{
    return [v isKindOfClass:[NSDecimalNumber class]] ? v : [NSDecimalNumber decimalNumberWithDecimal:[v decimalValue]];
}

static NSNumber *
number_result(double d)
{
    return [NSNumber numberWithDouble:d];
}

static id
arithmetic(NSString *f, NSArray *args)
{
    id a = [args count] > 0 ? args[0] : nil, b = [args count] > 1 ? args[1] : nil;
    if ([f isEqualToString:@"add:to:"] || [f isEqualToString:@"from:subtract:"]) {
        if ([a isKindOfClass:[NSDate class]] && [b isKindOfClass:[NSNumber class]])
            return [a dateByAddingTimeInterval:[f isEqualToString:@"add:to:"] ? [b doubleValue] : -[b doubleValue]];
        BOOL integral = strchr("cCsSiIlLqQ", *[a objCType]) && strchr("cCsSiIlLqQ", *[b objCType]);
        if (integral) {
            long long r = [f isEqualToString:@"add:to:"] ? [a longLongValue] + [b longLongValue] : [a longLongValue] - [b longLongValue];
            return [NSNumber numberWithLongLong:r];
        }
        return number_result([f isEqualToString:@"add:to:"] ? [a doubleValue] + [b doubleValue] : [a doubleValue] - [b doubleValue]);
    }
    if ([f isEqualToString:@"multiply:by:"]) {
        if (strchr("cCsSiIlLqQ", *[a objCType]) && strchr("cCsSiIlLqQ", *[b objCType])) return [NSNumber numberWithLongLong:[a longLongValue] * [b longLongValue]];
        return number_result([a doubleValue] * [b doubleValue]);
    }
    if ([f isEqualToString:@"divide:by:"]) {
        /* Integers divide as integers, as Apple's do (10 / 4 is 2). */
        if (strchr("cCsSiIlLqQ", *[a objCType]) && strchr("cCsSiIlLqQ", *[b objCType]) && [b longLongValue])
            return [NSNumber numberWithLongLong:[a longLongValue] / [b longLongValue]];
        return number_result([a doubleValue] / [b doubleValue]);
    }
    if ([f isEqualToString:@"modulus:by:"]) return [NSNumber numberWithLongLong:[a longLongValue] % MAX(1, [b longLongValue])];
    if ([f isEqualToString:@"raise:toPower:"]) return number_result(pow([a doubleValue], [b doubleValue]));
    if ([f isEqualToString:@"sqrt:"]) return number_result(sqrt([a doubleValue]));
    if ([f isEqualToString:@"log:"]) return number_result(log10([a doubleValue]));
    if ([f isEqualToString:@"ln:"]) return number_result(log([a doubleValue]));
    if ([f isEqualToString:@"exp:"]) return number_result(exp([a doubleValue]));
    if ([f isEqualToString:@"floor:"]) return number_result(floor([a doubleValue]));
    if ([f isEqualToString:@"ceiling:"]) return number_result(ceil([a doubleValue]));
    if ([f isEqualToString:@"abs:"]) return number_result(fabs([a doubleValue]));
    if ([f isEqualToString:@"trunc:"]) return number_result(trunc([a doubleValue]));
    if ([f isEqualToString:@"onesComplement:"]) return [NSNumber numberWithLongLong:~[a longLongValue]];
    if ([f isEqualToString:@"bitwiseAnd:with:"]) return [NSNumber numberWithLongLong:[a longLongValue] & [b longLongValue]];
    if ([f isEqualToString:@"bitwiseOr:with:"]) return [NSNumber numberWithLongLong:[a longLongValue] | [b longLongValue]];
    if ([f isEqualToString:@"bitwiseXor:with:"]) return [NSNumber numberWithLongLong:[a longLongValue] ^ [b longLongValue]];
    if ([f isEqualToString:@"leftshift:by:"]) return [NSNumber numberWithLongLong:[a longLongValue] << [b longLongValue]];
    if ([f isEqualToString:@"rightshift:by:"]) return [NSNumber numberWithLongLong:[a longLongValue] >> [b longLongValue]];
    if ([f isEqualToString:@"uppercase:"]) return [a uppercaseString];
    if ([f isEqualToString:@"lowercase:"]) return [a lowercaseString];
    if ([f isEqualToString:@"length:"]) return a ? [NSNumber numberWithUnsignedInteger:[a length]] : nil;
    if ([f isEqualToString:@"canonical:"]) return [a stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch locale:nil];
    if ([f isEqualToString:@"now"]) return [NSDate date];
    if ([f isEqualToString:@"random"]) return number_result((double)arc4random() / UINT32_MAX);
    if ([f isEqualToString:@"randomn:"]) return [NSNumber numberWithUnsignedInt:arc4random_uniform((uint32_t)[a unsignedIntValue])];
    if ([f isEqualToString:@"noindex:"]) return a;
    if ([f isEqualToString:@"distanceToLocation:fromLocation:"]) return nil;
    NSArray *list = as_array(a);
    if ([f isEqualToString:@"count:"]) return [NSNumber numberWithUnsignedInteger:[list count]];
    if ([f isEqualToString:@"sum:"] || [f isEqualToString:@"average:"]) {
        NSDecimalNumber *sum = [NSDecimalNumber zero];
        for (id v in list) sum = [sum decimalNumberByAdding:as_decimal(v)];
        if ([f isEqualToString:@"sum:"]) return sum;
        return [list count] ? [sum decimalNumberByDividingBy:[NSDecimalNumber decimalNumberWithMantissa:[list count] exponent:0 isNegative:NO]] : nil;
    }
    if ([f isEqualToString:@"min:"] || [f isEqualToString:@"max:"]) {
        id best = nil;
        BOOL max = [f isEqualToString:@"max:"];
        for (id v in list) if (!best || [v compare:best] == (max ? NSOrderedDescending : NSOrderedAscending)) best = v;
        return best;
    }
    if ([f isEqualToString:@"median:"]) {
        NSArray *s = [list sortedArrayUsingSelector:@selector(compare:)];
        return [s count] ? s[[s count] / 2] : nil;
    }
    if ([f isEqualToString:@"mode:"]) {
        NSCountedSet *c = [NSCountedSet setWithArray:list];
        NSMutableArray *r = [NSMutableArray array];
        NSUInteger most = 0;
        for (id v in c) most = MAX(most, [c countForObject:v]);
        for (id v in c) if ([c countForObject:v] == most) [r addObject:v];
        return r;
    }
    if ([f isEqualToString:@"stddev:"]) {
        double sum = 0, sq = 0;
        for (id v in list) { sum += [v doubleValue]; sq += [v doubleValue] * [v doubleValue]; }
        double n = (double)[list count];
        return n ? number_result(sqrt(sq / n - (sum / n) * (sum / n))) : nil;
    }
    FinchRaise(NSInvalidArgumentException, "Unsupported function %s", [f UTF8String]);
}

static id
index_into(id collection, id index)
{
    if ([index isKindOfClass:[NSString class]]) {
        NSArray *a = as_array(collection);
        if ([index isEqualToString:@"SIZE"]) return [NSNumber numberWithUnsignedInteger:[collection count]];
        if ([index isEqualToString:@"FIRST"]) return [a firstObject];
        if ([index isEqualToString:@"LAST"]) return [a lastObject];
        if ([collection isKindOfClass:[NSDictionary class]]) return [collection objectForKey:index];
        return nil;
    }
    if ([collection isKindOfClass:[NSDictionary class]]) return [collection objectForKey:index];
    NSArray *a = as_array(collection);
    NSUInteger i = [index unsignedIntegerValue];
    if (i >= [a count]) FinchRaise(NSRangeException, "*** -[NSArray objectAtIndex:]: index %lu beyond bounds", (unsigned long)i);
    return a[i];
}

static id
cast(id value, NSString *type)
{
    if ([type isEqualToString:@"NSDate"]) return [NSDate dateWithTimeIntervalSinceReferenceDate:[value doubleValue]];
    if ([type isEqualToString:@"NSNumber"]) {
        if ([value isKindOfClass:[NSDate class]]) return number_result([value timeIntervalSinceReferenceDate]);
        if ([value isKindOfClass:[NSString class]]) return number_result([value doubleValue]);
        return value;
    }
    if ([type isEqualToString:@"NSString"]) return [value description];
    Class c = NSClassFromString(type);
    return [value isKindOfClass:c] ? value : nil;
}

- (id)expressionValueWithObject:(id)object context:(NSMutableDictionary *)context
{
    if (_expressionType == SYMBOLIC_TYPE || _expressionType == KEY_PATH_SPECIFIER_TYPE) return _value;
    switch (_expressionType) {
    case NSConstantValueExpressionType: return _value;
    case NSEvaluatedObjectExpressionType: return object;
    case NSVariableExpressionType: {
        id v = [context objectForKey:_value];
        if (!v && ![context objectForKey:_value])
            FinchRaise(NSInvalidArgumentException, "Can't get value for '%s' in bindings %s.", [_value UTF8String], [[context description] UTF8String]);
        return v == [NSNull null] ? nil : v;
    }
    case NSKeyPathExpressionType: return [object valueForKeyPath:_value];
    case NSAnyKeyExpressionType: return [object isKindOfClass:[NSDictionary class]] ? [object allValues] : nil;
    case NSAggregateExpressionType: {
        NSMutableArray *a = [NSMutableArray array];
        for (NSExpression *e in _arguments) {
            id v = [e expressionValueWithObject:object context:context];
            [a addObject:v ? v : [NSNull null]];
        }
        return a;
    }
    case NSUnionSetExpressionType: case NSIntersectSetExpressionType: case NSMinusSetExpressionType: {
        NSMutableSet *s = [NSMutableSet setWithArray:as_array([_operand expressionValueWithObject:object context:context])];
        NSSet *r = [NSSet setWithArray:as_array([_right expressionValueWithObject:object context:context])];
        if (_expressionType == NSUnionSetExpressionType) [s unionSet:r];
        else if (_expressionType == NSIntersectSetExpressionType) [s intersectSet:r];
        else [s minusSet:r];
        return s;
    }
    case NSSubqueryExpressionType: {
        id coll = [_operand expressionValueWithObject:object context:context];
        NSMutableDictionary *bindings = context ? [[context mutableCopy] autorelease] : [NSMutableDictionary dictionary];
        NSMutableArray *r = [NSMutableArray array];
        for (id v in as_array(coll)) {
            [bindings setObject:v forKey:_value];
            if ([evaluate_predicate(_predicate, object, bindings) boolValue]) [r addObject:v];
        }
        return r;
    }
    case NSConditionalExpressionType:
        return [evaluate_predicate(_predicate, object, context) boolValue] ? [_operand expressionValueWithObject:object context:context]
                                                                           : [_right expressionValueWithObject:object context:context];
    case NSBlockExpressionType: return ((id (^)(id, NSArray *, NSMutableDictionary *))_value)(object, _arguments, context);
    case NSFunctionExpressionType: break;
    }
    NSMutableArray *args = [NSMutableArray array];
    for (NSExpression *e in _arguments) {
        id v = [e expressionValueWithObject:object context:context];
        [args addObject:v ? v : [NSNull null]];
    }
    for (NSUInteger i = 0; i < [args count]; i++) if (args[i] == [NSNull null] && ![_value hasPrefix:@"objectFrom"]) args[i] = (id)kCFNull;
    if (_operand) {
        id target = [_operand expressionValueWithObject:object context:context];
        if ([_value isEqualToString:@"valueForKeyPath:"]) return [target valueForKeyPath:[args firstObject]];
        SEL sel = NSSelectorFromString(_value);
        if (![target respondsToSelector:sel]) return nil;
        /* arm64 passes variadic arguments on the stack: call through exact types */
        switch ([args count]) {
        case 0: return ((id (*)(id, SEL))objc_msgSend)(target, sel);
        case 1: return ((id (*)(id, SEL, id))objc_msgSend)(target, sel, args[0]);
        case 2: return ((id (*)(id, SEL, id, id))objc_msgSend)(target, sel, args[0], args[1]);
        case 3: return ((id (*)(id, SEL, id, id, id))objc_msgSend)(target, sel, args[0], args[1], args[2]);
        default: return ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(target, sel, args[0], args[1], args[2], args[3]);
        }
    }
    if ([_value isEqualToString:@"objectFrom:withIndex:"]) return index_into(args[0] == [NSNull null] ? nil : args[0], args[1]);
    if ([_value isEqualToString:@"castObject:toType:"]) return cast(args[0], args[1]);
    for (NSUInteger i = 0; i < [args count]; i++) if (args[i] == (id)kCFNull) return nil;
    return arithmetic(_value, args);
}

@end

/* MARK: - Predicates */

@interface NSTruePredicate : NSPredicate @end
@interface NSFalsePredicate : NSPredicate @end
@interface NSBlockPredicate : NSPredicate {
@public
    BOOL (^_block)(id, NSDictionary *);
}
@end

static NSPredicate *parse_predicate(NSString *format, NSArray *argumentArray, va_list *argList);

/* MARK: - Metadata query strings */

/* Spotlight's query language, as Apple's translates it: comparisons ("attr == value",
   =, !=, <, <=, >, >=) of an attribute (or * for any) with a quoted or bare value that
   ends in modifiers (c, d, w); a value starting or ending in * a BEGINSWITH, ENDSWITH or
   CONTAINS; && binding tighter than ||, each grouping to the right; ! pushed into what it
   negates; InRange(attr, low, high); $time values made dates. Values stay strings, and
   what follows the first whole expression is ignored. */
typedef struct {
    NSString *text;
    NSUInteger at;
    BOOL failed;
} MDQuery;

static NSPredicate *mdq_or(MDQuery *q);

static unichar
mdq_peek(MDQuery *q, NSUInteger ahead)
{
    return q->at + ahead < [q->text length] ? [q->text characterAtIndex:q->at + ahead] : 0;
}

static void
mdq_space(MDQuery *q)
{
    while (q->at < [q->text length] && [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:mdq_peek(q, 0)])
        q->at++;
}

static BOOL
mdq_take(MDQuery *q, NSString *token)
{
    mdq_space(q);
    if ([q->text length] - q->at >= [token length] && [[q->text substringWithRange:NSMakeRange(q->at, [token length])] isEqualToString:token]) {
        q->at += [token length];
        return YES;
    }
    return NO;
}

static BOOL
mdq_bare(unichar c)
{
    return c && ![[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:c] && c != '(' && c != ')' && c != '&' && c != '|' &&
           c != '=' && c != '!' && c != '<' && c != '>' && c != '"' && c != '\'' && c != ',';
}

static NSString *
mdq_word(MDQuery *q)
{
    mdq_space(q);
    NSUInteger start = q->at;
    while (mdq_bare(mdq_peek(q, 0)))
        q->at++;
    return q->at > start ? [q->text substringWithRange:NSMakeRange(start, q->at - start)] : nil;
}

static NSArray *mdq_multivalued(void)
{
    static NSArray *names;
    if (!names)
        names = [@[ @"kMDItemAuthors", @"kMDItemKeywords", @"kMDItemContentTypeTree", @"kMDItemEmailAddresses", @"kMDItemPhoneNumbers",
                    @"kMDItemContributors", @"kMDItemEditors", @"kMDItemFonts", @"kMDItemLanguages", @"kMDItemRecipients",
                    @"kMDItemWhereFroms", @"kMDItemProjects", @"kMDItemUserTags", @"kMDItemCodecs", @"kMDItemMediaTypes",
                    @"kMDItemEncodingApplications", @"kMDItemOrganizations", @"kMDItemAuthorEmailAddresses",
                    @"kMDItemRecipientEmailAddresses", @"kMDItemInstantMessageAddresses", @"kMDItemAuthorAddresses",
                    @"kMDItemRecipientAddresses", @"kMDItemPerformers", @"kMDItemAudiences", @"kMDItemLayerNames",
                    @"kMDItemSupportFileType", @"kMDItemExecutableArchitectures", @"kMDItemApplicationCategories" ] retain];
    return names;
}

/* "$time.today(-1)" and the like as "$time.iso(...)" in UTC; others unchanged. */
static NSString *
mdq_time(NSString *value)
{
    NSString *rest = [value substringFromIndex:6];
    NSInteger offset = 0;
    NSRange paren = [rest rangeOfString:@"("];
    NSString *name = rest;
    if (paren.location != NSNotFound) {
        if ([rest hasPrefix:@"iso("])
            return value;
        name = [rest substringToIndex:paren.location];
        offset = [[rest substringFromIndex:NSMaxRange(paren)] integerValue];
    }
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDate *now = [NSDate date], *date = nil;
    NSDateComponents *step = [[[NSDateComponents alloc] init] autorelease];
    NSCalendarUnit start = 0;
    if ([name isEqualToString:@"now"]) {
        date = [now dateByAddingTimeInterval:offset];
    } else if ([name isEqualToString:@"today"] || [name isEqualToString:@"yesterday"]) {
        start = NSCalendarUnitDay;
        step.day = offset - ([name isEqualToString:@"yesterday"] ? 1 : 0);
    } else if ([name isEqualToString:@"this_week"]) {
        start = NSCalendarUnitWeekOfYear;
        step.weekOfYear = offset;
    } else if ([name isEqualToString:@"this_month"]) {
        start = NSCalendarUnitMonth;
        step.month = offset;
    } else if ([name isEqualToString:@"this_year"]) {
        start = NSCalendarUnitYear;
        step.year = offset;
    } else {
        return value;
    }
    if (!date) {
        NSDate *begin = nil;
        [calendar rangeOfUnit:start startDate:&begin interval:NULL forDate:now];
        date = [calendar dateByAddingComponents:step toDate:begin options:0];
    }
    NSDateFormatter *iso = [[[NSDateFormatter alloc] init] autorelease];
    iso.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    iso.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    iso.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
    return [NSString stringWithFormat:@"$time.iso(%@)", [iso stringFromDate:date]];
}

static NSNumber *
mdq_number(NSString *text)
{
    if ([text length] >= 2 && ([text hasPrefix:@"\""] || [text hasPrefix:@"'"]))
        return @0;
    double d = [text doubleValue];
    return d == (double)(long long)d ? [NSNumber numberWithLongLong:(long long)d] : [NSNumber numberWithDouble:d];
}

static NSPredicate *
mdq_comparison(MDQuery *q)
{
    mdq_space(q);
    NSString *attribute;
    if (mdq_peek(q, 0) == '*') {
        q->at++;
        attribute = @"*";
    } else if (!(attribute = mdq_word(q))) {
        q->failed = YES;
        return nil;
    }
    NSPredicateOperatorType type;
    BOOL negated = NO;
    if (mdq_take(q, @"=="))
        type = NSEqualToPredicateOperatorType;
    else if (mdq_take(q, @"!=")) {
        type = NSNotEqualToPredicateOperatorType;
        negated = YES;
    } else if (mdq_take(q, @"<="))
        type = NSLessThanOrEqualToPredicateOperatorType;
    else if (mdq_take(q, @">="))
        type = NSGreaterThanOrEqualToPredicateOperatorType;
    else if (mdq_take(q, @"<"))
        type = NSLessThanPredicateOperatorType;
    else if (mdq_take(q, @">"))
        type = NSGreaterThanPredicateOperatorType;
    else if (mdq_take(q, @"="))
        type = NSEqualToPredicateOperatorType;
    else {
        q->failed = YES;
        return nil;
    }
    mdq_space(q);
    unichar quote = mdq_peek(q, 0);
    NSMutableString *value = [NSMutableString string];
    BOOL leadingStar = NO, trailingStar = NO, wasEscaped = NO;
    NSComparisonPredicateOptions options = 0;
    if (quote == '"' || quote == '\'') {
        q->at++;
        NSUInteger begin = [value length];
        for (;;) {
            unichar c = mdq_peek(q, 0);
            if (!c) {
                q->failed = YES;
                return nil;
            }
            q->at++;
            if (c == quote)
                break;
            wasEscaped = c == '\\';
            if (wasEscaped) {
                c = mdq_peek(q, 0);
                q->at++;
            } else if (c == '*') {
                if ([value length] == begin)
                    leadingStar = YES;
                trailingStar = mdq_peek(q, 0) == quote;
            }
            [value appendFormat:@"%C", c];
        }
        for (unichar m; (m = mdq_peek(q, 0)) && [[NSCharacterSet letterCharacterSet] characterIsMember:m]; q->at++) {
            if (m == 'c')
                options |= NSCaseInsensitivePredicateOption;
            else if (m == 'd')
                options |= NSDiacriticInsensitivePredicateOption | LOCALE_OPTION;
            else if (m == 'w')
                options |= 0x10;
        }
    } else {
        NSString *word = mdq_word(q);
        if (!word) {
            q->failed = YES;
            return nil;
        }
        if ([word hasPrefix:@"$time."]) {
            if (mdq_peek(q, 0) == '(') {
                NSUInteger close = [q->text rangeOfString:@")" options:0 range:NSMakeRange(q->at, [q->text length] - q->at)].location;
                if (close == NSNotFound) {
                    q->failed = YES;
                    return nil;
                }
                word = [word stringByAppendingString:[q->text substringWithRange:NSMakeRange(q->at, close + 1 - q->at)]];
                q->at = close + 1;
            }
            word = mdq_time(word);
        }
        else {
            leadingStar = [word hasPrefix:@"*"];
            trailingStar = [word hasSuffix:@"*"];
        }
        [value setString:word];
    }
    NSPredicateOperatorType wild = 0;
    NSUInteger n = [value length];
    if (leadingStar && trailingStar && n > 2)
        wild = NSContainsPredicateOperatorType, value = [[[value substringWithRange:NSMakeRange(1, n - 2)] mutableCopy] autorelease];
    else if (leadingStar && n >= 2)
        wild = NSEndsWithPredicateOperatorType, value = [[[value substringFromIndex:1] mutableCopy] autorelease];
    else if (trailingStar)
        wild = NSBeginsWithPredicateOperatorType, value = [[[value substringToIndex:n - 1] mutableCopy] autorelease];
    NSExpression *left = [attribute isEqualToString:@"*"] ? [NSExpression expressionForAnyKey] : [NSExpression expressionForKeyPath:attribute];
    NSComparisonPredicateModifier modifier = [mdq_multivalued() containsObject:attribute] ? NSAnyPredicateModifier : NSDirectPredicateModifier;
    NSPredicate *p = [NSComparisonPredicate predicateWithLeftExpression:left
                                                        rightExpression:[NSExpression expressionForConstantValue:[[value copy] autorelease]]
                                                               modifier:modifier
                                                                   type:wild ?: type
                                                                options:options];
    return wild && negated ? [NSCompoundPredicate notPredicateWithSubpredicate:p] : p;
}

static NSPredicate *
mdq_negate(NSPredicate *p)
{
    if ([p isKindOfClass:[NSCompoundPredicate class]]) {
        NSCompoundPredicate *c = (NSCompoundPredicate *)p;
        if (c.compoundPredicateType == NSNotPredicateType)
            return c.subpredicates.firstObject;
        NSMutableArray *parts = [NSMutableArray array];
        for (NSPredicate *sub in c.subpredicates)
            [parts addObject:mdq_negate(sub)];
        return c.compoundPredicateType == NSAndPredicateType ? [NSCompoundPredicate orPredicateWithSubpredicates:parts]
                                                             : [NSCompoundPredicate andPredicateWithSubpredicates:parts];
    }
    NSComparisonPredicate *c = (NSComparisonPredicate *)p;
    NSPredicateOperatorType opposite;
    switch (c.predicateOperatorType) {
    case NSEqualToPredicateOperatorType: opposite = NSNotEqualToPredicateOperatorType; break;
    case NSNotEqualToPredicateOperatorType: opposite = NSEqualToPredicateOperatorType; break;
    case NSLessThanPredicateOperatorType: opposite = NSGreaterThanOrEqualToPredicateOperatorType; break;
    case NSLessThanOrEqualToPredicateOperatorType: opposite = NSGreaterThanPredicateOperatorType; break;
    case NSGreaterThanPredicateOperatorType: opposite = NSLessThanOrEqualToPredicateOperatorType; break;
    case NSGreaterThanOrEqualToPredicateOperatorType: opposite = NSLessThanPredicateOperatorType; break;
    default: return [NSCompoundPredicate notPredicateWithSubpredicate:p];
    }
    return [NSComparisonPredicate predicateWithLeftExpression:c.leftExpression rightExpression:c.rightExpression
                                                     modifier:c.comparisonPredicateModifier type:opposite options:c.options];
}

static NSPredicate *
mdq_primary(MDQuery *q)
{
    if (mdq_take(q, @"!")) {
        NSPredicate *p = mdq_primary(q);
        return p ? mdq_negate(p) : nil;
    }
    if (mdq_take(q, @"(")) {
        NSPredicate *p = mdq_or(q);
        if (!p || !mdq_take(q, @")")) {
            q->failed = YES;
            return nil;
        }
        return p;
    }
    NSUInteger mark = q->at;
    if (mdq_take(q, @"InRange") && mdq_take(q, @"(")) {
        NSString *attribute = mdq_word(q);
        NSMutableArray *bounds = [NSMutableArray array];
        for (int i = 0; i < 2; i++) {
            if (!mdq_take(q, @",")) {
                q->failed = YES;
                return nil;
            }
            mdq_space(q);
            NSUInteger start = q->at;
            while (mdq_peek(q, 0) && mdq_peek(q, 0) != ',' && mdq_peek(q, 0) != ')')
                q->at++;
            [bounds addObject:[NSExpression expressionForConstantValue:mdq_number([[q->text substringWithRange:NSMakeRange(start, q->at - start)]
                                  stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]])]];
        }
        if (!attribute || !mdq_take(q, @")")) {
            q->failed = YES;
            return nil;
        }
        return [NSComparisonPredicate predicateWithLeftExpression:[NSExpression expressionForKeyPath:attribute]
                                                  rightExpression:[NSExpression expressionForAggregate:bounds]
                                                         modifier:NSDirectPredicateModifier
                                                             type:NSBetweenPredicateOperatorType
                                                          options:0];
    }
    q->at = mark;
    return mdq_comparison(q);
}

static NSPredicate *
mdq_and(MDQuery *q)
{
    NSPredicate *left = mdq_primary(q);
    if (!left || !mdq_take(q, @"&&"))
        return left;
    NSPredicate *right = mdq_and(q);
    return right ? [NSCompoundPredicate andPredicateWithSubpredicates:@[ left, right ]] : nil;
}

static NSPredicate *
mdq_or(MDQuery *q)
{
    NSPredicate *left = mdq_and(q);
    if (!left || !mdq_take(q, @"||"))
        return left;
    NSPredicate *right = mdq_or(q);
    return right ? [NSCompoundPredicate orPredicateWithSubpredicates:@[ left, right ]] : nil;
}

@implementation NSPredicate

+ (BOOL)supportsSecureCoding { return YES; }

+ (NSPredicate *)predicateWithFormat:(NSString *)format argumentArray:(NSArray *)arguments { return parse_predicate(format, arguments, NULL); }

+ (NSPredicate *)predicateWithFormat:(NSString *)format, ...
{
    va_list ap;
    va_start(ap, format);
    NSPredicate *p = parse_predicate(format, nil, &ap);
    va_end(ap);
    return p;
}

+ (NSPredicate *)predicateWithFormat:(NSString *)format arguments:(va_list)argList
{
    va_list ap;
    va_copy(ap, argList);
    NSPredicate *p = parse_predicate(format, nil, &ap);
    va_end(ap);
    return p;
}

+ (NSPredicate *)predicateFromMetadataQueryString:(NSString *)queryString
{
    MDQuery q = { queryString ?: @"", 0, NO };
    NSPredicate *p = mdq_or(&q);
    if (!p || q.failed)
        [NSException raise:NSInternalInconsistencyException format:@"Syntax error in Metadata query string: %@", queryString];
    return p;
}

+ (NSPredicate *)predicateWithValue:(BOOL)value
{
    return [[[(value ? [NSTruePredicate class] : [NSFalsePredicate class]) alloc] init] autorelease];
}

+ (NSPredicate *)predicateWithBlock:(BOOL (^)(id, NSDictionary<NSString *, id> *))block
{
    NSBlockPredicate *p = [[[NSBlockPredicate alloc] init] autorelease];
    p->_block = [block copy];
    return p;
}

- (NSString *)predicateFormat { FinchAbstract(self, _cmd); }
- (NSString *)description { return [self predicateFormat]; }
- (instancetype)predicateWithSubstitutionVariables:(NSDictionary<NSString *, id> *)variables { return self; }
- (BOOL)evaluateWithObject:(id)object { return [self evaluateWithObject:object substitutionVariables:nil]; }
- (BOOL)evaluateWithObject:(id)object substitutionVariables:(NSDictionary<NSString *, id> *)bindings { FinchAbstract(self, _cmd); }
- (void)allowEvaluation { }
/* Evaluation is allowed once a validator has seen the predicate; Finch's validators
   accept every predicate they are shown. */
- (BOOL)allowEvaluationWithValidator:(id)validator error:(NSError **)error
{
    (void)validator; (void)error;
    [self allowEvaluation];
    return YES;
}
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
- (void)encodeWithCoder:(NSCoder *)coder { }
- (BOOL)isEqual:(id)object { return object == self || ([object isKindOfClass:[NSPredicate class]] && [[self predicateFormat] isEqualToString:[object predicateFormat]]); }
- (NSUInteger)hash { return [[self predicateFormat] hash]; }

@end

@implementation NSTruePredicate
- (NSString *)predicateFormat { return @"TRUEPREDICATE"; }
- (BOOL)evaluateWithObject:(id)object substitutionVariables:(NSDictionary *)bindings { return YES; }
@end

@implementation NSFalsePredicate
- (NSString *)predicateFormat { return @"FALSEPREDICATE"; }
- (BOOL)evaluateWithObject:(id)object substitutionVariables:(NSDictionary *)bindings { return NO; }
@end

@implementation NSBlockPredicate
- (void)dealloc { [_block release]; [super dealloc]; }
- (void)encodeWithCoder:(NSCoder *)coder { FinchRaise(NSInvalidArgumentException, "NSBlockPredicate cannot be encoded or decoded"); }
- (instancetype)initWithCoder:(NSCoder *)coder { [self release]; FinchRaise(NSInvalidArgumentException, "NSBlockPredicate cannot be encoded or decoded"); }
- (NSString *)predicateFormat { return [NSString stringWithFormat:@"BLOCKPREDICATE(%p)", _block]; }
- (BOOL)evaluateWithObject:(id)object substitutionVariables:(NSDictionary *)bindings { return _block(object, bindings); }
@end

static id
evaluate_predicate(NSPredicate *p, id object, NSMutableDictionary *bindings)
{
    return [NSNumber numberWithBool:[p evaluateWithObject:object substitutionVariables:bindings]];
}

/* Constants for the variables in an expression. */
static NSExpression *
substitute(NSExpression *e, NSDictionary *vars)
{
    if (!e) return nil;
    switch (e->_expressionType) {
    case NSVariableExpressionType: {
        id v = [vars objectForKey:e->_value];
        return v ? [NSExpression expressionForConstantValue:v == [NSNull null] ? nil : v] : e;
    }
    case NSFunctionExpressionType: case NSAggregateExpressionType: case NSBlockExpressionType: case NSUnionSetExpressionType:
    case NSIntersectSetExpressionType: case NSMinusSetExpressionType: case NSSubqueryExpressionType: case NSConditionalExpressionType: {
        NSExpression *c = [[[[e class] alloc] initWithExpressionType:e->_expressionType] autorelease];
        c->_value = [e->_value retain];
        c->_operand = [substitute(e->_operand, vars) retain];
        c->_right = [substitute(e->_right, vars) retain];
        c->_predicate = [[e->_predicate predicateWithSubstitutionVariables:vars] retain];
        NSMutableArray *a = e->_arguments ? [NSMutableArray array] : nil;
        for (NSExpression *x in e->_arguments) [a addObject:substitute(x, vars)];
        c->_arguments = [a copy];
        return c;
    }
    default: return e;
    }
}

/* MARK: - Operators in archives */

/* What a comparison is, as Apple's archives hold it: an object of a class per kind of
   operator, with its type, modifier and options. */
@interface NSPredicateOperator : NSObject <NSSecureCoding> {
@public
    NSPredicateOperatorType _type;
    NSComparisonPredicateModifier _modifier;
    NSComparisonPredicateOptions _options;
    NSString *_selectorName;
}
@end
@interface NSEqualityPredicateOperator : NSPredicateOperator @end
@interface NSComparisonPredicateOperator : NSPredicateOperator @end
@interface NSStringPredicateOperator : NSPredicateOperator @end
@interface NSLikePredicateOperator : NSStringPredicateOperator @end
@interface NSMatchingPredicateOperator : NSStringPredicateOperator @end
@interface NSSubstringPredicateOperator : NSStringPredicateOperator @end
@interface NSInPredicateOperator : NSStringPredicateOperator @end
@interface NSBetweenPredicateOperator : NSPredicateOperator @end
@interface NSCustomPredicateOperator : NSPredicateOperator @end

static Class
operator_class(NSPredicateOperatorType type)
{
    switch (type) {
    case NSEqualToPredicateOperatorType: case NSNotEqualToPredicateOperatorType: return [NSEqualityPredicateOperator class];
    case NSMatchesPredicateOperatorType: return [NSMatchingPredicateOperator class];
    case NSLikePredicateOperatorType: return [NSLikePredicateOperator class];
    case NSBeginsWithPredicateOperatorType: case NSEndsWithPredicateOperatorType: return [NSSubstringPredicateOperator class];
    case NSInPredicateOperatorType: case NSContainsPredicateOperatorType: return [NSInPredicateOperator class];
    case NSBetweenPredicateOperatorType: return [NSBetweenPredicateOperator class];
    case NSCustomSelectorPredicateOperatorType: return [NSCustomPredicateOperator class];
    default: return [NSComparisonPredicateOperator class];
    }
}

@implementation NSPredicateOperator
+ (BOOL)supportsSecureCoding { return YES; }
- (void)dealloc { [_selectorName release]; [super dealloc]; }

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeInteger:_type forKey:@"NSOperatorType"];
    [coder encodeInteger:_modifier forKey:@"NSModifier"];
    if ([self isKindOfClass:[NSStringPredicateOperator class]]) [coder encodeInteger:_options forKey:@"NSFlags"];
    if ([self isKindOfClass:[NSEqualityPredicateOperator class]]) {
        [coder encodeBool:_type == NSNotEqualToPredicateOperatorType forKey:@"NSNegate"];
        [coder encodeInteger:_options forKey:@"NSOptions"];
    }
    if ([self isKindOfClass:[NSComparisonPredicateOperator class]]) {
        [coder encodeInteger:_type forKey:@"NSVariant"];
        [coder encodeInteger:_options forKey:@"NSOptions"];
    }
    if ([self isKindOfClass:[NSSubstringPredicateOperator class]])
        [coder encodeInteger:_type == NSEndsWithPredicateOperatorType forKey:@"NSPosition"];
    if (_selectorName) [coder encodeObject:_selectorName forKey:@"NSSelectorName"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _type = [coder decodeIntegerForKey:@"NSOperatorType"];
        _modifier = [coder decodeIntegerForKey:@"NSModifier"];
        _options = [coder decodeIntegerForKey:[self isKindOfClass:[NSStringPredicateOperator class]] ? @"NSFlags" : @"NSOptions"];
        _selectorName = [[coder decodeObjectOfClass:[NSString class] forKey:@"NSSelectorName"] copy];
    }
    return self;
}
@end
@implementation NSEqualityPredicateOperator @end
@implementation NSComparisonPredicateOperator @end
@implementation NSStringPredicateOperator @end
@implementation NSLikePredicateOperator @end
@implementation NSMatchingPredicateOperator @end
@implementation NSSubstringPredicateOperator @end
@implementation NSInPredicateOperator @end
@implementation NSBetweenPredicateOperator @end
@implementation NSCustomPredicateOperator @end

/* MARK: - NSComparisonPredicate */

/* The UTI operators' types (not in the headers). */
enum { UTI_EQUALS = 1100, UTI_CONFORMS_TO = 1101 };

@implementation NSComparisonPredicate {
    NSExpression *_left, *_rightExpr;
    NSComparisonPredicateModifier _modifier;
    NSPredicateOperatorType _type;
    NSComparisonPredicateOptions _options;
    SEL _selector;
}

+ (NSComparisonPredicate *)predicateWithLeftExpression:(NSExpression *)lhs rightExpression:(NSExpression *)rhs modifier:(NSComparisonPredicateModifier)modifier
                                                   type:(NSPredicateOperatorType)type options:(NSComparisonPredicateOptions)options
{
    return [[[self alloc] initWithLeftExpression:lhs rightExpression:rhs modifier:modifier type:type options:options] autorelease];
}

+ (NSComparisonPredicate *)predicateWithLeftExpression:(NSExpression *)lhs rightExpression:(NSExpression *)rhs customSelector:(SEL)selector
{
    return [[[self alloc] initWithLeftExpression:lhs rightExpression:rhs customSelector:selector] autorelease];
}

- (instancetype)initWithLeftExpression:(NSExpression *)lhs rightExpression:(NSExpression *)rhs modifier:(NSComparisonPredicateModifier)modifier
                                  type:(NSPredicateOperatorType)type options:(NSComparisonPredicateOptions)options
{
    if (options && (type == (NSPredicateOperatorType)UTI_EQUALS || type == (NSPredicateOperatorType)UTI_CONFORMS_TO)) {
        [self release];
        [NSException raise:NSInternalInconsistencyException format:@"Unknown predicate type %lu", (unsigned long)type];
    }
    if ((self = [super init])) {
        _left = [lhs retain];
        _rightExpr = [rhs retain];
        _modifier = modifier;
        _type = type;
        _options = options;
    }
    return self;
}

- (instancetype)initWithLeftExpression:(NSExpression *)lhs rightExpression:(NSExpression *)rhs customSelector:(SEL)selector
{
    if ((self = [self initWithLeftExpression:lhs rightExpression:rhs modifier:NSDirectPredicateModifier type:NSCustomSelectorPredicateOperatorType options:0]))
        _selector = selector;
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    NSPredicateOperator *op = [[[operator_class(_type) alloc] init] autorelease];
    op->_type = _type;
    op->_modifier = _modifier;
    op->_options = _options;
    if (_selector) op->_selectorName = [NSStringFromSelector(_selector) copy];
    [coder encodeObject:op forKey:@"NSPredicateOperator"];
    [coder encodeObject:_rightExpr forKey:@"NSRightExpression"];
    [coder encodeObject:_left forKey:@"NSLeftExpression"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSPredicateOperator *op = [coder decodeObjectOfClass:[NSPredicateOperator class] forKey:@"NSPredicateOperator"];
    NSExpression *left = [coder decodeObjectOfClass:[NSExpression class] forKey:@"NSLeftExpression"];
    NSExpression *right = [coder decodeObjectOfClass:[NSExpression class] forKey:@"NSRightExpression"];
    if (![op isKindOfClass:[NSPredicateOperator class]] || ![left isKindOfClass:[NSExpression class]] || ![right isKindOfClass:[NSExpression class]]) {
        [self release];
        return nil;
    }
    if ((self = [self initWithLeftExpression:left rightExpression:right modifier:op->_modifier type:op->_type options:op->_options]) && op->_selectorName)
        _selector = NSSelectorFromString(op->_selectorName);
    return self;
}

- (void)dealloc
{
    [_left release];
    [_rightExpr release];
    [super dealloc];
}

- (NSPredicateOperatorType)predicateOperatorType { return _type; }
- (NSComparisonPredicateModifier)comparisonPredicateModifier { return _modifier; }
- (NSExpression *)leftExpression { return _left; }
- (NSExpression *)rightExpression { return _rightExpr; }
- (SEL)customSelector { return _selector; }
- (NSComparisonPredicateOptions)options { return _options; }

static NSString *
operator_name(NSPredicateOperatorType type)
{
    switch (type) {
    case NSLessThanPredicateOperatorType: return @"<";
    case NSLessThanOrEqualToPredicateOperatorType: return @"<=";
    case NSGreaterThanPredicateOperatorType: return @">";
    case NSGreaterThanOrEqualToPredicateOperatorType: return @">=";
    case NSEqualToPredicateOperatorType: return @"==";
    case NSNotEqualToPredicateOperatorType: return @"!=";
    case NSMatchesPredicateOperatorType: return @"MATCHES";
    case NSLikePredicateOperatorType: return @"LIKE";
    case NSBeginsWithPredicateOperatorType: return @"BEGINSWITH";
    case NSEndsWithPredicateOperatorType: return @"ENDSWITH";
    case NSInPredicateOperatorType: return @"IN";
    case NSContainsPredicateOperatorType: return @"CONTAINS";
    case NSBetweenPredicateOperatorType: return @"BETWEEN";
    case NSCustomSelectorPredicateOperatorType: return @"";
    }
    if ((NSUInteger)type == UTI_CONFORMS_TO) return @"UTI-CONFORMS-TO";
    if ((NSUInteger)type == UTI_EQUALS) return @"UTI-EQUALS";
    return @"?";
}

- (NSString *)predicateFormat
{
    NSMutableString *s = [NSMutableString string];
    if (_modifier == NSAnyPredicateModifier) [s appendString:@"ANY "];
    if (_modifier == NSAllPredicateModifier) [s appendString:@"ALL "];
    NSString *op = _type == NSCustomSelectorPredicateOperatorType ? NSStringFromSelector(_selector) : operator_name(_type);
    NSString *opts = @"";
    /* (Apple's letters: also l, locale-sensitive (8), and w, word-based (16), which
       metadata queries set) */
    if (_options & (NSCaseInsensitivePredicateOption | NSDiacriticInsensitivePredicateOption | NSNormalizedPredicateOption | LOCALE_OPTION | WORD_OPTION)) {
        opts = [NSString stringWithFormat:@"[%@%@%@%@%@]", (_options & NSCaseInsensitivePredicateOption) ? @"c" : @"",
            (_options & NSDiacriticInsensitivePredicateOption) ? @"d" : @"", (_options & LOCALE_OPTION) ? @"l" : @"",
            (_options & NSNormalizedPredicateOption) ? @"n" : @"", (_options & WORD_OPTION) ? @"w" : @""];
    }
    [s appendFormat:@"%@ %@%@ %@", _left, op, opts, _rightExpr];
    return s;
}

- (instancetype)predicateWithSubstitutionVariables:(NSDictionary *)variables
{
    NSComparisonPredicate *p = [[[NSComparisonPredicate alloc] initWithLeftExpression:substitute(_left, variables) rightExpression:substitute(_rightExpr, variables)
                                                                              modifier:_modifier type:_type options:_options] autorelease];
    p->_selector = _selector;
    return p;
}

static NSStringCompareOptions
string_options(NSComparisonPredicateOptions o)
{
    NSStringCompareOptions s = 0;
    if (o & NSNormalizedPredicateOption) return NSLiteralSearch;   /* (Apple's drops the others) */
    if (o & NSCaseInsensitivePredicateOption) s |= NSCaseInsensitiveSearch;
    if (o & NSDiacriticInsensitivePredicateOption) s |= NSDiacriticInsensitiveSearch;
    return s;
}

/* [c] and [d] fold the width too. */
static NSString *
fold_width(NSString *s, NSComparisonPredicateOptions o)
{
    BOOL fold = (o & (NSCaseInsensitivePredicateOption | NSDiacriticInsensitivePredicateOption)) && !(o & NSNormalizedPredicateOption);
    return fold ? [s stringByFoldingWithOptions:NSWidthInsensitiveSearch locale:nil] : s;
}

static BOOL
has_string(NSString *s, NSString *part, NSComparisonPredicateOptions o, NSStringCompareOptions where)
{
    if (![s isKindOfClass:[NSString class]] || ![part isKindOfClass:[NSString class]]) return NO;
    return [fold_width(s, o) rangeOfString:fold_width(part, o) options:string_options(o) | where].location != NSNotFound;
}

/* The order of two strings under a predicate's options: by the current locale with [l];
   by code unit but for the case, accents and width that [c] and [d] fold ([n] and [w] fold
   nothing); as compare: does without any. */
static NSComparisonResult
compare_strings(NSString *a, NSString *b, NSComparisonPredicateOptions o)
{
    if (o == 0) return [a compare:b];
    a = fold_width(a, o);
    b = fold_width(b, o);
    return [a compare:b options:string_options(o) | NSLiteralSearch range:NSMakeRange(0, [a length])
               locale:(o & LOCALE_OPTION) ? [NSLocale currentLocale] : nil];
}

static BOOL
equal_values(id a, id b, NSComparisonPredicateOptions options)
{
    if (a == b) return YES;
    if (!a || !b || a == [NSNull null] || b == [NSNull null]) return (!a || a == [NSNull null]) && (!b || b == [NSNull null]);
    if ([a isKindOfClass:[NSString class]] && [b isKindOfClass:[NSString class]])
        return options ? compare_strings(a, b, options) == NSOrderedSame : [a isEqualToString:b];
    if ([a isKindOfClass:[NSNumber class]] && [b isKindOfClass:[NSNumber class]]) return [a compare:b] == NSOrderedSame;
    return [a isEqual:b];
}

static NSString *
like_pattern(NSString *wild)
{
    NSMutableString *r = [NSMutableString stringWithString:@"^"];
    for (NSUInteger i = 0; i < [wild length]; i++) {
        unichar c = [wild characterAtIndex:i];
        if (c == '*') [r appendString:@".*"];
        else if (c == '?') [r appendString:@"."];
        else if (c == '\\' && i + 1 < [wild length]) [r appendString:[NSRegularExpression escapedPatternForString:[NSString stringWithFormat:@"%C", [wild characterAtIndex:++i]]]];
        else if (c == '\\') [NSException raise:NSInvalidArgumentException format:@"Can't do regex matching, reason: (Can't open pattern U_REGEX_BAD_ESCAPE_SEQUENCE (pattern %@))", wild];
        else [r appendString:[NSRegularExpression escapedPatternForString:[NSString stringWithFormat:@"%C", c]]];
    }
    [r appendString:@"$"];
    return r;
}

/* A regular expression over the whole string, both in their compatibility forms (so that
   an accent composed or not, or a full width letter, matches) but with [n], and without
   accents with [d]; a dot matches a newline too. */
static BOOL
regex_match(NSString *s, NSString *pattern, NSComparisonPredicateOptions options)
{
    if (![s isKindOfClass:[NSString class]] || ![pattern isKindOfClass:[NSString class]]) return NO;
    if (!(options & NSNormalizedPredicateOption)) {
        s = [s precomposedStringWithCompatibilityMapping];
        pattern = [pattern precomposedStringWithCompatibilityMapping];
        if (options & NSDiacriticInsensitivePredicateOption) {
            s = [s stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil];
            pattern = [pattern stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil];
        }
    }
    if (![pattern length]) return NO;
    NSRegularExpressionOptions o = NSRegularExpressionDotMatchesLineSeparators;
    if ((options & NSCaseInsensitivePredicateOption) && !(options & NSNormalizedPredicateOption)) o |= NSRegularExpressionCaseInsensitive;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:o error:NULL];
    if (!re) [NSException raise:NSInvalidArgumentException format:@"Can't do regex matching, reason: (Can't open pattern U_REGEX_RULE_SYNTAX (string %@, pattern %@, case %d, canon %d))",
        s, pattern, (options & NSCaseInsensitivePredicateOption) != 0, (options & NSDiacriticInsensitivePredicateOption) != 0];
    NSRange m = [re rangeOfFirstMatchInString:s options:NSMatchingAnchored range:NSMakeRange(0, [s length])];
    return m.location == 0 && m.length == [s length];
}

/* Uniform type identifiers, in any case; an unknown one conforms only to itself. */
static BOOL
compare_types(id l, id r, BOOL conforms)
{
    if (!l || !r) return NO;
    if (![l isKindOfClass:[NSString class]] || ![r isKindOfClass:[NSString class]]) [NSException raise:NSInvalidArgumentException format:@"Unsupported variant"];
    BOOL known;
    return [l caseInsensitiveCompare:r] == NSOrderedSame || (conforms && FinchTypeConforms([l lowercaseString], [r lowercaseString], &known));
}

static BOOL
compare(id l, id r, NSPredicateOperatorType type, NSComparisonPredicateOptions options, SEL selector)
{
    if (l == [NSNull null]) l = nil;
    if (r == [NSNull null]) r = nil;
    if ((NSUInteger)type == UTI_EQUALS || (NSUInteger)type == UTI_CONFORMS_TO) {
        return compare_types(l, r, (NSUInteger)type == UTI_CONFORMS_TO);
    }
    switch (type) {
    case NSEqualToPredicateOperatorType: return equal_values(l, r, options);
    case NSNotEqualToPredicateOperatorType: return !equal_values(l, r, options);
    case NSLessThanPredicateOperatorType: case NSLessThanOrEqualToPredicateOperatorType:
    case NSGreaterThanPredicateOperatorType: case NSGreaterThanOrEqualToPredicateOperatorType: {
        if (!l || !r) return NO;
        NSComparisonResult c = ([l isKindOfClass:[NSString class]] && [r isKindOfClass:[NSString class]]) ? compare_strings(l, r, options) : [l compare:r];
        if (type == NSLessThanPredicateOperatorType) return c == NSOrderedAscending;
        if (type == NSLessThanOrEqualToPredicateOperatorType) return c != NSOrderedDescending;
        if (type == NSGreaterThanPredicateOperatorType) return c == NSOrderedDescending;
        return c != NSOrderedAscending;
    }
    case NSMatchesPredicateOperatorType: return regex_match(l, r, options);
    case NSLikePredicateOperatorType: return [r isKindOfClass:[NSString class]] && [r length] && regex_match(l, like_pattern(r), options);
    case NSBeginsWithPredicateOperatorType:
        return has_string(l, r, options, NSAnchoredSearch);
    case NSEndsWithPredicateOperatorType:
        return has_string(l, r, options, NSAnchoredSearch | NSBackwardsSearch);
    case NSContainsPredicateOperatorType:
        if ([l isKindOfClass:[NSString class]]) return has_string(l, r, options, 0);
        for (id v in as_array(l)) if (equal_values(v, r, options)) return YES;
        return NO;
    case NSInPredicateOperatorType:
        if ([r isKindOfClass:[NSString class]]) return has_string(r, l, options, 0);
        if ([r isKindOfClass:[NSDictionary class]]) r = [r allValues];
        for (id v in as_array(r)) if (equal_values(l, v, options)) return YES;
        return NO;
    case NSBetweenPredicateOperatorType: {
        NSArray *bounds = as_array(r);
        if ([bounds count] != 2 || !l) return NO;
        return [l compare:bounds[0]] != NSOrderedAscending && [l compare:bounds[1]] != NSOrderedDescending;
    }
    case NSCustomSelectorPredicateOperatorType:
        return ((BOOL (*)(id, SEL, id))objc_msgSend)(l, selector, r);
    }
    return NO;
}

- (BOOL)evaluateWithObject:(id)object substitutionVariables:(NSDictionary *)bindings
{
    NSMutableDictionary *ctx = bindings ? [[bindings mutableCopy] autorelease] : nil;
    id l = [_left expressionValueWithObject:object context:ctx];
    id r = [_rightExpr expressionValueWithObject:object context:ctx];
    if (_modifier == NSDirectPredicateModifier) return compare(l, r, _type, _options, _selector);
    NSArray *items = as_array(l);
    if (!items) {
        if (!l) return NO;
        FinchRaise(NSInvalidArgumentException, "The left hand side for an ALL or ANY operator must be either an NSArray or an NSSet.");
    }
    for (id v in items) {
        BOOL m = compare(v, r, _type, _options, _selector);
        if (_modifier == NSAnyPredicateModifier && m) return YES;
        if (_modifier == NSAllPredicateModifier && !m) return NO;
    }
    return _modifier == NSAllPredicateModifier;
}

@end

/* MARK: - NSCompoundPredicate */

@implementation NSCompoundPredicate {
    NSCompoundPredicateType _type;
    NSArray *_subpredicates;
}

+ (NSCompoundPredicate *)andPredicateWithSubpredicates:(NSArray<NSPredicate *> *)subpredicates
{
    return [[[self alloc] initWithType:NSAndPredicateType subpredicates:subpredicates] autorelease];
}

+ (NSCompoundPredicate *)orPredicateWithSubpredicates:(NSArray<NSPredicate *> *)subpredicates
{
    return [[[self alloc] initWithType:NSOrPredicateType subpredicates:subpredicates] autorelease];
}

+ (NSCompoundPredicate *)notPredicateWithSubpredicate:(NSPredicate *)predicate
{
    return [[[self alloc] initWithType:NSNotPredicateType subpredicates:@[ predicate ]] autorelease];
}

- (instancetype)initWithType:(NSCompoundPredicateType)type subpredicates:(NSArray<NSPredicate *> *)subpredicates
{
    if (type == NSNotPredicateType && ![subpredicates count]) {
        [self release];
        FinchRaise(NSInvalidArgumentException, "Tried to construct NSCompoundPredicate for NSNotPredicateType with %@", subpredicates);
    }
    if ((self = [super init])) {
        _type = type;
        _subpredicates = [subpredicates copy];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeInteger:_type forKey:@"NSCompoundPredicateType"];
    [coder encodeObject:_subpredicates forKey:@"NSSubpredicates"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSCompoundPredicateType type = [coder decodeIntegerForKey:@"NSCompoundPredicateType"];
    NSArray *subs = [coder decodeObjectOfClasses:[NSSet setWithObjects:[NSArray class], [NSPredicate class], nil] forKey:@"NSSubpredicates"];
    BOOL ok = [subs isKindOfClass:[NSArray class]] && type <= NSOrPredicateType && (type != NSNotPredicateType || [subs count]);
    for (id p in ok ? subs : nil) if (![p isKindOfClass:[NSPredicate class]]) ok = NO;
    if (!ok) {
        [self release];
        return nil;
    }
    return [self initWithType:type subpredicates:subs];
}
- (void)dealloc { [_subpredicates release]; [super dealloc]; }
- (NSCompoundPredicateType)compoundPredicateType { return _type; }
- (NSArray *)subpredicates { return _subpredicates; }

/* Compound subpredicates are parenthesized, as Apple's are. */
static NSString *
sub_format(NSPredicate *p)
{
    NSString *f = [p predicateFormat];
    return [p isKindOfClass:[NSCompoundPredicate class]] ? [NSString stringWithFormat:@"(%@)", f] : f;
}

- (NSString *)predicateFormat
{
    if (_type == NSNotPredicateType) {
        /* (Apple's, with more than one: each after the first behind "NOT") */
        if ([_subpredicates count] == 1) return [@"NOT " stringByAppendingString:sub_format([_subpredicates firstObject])];
        NSMutableArray *parts = [NSMutableArray array];
        for (NSPredicate *p in _subpredicates) [parts addObject:sub_format(p)];
        return [parts componentsJoinedByString:@" NOT "];
    }
    if (![_subpredicates count]) return _type == NSAndPredicateType ? @"TRUEPREDICATE" : @"FALSEPREDICATE";
    NSMutableArray *parts = [NSMutableArray array];
    for (NSPredicate *p in _subpredicates) [parts addObject:sub_format(p)];
    return [parts componentsJoinedByString:_type == NSAndPredicateType ? @" AND " : @" OR "];
}

- (instancetype)predicateWithSubstitutionVariables:(NSDictionary *)variables
{
    NSMutableArray *subs = [NSMutableArray array];
    for (NSPredicate *p in _subpredicates) [subs addObject:[p predicateWithSubstitutionVariables:variables]];
    return [[[NSCompoundPredicate alloc] initWithType:_type subpredicates:subs] autorelease];
}

- (BOOL)evaluateWithObject:(id)object substitutionVariables:(NSDictionary *)bindings
{
    switch (_type) {
    case NSNotPredicateType: return ![[_subpredicates firstObject] evaluateWithObject:object substitutionVariables:bindings];
    case NSAndPredicateType:
        for (NSPredicate *p in _subpredicates) if (![p evaluateWithObject:object substitutionVariables:bindings]) return NO;
        return YES;
    case NSOrPredicateType:
        for (NSPredicate *p in _subpredicates) if ([p evaluateWithObject:object substitutionVariables:bindings]) return YES;
        return NO;
    }
    return NO;
}

@end

/* MARK: - The parser */

typedef enum { T_END, T_IDENT, T_NUMBER, T_STRING, T_VARIABLE, T_ARG, T_OP } TokenKind;

typedef struct {
    TokenKind kind;
    NSString *text;     /* identifier, operator, string contents, variable name, arg spec */
    id value;           /* number */
} Token;

typedef struct {
    NSString *format;
    NSMutableArray *tokens;   /* NSValue-wrapped Token pointers, kept alive by `storage` */
    NSMutableData *storage;
    NSUInteger at, count;
    NSArray *argArray;
    NSUInteger argIndex;
    va_list *args;
} Parser;

static void __attribute__((noreturn))
parse_error(Parser *p)
{
    FinchRaise(NSInvalidArgumentException, "Unable to parse the format string \"%@\"", p->format);
}

static Token *
tok(Parser *p, NSUInteger i)
{
    return i < p->count ? &((Token *)[p->storage mutableBytes])[i] : &((Token *)[p->storage mutableBytes])[p->count];
}

static Token *peek(Parser *p) { return tok(p, p->at); }
static Token *next(Parser *p) { Token *t = tok(p, p->at); if (p->at < p->count) p->at++; return t; }

static BOOL
is_word(Token *t, const char *word)
{
    return t->kind == T_IDENT && [t->text caseInsensitiveCompare:[NSString stringWithUTF8String:word]] == NSOrderedSame;
}

static BOOL
is_op(Token *t, const char *op)
{
    return t->kind == T_OP && [t->text isEqualToString:[NSString stringWithUTF8String:op]];
}

static void
expect_op(Parser *p, const char *op)
{
    if (!is_op(next(p), op)) parse_error(p);
}

static void
tokenize(Parser *p)
{
    NSString *s = p->format;
    NSUInteger n = [s length], i = 0;
    NSMutableData *store = [NSMutableData data];
    while (1) {
        while (i < n && [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:[s characterAtIndex:i]]) i++;
        Token t = { T_END, nil, nil };
        if (i >= n) {
            [store appendBytes:&t length:sizeof(t)];
            break;
        }
        unichar c = [s characterAtIndex:i];
        if (c == '"' || c == '\'') {
            NSMutableString *str = [NSMutableString string];
            i++;
            while (i < n && [s characterAtIndex:i] != c) {
                unichar d = [s characterAtIndex:i];
                if (d == '\\' && i + 1 < n) {
                    unichar e = [s characterAtIndex:++i];
                    switch (e) {
                    case 'n': d = '\n'; break;
                    case 't': d = '\t'; break;
                    case 'r': d = '\r'; break;
                    default: d = e; break;
                    }
                }
                [str appendFormat:@"%C", d];
                i++;
            }
            if (i >= n) parse_error(p);
            i++;
            t.kind = T_STRING;
            t.text = [str copy];
        } else if (c == '%') {
            NSUInteger start = i++;
            while (i < n && strchr("lhqz", (char)[s characterAtIndex:i])) i++;
            if (i >= n) parse_error(p);
            i++;
            t.kind = T_ARG;
            t.text = [[s substringWithRange:NSMakeRange(start, i - start)] retain];
            if ([t.text isEqualToString:@"%%"]) {
                t.kind = T_OP;
            }
        } else if (c == '$') {
            NSUInteger start = ++i;
            while (i < n && ([[NSCharacterSet alphanumericCharacterSet] characterIsMember:[s characterAtIndex:i]] || [s characterAtIndex:i] == '_')) i++;
            t.kind = T_VARIABLE;
            t.text = [[s substringWithRange:NSMakeRange(start, i - start)] retain];
        } else if ((c >= '0' && c <= '9') || (c == '.' && i + 1 < n && [s characterAtIndex:i + 1] >= '0' && [s characterAtIndex:i + 1] <= '9')) {
            NSUInteger start = i;
            if (c == '0' && i + 1 < n && strchr("xXoObB", (char)[s characterAtIndex:i + 1])) {
                unichar base = [s characterAtIndex:i + 1];
                i += 2;
                NSUInteger ds = i;
                while (i < n && [[NSCharacterSet alphanumericCharacterSet] characterIsMember:[s characterAtIndex:i]]) i++;
                /* Apple's reads hex; 0o and 0b literals come out as 0. */
                long long v = (base == 'x' || base == 'X') ? strtoll([[s substringWithRange:NSMakeRange(ds, i - ds)] UTF8String], NULL, 16) : 0;
                t.value = [[NSNumber numberWithLongLong:v] retain];
            } else {
                BOOL real = NO;
                while (i < n) {
                    unichar d = [s characterAtIndex:i];
                    if (d >= '0' && d <= '9') { i++; continue; }
                    if (d == '.' && !real) { real = YES; i++; continue; }
                    if ((d == 'e' || d == 'E') && i + 1 < n) {
                        real = YES;
                        i++;
                        if ([s characterAtIndex:i] == '-' || [s characterAtIndex:i] == '+') i++;
                        continue;
                    }
                    break;
                }
                NSString *num = [s substringWithRange:NSMakeRange(start, i - start)];
                t.value = [(real ? [NSNumber numberWithDouble:[num doubleValue]] : [NSNumber numberWithLongLong:[num longLongValue]]) retain];
            }
            t.kind = T_NUMBER;
        } else if ([[NSCharacterSet letterCharacterSet] characterIsMember:c] || c == '_' || c == '@' || c == '#') {
            NSUInteger start = i++;
            while (i < n) {
                unichar d = [s characterAtIndex:i];
                if ([[NSCharacterSet alphanumericCharacterSet] characterIsMember:d] || d == '_' || d == ':') { i++; continue; }
                if (d == '-' && i + 1 < n && [[s substringWithRange:NSMakeRange(start, i - start)] caseInsensitiveCompare:@"UTI"] == NSOrderedSame) { i++; continue; }
                if (d == '-' && [[[s substringWithRange:NSMakeRange(start, i - start)] uppercaseString] hasPrefix:@"UTI-"] && i + 1 < n) { i++; continue; }
                break;
            }
            t.kind = T_IDENT;
            t.text = [[s substringWithRange:NSMakeRange(start, i - start)] retain];
        } else {
            static const char *ops[] = { "**", "==", "!=", "<>", ">=", "=>", "<=", "=<", "&&", "||", "<", ">", "=", "!", "+", "-", "*", "/", "(", ")",
                                         "{", "}", "[", "]", ",", ".", NULL };
            const char *match = NULL;
            for (int k = 0; ops[k]; k++) {
                size_t len = strlen(ops[k]);
                if (i + len <= n && [[s substringWithRange:NSMakeRange(i, len)] isEqualToString:[NSString stringWithUTF8String:ops[k]]]) { match = ops[k]; break; }
            }
            if (!match) parse_error(p);
            t.kind = T_OP;
            t.text = [[NSString stringWithUTF8String:match] retain];
            i += strlen(match);
        }
        [store appendBytes:&t length:sizeof(t)];
    }
    p->storage = store;
    p->count = [store length] / sizeof(Token) - 1;
}

static void
release_tokens(Parser *p)
{
    Token *t = [p->storage mutableBytes];
    for (NSUInteger i = 0; i <= p->count; i++) {
        [t[i].text release];
        [t[i].value release];
    }
}

/* The next argument for a format specifier. */
static id
take_argument(Parser *p, NSString *spec)
{
    if (p->argArray) {
        if (p->argIndex >= [p->argArray count]) parse_error(p);
        id v = p->argArray[p->argIndex++];
        return v == [NSNull null] ? nil : v;
    }
    if (!p->args) parse_error(p);
    unichar c = [spec characterAtIndex:[spec length] - 1];
    BOOL longlong = [spec rangeOfString:@"ll"].location != NSNotFound || [spec rangeOfString:@"q"].location != NSNotFound;
    BOOL lng = !longlong && [spec rangeOfString:@"l"].location != NSNotFound;
    switch (c) {
    case '@': case 'K': return va_arg(*p->args, id);
    case 'd': case 'i':
        if (longlong) return [NSNumber numberWithLongLong:va_arg(*p->args, long long)];
        if (lng) return [NSNumber numberWithLong:va_arg(*p->args, long)];
        return [NSNumber numberWithInt:va_arg(*p->args, int)];
    case 'u': case 'x': case 'X': case 'o':
        if (longlong) return [NSNumber numberWithUnsignedLongLong:va_arg(*p->args, unsigned long long)];
        if (lng) return [NSNumber numberWithUnsignedLong:va_arg(*p->args, unsigned long)];
        return [NSNumber numberWithUnsignedInt:va_arg(*p->args, unsigned int)];
    case 'f': case 'e': case 'g': return [NSNumber numberWithDouble:va_arg(*p->args, double)];
    case 'c': return [NSString stringWithFormat:@"%c", (char)va_arg(*p->args, int)];
    case 's': {
        const char *s = va_arg(*p->args, const char *);
        return s ? [NSString stringWithUTF8String:s] : nil;
    }
    case 'p': return [NSNumber numberWithUnsignedLongLong:(unsigned long long)(uintptr_t)va_arg(*p->args, void *)];
    }
    parse_error(p);
}

static NSExpression *parse_expression(Parser *p);
static NSPredicate *parse_or(Parser *p);

static NSExpression *
keypath_or_function(Parser *p, NSExpression *base, NSString *component)
{
    if (!base) return [NSExpression expressionForKeyPath:component];
    if (base->_expressionType == NSKeyPathExpressionType)
        return [NSExpression expressionForKeyPath:[NSString stringWithFormat:@"%@.%@", base->_value, component]];
    if (base->_expressionType == NSEvaluatedObjectExpressionType) return [NSExpression expressionForKeyPath:component];
    /* (a longer path is one key path, as Apple's) */
    if (base->_expressionType == NSFunctionExpressionType && [base isKindOfClass:[NSKeyPathExpression class]])
        return key_path_of(base->_operand, key_path_specifier([NSString stringWithFormat:@"%@.%@", ((NSExpression *)base->_arguments[0])->_value, component]));
    return key_path_of(base, key_path_specifier(component));
}

static NSString *
identifier_text(Token *t)
{
    return [t->text hasPrefix:@"#"] ? [t->text substringFromIndex:1] : t->text;
}

static NSExpression *
parse_primary(Parser *p)
{
    Token *t = next(p);
    switch (t->kind) {
    case T_NUMBER: return [NSExpression expressionForConstantValue:t->value];
    case T_STRING: return [NSExpression expressionForConstantValue:t->text];
    case T_VARIABLE: return [NSExpression expressionForVariable:t->text];
    case T_ARG: {
        id v = take_argument(p, t->text);
        if ([t->text hasSuffix:@"K"]) {
            if (![v isKindOfClass:[NSString class]]) parse_error(p);
            return [NSExpression expressionForKeyPath:v];
        }
        return [NSExpression expressionForConstantValue:v];
    }
    case T_OP:
        if (is_op(t, "(")) {
            NSExpression *e = parse_expression(p);
            expect_op(p, ")");
            return e;
        }
        if (is_op(t, "{")) {
            NSMutableArray *items = [NSMutableArray array];
            if (!is_op(peek(p), "}")) {
                do [items addObject:parse_expression(p)];
                while (is_op(peek(p), ",") && next(p));
            }
            expect_op(p, "}");
            return [NSExpression expressionForAggregate:items];
        }
        parse_error(p);
    case T_IDENT: break;
    default: parse_error(p);
    }
    NSString *word = [t->text uppercaseString];
    if ([word isEqualToString:@"SELF"]) return [NSExpression expressionForEvaluatedObject];
    if ([word isEqualToString:@"NIL"] || [word isEqualToString:@"NULL"]) return [NSExpression expressionForConstantValue:nil];
    if ([word isEqualToString:@"YES"] || [word isEqualToString:@"TRUE"]) return [NSExpression expressionForConstantValue:@YES];
    if ([word isEqualToString:@"NO"] || [word isEqualToString:@"FALSE"]) return [NSExpression expressionForConstantValue:@NO];
    if ([word isEqualToString:@"FIRST"] || [word isEqualToString:@"LAST"] || [word isEqualToString:@"SIZE"]) return symbol(word);
    if ([word isEqualToString:@"ANYKEY"]) return [NSExpression expressionForAnyKey];
    if ([word isEqualToString:@"SUBQUERY"] && is_op(peek(p), "(")) {
        next(p);
        NSExpression *coll = parse_expression(p);
        expect_op(p, ",");
        Token *v = next(p);
        if (v->kind != T_VARIABLE) parse_error(p);
        expect_op(p, ",");
        NSPredicate *pred = parse_or(p);
        expect_op(p, ")");
        return [NSExpression expressionForSubquery:coll usingIteratorVariable:v->text predicate:pred];
    }
    if ([word isEqualToString:@"FUNCTION"] && is_op(peek(p), "(")) {
        next(p);
        NSExpression *target = parse_expression(p);
        expect_op(p, ",");
        Token *sel = next(p);
        if (sel->kind != T_STRING) parse_error(p);
        NSMutableArray *args = [NSMutableArray array];
        while (is_op(peek(p), ",") && next(p)) [args addObject:parse_expression(p)];
        expect_op(p, ")");
        return [NSExpression expressionForFunction:target selectorName:sel->text arguments:args];
    }
    if (([word isEqualToString:@"CAST"] || [word isEqualToString:@"TERNARY"]) && is_op(peek(p), "(")) {
        next(p);
        if ([word isEqualToString:@"TERNARY"]) {
            NSPredicate *cond = parse_or(p);
            expect_op(p, ",");
            NSExpression *a = parse_expression(p);
            expect_op(p, ",");
            NSExpression *b = parse_expression(p);
            expect_op(p, ")");
            return [NSExpression expressionForConditional:cond trueExpression:a falseExpression:b];
        }
        NSExpression *value = parse_expression(p);
        expect_op(p, ",");
        NSExpression *type = parse_expression(p);
        expect_op(p, ")");
        /* Casts of constants are done here, as Apple's are. */
        if (type->_expressionType == NSConstantValueExpressionType && value->_expressionType == NSConstantValueExpressionType &&
            [type->_value isKindOfClass:[NSString class]])
            return [NSExpression expressionForConstantValue:cast(value->_value, type->_value)];
        return [NSExpression expressionForFunction:@"castObject:toType:" arguments:@[ value, type ]];
    }
    /* A function call: name:(args), e.g. sum:({1, 2}) */
    if ([t->text hasSuffix:@":"] && is_op(peek(p), "(")) {
        next(p);
        NSMutableArray *args = [NSMutableArray array];
        if (!is_op(peek(p), ")")) {
            do [args addObject:parse_expression(p)];
            while (is_op(peek(p), ",") && next(p));
        }
        expect_op(p, ")");
        return [NSExpression expressionForFunction:t->text arguments:args];
    }
    if (([word isEqualToString:@"NOW"] || [word isEqualToString:@"RANDOM"]) && is_op(peek(p), "(")) {
        next(p);
        expect_op(p, ")");
        return [NSExpression expressionForFunction:[t->text lowercaseString] arguments:@[]];
    }
    return [NSExpression expressionForKeyPath:identifier_text(t)];
}

static NSExpression *
parse_postfix(Parser *p)
{
    NSExpression *e = parse_primary(p);
    for (;;) {
        if (is_op(peek(p), ".")) {
            next(p);
            Token *c = next(p);
            if (c->kind == T_ARG && [c->text hasSuffix:@"K"]) {
                id v = take_argument(p, c->text);
                e = keypath_or_function(p, e, v);
            } else if (c->kind == T_IDENT) {
                e = keypath_or_function(p, e, identifier_text(c));
            } else {
                parse_error(p);
            }
        } else if (is_op(peek(p), "[")) {
            next(p);
            NSExpression *index = parse_expression(p);
            expect_op(p, "]");
            e = [NSExpression expressionForFunction:@"objectFrom:withIndex:" arguments:@[ e, index ]];
        } else {
            return e;
        }
    }
}

static NSExpression *
parse_unary(Parser *p)
{
    if (is_op(peek(p), "-")) {
        next(p);
        NSExpression *e = parse_unary(p);
        if (e->_expressionType == NSConstantValueExpressionType && [e->_value isKindOfClass:[NSNumber class]]) {
            NSNumber *n = e->_value;
            return [NSExpression expressionForConstantValue:strchr("fd", *[n objCType]) ? [NSNumber numberWithDouble:-[n doubleValue]]
                                                                                        : [NSNumber numberWithLongLong:-[n longLongValue]]];
        }
        return [NSExpression expressionForFunction:@"from:subtract:" arguments:@[ [NSExpression expressionForConstantValue:@0], e ]];
    }
    return parse_postfix(p);
}

static NSExpression *
parse_power(Parser *p)
{
    NSExpression *e = parse_unary(p);
    while (is_op(peek(p), "**")) {
        next(p);
        e = [NSExpression expressionForFunction:@"raise:toPower:" arguments:@[ e, parse_unary(p) ]];
    }
    return e;
}

static NSExpression *
parse_multiplicative(Parser *p)
{
    NSExpression *e = parse_power(p);
    for (;;) {
        if (is_op(peek(p), "*")) { next(p); e = [NSExpression expressionForFunction:@"multiply:by:" arguments:@[ e, parse_power(p) ]]; }
        else if (is_op(peek(p), "/")) { next(p); e = [NSExpression expressionForFunction:@"divide:by:" arguments:@[ e, parse_power(p) ]]; }
        else return e;
    }
}

static NSExpression *
parse_expression(Parser *p)
{
    NSExpression *e = parse_multiplicative(p);
    for (;;) {
        if (is_op(peek(p), "+")) { next(p); e = [NSExpression expressionForFunction:@"add:to:" arguments:@[ e, parse_multiplicative(p) ]]; }
        else if (is_op(peek(p), "-")) { next(p); e = [NSExpression expressionForFunction:@"from:subtract:" arguments:@[ e, parse_multiplicative(p) ]]; }
        else return e;
    }
}

/* An operator and its [cdn] options, if one is next. */
static BOOL
parse_operator(Parser *p, NSPredicateOperatorType *type, NSComparisonPredicateOptions *options)
{
    Token *t = peek(p);
    NSPredicateOperatorType op;
    if (is_op(t, "==") || is_op(t, "=")) op = NSEqualToPredicateOperatorType;
    else if (is_op(t, "!=") || is_op(t, "<>")) op = NSNotEqualToPredicateOperatorType;
    else if (is_op(t, "<")) op = NSLessThanPredicateOperatorType;
    else if (is_op(t, "<=") || is_op(t, "=<")) op = NSLessThanOrEqualToPredicateOperatorType;
    else if (is_op(t, ">")) op = NSGreaterThanPredicateOperatorType;
    else if (is_op(t, ">=") || is_op(t, "=>")) op = NSGreaterThanOrEqualToPredicateOperatorType;
    else if (is_word(t, "MATCHES")) op = NSMatchesPredicateOperatorType;
    else if (is_word(t, "LIKE")) op = NSLikePredicateOperatorType;
    else if (is_word(t, "BEGINSWITH")) op = NSBeginsWithPredicateOperatorType;
    else if (is_word(t, "ENDSWITH")) op = NSEndsWithPredicateOperatorType;
    else if (is_word(t, "IN")) op = NSInPredicateOperatorType;
    else if (is_word(t, "CONTAINS")) op = NSContainsPredicateOperatorType;
    else if (is_word(t, "BETWEEN")) op = NSBetweenPredicateOperatorType;
    else if (is_word(t, "UTI-CONFORMS-TO")) op = (NSPredicateOperatorType)UTI_CONFORMS_TO;
    else if (is_word(t, "UTI-EQUALS")) op = (NSPredicateOperatorType)UTI_EQUALS;
    else return NO;
    next(p);
    NSComparisonPredicateOptions o = 0;
    if (is_op(peek(p), "[")) {
        next(p);
        Token *f = next(p);
        if (f->kind != T_IDENT) parse_error(p);
        for (NSUInteger i = 0; i < [f->text length]; i++) {
            unichar c = [f->text characterAtIndex:i];
            if (c == 'c' || c == 'C') o |= NSCaseInsensitivePredicateOption;
            else if (c == 'd' || c == 'D') o |= NSDiacriticInsensitivePredicateOption;
            else if (c == 'n' || c == 'N') o |= NSNormalizedPredicateOption;
            else if (c == 'l' || c == 'L') o |= LOCALE_OPTION;
            /* (any other letter is ignored) */
        }
        expect_op(p, "]");
    }
    *type = op;
    *options = o;
    return YES;
}


static NSPredicate *
parse_comparison(Parser *p)
{
    Token *t = peek(p);
    if (is_word(t, "TRUEPREDICATE")) { next(p); return [NSPredicate predicateWithValue:YES]; }
    if (is_word(t, "FALSEPREDICATE")) { next(p); return [NSPredicate predicateWithValue:NO]; }
    NSComparisonPredicateModifier modifier = NSDirectPredicateModifier;
    BOOL none = NO;
    if (is_word(t, "ANY") || is_word(t, "SOME")) { next(p); modifier = NSAnyPredicateModifier; }
    else if (is_word(t, "ALL")) { next(p); modifier = NSAllPredicateModifier; }
    else if (is_word(t, "NONE")) { next(p); modifier = NSAnyPredicateModifier; none = YES; }
    NSExpression *left = parse_expression(p);
    NSPredicateOperatorType type;
    NSComparisonPredicateOptions options;
    if (!parse_operator(p, &type, &options)) parse_error(p);
    NSExpression *right = parse_expression(p);
    NSPredicate *c = [NSComparisonPredicate predicateWithLeftExpression:left rightExpression:right modifier:modifier type:type options:options];
    return none ? [NSCompoundPredicate notPredicateWithSubpredicate:c] : c;
}

static NSPredicate *
parse_not(Parser *p)
{
    if (is_word(peek(p), "NOT") || is_op(peek(p), "!")) {
        next(p);
        return [NSCompoundPredicate notPredicateWithSubpredicate:parse_not(p)];
    }
    if (is_op(peek(p), "(")) {
        /* A parenthesized predicate, or an expression that starts with "(". */
        NSUInteger save = p->at, saveArg = p->argIndex;
        va_list saved;
        if (p->args) va_copy(saved, *p->args);
        @try {
            next(p);
            NSPredicate *inner = parse_or(p);
            expect_op(p, ")");
            if (p->args) va_end(saved);
            return inner;
        } @catch (NSException *e) {
            p->at = save;
            p->argIndex = saveArg;
            if (p->args) {
                va_end(*p->args);
                va_copy(*p->args, saved);
                va_end(saved);
            }
        }
    }
    return parse_comparison(p);
}

static NSPredicate *
parse_and(Parser *p)
{
    NSMutableArray *subs = [NSMutableArray arrayWithObject:parse_not(p)];
    while (is_word(peek(p), "AND") || is_op(peek(p), "&&")) {
        next(p);
        [subs addObject:parse_not(p)];
    }
    return [subs count] == 1 ? subs[0] : [NSCompoundPredicate andPredicateWithSubpredicates:subs];
}

static NSPredicate *
parse_or(Parser *p)
{
    NSMutableArray *subs = [NSMutableArray arrayWithObject:parse_and(p)];
    while (is_word(peek(p), "OR") || is_op(peek(p), "||")) {
        next(p);
        [subs addObject:parse_and(p)];
    }
    return [subs count] == 1 ? subs[0] : [NSCompoundPredicate orPredicateWithSubpredicates:subs];
}

static NSPredicate *
parse_predicate(NSString *format, NSArray *argumentArray, va_list *argList)
{
    if (!format) FinchRaise(NSInvalidArgumentException, "*** +[NSPredicate predicateWithFormat:]: nil format string");
    Parser p = { 0 };
    p.format = format;
    p.argArray = argumentArray;
    p.args = argList;
    tokenize(&p);
    NSPredicate *result = nil;
    @try {
        result = parse_or(&p);
        if (peek(&p)->kind != T_END) parse_error(&p);
    } @finally {
        release_tokens(&p);
    }
    return result;
}

static NSExpression *
parse_expression_format(NSString *format, NSArray *argumentArray, va_list *argList)
{
    Parser p = { 0 };
    p.format = format;
    p.argArray = argumentArray;
    p.args = argList;
    tokenize(&p);
    NSExpression *result = nil;
    @try {
        result = parse_expression(&p);
        if (peek(&p)->kind != T_END) parse_error(&p);
    } @finally {
        release_tokens(&p);
    }
    return result;
}

@implementation NSExpression (NSExpressionFormat)

+ (NSExpression *)expressionWithFormat:(NSString *)format argumentArray:(NSArray *)arguments
{
    return parse_expression_format(format, arguments, NULL);
}

+ (NSExpression *)expressionWithFormat:(NSString *)format, ...
{
    va_list ap;
    va_start(ap, format);
    NSExpression *e = parse_expression_format(format, nil, &ap);
    va_end(ap);
    return e;
}

+ (NSExpression *)expressionWithFormat:(NSString *)format arguments:(va_list)argList
{
    va_list ap;
    va_copy(ap, argList);
    NSExpression *e = parse_expression_format(format, nil, &ap);
    va_end(ap);
    return e;
}

@end

/* MARK: - Filtering collections */

@implementation NSArray (NSPredicateSupport)
- (NSArray *)filteredArrayUsingPredicate:(NSPredicate *)predicate
{
    NSMutableArray *r = [NSMutableArray array];
    for (id o in self) if ([predicate evaluateWithObject:o]) [r addObject:o];
    return [NSArray arrayWithArray:r];
}
@end

@implementation NSMutableArray (NSPredicateSupport)
- (void)filterUsingPredicate:(NSPredicate *)predicate
{
    NSMutableIndexSet *drop = [NSMutableIndexSet indexSet];
    NSUInteger i = 0;
    for (id o in self) {
        if (![predicate evaluateWithObject:o]) [drop addIndex:i];
        i++;
    }
    [self removeObjectsAtIndexes:drop];
}
@end

@implementation NSSet (NSPredicateSupport)
- (NSSet *)filteredSetUsingPredicate:(NSPredicate *)predicate
{
    NSMutableSet *r = [NSMutableSet set];
    for (id o in self) if ([predicate evaluateWithObject:o]) [r addObject:o];
    return [NSSet setWithSet:r];
}
@end

@implementation NSMutableSet (NSPredicateSupport)
- (void)filterUsingPredicate:(NSPredicate *)predicate
{
    for (id o in [self allObjects]) if (![predicate evaluateWithObject:o]) [self removeObject:o];
}
@end

@implementation NSOrderedSet (NSPredicateSupport)
- (NSOrderedSet *)filteredOrderedSetUsingPredicate:(NSPredicate *)p
{
    NSMutableOrderedSet *r = [NSMutableOrderedSet orderedSet];
    for (id o in self) if ([p evaluateWithObject:o]) [r addObject:o];
    return [NSOrderedSet orderedSetWithOrderedSet:r];
}
@end

@implementation NSMutableOrderedSet (NSPredicateSupport)
- (void)filterUsingPredicate:(NSPredicate *)p
{
    for (id o in [self array]) if (![p evaluateWithObject:o]) [self removeObject:o];
}
@end
