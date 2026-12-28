/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: scenes. */
#import "SCN_Finch.h"

NSString * const SCNSceneStartTimeAttributeKey = @"kSceneStartTimeAttributeKey";
NSString * const SCNSceneEndTimeAttributeKey = @"kSceneEndTimeAttributeKey";
NSString * const SCNSceneFrameRateAttributeKey = @"kSceneFrameRateAttributeKey";
NSString * const SCNSceneUpAxisAttributeKey = @"kSceneUpAxisAttributeKey";
NSString * const SCNErrorDomain = @"SCNErrorDomain";
NSString * const SCNSceneExportDestinationURL = @"SCNSceneExportDestinationURL";

@implementation SCNScene {
    NSMutableDictionary<NSString *, id> *_attributes, *_own;
    SCNMaterialProperty *_background, *_lightingEnvironment;
}
@synthesize rootNode = _rootNode, fogStartDistance = _fogStartDistance, fogEndDistance = _fogEndDistance, fogDensityExponent = _fogDensityExponent, fogColor = _fogColor;
@synthesize wantsScreenSpaceReflection = _wantsScreenSpaceReflection, screenSpaceReflectionSampleCount = _screenSpaceReflectionSampleCount;
@synthesize screenSpaceReflectionMaximumDistance = _screenSpaceReflectionMaximumDistance, screenSpaceReflectionStride = _screenSpaceReflectionStride, paused = _paused;

static const FSCNField sceneFields[] = {
    { "fogStartDistance", NULL, 'f' }, { "fogEndDistance", NULL, 'f' }, { "fogDensityExponent", NULL, 'f' }, { "paused", NULL, 'b' }, { "wantsScreenSpaceReflection", NULL, 'b' },
    { "screenSpaceReflectionSampleCount", NULL, 'i' }, { "screenSpaceReflectionMaximumDistance", NULL, 'f' }, { "screenSpaceReflectionStride", NULL, 'f' },
};
static const size_t sceneFieldCount = sizeof sceneFields / sizeof *sceneFields;

+ (instancetype)scene { return [self new]; }
- (instancetype)init
{
    if (!(self = [super init])) return nil;
    _rootNode = [SCNNode node];
    _fogDensityExponent = 1;
    _fogColor = FSCNExtendedSRGB(1, 1, 1);
    _screenSpaceReflectionSampleCount = 64;
    _screenSpaceReflectionMaximumDistance = 1000;
    _screenSpaceReflectionStride = 8;
    _attributes = [@{ SCNSceneStartTimeAttributeKey: @0.0, SCNSceneEndTimeAttributeKey: @0.0, SCNSceneFrameRateAttributeKey: @60.0,
                      SCNSceneUpAxisAttributeKey: [NSValue valueWithSCNVector3:SCNVector3Make(0, 1, 0)] } mutableCopy];
    _own = [NSMutableDictionary new];
    return self;
}
/* Its root node is paused with it; that one can go on by itself. */
- (void)setPaused:(BOOL)paused { _paused = _rootNode.paused = paused; }
- (void)setFogColor:(id)color { _fogColor = FSCNColor(color) ?: _fogColor; }
- (SCNMaterialProperty *)background { return _background ?: (_background = [[SCNMaterialProperty alloc] initFinchFor:self type:FSCNBackground]); }
- (SCNMaterialProperty *)lightingEnvironment { return _lightingEnvironment ?: (_lightingEnvironment = [[SCNMaterialProperty alloc] initFinchFor:self type:FSCNProbeEnvironment]); }
- (id)attributeForKey:(NSString *)key { return _attributes[key] ?: _own[key]; }
- (void)setAttribute:(id)attribute forKey:(NSString *)key
{
    if ([key isEqualToString:SCNSceneUpAxisAttributeKey]) {
        SCNVector3 axis = [attribute isKindOfClass:NSValue.class] ? [attribute SCNVector3Value] : SCNVector3Zero;
        _attributes[key] = [NSValue valueWithSCNVector3:axis];
    } else if (_attributes[key]) {
        _attributes[key] = @([attribute respondsToSelector:@selector(doubleValue)] ? [attribute doubleValue] : 0);
    } else _own[key] = attribute;
}

- (void)_finchCollect:(FSCNFrameUpdate *)update
{
    [update collect:_background paused:_paused];
    [update collect:_lightingEnvironment paused:_paused];
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    FSCNEncodeFields(c, self, sceneFields, sceneFieldCount);
    [c encodeInteger:1 forKey:@"version"];
    [c encodeDouble:[_attributes[SCNSceneStartTimeAttributeKey] doubleValue] forKey:@"startTime"];
    [c encodeDouble:[_attributes[SCNSceneEndTimeAttributeKey] doubleValue] forKey:@"endTime"];
    [c encodeDouble:[_attributes[SCNSceneFrameRateAttributeKey] doubleValue] forKey:@"frameRate"];
    SCNVector3 up = [_attributes[SCNSceneUpAxisAttributeKey] SCNVector3Value];
    float axis[3] = { (float)up.x, (float)up.y, (float)up.z };
    FSCNEncodeFloats(c, @"upAxis", axis, 3);
    [c encodeObject:[NSKeyedArchiver archivedDataWithRootObject:_fogColor requiringSecureCoding:YES error:NULL] forKey:@"fogColor"];
    [c encodeObject:_rootNode forKey:@"rootNode"];
    if (_own.count) [c encodeObject:_own forKey:@"userAttributes"];
    if (_background) [c encodeObject:_background forKey:@"background"];
    if (_lightingEnvironment) [c encodeObject:_lightingEnvironment forKey:@"environment"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    FSCNDecodeFields(c, self, sceneFields, sceneFieldCount);
    _attributes[SCNSceneStartTimeAttributeKey] = @([c decodeDoubleForKey:@"startTime"]);
    _attributes[SCNSceneEndTimeAttributeKey] = @([c decodeDoubleForKey:@"endTime"]);
    if ([c containsValueForKey:@"frameRate"]) _attributes[SCNSceneFrameRateAttributeKey] = @([c decodeDoubleForKey:@"frameRate"]);
    float axis[3];
    if (FSCNDecodeFloats(c, @"upAxis", axis, 3)) _attributes[SCNSceneUpAxisAttributeKey] = [NSValue valueWithSCNVector3:SCNVector3Make(axis[0], axis[1], axis[2])];
    NSData *fog = [c decodeObjectOfClass:NSData.class forKey:@"fogColor"];
    if ([fog isKindOfClass:NSData.class]) _fogColor = [NSKeyedUnarchiver unarchivedObjectOfClass:NSColor.class fromData:fog error:NULL] ?: _fogColor;
    _rootNode = [c decodeObjectOfClass:SCNNode.class forKey:@"rootNode"] ?: _rootNode;
    NSDictionary *own = [c decodeObjectOfClasses:FSCNAttributeClasses() forKey:@"userAttributes"];
    if ([own isKindOfClass:NSDictionary.class]) [_own addEntriesFromDictionary:own];
    _background = [c decodeObjectOfClass:SCNMaterialProperty.class forKey:@"background"];
    _lightingEnvironment = [c decodeObjectOfClass:SCNMaterialProperty.class forKey:@"environment"];
    return self;
}
@end
