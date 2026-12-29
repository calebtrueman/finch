/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: the animations in an object's archive. macOS keeps them as property lists, the values as big-endian numbers with
 * a type each. What is read may come from anywhere: every kind, count and length is checked, and what isn't right is left out.
 */
#import "SCN_Finch.h"

typedef NS_ENUM(NSInteger, FSCNBaseType) { FSCNFloat = 1, FSCNInt, FSCNBool, FSCNDouble = 6, FSCNPart, FSCNTwo, FSCNThree, FSCNFour, FSCNSixteen };
enum { mostDeep = 8, mostKeyframes = 1 << 20 };

static size_t Bytes(FSCNBaseType type)
{
    switch (type) {
    case FSCNFloat: case FSCNInt: case FSCNPart: return 4;
    case FSCNBool: return 1;
    case FSCNDouble: case FSCNTwo: return 8;
    case FSCNThree: return 12;
    case FSCNFour: return 16;
    case FSCNSixteen: return 64;
    }
    return 0;
}

#pragma mark - Writing

static void Add32(NSMutableData *d, double value)
{
    CFSwappedFloat32 v = CFConvertFloat32HostToSwapped((float)value);
    [d appendBytes:&v length:4];
}
static void Add64(NSMutableData *d, double value)
{
    CFSwappedFloat64 v = CFConvertFloat64HostToSwapped(value);
    [d appendBytes:&v length:8];
}
/* What kind of value a property has: 0 for one that archives can't keep. */
static FSCNBaseType TypeOf(id value, id object, NSString *path)
{
    if ([value isKindOfClass:NSNumber.class]) {
        FSCNPropertyKind kind = [path hasSuffix:@"]"] ? FSCNUnknownKind : FSCNKindOfProperty(object, path);
        NSString *last = [path componentsSeparatedByString:@"."].lastObject;
        BOOL part = last.length == 1 && [@"xyzw" containsString:last] && ![last isEqualToString:path];
        if (kind == FSCNPartKind || (kind == FSCNUnknownKind && part)) return FSCNPart;
        if (kind == FSCNFloatKind) return FSCNFloat;
        if (kind == FSCNBoolKind) return FSCNBool;
        const char *type = [value objCType];
        return CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ? FSCNBool : *type == 'f' ? FSCNFloat : *type == 'd' ? FSCNDouble : FSCNInt;
    }
    if (![value isKindOfClass:NSValue.class]) return 0;
    const char *type = [value objCType];
    if (!strcmp(type, @encode(NSRect)) && FSCNKindOfProperty(object, path) == FSCNThreeKind) return FSCNThree;       /* (vectors are boxed as rectangles) */
    return !strcmp(type, @encode(SCNVector3)) ? FSCNThree : !strcmp(type, @encode(SCNMatrix4)) ? FSCNSixteen : !strcmp(type, @encode(NSPoint)) || !strcmp(type, @encode(NSSize)) ? FSCNTwo
         : !strcmp(type, @encode(SCNVector4)) || !strcmp(type, @encode(NSRect)) ? FSCNFour : 0;
}
static BOOL AddValue(NSMutableData *d, id value, FSCNBaseType type)
{
    if (type == FSCNFloat || type == FSCNPart || type == FSCNDouble || type == FSCNInt || type == FSCNBool) {
        if (![value isKindOfClass:NSNumber.class]) return NO;
        if (type == FSCNDouble) Add64(d, [value doubleValue]);
        else if (type == FSCNInt) {
            int32_t v = (int32_t)OSSwapHostToLittleInt32((uint32_t)[value intValue]);       /* (the one that isn't big-endian) */
            [d appendBytes:&v length:4];
        } else if (type == FSCNBool) {
            uint8_t v = [value boolValue];
            [d appendBytes:&v length:1];
        } else Add32(d, [value doubleValue]);
        return YES;
    }
    size_t count = Bytes(type) / 4;
    double parts[16];
    NSUInteger size = 0;
    if (![value isKindOfClass:NSValue.class] || [value isKindOfClass:NSNumber.class]) return NO;
    NSGetSizeAndAlignment([value objCType], &size, NULL);
    /* (a vector of three may be boxed with room for four) */
    if (!count || size > sizeof parts || size < count * sizeof(double)) return NO;
    [value getValue:parts size:size];
    for (size_t i = 0; i < count; i++) Add32(d, parts[i]);
    return YES;
}
static NSDictionary *Accessor(NSUInteger count, FSCNBaseType type, NSUInteger each)
{
    return @{ @"attributes": @{}, @"accessor": @{ @"componentsPerValue": @(each), @"componentsType": @(type), @"offset": @0, @"padding": @0, @"sourceTypeID": @"genericSource",
                              @"stride": @(Bytes(type) * each), @"valuesCount": @(count) } };
}
static void AddNumbers(NSMutableDictionary *to, NSString *name, NSArray<NSNumber *> *numbers)
{
    if (!numbers.count) return;
    NSMutableData *d = [NSMutableData new];
    for (NSNumber *n in numbers) Add32(d, n.doubleValue);
    to[name] = Accessor(numbers.count, FSCNFloat, 1);
    to[[name stringByAppendingString:@"-data"]] = [d copy];
}
static NSDictionary *Keyframes(CAKeyframeAnimation *k, id object)
{
    NSArray *values = k.values;
    NSUInteger n = values.count;
    FSCNBaseType type = n ? TypeOf(values[0], object, k.keyPath) : 0;
    if (!type) return nil;
    NSMutableData *all = [NSMutableData new], *times = [NSMutableData new];
    for (id v in values) if (!AddValue(all, v, type)) return nil;
    NSArray<NSNumber *> *given = k.keyTimes;
    for (NSUInteger i = 0; i < n; i++) Add64(times, given.count == n ? given[i].doubleValue * k.duration : k.duration * i / n);
    NSString *mode = k.calculationMode;
    BOOL cubic = [mode isEqual:kCAAnimationCubic] || [mode isEqual:kCAAnimationCubicPaced], paced = [mode isEqual:kCAAnimationPaced] || [mode isEqual:kCAAnimationCubicPaced];
    NSMutableDictionary *d = [@{ @"calculationMode": @(paced ? 1 : 0), @"interpolationMode": @([mode isEqual:kCAAnimationDiscrete] ? 1 : cubic ? 2 : 0), @"keyframeVersion": @"0.12",
                                 @"keytimes": Accessor(n, FSCNDouble, 1), @"keytimes-data": [times copy], @"values": Accessor(n, type, 1), @"values-data": [all copy] } mutableCopy];
    AddNumbers(d, @"tensionValues", k.tensionValues);
    AddNumbers(d, @"continuityValues", k.continuityValues);
    AddNumbers(d, @"biasValues", k.biasValues);
    if (cubic) {        /* macOS writes these, all of them 0 */
        NSUInteger each = Bytes(type) / 4;
        for (NSString *name in @[ @"inTangents", @"outTangents" ]) {
            d[name] = Accessor(n, FSCNTwo, each);
            d[[name stringByAppendingString:@"-data"]] = [[NSMutableData dataWithLength:n * each * 8] copy];
        }
    }
    if (k.timingFunctions.count) {
        NSMutableData *curves = [NSMutableData dataWithLength:n * 16];
        NSUInteger i = 0;
        for (CAMediaTimingFunction *f in k.timingFunctions) {
            float c[4];
            [f getControlPointAtIndex:1 values:c];
            [f getControlPointAtIndex:2 values:c + 2];
            NSMutableData *one = [NSMutableData new];
            for (int p = 0; p < 4; p++) Add32(one, c[p]);
            if (i < n) [curves replaceBytesInRange:NSMakeRange(i++ * 16, 16) withBytes:one.bytes];
        }
        d[@"timingFunctions"] = Accessor(n, FSCNPart, 4);
        d[@"timingFunctions-data"] = [curves copy];
    }
    return d;
}
/* An animation without the name of what it moves; nil if its values can't be kept. */
static NSMutableDictionary *Plain(CAAnimation *a, id object, int deep)
{
    if (deep > mostDeep) return nil;
    NSMutableDictionary *d = [NSMutableDictionary new];
    CAPropertyAnimation *p = [a isKindOfClass:CAPropertyAnimation.class] ? (CAPropertyAnimation *)a : nil;
    d[@"duration"] = @(a.duration);
    d[@"additive"] = @((NSInteger)p.additive);
    d[@"cumulative"] = @((NSInteger)p.cumulative);
    d[@"autoreverses"] = @((NSInteger)a.autoreverses);
    d[@"removeOnCompletion"] = @((NSInteger)a.removedOnCompletion);
    d[@"sceneTimeBased"] = @((NSInteger)a.usesSceneTimeBase);
    d[@"attributes"] = @{};
    d[@"beginTime"] = @(a.beginTime);
    d[@"timeOffset"] = @(a.timeOffset);
    d[@"speed"] = @((double)a.speed);
    d[@"fadeInDuration"] = @((double)(float)a.fadeInDuration);
    d[@"fadeOutDuration"] = @((double)(float)a.fadeOutDuration);
    float repeats = a.repeatCount;
    if (!(repeats > 0) && a.repeatDuration > 0 && a.duration > 0) repeats = (float)(a.repeatDuration / (a.duration * (a.autoreverses ? 2 : 1)));
    d[@"repeatCount"] = @(repeats);
    NSString *fill = a.fillMode;
    BOOL both = [fill isEqual:kCAFillModeBoth];
    d[@"fillModeMask"] = @((NSInteger)(both || [fill isEqual:kCAFillModeForwards] ? 1 : 0) + (both || [fill isEqual:kCAFillModeBackwards] ? 2 : 0));
    if (a.timingFunction) {
        float c[4];
        [a.timingFunction getControlPointAtIndex:1 values:c];
        [a.timingFunction getControlPointAtIndex:2 values:c + 2];
        d[@"timingFunction"] = @{ @"c0": @((double)c[0]), @"c1": @((double)c[1]), @"c2": @((double)c[2]), @"c3": @((double)c[3]) };
    }
    if ([a isKindOfClass:CAAnimationGroup.class]) {
        NSMutableArray *channels = [NSMutableArray new], *groups = [NSMutableArray new];
        for (CAAnimation *each in ((CAAnimationGroup *)a).animations) {
            NSDictionary *one = Plain(each, object, deep + 1);
            if (!one) continue;
            if ([each isKindOfClass:CAPropertyAnimation.class]) [channels addObject:@{ @"animation": one, @"targetPath": [((CAPropertyAnimation *)each).keyPath componentsSeparatedByString:@"."] ?: @[] }];
            else [groups addObject:one];
        }
        if (channels.count) d[@"channels"] = channels;
        if (groups.count) d[@"subAnimations"] = groups;
    } else if ([a isKindOfClass:CAKeyframeAnimation.class]) {
        d[@"type"] = @"keyframedAnimation";
        if (!(d[@"keyframeController"] = Keyframes((CAKeyframeAnimation *)a, object))) return nil;
    } else if ([a isKindOfClass:CABasicAnimation.class]) {
        CABasicAnimation *b = (CABasicAnimation *)a;
        FSCNBaseType type = TypeOf(b.toValue ?: b.fromValue ?: b.byValue, object, b.keyPath);
        if (!type) return nil;
        d[@"type"] = @"simpleAnimation";
        d[@"baseType"] = @(type);
        NSDictionary *values = @{ @"startValue": b.fromValue ?: NSNull.null, @"endValue": b.toValue ?: NSNull.null, @"byValue": b.byValue ?: NSNull.null };
        for (NSString *name in values) {
            NSMutableData *one = [NSMutableData new];
            if (values[name] == NSNull.null) continue;
            if (!AddValue(one, values[name], type)) return nil;
            d[name] = [one copy];      /* (macOS has data that can change as an object of its own) */
        }
    } else return nil;
    return d;
}

void FSCNEncodeAnimations(NSCoder *c, id<FSCNAnimated> object, NSString *prefix)
{
    FSCNAnimations *all = [object _finchAnimations:NO];
    NSMutableArray *keys = [NSMutableArray new], *players = [NSMutableArray new];
    NSMutableDictionary *animations = [NSMutableDictionary new];
    for (NSString *key in all.keys) {
        SCNAnimationPlayer *player = [all playerForKey:key];
        CAAnimation *a = [player.animation _finchCAAnimation];
        if (!a) continue;
        NSDictionary *plain = Plain(a, object, 0);
        if (!plain) {
            NSLog(@"SceneKit: the values of the animation %@ can't be archived", key);
            continue;
        }
        NSMutableDictionary *d = [@{ @"animation": plain, @"class": [a isKindOfClass:CAAnimationGroup.class] ? @"group" : [a isKindOfClass:CAKeyframeAnimation.class] ? @"keyframe" : @"basic" } mutableCopy];
        NSString *path = [a isKindOfClass:CAPropertyAnimation.class] ? ((CAPropertyAnimation *)a).keyPath : nil;
        if ([object isKindOfClass:SCNNode.class] && [path isEqualToString:@"renderingOrder"]) path = @"customProperty.renderingOrder";
        if (path) d[@"keyPath"] = prefix ? [prefix stringByAppendingString:path] : path;
        if (a.usesSceneTimeBase) d[@"usesSceneTimeBase"] = @YES;
        [keys addObject:key];
        [players addObject:player];
        animations[key] = d;
    }
    if (!keys.count) return;
    [c encodeObject:keys forKey:@"animation-keys"];
    [c encodeObject:players forKey:@"animation-players"];
    [c encodeObject:animations forKey:@"animations"];
}

#pragma mark - Reading

static id Kept(NSDictionary *d, NSString *key, Class class)
{
    id value = [d isKindOfClass:NSDictionary.class] ? d[key] : nil;
    return [value isKindOfClass:class] ? value : nil;
}
static double Number(NSDictionary *d, NSString *key)
{
    double v = [Kept(d, key, NSNumber.class) doubleValue];
    return isfinite(v) ? v : 0;
}
static float Get32(const uint8_t *p)
{
    CFSwappedFloat32 v;
    memcpy(&v, p, 4);
    return CFConvertFloat32SwappedToHost(v);
}
static double Get64(const uint8_t *p)
{
    CFSwappedFloat64 v;
    memcpy(&v, p, 8);
    return CFConvertFloat64SwappedToHost(v);
}
/* (there are Bytes(type) bytes at p) */
static id Value(const uint8_t *p, FSCNBaseType type)
{
    float f[16];
    if (type >= FSCNTwo) for (size_t i = 0; i < Bytes(type) / 4; i++) f[i] = Get32(p + i * 4);
    switch (type) {
    case FSCNFloat: case FSCNPart: return @(Get32(p));
    case FSCNInt: return @((int32_t)OSReadLittleInt32(p, 0));
    case FSCNBool: return @(*p != 0);
    case FSCNDouble: return @(Get64(p));
    case FSCNTwo: return [NSValue valueWithPoint:NSMakePoint(f[0], f[1])];
    case FSCNThree: return [NSValue valueWithSCNVector3:SCNVector3Make(f[0], f[1], f[2])];
    case FSCNFour: return [NSValue valueWithSCNVector4:SCNVector4Make(f[0], f[1], f[2], f[3])];
    case FSCNSixteen: {
        SCNMatrix4 m;
        for (int i = 0; i < 16; i++) (&m.m11)[i] = f[i];
        return [NSValue valueWithSCNMatrix4:m];
    }
    }
    return nil;
}
/* A list of values as its accessor says it lies in its data; nil if it doesn't. */
static NSArray *List(NSDictionary *d, NSString *name, FSCNBaseType wanted, NSUInteger each)
{
    NSDictionary *how = Kept(Kept(d, name, NSDictionary.class), @"accessor", NSDictionary.class);
    NSData *data = Kept(d, [name stringByAppendingString:@"-data"], NSData.class);
    if (!how || !data) return nil;
    long long count = [Kept(how, @"valuesCount", NSNumber.class) longLongValue], stride = [Kept(how, @"stride", NSNumber.class) longLongValue], at = [Kept(how, @"offset", NSNumber.class) longLongValue];
    FSCNBaseType type = [Kept(how, @"componentsType", NSNumber.class) integerValue];
    size_t size = Bytes(type);
    if (!size || (wanted && type != wanted) || [Kept(how, @"componentsPerValue", NSNumber.class) unsignedIntegerValue] != each) return nil;
    long long length = (long long)data.length, whole = (long long)(size * each);
    if (count < 1 || count > mostKeyframes || at < 0 || at > length || stride < whole || stride > length || (count - 1) * stride + whole > length - at) return nil;
    NSMutableArray *all = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (long long i = 0; i < count; i++)
        for (NSUInteger part = 0; part < each; part++) [all addObject:Value((const uint8_t *)data.bytes + at + i * stride + (long long)(part * size), type)];
    return all;
}
static CAAnimation *Read(NSDictionary *d, NSString *path, int deep)
{
    if (![d isKindOfClass:NSDictionary.class] || deep > mostDeep) return nil;
    CAAnimation *a = nil;
    double duration = Number(d, @"duration");
    NSDictionary *frames = Kept(d, @"keyframeController", NSDictionary.class);
    NSArray *channels = Kept(d, @"channels", NSArray.class), *groups = Kept(d, @"subAnimations", NSArray.class);
    FSCNBaseType type = [Kept(d, @"baseType", NSNumber.class) integerValue];
    if (frames) {
        CAKeyframeAnimation *k = [CAKeyframeAnimation animationWithKeyPath:path];
        NSArray<NSNumber *> *times = List(frames, @"keytimes", FSCNDouble, 1), *curves = List(frames, @"timingFunctions", FSCNPart, 4);
        k.values = List(frames, @"values", 0, 1);
        if (!k.values || !times) return nil;
        NSMutableArray *parts = [NSMutableArray new], *functions = [NSMutableArray new];
        for (NSNumber *t in times) [parts addObject:@(duration > 0 && isfinite(t.doubleValue) ? t.doubleValue / duration : 0)];
        k.keyTimes = parts;
        for (NSUInteger i = 0; i + 3 < curves.count && functions.count + 1 < k.values.count; i += 4)
            [functions addObject:[CAMediaTimingFunction functionWithControlPoints:curves[i].floatValue :curves[i + 1].floatValue :curves[i + 2].floatValue :curves[i + 3].floatValue]];
        if (functions.count) k.timingFunctions = functions;
        k.tensionValues = List(frames, @"tensionValues", FSCNFloat, 1);
        k.continuityValues = List(frames, @"continuityValues", FSCNFloat, 1);
        k.biasValues = List(frames, @"biasValues", FSCNFloat, 1);
        BOOL paced = Number(frames, @"calculationMode") == 1;
        int between = (int)Number(frames, @"interpolationMode");
        k.calculationMode = between == 1 ? kCAAnimationDiscrete : between == 2 ? paced ? kCAAnimationCubicPaced : kCAAnimationCubic : paced ? kCAAnimationPaced : kCAAnimationLinear;
        a = k;
    } else if (type) {
        CABasicAnimation *b = [CABasicAnimation animationWithKeyPath:path];
        size_t size = Bytes(type);
        NSData *start = Kept(d, @"startValue", NSData.class), *end = Kept(d, @"endValue", NSData.class), *by = Kept(d, @"byValue", NSData.class);
        if (!size) return nil;
        if (start.length == size) b.fromValue = Value(start.bytes, type);
        if (end.length == size) b.toValue = Value(end.bytes, type);
        if (by.length == size) b.byValue = Value(by.bytes, type);
        a = b;
    } else if (channels || groups) {
        CAAnimationGroup *g = [CAAnimationGroup animation];
        NSMutableArray *all = [NSMutableArray new];
        for (NSDictionary *channel in channels) {
            NSArray *target = Kept(channel, @"targetPath", NSArray.class);
            BOOL named = target.count > 0;
            for (id part in target) named &= [part isKindOfClass:NSString.class];
            CAAnimation *one = named ? Read(Kept(channel, @"animation", NSDictionary.class), [target componentsJoinedByString:@"."], deep + 1) : nil;
            if (one) [all addObject:one];
        }
        for (NSDictionary *group in groups) {
            CAAnimation *one = Read(group, nil, deep + 1);
            if (one) [all addObject:one];
        }
        g.animations = all;
        a = g;
    }
    a.duration = MAX(duration, 0);
    a.repeatCount = (float)MAX(Number(d, @"repeatCount"), 0);
    if ([Kept(d, @"repeatCount", NSNumber.class) doubleValue] == INFINITY) a.repeatCount = INFINITY;
    a.autoreverses = Number(d, @"autoreverses") != 0;
    a.removedOnCompletion = d[@"removeOnCompletion"] ? Number(d, @"removeOnCompletion") != 0 : YES;
    a.usesSceneTimeBase = Number(d, @"sceneTimeBased") != 0;
    a.beginTime = Number(d, @"beginTime");
    a.timeOffset = Number(d, @"timeOffset");
    if (d[@"speed"]) a.speed = (float)Number(d, @"speed");
    a.fadeInDuration = Number(d, @"fadeInDuration");
    a.fadeOutDuration = Number(d, @"fadeOutDuration");
    int fill = (int)Number(d, @"fillModeMask");
    a.fillMode = fill == 3 ? kCAFillModeBoth : fill == 1 ? kCAFillModeForwards : fill == 2 ? kCAFillModeBackwards : kCAFillModeRemoved;
    NSDictionary *curve = Kept(d, @"timingFunction", NSDictionary.class);
    if (curve) a.timingFunction = [CAMediaTimingFunction functionWithControlPoints:(float)Number(curve, @"c0") :(float)Number(curve, @"c1") :(float)Number(curve, @"c2") :(float)Number(curve, @"c3")];
    if ([a isKindOfClass:CAPropertyAnimation.class]) {
        ((CAPropertyAnimation *)a).additive = Number(d, @"additive") != 0;
        ((CAPropertyAnimation *)a).cumulative = Number(d, @"cumulative") != 0;
    }
    return a;
}

void FSCNDecodeAnimations(NSCoder *c, id<FSCNAnimated> object, NSString *prefix)
{
    if (![c containsValueForKey:@"animations"]) return;
    NSSet *lists = FSCNAttributeClasses();
    NSDictionary *animations = FSCNTakeAny(c, lists, @"animations");
    NSArray *keys = FSCNTakeAny(c, lists, @"animation-keys");
    NSArray *players = FSCNTakeList(c, SCNAnimationPlayer.class, @"animation-players");
    if (![animations isKindOfClass:NSDictionary.class]) return;
    if (![keys isKindOfClass:NSArray.class]) keys = [animations.allKeys sortedArrayUsingSelector:@selector(compare:)];
    if (![players isKindOfClass:NSArray.class] || players.count != keys.count) players = nil;
    NSUInteger i = 0;
    for (NSString *key in keys) {
        SCNAnimationPlayer *player = players[i++];
        if (![key isKindOfClass:NSString.class]) continue;
        NSDictionary *d = Kept(animations, key, NSDictionary.class);
        NSString *path = Kept(d, @"keyPath", NSString.class);
        if (prefix && [path hasPrefix:prefix]) path = [path substringFromIndex:prefix.length];
        if ([path hasPrefix:@"customProperty."]) path = [path substringFromIndex:15];
        CAAnimation *a = Read(Kept(d, @"animation", NSDictionary.class), path, 0);
        if (!a) continue;
        SCNAnimation *animation = [SCNAnimation animationWithCAAnimation:a];
        if ([player isKindOfClass:SCNAnimationPlayer.class]) [player _finchTake:animation];
        else {
            player = [SCNAnimationPlayer animationPlayerWithAnimation:animation];
            player.paused = NO;
        }
        [[object _finchAnimations:YES] add:player key:key];
    }
}
