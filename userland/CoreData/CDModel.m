// SPDX-License-Identifier: MIT OR Apache-2.0
#import "CDInternal.h"
#import <CommonCrypto/CommonDigest.h>

// Version hashes are Core Data's: SHA-256 digests over the same fields in the
// same order, so stores and mapping models made on macOS match Finch's models.
static void CDDigestString(CC_SHA256_CTX *context, NSString *text) {
    const char *bytes = [text UTF8String];
    if (bytes) CC_SHA256_Update(context, bytes, (CC_LONG)strlen(bytes));
}

static NSData *CDDigestData(CC_SHA256_CTX *context) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, context);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

id CDDecode(NSCoder *coder, NSString *key) {
    static NSSet *classes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        classes = [[NSSet alloc] initWithObjects:[NSManagedObjectModel class], [NSEntityDescription class], [NSPropertyDescription class], [NSFetchIndexDescription class],
                   [NSFetchIndexElementDescription class], [NSFetchRequest class], [NSDictionary class], [NSArray class], [NSSet class], [NSString class], [NSNumber class],
                   [NSDate class], [NSData class], [NSUUID class], [NSURL class], [NSNull class], [NSPredicate class], [NSExpression class], [NSSortDescriptor class], nil];
    });
    return coder.requiresSecureCoding ? [coder decodeObjectOfClasses:classes forKey:key] : [coder decodeObjectForKey:key];
}

static NSInteger CDCompareNames(id a, id b, void *context) {
    (void)context;
    return [[a name] compare:[b name]];
}

static NSURL *CDResolveModelURL(NSURL *url) {
    BOOL directory = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:[url path] isDirectory:&directory] && directory) {
        NSURL *versionInfo = [url URLByAppendingPathComponent:@"VersionInfo.plist"];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:versionInfo];
        NSString *name = [info objectForKey:@"NSManagedObjectModel_CurrentVersionName"];
        if (name) {
            NSURL *version = [url URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"mom"]];
            if ([[NSFileManager defaultManager] fileExistsAtPath:[version path]]) return version;
        }
        NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[url path] error:NULL];
        for (NSString *file in files) {
            if ([[file pathExtension] isEqualToString:@"mom"])
                return [url URLByAppendingPathComponent:file];
        }
        return nil;
    }
    return url;
}

static BOOL CDSame(id a, id b) { return a == b || [a isEqual:b]; }

@implementation NSPropertyDescription
+ (BOOL)supportsSecureCoding { return YES; }

- (NSString *)name { return CDGet(self, @"name"); }
- (void)setName:(NSString *)name { CDSet(self, @"name", [name copy]); }
- (NSEntityDescription *)entity { return CDGet(self, @"entity"); }
- (BOOL)isOptional { NSNumber *value = CDGet(self, @"optional"); return value ? value.boolValue : YES; }
- (void)setOptional:(BOOL)value { CDSet(self, @"optional", [NSNumber numberWithBool:value]); }
- (BOOL)isTransient { return [CDGet(self, @"transient") boolValue]; }
- (void)setTransient:(BOOL)value { CDSet(self, @"transient", [NSNumber numberWithBool:value]); }
- (NSDictionary *)userInfo { return CDGet(self, @"userInfo") ?: [NSDictionary dictionary]; }
- (void)setUserInfo:(NSDictionary *)value { CDSet(self, @"userInfo", [[value copy] autorelease]); }
- (BOOL)isIndexed { return [CDGet(self, @"indexed") boolValue]; }
/* (an indexed property has an index of its entity's, with its name) */
- (void)setIndexed:(BOOL)value {
    CDSet(self, @"indexed", [NSNumber numberWithBool:value]);
    NSEntityDescription *entity = self.entity;
    if (!entity || ![self isKindOfClass:[NSAttributeDescription class]]) return;
    NSMutableArray *indexes = [NSMutableArray array];
    for (NSFetchIndexDescription *index in entity.indexes) if (![index.name isEqualToString:self.name]) [indexes addObject:index];
    if (value) {
        NSFetchIndexElementDescription *element = [[[NSFetchIndexElementDescription alloc] initWithProperty:self collationType:NSFetchIndexElementTypeBinary] autorelease];
        [indexes addObject:[[[NSFetchIndexDescription alloc] initWithName:self.name elements:[NSArray arrayWithObject:element]] autorelease]];
    }
    entity.indexes = indexes;
}
- (BOOL)isIndexedBySpotlight { return [CDGet(self, @"indexedBySpotlight") boolValue]; }
- (void)setIndexedBySpotlight:(BOOL)value { CDSet(self, @"indexedBySpotlight", [NSNumber numberWithBool:value]); }
- (BOOL)isStoredInExternalRecord { return [CDGet(self, @"storedInExternalRecord") boolValue]; }
- (void)setStoredInExternalRecord:(BOOL)value { CDSet(self, @"storedInExternalRecord", [NSNumber numberWithBool:value]); }
- (NSString *)versionHashModifier { return CDGet(self, @"versionHashModifier"); }
- (void)setVersionHashModifier:(NSString *)value { CDSet(self, @"versionHashModifier", [value copy]); }
- (NSString *)renamingIdentifier { return CDGet(self, @"renamingIdentifier") ?: self.name; }
- (void)setRenamingIdentifier:(NSString *)value { CDSet(self, @"renamingIdentifier", [value copy]); }
- (NSArray *)validationPredicates { return CDGet(self, @"validationPredicates") ?: [NSArray array]; }
- (NSArray *)validationWarnings { return CDGet(self, @"validationWarnings") ?: [NSArray array]; }
- (void)setValidationPredicates:(NSArray *)predicates withValidationWarnings:(NSArray *)warnings {
    if (predicates.count != warnings.count)
        [NSException raise:NSInvalidArgumentException format:@"Mismatch between length of validation predicates and warnings"];
    CDSet(self, @"validationPredicates", [predicates copy]);
    CDSet(self, @"validationWarnings", [warnings copy]);
}
- (NSData *)versionHash {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    CDDigestString(&context, self.name);
    uint16_t flags = (self.optional ? 1 : 0) | (self.transient ? 2 : 0) |
                     ([self isKindOfClass:[NSDerivedAttributeDescription class]] ? 4 : 0);
    CC_SHA256_Update(&context, &flags, sizeof(flags));
    CDDigestString(&context, self.versionHashModifier);
    return CDDigestData(&context);
}
static NSString *CDYesNo(BOOL value) { return value ? @"YES" : @"NO"; }
- (NSString *)description {
    return [NSString stringWithFormat:@"(<%@: %p>), name %@, isOptional %d, isTransient %d, entity %@, renamingIdentifier %@, validation predicates %@, warnings %@, versionHashModifier %@\n userInfo %@",
            [self class], self, self.name, self.optional, self.transient, self.entity.name, self.renamingIdentifier,
            self.validationPredicates, self.validationWarnings, self.versionHashModifier, self.userInfo ?: [NSDictionary dictionary]];
}
- (BOOL)isEqual:(id)other {
    if (other == self) return YES;
    if (![other isKindOfClass:[self class]] || ![self isKindOfClass:[other class]]) return NO;
    NSPropertyDescription *property = other;
    return CDSame(self.name, property.name) && self.optional == property.optional && self.transient == property.transient &&
           CDSame(self.userInfo, property.userInfo) && CDSame(self.versionHashModifier, property.versionHashModifier) &&
           CDSame(CDGet(self, @"renamingIdentifier"), CDGet(property, @"renamingIdentifier")) &&
           CDSame(self.validationPredicates, property.validationPredicates) && CDSame(self.validationWarnings, property.validationWarnings) &&
           self.indexed == property.indexed;
}
- (NSUInteger)hash { return [self.name hash]; }
- (id)copyWithZone:(NSZone *)zone {
    NSPropertyDescription *copy = [[[self class] allocWithZone:zone] init];
    [copy setName:self.name];
    [copy setOptional:self.optional];
    [copy setTransient:self.transient];
    [copy setUserInfo:self.userInfo];
    [copy setIndexed:self.indexed];
    [copy setIndexedBySpotlight:self.indexedBySpotlight];
    [copy setVersionHashModifier:self.versionHashModifier];
    [copy setRenamingIdentifier:CDGet(self, @"renamingIdentifier")];
    [copy setValidationPredicates:self.validationPredicates withValidationWarnings:self.validationWarnings];
    return copy;
}
- (id)initWithCoder:(NSCoder *)coder {
    self = [self init];
    if (self) {
        [self setName:CDDecode(coder, @"NSPropertyName") ?: CDDecode(coder, @"NSName")];
        [self setOptional:[coder decodeBoolForKey:@"NSIsOptional"]];
        [self setTransient:[coder decodeBoolForKey:@"NSIsTransient"]];
        [self setIndexed:[coder decodeBoolForKey:@"NSIsIndexed"]];
        [self setIndexedBySpotlight:[coder decodeBoolForKey:@"NSIndexedBySpotlight"]];
        [self setStoredInExternalRecord:[coder decodeBoolForKey:@"NSStoredInExternalRecord"]];
        [self setUserInfo:CDDecode(coder, @"NSUserInfo")];
        [self setRenamingIdentifier:CDDecode(coder, @"NSRenamingIdentifier")];
        [self setVersionHashModifier:CDDecode(coder, @"NSVersionHashModifier")];
        NSArray *predicates = CDDecode(coder, @"NSValidationPredicates"), *warnings = CDDecode(coder, @"NSValidationWarnings");
        for (NSPredicate *predicate in predicates) [predicate allowEvaluation];
        if (predicates.count && predicates.count == warnings.count) [self setValidationPredicates:predicates withValidationWarnings:warnings];
    }
    return self;
}
/* What there is to read is told ahead, a bit for each. */
- (void)encodeWithCoder:(NSCoder *)coder {
    BOOL ordered = [self isKindOfClass:[NSRelationshipDescription class]] && [(NSRelationshipDescription *)self isOrdered];
    BOOL encrypted = [self isKindOfClass:[NSAttributeDescription class]] && [(NSAttributeDescription *)self allowsCloudEncryption];
    BOOL derived = [self isKindOfClass:[NSDerivedAttributeDescription class]];
    struct { BOOL set; int bit; NSString *key; } flags[] = {
        { self.optional, 0x2, @"NSIsOptional" }, { derived, 0x4, @"NSIsReadOnly" }, { self.transient, 0x8, @"NSIsTransient" },
        { self.indexedBySpotlight, 0x100, @"NSIndexedBySpotlight" }, { self.storedInExternalRecord, 0x200, @"NSStoredInExternalRecord" },
        { ordered, 0x400, @"NSIsOrdered" }, { encrypted, 0x800, @"NSAllowsCloudEncryption" } };
    int bits = 1;
    for (size_t i = 0; i < sizeof(flags) / sizeof(flags[0]); i++)
        if (flags[i].set) { bits |= flags[i].bit; [coder encodeBool:YES forKey:flags[i].key]; }
    if (self.indexed) [coder encodeBool:YES forKey:@"NSIsIndexed"];
    [coder encodeObject:self.renamingIdentifier forKey:@"NSRenamingIdentifier"];
    [coder encodeObject:self.name forKey:@"NSPropertyName"];
    [coder encodeConditionalObject:self.entity forKey:@"NSEntity"];
    if (self.validationPredicates.count) [coder encodeObject:self.validationPredicates forKey:@"NSValidationPredicates"]; else bits |= 0x10;
    if (self.validationWarnings.count) [coder encodeObject:self.validationWarnings forKey:@"NSValidationWarnings"]; else bits |= 0x20;
    if (self.userInfo.count) [coder encodeObject:self.userInfo forKey:@"NSUserInfo"]; else bits |= 0x40;
    if (self.versionHashModifier) [coder encodeObject:self.versionHashModifier forKey:@"NSVersionHashModifier"]; else bits |= 0x80;
    [coder encodeInt:bits forKey:@"_P"];
}
@end

@implementation NSAttributeDescription
- (NSAttributeType)attributeType { return [CDGet(self, @"attributeType") unsignedIntegerValue]; }
- (void)setAttributeType:(NSAttributeType)value {
    if (value == NSUndefinedAttributeType && !self.isTransient && self.attributeType != value)
        [NSException raise:NSInvalidArgumentException format:@"Can't set attribute type to undefined for non-transient attribute."];
    if (value == NSObjectIDAttributeType)
        [NSException raise:NSInvalidArgumentException format:@"'NSObjectIDAttributeType' is only supported for use with 'NSExpressionDescription'."];
    CDSet(self, @"attributeType", [NSNumber numberWithUnsignedInteger:value]);
}
- (NSString *)attributeValueClassName {
    NSString *name = CDGet(self, @"attributeValueClassName");
    if (name) return name;
    switch (self.attributeType) {
        case NSInteger16AttributeType: case NSInteger32AttributeType: case NSInteger64AttributeType:
        case NSDoubleAttributeType: case NSFloatAttributeType: case NSBooleanAttributeType: return @"NSNumber";
        case NSDecimalAttributeType: return @"NSDecimalNumber";
        case NSStringAttributeType: return @"NSString";
        case NSDateAttributeType: return @"NSDate";
        case NSBinaryDataAttributeType: return @"NSData";
        case NSUUIDAttributeType: return @"NSUUID";
        case NSURIAttributeType: return @"NSURL";
        default: return nil;
    }
}
- (NSString *)description {
    return [NSString stringWithFormat:@"%@, attributeType %lu , attributeValueClassName %@, defaultValue %@, preservesValueInHistoryOnDeletion %@, allowsCloudEncryption %@",
            [super description], (unsigned long)self.attributeType, self.attributeValueClassName, self.defaultValue,
            CDYesNo(self.preservesValueInHistoryOnDeletion), CDYesNo(self.allowsCloudEncryption)];
}
- (BOOL)isEqual:(id)other {
    if (![super isEqual:other]) return NO;
    NSAttributeDescription *attribute = other;
    return self.attributeType == attribute.attributeType && CDSame(self.defaultValue, attribute.defaultValue) &&
           CDSame(self.attributeValueClassName, attribute.attributeValueClassName) &&
           CDSame(self.valueTransformerName, attribute.valueTransformerName) &&
           self.allowsExternalBinaryDataStorage == attribute.allowsExternalBinaryDataStorage;
}
- (NSUInteger)hash { return [super hash]; }
- (id)copyWithZone:(NSZone *)zone {
    NSAttributeDescription *copy = [super copyWithZone:zone];
    CDSet(copy, @"attributeType", CDGet(self, @"attributeType"));
    copy.attributeValueClassName = CDGet(self, @"attributeValueClassName");
    copy.defaultValue = self.defaultValue;
    copy.valueTransformerName = self.valueTransformerName;
    copy.allowsExternalBinaryDataStorage = self.allowsExternalBinaryDataStorage;
    copy.preservesValueInHistoryOnDeletion = self.preservesValueInHistoryOnDeletion;
    copy.allowsCloudEncryption = self.allowsCloudEncryption;
    return copy;
}
- (void)setAttributeValueClassName:(NSString *)value { CDSet(self, @"attributeValueClassName", [value copy]); }
- (id)defaultValue { return CDGet(self, @"defaultValue"); }
- (void)setDefaultValue:(id)value { CDSet(self, @"defaultValue", value); }
- (NSString *)valueTransformerName { return CDGet(self, @"valueTransformerName"); }
- (void)setValueTransformerName:(NSString *)value { CDSet(self, @"valueTransformerName", [value copy]); }
- (BOOL)allowsExternalBinaryDataStorage { return [CDGet(self, @"allowsExternalBinaryDataStorage") boolValue]; }
- (void)setAllowsExternalBinaryDataStorage:(BOOL)value { CDSet(self, @"allowsExternalBinaryDataStorage", [NSNumber numberWithBool:value]); }
- (BOOL)preservesValueInHistoryOnDeletion { return [CDGet(self, @"preservesValueInHistoryOnDeletion") boolValue]; }
- (void)setPreservesValueInHistoryOnDeletion:(BOOL)value { CDSet(self, @"preservesValueInHistoryOnDeletion", [NSNumber numberWithBool:value]); }
- (BOOL)allowsCloudEncryption { return [CDGet(self, @"allowsCloudEncryption") boolValue]; }
- (void)setAllowsCloudEncryption:(BOOL)value { CDSet(self, @"allowsCloudEncryption", [NSNumber numberWithBool:value]); }
- (NSData *)versionHash {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    NSData *property = [super versionHash];
    CC_SHA256_Update(&context, property.bytes, (CC_LONG)property.length);
    uint32_t type = (uint32_t)self.attributeType;
    CC_SHA256_Update(&context, &type, sizeof(type));
    uint8_t one = 1;
    if (self.allowsExternalBinaryDataStorage) CC_SHA256_Update(&context, &one, 1);
    if (self.preservesValueInHistoryOnDeletion) CC_SHA256_Update(&context, &one, 1);
    return CDDigestData(&context);
}
- (id)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        CDSet(self, @"attributeType", [NSNumber numberWithInteger:[coder decodeIntegerForKey:@"NSAttributeType"]]);
        [self setAttributeValueClassName:CDDecode(coder, @"NSAttributeValueClassName")];
        [self setDefaultValue:CDDecode(coder, @"NSDefaultValue")];
        [self setValueTransformerName:CDDecode(coder, @"NSValueTransformerName")];
        int flags = [coder decodeIntForKey:@"NSFlagsKey"];
        if (flags & 4) self.allowsExternalBinaryDataStorage = YES;
        if (flags & 16) self.preservesValueInHistoryOnDeletion = YES;
        if ([coder decodeBoolForKey:@"NSAllowsCloudEncryption"]) self.allowsCloudEncryption = YES;
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [super encodeWithCoder:coder];
    [coder encodeInteger:self.attributeType forKey:@"NSAttributeType"];
    [coder encodeInt:(self.allowsExternalBinaryDataStorage ? 4 : 0) | (self.preservesValueInHistoryOnDeletion ? 16 : 0) forKey:@"NSFlagsKey"];
    [coder encodeObject:self.attributeValueClassName forKey:@"NSAttributeValueClassName"];
    [coder encodeObject:self.defaultValue forKey:@"NSDefaultValue"];
    [coder encodeObject:self.valueTransformerName forKey:@"NSValueTransformerName"];
}
@end

@implementation NSRelationshipDescription
- (NSEntityDescription *)destinationEntity { return CDGet(self, @"destinationEntity"); }
- (void)setDestinationEntity:(NSEntityDescription *)value { CDSet(self, @"destinationEntity", value); }
- (NSRelationshipDescription *)inverseRelationship { return CDGet(self, @"inverseRelationship"); }
- (void)setInverseRelationship:(NSRelationshipDescription *)value { CDSet(self, @"inverseRelationship", value); }
- (NSUInteger)maxCount { return [CDGet(self, @"maxCount") unsignedIntegerValue]; }
- (void)setMaxCount:(NSUInteger)value { CDSet(self, @"maxCount", [NSNumber numberWithUnsignedInteger:value]); }
- (NSUInteger)minCount { return [CDGet(self, @"minCount") unsignedIntegerValue]; }
- (void)setMinCount:(NSUInteger)value { CDSet(self, @"minCount", [NSNumber numberWithUnsignedInteger:value]); }
- (NSDeleteRule)deleteRule { NSNumber *rule = CDGet(self, @"deleteRule"); return rule ? rule.unsignedIntegerValue : NSNullifyDeleteRule; }
- (NSString *)description {
    return [NSString stringWithFormat:@"%@, destination entity %@, inverseRelationship %@, minCount %lu, maxCount %lu, isOrdered %d, deleteRule %lu",
            [super description], self.destinationEntity.name, self.inverseRelationship.name, (unsigned long)self.minCount,
            (unsigned long)self.maxCount, self.isOrdered, (unsigned long)self.deleteRule];
}
- (BOOL)isEqual:(id)other {
    if (![super isEqual:other]) return NO;
    NSRelationshipDescription *relationship = other;
    return CDSame(self.destinationEntity.name, relationship.destinationEntity.name) &&
           CDSame(self.inverseRelationship.name, relationship.inverseRelationship.name) && self.minCount == relationship.minCount &&
           self.maxCount == relationship.maxCount && self.deleteRule == relationship.deleteRule && self.isOrdered == relationship.isOrdered;
}
- (NSUInteger)hash { return [super hash]; }
/* (where it leads isn't copied: the copy belongs to no model yet) */
- (id)copyWithZone:(NSZone *)zone {
    NSRelationshipDescription *copy = [super copyWithZone:zone];
    copy.minCount = self.minCount;
    copy.maxCount = self.maxCount;
    copy.deleteRule = self.deleteRule;
    copy.ordered = self.isOrdered;
    return copy;
}
- (void)setDeleteRule:(NSDeleteRule)value { CDSet(self, @"deleteRule", [NSNumber numberWithUnsignedInteger:value]); }
- (BOOL)isToMany { return self.maxCount == 0 || self.maxCount > 1; }
- (BOOL)isOrdered { return [CDGet(self, @"ordered") boolValue]; }
- (void)setOrdered:(BOOL)value { CDSet(self, @"ordered", [NSNumber numberWithBool:value]); }
- (NSData *)versionHash {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    NSData *property = [super versionHash];
    CC_SHA256_Update(&context, property.bytes, (CC_LONG)property.length);
    CDDigestString(&context, self.destinationEntity.name ?: CDGet(self, @"destinationName"));
    NSRelationshipDescription *inverse = self.inverseRelationship;
    if (inverse && inverse != self) CDDigestString(&context, inverse.name);
    else if (!inverse) CDDigestString(&context, CDGet(self, @"inverseName"));
    uint32_t counts[2] = { (uint32_t)self.maxCount, (uint32_t)self.minCount };
    CC_SHA256_Update(&context, counts, sizeof(counts));
    uint16_t ordered = 1;
    if (self.isOrdered) CC_SHA256_Update(&context, &ordered, sizeof(ordered));
    return CDDigestData(&context);
}
- (id)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self setDestinationEntity:CDDecode(coder, @"NSDestinationEntity")];
        [self setInverseRelationship:CDDecode(coder, @"NSInverseRelationship")];
        [self setMinCount:(NSUInteger)[coder decodeIntegerForKey:@"NSMinCount"]];
        [self setMaxCount:(NSUInteger)[coder decodeIntegerForKey:@"NSMaxCount"]];
        [self setDeleteRule:(NSDeleteRule)[coder decodeIntegerForKey:@"NSDeleteRule"]];
        [self setOrdered:[coder decodeBoolForKey:@"NSIsOrdered"]];
        CDSet(self, @"destinationName", CDDecode(coder, @"_NSDestinationEntityName"));
        CDSet(self, @"inverseName", CDDecode(coder, @"_NSInverseRelationshipName"));
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [super encodeWithCoder:coder];
    [coder encodeObject:self.destinationEntity forKey:@"NSDestinationEntity"];
    [coder encodeObject:self.inverseRelationship forKey:@"NSInverseRelationship"];
    [coder encodeInteger:self.minCount forKey:@"NSMinCount"];
    [coder encodeInteger:self.maxCount forKey:@"NSMaxCount"];
    [coder encodeInteger:self.deleteRule forKey:@"NSDeleteRule"];
    [coder encodeObject:self.destinationEntity.name forKey:@"_NSDestinationEntityName"];
    [coder encodeObject:self.inverseRelationship.name forKey:@"_NSInverseRelationshipName"];
}
@end

@implementation NSFetchedPropertyDescription
- (NSFetchRequest *)fetchRequest { return CDGet(self, @"fetchRequest"); }
- (void)setFetchRequest:(NSFetchRequest *)value {
    (void)value.entity; // a request made from a bare entity name raises, as Core Data's does
    CDSet(self, @"fetchRequest", [value copy]);
}
@end

@implementation NSExpressionDescription
- (NSExpression *)expression { return CDGet(self, @"expression"); }
- (void)setExpression:(NSExpression *)value { CDSet(self, @"expression", value); }
- (NSAttributeType)expressionResultType { return [CDGet(self, @"expressionResultType") unsignedIntegerValue]; }
- (void)setExpressionResultType:(NSAttributeType)value { CDSet(self, @"expressionResultType", [NSNumber numberWithUnsignedInteger:value]); }
@end

@implementation NSFetchIndexDescription
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithName:(NSString *)name elements:(NSArray *)elements {
    self = [self init];
    if (self) { self.name = name; self.elements = elements ?: [NSArray array]; }
    return self;
}
- (NSString *)name { return CDGet(self, @"name"); }
- (void)setName:(NSString *)value { CDSet(self, @"name", [value copy]); }
- (NSArray *)elements { return CDGet(self, @"elements") ?: [NSArray array]; }
- (void)setElements:(NSArray *)value {
    CDSet(self, @"elements", [[value copy] autorelease]);
    for (id element in value) CDSet(element, @"indexDescription", self);
}
- (NSEntityDescription *)entity { return CDGet(self, @"entity"); }
- (NSPredicate *)partialIndexPredicate { return CDGet(self, @"partialIndexPredicate"); }
- (void)setPartialIndexPredicate:(NSPredicate *)value { CDSet(self, @"partialIndexPredicate", [value copy]); }
- (id)copyWithZone:(NSZone *)zone {
    NSFetchIndexDescription *copy = [[[self class] allocWithZone:zone] initWithName:self.name elements:self.elements];
    copy.partialIndexPredicate = self.partialIndexPredicate;
    return copy;
}
- (BOOL)isEqual:(id)other {
    return other == self || ([other isKindOfClass:[NSFetchIndexDescription class]] && CDSame(self.name, [other name]) && CDSame(self.elements, [other elements]) &&
                             CDSame(self.partialIndexPredicate, [other partialIndexPredicate]));
}
- (NSUInteger)hash { return [self.name hash]; }
- (id)initWithCoder:(NSCoder *)coder {
    self = [self init];
    if (self) { 
        self.name = CDDecode(coder, @"NSIndexName");
        self.elements = CDDecode(coder, @"NSIndexElements");
        self.partialIndexPredicate = CDDecode(coder, @"NSPartialIndexPredicate");
        for (id element in self.elements) CDSet(element, @"indexDescription", self);
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:self.name forKey:@"NSIndexName"];
    [coder encodeObject:self.elements forKey:@"NSIndexElements"];
    [coder encodeObject:self.partialIndexPredicate forKey:@"NSPartialIndexPredicate"];
    [coder encodeConditionalObject:self.entity forKey:@"NSEntity"];
}
@end

@implementation NSFetchIndexElementDescription
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithProperty:(NSPropertyDescription *)property collationType:(NSFetchIndexElementType)type {
    if (!property.name.length) {
        [self release];
        [NSException raise:NSInvalidArgumentException format:@"Can't create an index element with an unnamed property"];
    }
    self = [super init];
    if (self) { CDSet(self, @"property", property); self.collationType = type; }
    return self;
}
- (NSPropertyDescription *)property {
    return CDGet(self, @"property") ?: [self.indexDescription.entity.propertiesByName objectForKey:CDGet(self, @"propertyName") ?: @""];
}
- (NSString *)propertyName { return [CDGet(self, @"property") name] ?: CDGet(self, @"propertyName"); }
- (BOOL)isEqual:(id)other {
    return other == self || ([other isKindOfClass:[NSFetchIndexElementDescription class]] && CDSame(self.propertyName, [other propertyName]) &&
                             self.collationType == [(NSFetchIndexElementDescription *)other collationType] && self.isAscending == [other isAscending]);
}
- (NSUInteger)hash { return [self.propertyName hash]; }
- (NSFetchIndexElementType)collationType { return [CDGet(self, @"collationType") unsignedIntegerValue]; }
- (void)setCollationType:(NSFetchIndexElementType)value {
    if (value == NSFetchIndexElementTypeRTree && [self.property isKindOfClass:[NSAttributeDescription class]]) {
        NSAttributeType type = [(NSAttributeDescription *)self.property attributeType];
        if (type != NSInteger16AttributeType && type != NSFloatAttributeType && type != NSDoubleAttributeType)
            [NSException raise:NSInvalidArgumentException format:@"Invalid collation type (rtree indexes can only be created for floats or integers < 32 bit)."];
    }
    CDSet(self, @"collationType", [NSNumber numberWithUnsignedInteger:value]);
}
- (BOOL)isAscending { return CDGet(self, @"ascending") ? [CDGet(self, @"ascending") boolValue] : YES; }
- (void)setAscending:(BOOL)value { CDSet(self, @"ascending", [NSNumber numberWithBool:value]); }
- (NSFetchIndexDescription *)indexDescription { return CDGet(self, @"indexDescription"); }
- (id)copyWithZone:(NSZone *)zone {
    NSFetchIndexElementDescription *copy = [[[self class] allocWithZone:zone] initWithProperty:self.property collationType:self.collationType];
    copy.ascending = self.ascending;
    return copy;
}
- (id)initWithCoder:(NSCoder *)coder {
    self = [self init];
    if (self) {
        CDSet(self, @"property", CDDecode(coder, @"NSProperty"));
        CDSet(self, @"propertyName", CDDecode(coder, @"NSPropertyName"));
        CDSet(self, @"collationType", [NSNumber numberWithInteger:[coder decodeIntegerForKey:@"NSFetchIndexElementType"]]);
        [self setAscending:[coder decodeBoolForKey:@"NSAscending"]];
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeConditionalObject:self.indexDescription forKey:@"NSFetchIndexDescription"];
    [coder encodeObject:self.propertyName forKey:@"NSPropertyName"];
    [coder encodeInteger:self.collationType forKey:@"NSFetchIndexElementType"];
    [coder encodeBool:self.ascending forKey:@"NSAscending"];
}
@end

@implementation NSEntityDescription
+ (BOOL)supportsSecureCoding { return YES; }
+ (NSEntityDescription *)entityForName:(NSString *)name inManagedObjectContext:(NSManagedObjectContext *)context {
    NSManagedObjectContext *owner = context;
    while (owner && !owner.persistentStoreCoordinator) owner = owner.parentContext;
    NSManagedObjectModel *model = owner.persistentStoreCoordinator.managedObjectModel;
    if (!model)
        [NSException raise:NSInvalidArgumentException format:@"+entityForName: nil is not a legal NSPersistentStoreCoordinator for searching for entity name '%@'", name];
    return [model.entitiesByName objectForKey:name];
}
+ (NSManagedObject *)insertNewObjectForEntityForName:(NSString *)name inManagedObjectContext:(NSManagedObjectContext *)context {
    NSEntityDescription *entity = [self entityForName:name inManagedObjectContext:context];
    return entity ? CDNewObject(entity, context) : nil;
}
- (NSString *)name { return CDGet(self, @"name"); }
- (void)setName:(NSString *)value { CDSet(self, @"name", [value copy]); }
- (NSString *)managedObjectClassName { return CDGet(self, @"managedObjectClassName") ?: NSStringFromClass([NSManagedObject class]); }
- (void)setManagedObjectClassName:(NSString *)value { CDSet(self, @"managedObjectClassName", [value copy]); }
- (NSManagedObjectModel *)managedObjectModel { return CDGet(self, @"managedObjectModel"); }
- (NSEntityDescription *)superentity { return CDGet(self, @"superentity"); }
- (void)setSuperentity:(NSEntityDescription *)value { CDSet(self, @"superentity", value); }
- (NSArray *)subentities { return CDGet(self, @"subentities") ?: [NSArray array]; }
- (void)setSubentities:(NSArray *)value {
    for (NSEntityDescription *entity in self.subentities)
        if (entity.superentity == self && [value indexOfObjectIdenticalTo:entity] == NSNotFound) CDSet(entity, @"superentity", nil);
    CDSet(self, @"subentities", [[value copy] autorelease]);
    for (NSEntityDescription *entity in value) { CDSet(entity, @"superentity", self); (void)entity.properties; }
}
static BOOL CDInUse(NSEntityDescription *entity) { return [CDGet(CDGet(entity, @"managedObjectModel"), @"inUse") boolValue]; }
// A subentity's properties are its own followed by its copies of those it inherits, whose entity
// it is. A copy is made once for each of the parent's.
- (NSArray *)properties {
    NSArray *own = CDGet(self, @"properties") ?: [NSArray array];
    NSEntityDescription *parent = self.superentity;
    if (!parent || parent == self) return own;
    BOOL used = CDInUse(self);
    NSArray *kept = used ? CDGet(self, @"allProperties") : nil;
    if (kept) return kept;
    NSMutableArray *all = [NSMutableArray arrayWithArray:own];
    NSSet *names = [NSSet setWithArray:[own valueForKey:@"name"]];
    NSMutableDictionary *copies = CDGet(self, @"inherited");
    if (!copies) { copies = [NSMutableDictionary dictionary]; CDSet(self, @"inherited", copies); }
    for (NSPropertyDescription *property in parent.properties) {
        if (!property.name || [names containsObject:property.name]) continue;
        NSPropertyDescription *copy = [copies objectForKey:property.name];
        if (!copy || CDGet(copy, @"copyOf") != property) {
            copy = [[property copy] autorelease];
            CDSet(copy, @"copyOf", property);
            CDSet(copy, @"entity", self);
            if ([copy isKindOfClass:[NSFetchedPropertyDescription class]]) CDSet(copy, @"fetchRequest", [(NSFetchedPropertyDescription *)property fetchRequest]);
            if ([copy isKindOfClass:[NSCompositeAttributeDescription class]])
                for (NSPropertyDescription *element in [(NSCompositeAttributeDescription *)copy elements]) CDSet(element, @"entity", self);
            [copies setObject:copy forKey:property.name];
        }
        if ([copy isKindOfClass:[NSRelationshipDescription class]]) {
            /* where it leads may be told later */
            CDSet(copy, @"destinationEntity", [(NSRelationshipDescription *)property destinationEntity]);
            CDSet(copy, @"inverseRelationship", [(NSRelationshipDescription *)property inverseRelationship]);
        }
        [all addObject:copy];
    }
    if (used) CDSet(self, @"allProperties", all);
    return all;
}
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state objects:(id __unsafe_unretained [])buffer count:(NSUInteger)length {
    return [self.properties countByEnumeratingWithState:state objects:buffer count:length];
}
- (void)setProperties:(NSArray *)value {
    for (NSPropertyDescription *property in value)
        if (!property.name || [property isKindOfClass:[NSExpressionDescription class]])
            [NSException raise:NSInternalInconsistencyException format:@"Invalid property passed to setProperties: property has nil name or is an NSExpressionDescription."];
    NSArray *properties = [value copy] ?: [[NSArray alloc] init];
    CDSet(self, @"properties", properties);
    for (NSPropertyDescription *property in properties) {
        CDSet(property, @"entity", self);
        if ([property isKindOfClass:[NSFetchIndexDescription class]]) CDSet(property, @"entity", self);
        if ([property isKindOfClass:[NSCompositeAttributeDescription class]])
            for (NSPropertyDescription *element in [(NSCompositeAttributeDescription *)property elements]) CDSet(element, @"entity", self);
    }
    for (NSEntityDescription *entity in self.subentities) (void)entity.properties;
    [properties release];
}
- (NSDictionary *)propertiesByName {
    BOOL used = CDInUse(self);
    NSMutableDictionary *map = used ? CDGet(self, @"kept.propertiesByName") : nil;
    if (map) return map;
    map = [NSMutableDictionary dictionary];
    for (NSPropertyDescription *property in self.properties) if (property.name) [map setObject:property forKey:property.name];
    if (used) CDSet(self, @"kept.propertiesByName", map);
    return map;
}
- (NSDictionary *)attributesByName {
    BOOL used = CDInUse(self);
    NSMutableDictionary *map = used ? CDGet(self, @"kept.attributesByName") : nil;
    if (map) return map;
    map = [NSMutableDictionary dictionary];
    for (NSPropertyDescription *property in self.properties)
        if ([property isKindOfClass:[NSAttributeDescription class]] && property.name) [map setObject:property forKey:property.name];
    if (used) CDSet(self, @"kept.attributesByName", map);
    return map;
}
- (NSDictionary *)relationshipsByName {
    BOOL used = CDInUse(self);
    NSMutableDictionary *map = used ? CDGet(self, @"kept.relationshipsByName") : nil;
    if (map) return map;
    map = [NSMutableDictionary dictionary];
    for (NSPropertyDescription *property in self.properties)
        if ([property isKindOfClass:[NSRelationshipDescription class]] && property.name) [map setObject:property forKey:property.name];
    if (used) CDSet(self, @"kept.relationshipsByName", map);
    return map;
}
- (NSDictionary *)subentitiesByName {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (NSEntityDescription *entity in self.subentities) if (entity.name) [map setObject:entity forKey:entity.name];
    return map;
}
- (NSArray *)relationshipsWithDestinationEntity:(NSEntityDescription *)entity {
    NSMutableArray *matches = [NSMutableArray array];
    for (NSRelationshipDescription *relationship in [self.relationshipsByName allValues])
        if (relationship.destinationEntity == entity) [matches addObject:relationship];
    return matches;
}
- (BOOL)isAbstract { return [CDGet(self, @"abstract") boolValue]; }
- (void)setAbstract:(BOOL)value { CDSet(self, @"abstract", [NSNumber numberWithBool:value]); }
- (NSDictionary *)userInfo { return CDGet(self, @"userInfo") ?: [NSDictionary dictionary]; }
- (NSString *)description {
    NSMutableDictionary *properties = [NSMutableDictionary dictionary];
    for (NSPropertyDescription *property in self.properties) if (property.name) [properties setObject:property forKey:property.name];
    return [NSString stringWithFormat:@"(<%@: %p>) name %@, managedObjectClassName %@, renamingIdentifier %@, isAbstract %d, superentity name %@, properties %@, subentities %@, userInfo %@, versionHashModifier %@, uniquenessConstraints %@",
            [self class], self, self.name, self.managedObjectClassName, self.renamingIdentifier, self.isAbstract, self.superentity.name,
            properties, self.subentitiesByName, self.userInfo, self.versionHashModifier, self.uniquenessConstraints];
}
- (void)setUserInfo:(NSDictionary *)value { CDSet(self, @"userInfo", [value copy]); }
- (NSString *)versionHashModifier { return CDGet(self, @"versionHashModifier"); }
- (void)setVersionHashModifier:(NSString *)value { CDSet(self, @"versionHashModifier", [value copy]); }
- (NSString *)renamingIdentifier { return CDGet(self, @"renamingIdentifier") ?: self.name; }
- (void)setRenamingIdentifier:(NSString *)value { CDSet(self, @"renamingIdentifier", [value copy]); }
- (NSArray *)indexes { return CDGet(self, @"indexes") ?: [NSArray array]; }
- (void)setIndexes:(NSArray *)value {
    CDSet(self, @"indexes", [[value copy] autorelease]);
    for (NSFetchIndexDescription *index in value) CDSet(index, @"entity", self);
}
- (NSArray *)compoundIndexes { return CDGet(self, @"compoundIndexes") ?: [NSArray array]; }
- (void)setCompoundIndexes:(NSArray *)value { CDSet(self, @"compoundIndexes", [value copy]); }
// (a subentity's are its parent's too)
- (NSArray *)uniquenessConstraints {
    NSArray *own = CDGet(self, @"uniquenessConstraints") ?: [NSArray array];
    NSEntityDescription *parent = self.superentity;
    if (!parent || parent == self) return own;
    NSMutableArray *all = [NSMutableArray arrayWithArray:own];
    for (NSArray *constraint in parent.uniquenessConstraints) if (![all containsObject:constraint]) [all addObject:constraint];
    return all;
}
- (void)setUniquenessConstraints:(NSArray *)value { CDSet(self, @"uniquenessConstraints", [value copy]); }
- (NSExpression *)coreSpotlightDisplayNameExpression { return CDGet(self, @"coreSpotlightDisplayNameExpression"); }
- (void)setCoreSpotlightDisplayNameExpression:(NSExpression *)value { CDSet(self, @"coreSpotlightDisplayNameExpression", value); }
- (BOOL)isKindOfEntity:(NSEntityDescription *)entity {
    for (NSEntityDescription *current = self; current; current = current.superentity) if (current == entity) return YES;
    return NO;
}
- (NSData *)versionHash {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    CDDigestString(&context, self.name);
    uint8_t abstract = self.isAbstract ? 1 : 0;
    CC_SHA256_Update(&context, &abstract, 1);
    if (self.superentity) {
        NSData *parent = self.superentity.versionHash;
        CC_SHA256_Update(&context, parent.bytes, (CC_LONG)parent.length);
    }
    for (NSPropertyDescription *property in [self.properties sortedArrayUsingFunction:CDCompareNames context:NULL]) {
        if (property.isTransient) continue;
        if (![property isKindOfClass:[NSAttributeDescription class]] && ![property isKindOfClass:[NSRelationshipDescription class]]) continue;
        NSData *hash = property.versionHash;
        CC_SHA256_Update(&context, hash.bytes, (CC_LONG)hash.length);
    }
    CDDigestString(&context, self.versionHashModifier);
    NSMutableArray *constraints = [NSMutableArray array];
    NSArray *inherited = self.superentity.uniquenessConstraints;
    for (NSArray *constraint in CDGet(self, @"uniquenessConstraints")) {
        if ([inherited containsObject:constraint]) continue;
        NSMutableArray *names = [NSMutableArray array];
        for (id item in constraint) [names addObject:[item isKindOfClass:[NSString class]] ? item : [item name]];
        [constraints addObject:[names componentsJoinedByString:@"."]];
    }
    [constraints sortUsingSelector:@selector(compare:)];
    for (NSString *constraint in constraints) if (constraint.length) CDDigestString(&context, constraint);
    return CDDigestData(&context);
}
- (id)copyWithZone:(NSZone *)zone {
    NSEntityDescription *copy = [[[self class] allocWithZone:zone] init];
    copy.name = self.name;
    copy.managedObjectClassName = self.managedObjectClassName;
    copy.abstract = self.abstract;
    copy.properties = [[[NSArray alloc] initWithArray:self.properties copyItems:YES] autorelease];
    copy.subentities = [[[NSArray alloc] initWithArray:self.subentities copyItems:YES] autorelease];
    copy.userInfo = self.userInfo;
    copy.versionHashModifier = self.versionHashModifier;
    copy.renamingIdentifier = CDGet(self, @"renamingIdentifier");
    copy.indexes = [[[NSArray alloc] initWithArray:self.indexes copyItems:YES] autorelease];
    copy.uniquenessConstraints = self.uniquenessConstraints;
    return copy;
}
static NSSet *CDNamesOfEntities(NSArray *entities) { return [NSSet setWithArray:[entities valueForKey:@"name"]]; }
- (BOOL)isEqual:(id)other {
    if (other == self) return YES;
    if (![other isKindOfClass:[NSEntityDescription class]]) return NO;
    NSEntityDescription *entity = other;
    return CDSame(self.name, entity.name) && CDSame(self.managedObjectClassName, entity.managedObjectClassName) && self.isAbstract == entity.isAbstract &&
           CDSame(self.userInfo, entity.userInfo) && CDSame(self.versionHashModifier, entity.versionHashModifier) && CDSame(self.renamingIdentifier, entity.renamingIdentifier) &&
           CDSame(self.superentity.name, entity.superentity.name) && [CDNamesOfEntities(self.subentities) isEqual:CDNamesOfEntities(entity.subentities)] &&
           CDSame(self.propertiesByName, entity.propertiesByName) && CDSame(self.uniquenessConstraints, entity.uniquenessConstraints) && CDSame(self.indexes, entity.indexes);
}
- (NSUInteger)hash { return [self.name hash]; }
- (id)initWithCoder:(NSCoder *)coder {
    self = [self init];
    if (self) {
        self.name = CDDecode(coder, @"NSEntityName");
        self.abstract = [coder decodeBoolForKey:@"NSIsAbstract"];
        self.managedObjectClassName = CDDecode(coder, @"NSClassNameForEntity");
        id properties = CDDecode(coder, @"NSProperties");
        self.properties = [properties isKindOfClass:[NSDictionary class]] ? [properties allValues] : properties;
        id subentities = CDDecode(coder, @"NSSubentities");
        self.subentities = [subentities isKindOfClass:[NSDictionary class]] ? [subentities allValues] : subentities;
        self.superentity = CDDecode(coder, @"NSSuperentity");
        self.userInfo = CDDecode(coder, @"NSUserInfo");
        self.versionHashModifier = CDDecode(coder, @"NSVersionHashModifier");
        self.renamingIdentifier = CDDecode(coder, @"NSRenamingIdentifier");
        self.compoundIndexes = CDDecode(coder, @"NSCompoundIndexes");
        self.uniquenessConstraints = CDDecode(coder, @"NSUniqueTuples");
        self.indexes = CDDecode(coder, @"NSFetchIndexDescriptions");
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:self.name forKey:@"NSEntityName"];
    NSString *className = CDGet(self, @"managedObjectClassName");
    [coder encodeObject:[className isEqualToString:@"NSManagedObject"] ? nil : className forKey:@"NSClassNameForEntity"];
    if (self.isAbstract) [coder encodeBool:YES forKey:@"NSIsAbstract"];
    [coder encodeObject:self.renamingIdentifier forKey:@"NSRenamingIdentifier"];
    [coder encodeConditionalObject:self.managedObjectModel forKey:@"NSManagedObjectModel"];
    /* (what the parent has too can only be told there) */
    NSMutableArray *unique = [NSMutableArray array];
    for (NSArray *constraint in CDGet(self, @"uniquenessConstraints")) if (![self.superentity.uniquenessConstraints containsObject:constraint]) [unique addObject:constraint];
    if (self.indexes.count || unique.count || self.compoundIndexes.count)
        [coder encodeObject:[NSMutableArray arrayWithArray:self.compoundIndexes] forKey:@"NSCompoundIndexes"];
    if (self.indexes.count) [coder encodeObject:[NSMutableArray arrayWithArray:self.indexes] forKey:@"NSFetchIndexDescriptions"];
    if (unique.count) {
        NSMutableArray *tuples = [NSMutableArray array];
        for (NSArray *constraint in unique) {
            NSMutableArray *names = [NSMutableArray array];
            for (id item in constraint) [names addObject:[item isKindOfClass:[NSString class]] ? item : [item name]];
            [tuples addObject:names];
        }
        [coder encodeObject:tuples forKey:@"NSUniqueTuples"];
    }
    NSMutableDictionary *own = [NSMutableDictionary dictionary];
    /* in a model that is in use a subentity has what it inherits too */
    for (NSPropertyDescription *property in [CDGet(self.managedObjectModel, @"inUse") boolValue] ? self.properties : CDGet(self, @"properties")) if (property.name) [own setObject:property forKey:property.name];
    [coder encodeObject:own forKey:@"NSProperties"];
    [coder encodeObject:self.subentitiesByName forKey:@"NSSubentities"];
    [coder encodeObject:self.superentity forKey:@"NSSuperentity"];
    [coder encodeObject:self.userInfo forKey:@"NSUserInfo"];
    [coder encodeObject:self.versionHashModifier forKey:@"NSVersionHashModifier"];
}
@end

@implementation NSManagedObjectModel
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)init {
    self = [super init];
    if (self) { CDSet(self, @"entities", [NSArray array]); CDSet(self, @"versionIdentifiers", [NSSet set]); }
    return self;
}
- (instancetype)initWithContentsOfURL:(NSURL *)url {
    self = [self init];
    if (!self) return nil;
    NSURL *modelURL = CDResolveModelURL(url);
    if (!modelURL) { [self release]; return nil; }
    NSData *data = [NSData dataWithContentsOfURL:modelURL];
    if (!data) { [self release]; return nil; }
    [self release];
    id model = [NSKeyedUnarchiver unarchiveObjectWithData:data];
    return [model isKindOfClass:[NSManagedObjectModel class]] ? [model retain] : nil;
}
- (NSArray *)entities { return CDGet(self, @"entities") ?: [NSArray array]; }
- (void)setEntities:(NSArray *)entities {
    CDSet(self, @"entities", [entities copy] ?: [NSArray array]);
    for (NSEntityDescription *entity in entities) {
        CDSet(entity, @"managedObjectModel", self);
        for (NSRelationshipDescription *relationship in [entity.relationshipsByName allValues]) {
            NSString *name = CDGet(relationship, @"destinationName");
            if (name) relationship.destinationEntity = [self.entitiesByName objectForKey:name];
            NSString *inverseName = CDGet(relationship, @"inverseName");
            if (!relationship.inverseRelationship && inverseName)
                relationship.inverseRelationship = [relationship.destinationEntity.propertiesByName objectForKey:inverseName];
        }
    }
}
- (NSDictionary *)entitiesByName {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (NSEntityDescription *entity in self.entities) if (entity.name) [map setObject:entity forKey:entity.name];
    return map;
}
- (NSArray *)configurations { return [[CDGet(self, @"configurationEntities") allKeys] sortedArrayUsingSelector:@selector(compare:)]; }
- (NSArray *)entitiesForConfiguration:(NSString *)configuration {
    if (!configuration) return self.entities;
    return [[CDGet(self, @"configurationEntities") objectForKey:configuration] copy] ?: nil;
}
- (void)setEntities:(NSArray *)entities forConfiguration:(NSString *)configuration {
    NSMutableDictionary *map = CDGet(self, @"configurationEntities");
    if (!map) { map = [NSMutableDictionary dictionary]; CDSet(self, @"configurationEntities", map); }
    [map setObject:[[entities copy] autorelease] forKey:configuration];
}
- (NSDictionary *)fetchRequestTemplatesByName { return CDGet(self, @"templates") ?: [NSDictionary dictionary]; }
- (NSString *)description {
    return [NSString stringWithFormat:@"(<%@: %p>) isEditable %d, entities %@, fetch request templates %@", [self class], self,
            ![CDGet(self, @"inUse") boolValue], self.entitiesByName, self.fetchRequestTemplatesByName];
}
- (void)setFetchRequestTemplate:(NSFetchRequest *)request forName:(NSString *)name {
    NSMutableDictionary *map = CDGet(self, @"templates");
    if (!map) { map = [NSMutableDictionary dictionary]; CDSet(self, @"templates", map); }
    if (request) [map setObject:request forKey:name]; else [map removeObjectForKey:name];
}
- (NSFetchRequest *)fetchRequestTemplateForName:(NSString *)name { return [self.fetchRequestTemplatesByName objectForKey:name]; }
- (NSFetchRequest *)fetchRequestFromTemplateWithName:(NSString *)name substitutionVariables:(NSDictionary *)variables {
    NSFetchRequest *request = [[self fetchRequestTemplateForName:name] copy];
    if (!request) return nil;
    request.predicate = [request.predicate predicateWithSubstitutionVariables:variables ?: [NSDictionary dictionary]];
    return [request autorelease];
}
- (NSDictionary *)localizationDictionary { return CDGet(self, @"localizationDictionary"); }
- (void)setLocalizationDictionary:(NSDictionary *)value { CDSet(self, @"localizationDictionary", [value copy]); }
- (NSSet *)versionIdentifiers { return CDGet(self, @"versionIdentifiers") ?: [NSSet set]; }
- (void)setVersionIdentifiers:(NSSet *)value { CDSet(self, @"versionIdentifiers", [value copy]); }
- (NSDictionary *)entityVersionHashesByName {
    NSMutableDictionary *hashes = [NSMutableDictionary dictionary];
    for (NSEntityDescription *entity in self.entities) if (entity.name) [hashes setObject:entity.versionHash forKey:entity.name];
    return hashes;
}
- (NSData *)versionHash {
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    for (NSEntityDescription *entity in [self.entities sortedArrayUsingFunction:CDCompareNames context:NULL]) {
        NSData *hash = entity.versionHash;
        CC_SHA256_Update(&context, hash.bytes, (CC_LONG)hash.length);
    }
    return CDDigestData(&context);
}
- (NSString *)versionChecksum { return [self.versionHash base64EncodedStringWithOptions:0]; }
- (BOOL)isConfiguration:(NSString *)configuration compatibleWithStoreMetadata:(NSDictionary *)metadata {
    NSDictionary *stored = [metadata objectForKey:@"NSStoreModelVersionHashes"];
    if (![stored isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *current = self.entityVersionHashesByName;
    for (NSString *name in stored) {
        NSData *hash = [current objectForKey:name];
        if (!hash || ![hash isEqual:[stored objectForKey:name]]) return NO;
    }
    return [stored count] == [current count];
}
- (id)copyWithZone:(NSZone *)zone {
    NSManagedObjectModel *copy = [[[self class] allocWithZone:zone] init];
    NSArray *entities = self.entities;
    NSMutableArray *copies = [NSMutableArray array];
    NSMutableDictionary *byName = [NSMutableDictionary dictionary];
    for (NSEntityDescription *entity in entities) {
        NSEntityDescription *made = [[entity copy] autorelease];
        made.subentities = [NSArray array];
        NSMutableArray *own = [NSMutableArray array];
        for (NSPropertyDescription *property in CDGet(entity, @"properties")) [own addObject:[[property copy] autorelease]];
        made.properties = own;
        CDSet(made, @"uniquenessConstraints", CDGet(entity, @"uniquenessConstraints"));
        [copies addObject:made];
        if (entity.name) [byName setObject:made forKey:entity.name];
    }
    /* what led from entity to entity does so among the copies */
    for (NSUInteger i = 0; i < entities.count; i++) {
        NSEntityDescription *entity = [entities objectAtIndex:i], *made = [copies objectAtIndex:i];
        NSMutableArray *subentities = [NSMutableArray array];
        for (NSEntityDescription *each in entity.subentities) if ([byName objectForKey:each.name]) [subentities addObject:[byName objectForKey:each.name]];
        made.subentities = subentities;
        NSArray *was = CDGet(entity, @"properties"), *is = CDGet(made, @"properties");
        for (NSUInteger j = 0; j < was.count; j++) {
            if ([[was objectAtIndex:j] isKindOfClass:[NSFetchedPropertyDescription class]]) {
                NSFetchRequest *request = [[[[was objectAtIndex:j] fetchRequest] copy] autorelease];
                if (request.entityName && [byName objectForKey:request.entityName]) request.entity = [byName objectForKey:request.entityName];
                CDSet([is objectAtIndex:j], @"fetchRequest", request);
            }
            if (![[was objectAtIndex:j] isKindOfClass:[NSRelationshipDescription class]]) continue;
            NSRelationshipDescription *from = [was objectAtIndex:j], *to = [is objectAtIndex:j];
            NSEntityDescription *destination = [byName objectForKey:from.destinationEntity.name ?: @""];
            to.destinationEntity = destination;
            NSRelationshipDescription *inverse = nil;
            for (NSEntityDescription *each = destination; each && !inverse; each = each.superentity)
                for (NSPropertyDescription *property in CDGet(each, @"properties"))
                    if (from.inverseRelationship && [property.name isEqualToString:from.inverseRelationship.name]) inverse = (NSRelationshipDescription *)property;
            to.inverseRelationship = inverse;
        }
    }
    copy.entities = copies;
    for (NSString *name in self.configurations) {
        NSMutableArray *members = [NSMutableArray array];
        for (NSEntityDescription *entity in [self entitiesForConfiguration:name]) if ([byName objectForKey:entity.name]) [members addObject:[byName objectForKey:entity.name]];
        [copy setEntities:members forConfiguration:name];
    }
    for (NSString *name in self.fetchRequestTemplatesByName) {
        NSFetchRequest *request = [[[self fetchRequestTemplateForName:name] copy] autorelease];
        if (request.entityName && [byName objectForKey:request.entityName]) request.entity = [byName objectForKey:request.entityName];
        [copy setFetchRequestTemplate:request forName:name];
    }
    copy.versionIdentifiers = self.versionIdentifiers;
    copy.localizationDictionary = self.localizationDictionary;
    return copy;
}
- (id)initWithCoder:(NSCoder *)coder {
    self = [self init];
    if (self) {
        id entities = CDDecode(coder, @"NSEntities");
        entities = [[entities isKindOfClass:[NSDictionary class]] ? [entities allValues] : entities sortedArrayUsingFunction:CDCompareNames context:NULL];
        /* a model that was used has what a subentity inherits among its own */
        for (NSEntityDescription *entity in entities) {
            NSDictionary *inherited = entity.superentity.propertiesByName;
            NSMutableArray *own = [NSMutableArray array];
            for (NSPropertyDescription *property in CDGet(entity, @"properties")) if (![inherited objectForKey:property.name]) [own addObject:property];
            if (inherited) entity.properties = own;
        }
        self.entities = entities;
        NSDictionary *configurations = CDDecode(coder, @"NSConfigurations");
        for (NSString *name in configurations) [self setEntities:[[[configurations objectForKey:name] allObjects] sortedArrayUsingFunction:CDCompareNames context:NULL] forConfiguration:name];
        self.versionIdentifiers = CDDecode(coder, @"NSVersionIdentifiers") ?: [NSSet set];
        id templates = CDDecode(coder, @"NSFetchRequestTemplates");
        if ([templates isKindOfClass:[NSDictionary class]]) CDSet(self, @"templates", templates);
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder {
    NSArray *entities = [self.entities sortedArrayUsingFunction:CDCompareNames context:NULL];
    [coder encodeObject:[CDGet(self, @"inUse") boolValue] ? CDKnownKeys([entities valueForKey:@"name"], entities) : self.entitiesByName forKey:@"NSEntities"];
    [coder encodeObject:self.versionIdentifiers forKey:@"NSVersionIdentifiers"];
    [coder encodeObject:self.fetchRequestTemplatesByName.count ? self.fetchRequestTemplatesByName : nil forKey:@"NSFetchRequestTemplates"];
    NSMutableDictionary *configurations = [NSMutableDictionary dictionary];
    for (NSString *name in self.configurations) [configurations setObject:[NSSet setWithArray:[self entitiesForConfiguration:name]] forKey:name];
    if (configurations.count) [coder encodeObject:configurations forKey:@"NSConfigurations"];
}
- (BOOL)isEqual:(id)other {
    return other == self || ([other isKindOfClass:[NSManagedObjectModel class]] && CDSame(self.entitiesByName, [other entitiesByName]) &&
                             CDSame(self.fetchRequestTemplatesByName, [other fetchRequestTemplatesByName]) && CDSame(self.localizationDictionary, [other localizationDictionary]));
}
- (NSUInteger)hash { return [CDNamesOfEntities(self.entities) hash]; }
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state objects:(id *)buffer count:(NSUInteger)len {
    return [self.entities countByEnumeratingWithState:state objects:buffer count:len];
}
static BOOL CDIsSameEntity(NSEntityDescription *a, NSEntityDescription *b) {
    return [a.versionHash isEqual:b.versionHash] && [a.managedObjectClassName ?: @"" isEqual:b.managedObjectClassName ?: @""] &&
        [a.userInfo ?: @{} isEqual:b.userInfo ?: @{}];
}
+ (NSManagedObjectModel *)modelByMergingModels:(NSArray *)models {
    NSManagedObjectModel *merged = [[[self alloc] init] autorelease];
    NSMutableArray *entities = [NSMutableArray array];
    NSMutableDictionary *byName = [NSMutableDictionary dictionary], *configurations = [NSMutableDictionary dictionary], *templates = [NSMutableDictionary dictionary];
    NSMutableSet *versions = [NSMutableSet set];
    NSDictionary *localization = nil;
    for (NSManagedObjectModel *model in models) {
        /* (the models that are merged keep their entities; an entity that two of them have is one) */
        NSManagedObjectModel *copy = [[model copy] autorelease];
        NSMutableArray *new = [NSMutableArray array];
        for (NSEntityDescription *entity in copy.entities) {
            NSEntityDescription *other = [byName objectForKey:entity.name];
            if (!other) [new addObject:entity];
            else if (!CDIsSameEntity(entity, other))
                [NSException raise:NSInvalidArgumentException format:@"Can't merge models with two different entities named '%@'", entity.name];
        }
        for (NSEntityDescription *entity in new) [byName setObject:entity forKey:entity.name];
        for (NSEntityDescription *entity in new) {
            NSEntityDescription *parent = entity.superentity, *kept = parent ? [byName objectForKey:parent.name] : nil;
            if (kept && kept != parent) kept.subentities = [kept.subentities arrayByAddingObject:entity];
            for (NSPropertyDescription *property in entity.properties) {
                if (![property isKindOfClass:[NSRelationshipDescription class]]) continue;
                NSRelationshipDescription *relationship = (NSRelationshipDescription *)property, *inverse = relationship.inverseRelationship;
                NSEntityDescription *to = relationship.destinationEntity, *destination = to ? [byName objectForKey:to.name] : nil;
                if (!destination || destination == to) continue;
                NSRelationshipDescription *keptInverse = inverse ? [destination.relationshipsByName objectForKey:inverse.name] : nil;
                relationship.destinationEntity = destination;
                relationship.inverseRelationship = keptInverse;
            }
        }
        [entities addObjectsFromArray:new];
        for (NSString *name in copy.configurations) {
            NSMutableSet *names = [configurations objectForKey:name];
            if (!names) [configurations setObject:names = [NSMutableSet set] forKey:name];
            for (NSEntityDescription *entity in [copy entitiesForConfiguration:name]) [names addObject:entity.name];
        }
        NSDictionary *own = copy.fetchRequestTemplatesByName;
        for (NSString *name in own) {
            NSFetchRequest *request = [own objectForKey:name], *other = [templates objectForKey:name];
            if (other && ![other.entityName isEqual:request.entityName])
                [NSException raise:NSInvalidArgumentException format:@"Can't merge models with two different fetch request templates for name'%@'", name];
            if (!other) [templates setObject:request forKey:name];
        }
        [versions unionSet:model.versionIdentifiers];
        if (model != [models objectAtIndex:0] || [models indexOfObject:model inRange:NSMakeRange(1, models.count - 1)] != NSNotFound) localization = model.localizationDictionary ?: localization;
    }
    merged.entities = entities;
    merged.versionIdentifiers = versions;
    for (NSString *name in configurations) {
        NSMutableArray *own = [NSMutableArray array];
        for (NSEntityDescription *entity in entities) if ([[configurations objectForKey:name] containsObject:entity.name]) [own addObject:entity];
        [merged setEntities:own forConfiguration:name];
    }
    for (NSString *name in templates) {
        NSFetchRequest *request = [[[templates objectForKey:name] copy] autorelease];
        NSEntityDescription *entity = [byName objectForKey:request.entityName];
        if (entity) request.entity = entity;
        [merged setFetchRequestTemplate:request forName:name];
    }
    merged.localizationDictionary = localization ?: (models.count ? @{} : nil);
    return merged;
}
+ (NSManagedObjectModel *)mergedModelFromBundles:(NSArray *)bundles {
    if (!bundles) bundles = [NSArray arrayWithObject:[NSBundle mainBundle]];
    NSMutableArray *models = [NSMutableArray array];
    for (NSBundle *bundle in bundles) {
        NSString *resources = [bundle resourcePath];
        NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:resources error:NULL];
        for (NSString *file in files) {
            NSString *extension = [file pathExtension];
            if (![extension isEqualToString:@"momd"] && ![extension isEqualToString:@"mom"]) continue;
            NSURL *url = [NSURL fileURLWithPath:[resources stringByAppendingPathComponent:file]];
            NSManagedObjectModel *model = [[[NSManagedObjectModel alloc] initWithContentsOfURL:url] autorelease];
            if (model) [models addObject:model];
        }
    }
    return models.count ? [self modelByMergingModels:models] : nil;
}
// Every model a bundle holds: plain .mom files and each version inside a .momd.
static NSArray *CDModelsInBundles(NSArray *bundles) {
    if (!bundles) bundles = [NSArray arrayWithObject:[NSBundle mainBundle]];
    NSMutableArray *models = [NSMutableArray array];
    for (NSBundle *bundle in bundles) {
        NSString *resources = [bundle resourcePath];
        for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:resources error:NULL]) {
            NSString *path = [resources stringByAppendingPathComponent:file];
            NSArray *candidates = [NSArray array];
            if ([[file pathExtension] isEqualToString:@"mom"]) candidates = [NSArray arrayWithObject:path];
            else if ([[file pathExtension] isEqualToString:@"momd"]) {
                NSMutableArray *versions = [NSMutableArray array];
                for (NSString *version in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:NULL])
                    if ([[version pathExtension] isEqualToString:@"mom"]) [versions addObject:[path stringByAppendingPathComponent:version]];
                candidates = versions;
            }
            for (NSString *candidate in candidates) {
                NSManagedObjectModel *model = [[[NSManagedObjectModel alloc] initWithContentsOfURL:[NSURL fileURLWithPath:candidate]] autorelease];
                if (model) [models addObject:model];
            }
        }
    }
    return models;
}

+ (NSManagedObjectModel *)mergedModelFromBundles:(NSArray *)bundles forStoreMetadata:(NSDictionary *)metadata {
    NSManagedObjectModel *merged = [self mergedModelFromBundles:bundles];
    if ([merged isConfiguration:nil compatibleWithStoreMetadata:metadata]) return merged;
    for (NSManagedObjectModel *model in CDModelsInBundles(bundles))
        if ([model isConfiguration:nil compatibleWithStoreMetadata:metadata]) return model;
    return nil;
}
+ (NSManagedObjectModel *)modelByMergingModels:(NSArray *)models forStoreMetadata:(NSDictionary *)metadata {
    NSManagedObjectModel *merged = [self modelByMergingModels:models];
    return [merged isConfiguration:nil compatibleWithStoreMetadata:metadata] ? merged : nil;
}
// Each version's checksum in a .momd, by version name (a lone .mom by its own name).
+ (NSDictionary *)checksumsForVersionedModelAtURL:(NSURL *)url error:(NSError **)error {
    (void)error;
    NSMutableDictionary *checksums = [NSMutableDictionary dictionary];
    NSString *path = url.path;
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:NULL];
    NSMutableArray *models = [NSMutableArray array];
    if (files) { for (NSString *file in files) if ([[file pathExtension] isEqualToString:@"mom"]) [models addObject:[path stringByAppendingPathComponent:file]]; }
    else if (path && [[NSFileManager defaultManager] fileExistsAtPath:path]) [models addObject:path];
    for (NSString *file in models) {
        NSManagedObjectModel *model = [[[self alloc] initWithContentsOfURL:[NSURL fileURLWithPath:file]] autorelease];
        if (model) [checksums setObject:model.versionChecksum forKey:[[file lastPathComponent] stringByDeletingPathExtension]];
    }
    return checksums;
}
@end

double NSCoreDataVersionNumber = 1526.0;
const unsigned char NSCoreDataVersionString[] = "1526";
