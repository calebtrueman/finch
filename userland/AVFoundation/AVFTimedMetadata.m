/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Timed metadata ('mebx'): a sample is a metadata group's items one after another, each its size, the
 * local ID its key has in the format description, and its value, in big-endian order as its data type
 * says. A group without items is a sample of eight bytes: a size and no key.
 */
#import "AVFInternal.h"

#define BASE(name) ((__bridge NSString *)kCMMetadataBaseDataType_##name)

/* --- keys --- */

@interface AVFMetadataKey : NSObject {
@public
    uint32_t localID;
    NSString *identifier, *dataType, *baseType, *language;
}
@end
@implementation AVFMetadataKey
@end

/* The type a key's data type is, which files have as a number for those that are Apple's. */
static NSString *
type_named(NSDictionary *entry)
{
    static NSDictionary<NSData *, NSString *> *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *all = [NSMutableDictionary dictionary];
        for (NSString *type in (__bridge NSArray *)CMMetadataDataTypeRegistryGetBaseDataTypes()) {
            NSDictionary *specification = @{(__bridge id)kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: @"mdta/a",
                                            (__bridge id)kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: type};
            CMFormatDescriptionRef f = NULL;
            if (CMMetadataFormatDescriptionCreateWithMetadataSpecifications(NULL, kCMMetadataFormatType_Boxed, (__bridge CFArrayRef)@[specification], &f))
                continue;
            NSDictionary *made = (__bridge NSDictionary *)CMMetadataFormatDescriptionGetKeyWithLocalID(f, 1);
            if (![made[@"MetadataKeyDataTypeNameSpace"] intValue])
                all[made[@"MetadataKeyDataType"]] = type;
            CFRelease(f);
        }
        known = all;
    });
    NSData *type = entry[@"MetadataKeyDataType"];
    if (!type)
        return nil;
    return [entry[@"MetadataKeyDataTypeNameSpace"] intValue] ? [[NSString alloc] initWithData:type encoding:NSUTF8StringEncoding] : known[type];
}

static NSString *
base_type(NSString *type, NSDictionary *entry)
{
    NSString *base = type ? (__bridge NSString *)CMMetadataDataTypeRegistryGetBaseDataTypeForConformingDataType((__bridge CFStringRef)type) : nil;
    for (NSDictionary *each in base ? nil : entry[@"MetadataKeyConformingDataTypes"])
        base = base ?: type_named(each);
    return base;
}

static NSArray<AVFMetadataKey *> *
keys_of(CMFormatDescriptionRef description)
{
    NSDictionary<NSString *, NSDictionary *> *table = (__bridge NSDictionary *)CMFormatDescriptionGetExtension(description, CFSTR("MetadataKeyTable"));
    NSMutableArray *keys = [NSMutableArray array];
    [table enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSDictionary *entry, BOOL *stop) {
        AVFMetadataKey *key = [[AVFMetadataKey alloc] init];
        key->localID = [entry[@"MetadataKeyLocalID"] unsignedIntValue];
        uint32_t space = CFSwapInt32HostToBig([entry[@"MetadataKeyNamespace"] unsignedIntValue]);
        NSString *keySpace = [[NSString alloc] initWithBytes:&space length:strnlen((const char *)&space, 4) encoding:NSMacOSRomanStringEncoding];
        if ([keySpace isEqualToString:@"id3"])
            keySpace = AVMetadataKeySpaceID3;
        CFStringRef identifier = NULL;
        id value = entry[@"MetadataKeyValue"];
        if (value && !CMMetadataCreateIdentifierForKeyAndKeySpace(NULL, (__bridge CFTypeRef)value, (__bridge CFStringRef)keySpace, &identifier))
            key->identifier = CFBridgingRelease(identifier);
        key->dataType = type_named(entry);
        key->baseType = base_type(key->dataType, entry);
        key->language = entry[@"MetadataKeyLanguageTag"];
        if (key->identifier)
            [keys addObject:key];
    }];
    return keys;
}

/* --- values --- */

static void
put_int(NSMutableData *d, uint64_t v, int bytes)
{
    v = CFSwapInt64HostToBig(v);
    [d appendBytes:(uint8_t *)&v + 8 - bytes length:(NSUInteger)bytes];
}

static void
put_float(NSMutableData *d, double v)
{
    CFSwappedFloat32 f = CFConvertFloat32HostToSwapped((float)v);
    [d appendBytes:&f length:4];
}

static void
put_double(NSMutableData *d, double v)
{
    CFSwappedFloat64 f = CFConvertFloat64HostToSwapped(v);
    [d appendBytes:&f length:8];
}

static uint64_t
get_int(const uint8_t *p, int bytes)
{
    uint64_t v = 0;
    while (bytes--)
        v = v << 8 | *p++;
    return v;
}

static double
get_float(const uint8_t *p)
{
    CFSwappedFloat32 f;
    memcpy(&f, p, 4);
    return CFConvertFloat32SwappedToHost(f);
}

static double
get_double(const uint8_t *p)
{
    CFSwappedFloat64 f;
    memcpy(&f, p, 8);
    return CFConvertFloat64SwappedToHost(f);
}

/* How many bytes of whole number, and whether it has a sign; 0 for what isn't one. */
static int
integer_size(NSString *type, BOOL *isSigned)
{
    static NSDictionary<NSString *, NSNumber *> *sizes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sizes = @{BASE(SInt8): @-1, BASE(SInt16): @-2, BASE(SInt32): @-4, BASE(SInt64): @-8, BASE(UInt8): @1, BASE(UInt16): @2, BASE(UInt32): @4, BASE(UInt64): @8};
    });
    int size = sizes[type].intValue;
    *isSigned = size < 0;
    return abs(size);
}

static BOOL
is_bytes(NSString *type)
{
    return [@[BASE(RawData), BASE(GIF), BASE(JPEG), BASE(PNG), BASE(BMP)] containsObject:type];
}

/* How many floats a point, a size and a rectangle are. */
static int
geometry_size(NSString *type)
{
    return [type isEqualToString:BASE(PointF32)] || [type isEqualToString:BASE(DimensionsF32)] ? 2 : [type isEqualToString:BASE(RectF32)] ? 4 : 0;
}

static BOOL
all_are(NSArray *values, Class class)
{
    for (id each in values)
        if (![each isKindOfClass:class])
            return NO;
    return YES;
}

static BOOL
is_geometry(id value, const char *type)
{
    return [value isKindOfClass:NSValue.class] && !strcmp([value objCType], type);
}

/* A value's bytes; nil when it isn't one of the type. */
static NSData *
bytes_of_value(id value, NSString *type)
{
    NSMutableData *d = [NSMutableData data];
    BOOL isSigned;
    int size = integer_size(type, &isSigned), geometry = geometry_size(type);
    if (is_bytes(type))
        return [value isKindOfClass:NSData.class] ? value : nil;
    if ([type isEqualToString:BASE(UTF8)] || [type isEqualToString:BASE(UTF16)])
        return [value isKindOfClass:NSString.class] ? [value dataUsingEncoding:[type isEqualToString:BASE(UTF8)] ? NSUTF8StringEncoding : NSUTF16BigEndianStringEncoding] : nil;
    if (size || [type isEqualToString:BASE(Float32)] || [type isEqualToString:BASE(Float64)]) {
        if (![value isKindOfClass:NSNumber.class])
            return nil;
        if (size)
            put_int(d, isSigned ? (uint64_t)[value longLongValue] : [value unsignedLongLongValue], size);
        else
            [type isEqualToString:BASE(Float32)] ? put_float(d, [value doubleValue]) : put_double(d, [value doubleValue]);
        return d;
    }
    if (geometry) {
        CGFloat v[4];
        if (!is_geometry(value, geometry == 4 ? @encode(CGRect) : [type isEqualToString:BASE(PointF32)] ? @encode(CGPoint) : @encode(CGSize)))
            return nil;
        [value getValue:v size:sizeof(CGFloat) * (size_t)geometry];
        for (int i = 0; i < geometry; i++)
            put_float(d, v[i]);
        return d;
    }
    if ([type isEqualToString:BASE(JSON)])
        return [NSJSONSerialization isValidJSONObject:value] ? [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL] : nil;
    if (![value isKindOfClass:NSArray.class])
        return nil;
    NSArray<NSNumber *> *values = value;
    NSUInteger count = values.count;
    if ([type isEqualToString:BASE(PolygonF32)] || [type isEqualToString:BASE(PolylineF32)]) {
        if (count < ([type isEqualToString:BASE(PolygonF32)] ? 3 : 2))
            return nil;
        for (id each in value) {
            CGPoint p;
            if (!is_geometry(each, @encode(CGPoint)))
                return nil;
            [each getValue:&p size:sizeof p];
            put_float(d, p.x), put_float(d, p.y);
        }
        return d;
    }
    if (!all_are(values, NSNumber.class))
        return nil;
    if ([type isEqualToString:BASE(AffineTransformF64)] || [type isEqualToString:BASE(PerspectiveTransformF64)]) {
        for (NSNumber *each in values)
            put_double(d, each.doubleValue);
        return count == 9 ? d : nil;
    }
    /* A rectangle in a raster: six numbers; its extended kind has two more in a byte, and up to four after them. */
    BOOL extended = [type isEqualToString:BASE(ExtendedRasterRectangleValue)];
    if (!(count == 6 && (extended || [type isEqualToString:BASE(RasterRectangleValue)])) && !(extended && count >= 8 && count <= 12))
        return nil;
    for (NSUInteger i = 0; i < count; i++)
        if (i == 6) {
            put_int(d, (values[6].unsignedIntValue & 15) << 4 | (values[7].unsignedIntValue & 15), 1);
            i++;
        } else {
            put_int(d, [values[i] unsignedIntValue], 2);
        }
    return d;
}

static NSValue *
geometry_from(const uint8_t *p, NSString *type)
{
    CGFloat v[4] = {0};
    int n = geometry_size(type);
    for (int i = 0; i < n; i++)
        v[i] = get_float(p + 4 * i);
    return [NSValue valueWithBytes:v objCType:n == 4 ? @encode(CGRect) : [type isEqualToString:BASE(PointF32)] ? @encode(CGPoint) : @encode(CGSize)];
}

static id
value_of_bytes(NSData *data, NSString *type)
{
    const uint8_t *p = data.bytes;
    size_t n = data.length;
    BOOL isSigned;
    int size = integer_size(type, &isSigned), geometry = geometry_size(type);
    if (!n)
        return nil;
    if (is_bytes(type))
        return data;
    if ([type isEqualToString:BASE(UTF8)])
        return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if ([type isEqualToString:BASE(UTF16)])
        return [[NSString alloc] initWithData:data encoding:NSUTF16BigEndianStringEncoding];
    if (size) {
        if (n != (size_t)size)
            return nil;
        uint64_t v = get_int(p, size);
        return isSigned ? @((int64_t)(v << (64 - 8 * size)) >> (64 - 8 * size)) : @(v);
    }
    if ([type isEqualToString:BASE(Float32)])
        return n == 4 ? @((float)get_float(p)) : nil;
    if ([type isEqualToString:BASE(Float64)])
        return n == 8 ? @(get_double(p)) : nil;
    if (geometry)
        return n == 4 * (size_t)geometry ? geometry_from(p, type) : nil;
    if ([type isEqualToString:BASE(JSON)])
        return [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:NULL];
    NSMutableArray *values = [NSMutableArray array];
    if ([type isEqualToString:BASE(PolygonF32)] || [type isEqualToString:BASE(PolylineF32)]) {
        for (size_t at = 0; at + 8 <= n; at += 8)
            [values addObject:geometry_from(p + at, BASE(PointF32))];
        return n % 8 ? nil : values;
    }
    if ([type isEqualToString:BASE(AffineTransformF64)] || [type isEqualToString:BASE(PerspectiveTransformF64)]) {
        for (size_t at = 0; at + 8 <= n; at += 8)
            [values addObject:@(get_double(p + at))];
        return n == 72 ? values : nil;
    }
    BOOL extended = [type isEqualToString:BASE(ExtendedRasterRectangleValue)];
    if (n < 12 || !(extended || [type isEqualToString:BASE(RasterRectangleValue)]))
        return nil;
    for (size_t at = 0; at < 12; at += 2)
        [values addObject:@(get_int(p + at, 2))];
    if (extended && n >= 13)
        [values addObjectsFromArray:@[@(p[12] >> 4), @(p[12] & 15)]];
    /* (the numbers after those come in pairs) */
    for (size_t at = 13; extended && at + 4 <= n && at < 21; at += 4)
        [values addObjectsFromArray:@[@(get_int(p + at, 2)), @(get_int(p + at + 2, 2))]];
    return values;
}

/* --- groups --- */

NSString *
AVFMetadataTypeOfItem(AVMetadataItem *item)
{
    id value = item.value;
    if (item.dataType)
        return item.dataType;
    if ([value isKindOfClass:NSString.class])
        return BASE(UTF8);
    if ([value isKindOfClass:NSData.class])
        return BASE(RawData);
    if ([value isKindOfClass:NSNumber.class])
        return CFNumberIsFloatType((__bridge CFNumberRef)value) ? BASE(Float64) : [value longLongValue] == [value intValue] ? BASE(SInt32) : BASE(SInt64);
    return nil;
}

NSData *
AVFTimedMetadataBytes(AVTimedMetadataGroup *group, CMFormatDescriptionRef description, NSString **problem)
{
    NSMutableData *out = [NSMutableData data];
    NSArray<AVFMetadataKey *> *keys = keys_of(description);
    for (AVMetadataItem *item in group.items) {
        NSString *type = AVFMetadataTypeOfItem(item), *language = item.extendedLanguageTag;
        AVFMetadataKey *key = nil;
        for (AVFMetadataKey *each in keys)
            if ([each->identifier isEqualToString:item.identifier] && [each->dataType isEqualToString:type] && (each->language == language || [each->language isEqualToString:language]))
                key = each;
        if (!key) {
            *problem = [NSString stringWithFormat:@"No entry in format description %p for metadata item %p with identifier %@, data type %@ and extended language tag %@.  "
                                                  @"If you created this format description using -[AVTimedMetadataGroup copyFormatDescription], make sure the instance of "
                                                  @"AVTimedMetadataGroup used to create the format description contains a representative sample of metadata items which includes "
                                                  @"an item with the same combination of identifier, dataType, and extended language tag as this one",
                                                  description, item, item.identifier, type, language];
            return nil;
        }
        id value = item.value;
        NSData *bytes = value && key->baseType ? bytes_of_value(value, key->baseType) : nil;
        if (!bytes && [key->baseType isEqualToString:BASE(JSON)]) {
            *problem = @"+[NSJSONSerialization isValidJSONObject:] returned NO for the AVMetadataItem's value";
            return nil;
        }
        if (!bytes) {
            *problem = [NSString stringWithFormat:@"Value \"%@\" of class %@ in metadata item %p is not compatible with base data type %@", value, [value class], item, key->baseType];
            return nil;
        }
        put_int(out, 8 + bytes.length, 4);
        put_int(out, key->localID, 4);
        [out appendData:bytes];
    }
    if (!out.length)
        put_int(out, 8, 4), put_int(out, 0, 4);
    return out;
}

NSArray<AVMetadataItem *> *
AVFTimedMetadataItems(CMSampleBufferRef sample, CMTimeRange range)
{
    CMFormatDescriptionRef description = CMSampleBufferGetFormatDescription(sample);
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    if (!block || !description || CMFormatDescriptionGetMediaSubType(description) != kCMMetadataFormatType_Boxed)
        return @[];
    NSMutableData *data = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(block)];
    if (CMBlockBufferCopyDataBytes(block, 0, data.length, data.mutableBytes))
        return @[];
    NSArray<AVFMetadataKey *> *keys = keys_of(description);
    NSMutableArray *items = [NSMutableArray array];
    const uint8_t *p = data.bytes;
    size_t left = data.length;
    while (left) {
        size_t size = left < 8 ? 0 : get_int(p, 4) ?: left; /* (0: the rest of it) */
        if (size < 8 || size > left)
            return @[];
        uint32_t localID = (uint32_t)get_int(p + 4, 4);
        for (AVFMetadataKey *key in keys) {
            NSData *bytes = [NSData dataWithBytes:p + 8 length:size - 8];
            id value = key->localID == localID && key->baseType ? value_of_bytes(bytes, key->baseType) : nil;
            if (!value)
                continue;
            AVMutableMetadataItem *item = [AVMutableMetadataItem metadataItem];
            item.identifier = key->identifier;
            item.dataType = key->dataType;
            item.extendedLanguageTag = key->language;
            item.locale = key->language ? [NSLocale localeWithLocaleIdentifier:key->language] : nil;
            item.value = value;
            item.time = range.start;
            item.duration = range.duration;
            item.extraAttributes = @{@"dataLength": @(bytes.length), @"dataType": key->dataType, @"dataTypeNamespace": @"com.apple.coremedia"};
            [items addObject:item];
        }
        p += size;
        left -= size;
    }
    return items;
}
