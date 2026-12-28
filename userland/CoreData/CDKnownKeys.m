// SPDX-License-Identifier: MIT OR Apache-2.0
// A dictionary whose keys are known when it is made and stay in their order. A model that is in
// use has its entities in one, by name, and archives them so.
#import "CDInternal.h"

@interface NSKnownKeysMappingStrategy : NSObject <NSSecureCoding>
@end
@interface NSKnownKeysMappingStrategy1 : NSKnownKeysMappingStrategy
@end

@implementation NSKnownKeysMappingStrategy {
@package
    NSArray *_keys;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (id)initWithKeys:(NSArray *)keys {
    if ((self = [super init])) _keys = [keys copy];
    return self;
}
- (void)dealloc { [_keys release]; [super dealloc]; }
- (id)initWithCoder:(NSCoder *)coder {
    NSArray *keys = CDDecode(coder, @"keys");
    if (![keys isKindOfClass:[NSArray class]]) { [self release]; return nil; }
    return [self initWithKeys:keys];
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInt:1 forKey:@"version"];
    [coder encodeInteger:(NSInteger)_keys.count forKey:@"length"];
    [coder encodeObject:_keys forKey:@"keys"];
}
- (NSArray *)keys { return _keys; }
- (NSUInteger)length { return _keys.count; }
- (NSUInteger)indexForKey:(id)key { return key ? [_keys indexOfObject:key] : NSNotFound; }
@end
@implementation NSKnownKeysMappingStrategy1
@end

static NSString * const CDEmptySlot = @"__empty_slot_token_4c24_98dc_ac1e_b773__";

@interface NSKnownKeysDictionary : NSMutableDictionary
@end
@interface NSKnownKeysDictionary1 : NSKnownKeysDictionary
@end

@implementation NSKnownKeysDictionary {
    NSKnownKeysMappingStrategy *_searchMapping;
    NSMutableArray *_values;    // the empty slot's token where there is no value
}
+ (BOOL)supportsSecureCoding { return YES; }
- (id)initWithSearchStrategy:(NSKnownKeysMappingStrategy *)strategy values:(NSArray *)values {
    if ((self = [super init])) {
        _searchMapping = [strategy retain];
        _values = [[NSMutableArray alloc] initWithArray:values ?: [NSArray array]];
        while (_values.count < strategy.length) [_values addObject:CDEmptySlot];
    }
    return self;
}
- (id)initWithSearchStrategy:(NSKnownKeysMappingStrategy *)strategy { return [self initWithSearchStrategy:strategy values:nil]; }
- (void)dealloc { [_searchMapping release]; [_values release]; [super dealloc]; }
- (id)initWithCoder:(NSCoder *)coder {
    NSKnownKeysMappingStrategy *strategy = [coder decodeObjectOfClass:[NSKnownKeysMappingStrategy class] forKey:@"searchMapping"];
    NSArray *values = CDDecode(coder, @"values");
    if (!strategy || ![values isKindOfClass:[NSArray class]] || values.count != strategy.length) { [self release]; return nil; }
    return [self initWithSearchStrategy:strategy values:values];
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInt:1 forKey:@"version"];
    [coder encodeObject:_searchMapping forKey:@"searchMapping"];
    [coder encodeObject:CDEmptySlot forKey:@"emptyToken"];
    [coder encodeObject:_values forKey:@"values"];
}
- (Class)classForCoder { return [self class]; }
- (Class)classForKeyedArchiver { return [self class]; }
- (NSKnownKeysMappingStrategy *)mapping { return _searchMapping; }
- (NSUInteger)count {
    NSUInteger count = 0;
    for (id value in _values) if (![value isEqual:CDEmptySlot]) count++;
    return count;
}
- (id)objectForKey:(id)key {
    NSUInteger index = [_searchMapping indexForKey:key];
    id value = index == NSNotFound ? nil : [_values objectAtIndex:index];
    return [value isEqual:CDEmptySlot] ? nil : value;
}
- (NSEnumerator *)keyEnumerator {
    NSMutableArray *keys = [NSMutableArray array];
    NSUInteger index = 0;
    for (id key in _searchMapping.keys) if (![[_values objectAtIndex:index++] isEqual:CDEmptySlot]) [keys addObject:key];
    return [keys objectEnumerator];
}
- (void)setObject:(id)value forKey:(id<NSCopying>)key {
    NSUInteger index = [_searchMapping indexForKey:key];
    if (index == NSNotFound) [NSException raise:NSInvalidArgumentException format:@"Unknown key in NSKnownKeysDictionary: %@", key];
    [_values replaceObjectAtIndex:index withObject:value];
}
- (void)removeObjectForKey:(id)key {
    NSUInteger index = [_searchMapping indexForKey:key];
    if (index != NSNotFound) [_values replaceObjectAtIndex:index withObject:CDEmptySlot];
}
- (id)copyWithZone:(NSZone *)zone { return [[[self class] allocWithZone:zone] initWithSearchStrategy:_searchMapping values:_values]; }
- (id)mutableCopyWithZone:(NSZone *)zone { return [[NSMutableDictionary allocWithZone:zone] initWithDictionary:self]; }
@end
@implementation NSKnownKeysDictionary1
@end

NSDictionary *CDKnownKeys(NSArray *keys, NSArray *values) {
    NSKnownKeysMappingStrategy1 *strategy = [[[NSKnownKeysMappingStrategy1 alloc] initWithKeys:keys] autorelease];
    return [[[NSKnownKeysDictionary1 alloc] initWithSearchStrategy:strategy values:values] autorelease];
}
