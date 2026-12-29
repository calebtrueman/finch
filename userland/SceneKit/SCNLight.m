/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: lights and cameras. */
#import "SCN_Finch.h"
#define COUNT(array) (sizeof(array) / sizeof *(array))

SCNLightType const SCNLightTypeAmbient = @"ambient";
SCNLightType const SCNLightTypeOmni = @"omni";
SCNLightType const SCNLightTypeDirectional = @"directional";
SCNLightType const SCNLightTypeSpot = @"spot";
SCNLightType const SCNLightTypeIES = @"ies";
SCNLightType const SCNLightTypeProbe = @"probe";
SCNLightType const SCNLightTypeArea = @"area";

@implementation SCNLight { SCNMaterialProperty *_gobo, *_probeEnvironment; FSCNAnimations *_animations; }
FSCN_ANIMATABLE
@synthesize type = _type, color = _color, temperature = _temperature, intensity = _intensity, name = _name, castsShadow = _castsShadow, shadowColor = _shadowColor;
@synthesize shadowRadius = _shadowRadius, shadowMapSize = _shadowMapSize, shadowSampleCount = _shadowSampleCount, shadowMode = _shadowMode, shadowBias = _shadowBias;
@synthesize automaticallyAdjustsShadowProjection = _automaticallyAdjustsShadowProjection, maximumShadowDistance = _maximumShadowDistance;
@synthesize forcesBackFaceCasters = _forcesBackFaceCasters, sampleDistributedShadowMaps = _sampleDistributedShadowMaps, shadowCascadeCount = _shadowCascadeCount;
@synthesize shadowCascadeSplittingFactor = _shadowCascadeSplittingFactor, orthographicScale = _orthographicScale, zNear = _zNear, zFar = _zFar;
@synthesize attenuationStartDistance = _attenuationStartDistance, attenuationEndDistance = _attenuationEndDistance, attenuationFalloffExponent = _attenuationFalloffExponent;
@synthesize spotInnerAngle = _spotInnerAngle, spotOuterAngle = _spotOuterAngle, IESProfileURL = _IESProfileURL, probeType = _probeType, probeUpdateType = _probeUpdateType;
@synthesize probeExtents = _probeExtents, probeOffset = _probeOffset, parallaxCorrectionEnabled = _parallaxCorrectionEnabled, parallaxExtentsFactor = _parallaxExtentsFactor;
@synthesize parallaxCenterOffset = _parallaxCenterOffset, areaType = _areaType, areaExtents = _areaExtents, areaPolygonVertices = _areaPolygonVertices;
@synthesize drawsArea = _drawsArea, doubleSided = _doubleSided, categoryBitMask = _categoryBitMask;

static const FSCNField lightFields[] = {
    { "name", NULL, 's' }, { "type", NULL, 's' }, { "temperature", NULL, 'f' }, { "intensity", NULL, 'f' }, { "castsShadow", NULL, 'b' }, { "shadowRadius", NULL, 'f' },
    { "shadowBias", NULL, 'f' }, { "automaticallyAdjustsShadowProjection", "autoShadowProjection", 'b' }, { "maximumShadowDistance", NULL, 'f' }, { "forcesBackFaceCasters", NULL, 'b' },
    { "sampleDistributedShadowMaps", NULL, 'b' }, { "shadowCascadeCount", NULL, 'i' }, { "shadowCascadeSplittingFactor", NULL, 'f' }, { "orthographicScale", NULL, 'f' },
    { "zNear", NULL, 'f' }, { "zFar", NULL, 'f' }, { "attenuationStartDistance", NULL, 'f' }, { "attenuationEndDistance", NULL, 'f' }, { "attenuationFalloffExponent", NULL, 'f' },
    { "spotInnerAngle", NULL, 'f' }, { "spotOuterAngle", NULL, 'f' }, { "areaType", NULL, 'i' }, { "drawsArea", NULL, 'b' }, { "doubleSided", NULL, 'b' },
    { "categoryBitMask", "lightCategoryBitMask", 'i' },
};
+ (instancetype)light { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) {
        _type = SCNLightTypeOmni;
        _color = FSCNExtendedSRGB(1, 1, 1);
        _shadowColor = FSCNExtendedSRGB(0, 0, 0);
        _temperature = 6500;
        _intensity = 1000;
        _shadowRadius = 3;
        _shadowBias = _orthographicScale = _zNear = 1;
        _automaticallyAdjustsShadowProjection = YES;
        _maximumShadowDistance = _zFar = 100;
        _shadowCascadeCount = 1;
        _shadowCascadeSplittingFactor = 0.15;
        _attenuationFalloffExponent = 2;
        _spotOuterAngle = 45;
        _probeExtents = simd_make_float3(10, 10, 10);
        _parallaxExtentsFactor = _areaExtents = simd_make_float3(1, 1, 1);
        _areaType = SCNLightAreaTypeRectangle;
        _categoryBitMask = NSUIntegerMax;
    }
    return self;
}
/* Every type starts with an area of this size, seen or not. */
- (void)setType:(SCNLightType)type
{
    _type = [type copy];
    _areaExtents = simd_make_float3(0.5f, 0.5f, 0.5f);
    _drawsArea = YES;
}
- (void)setColor:(id)color { _color = FSCNColor(color) ?: FSCNExtendedSRGB(1, 1, 1); }
- (void)setShadowColor:(id)color { _shadowColor = FSCNColor(color) ?: FSCNExtendedSRGB(0, 0, 0); }
- (SCNMaterialProperty *)gobo { return _gobo ?: (_gobo = [[SCNMaterialProperty alloc] initFinchFor:self type:FSCNGobo]); }
- (SCNMaterialProperty *)probeEnvironment { return _probeEnvironment ?: (_probeEnvironment = [[SCNMaterialProperty alloc] initFinchFor:self type:FSCNProbeEnvironment]); }
- (NSData *)sphericalHarmonicsCoefficients { return nil; }      /* no probe has been lit */
- (id)copyWithZone:(NSZone *)zone
{
    SCNLight *l = [[self.class alloc] init];
    FSCNCopyFields(self, l, lightFields, COUNT(lightFields));
    l->_color = _color;
    l->_shadowColor = _shadowColor;
    l->_shadowSampleCount = _shadowSampleCount;
    /* What macOS's copies forget: they start with a new light's values. (The size and the mode of the shadow map, too.) */
    l->_temperature = 6500;
    l->_shadowBias = 1;
    l->_shadowCascadeSplittingFactor = 0.15;
    l->_forcesBackFaceCasters = l->_sampleDistributedShadowMaps = NO;
    l->_IESProfileURL = _IESProfileURL;
    l->_probeType = _probeType;
    l->_probeUpdateType = _probeUpdateType;
    l->_probeExtents = _probeExtents;
    l->_probeOffset = _probeOffset;
    l->_parallaxCorrectionEnabled = _parallaxCorrectionEnabled;
    l->_areaExtents = _areaExtents;
    l->_areaPolygonVertices = _areaPolygonVertices;
    l->_gobo = [_gobo _finchCopyFor:l];
    l->_probeEnvironment = [_probeEnvironment _finchCopyFor:l];
    return l;
}
/* Unlike the app's copies this one is whole. */
- (id)_finchShownCopy
{
    SCNLight *l = [self copy];
    l->_temperature = _temperature;
    l->_shadowBias = _shadowBias;
    l->_shadowCascadeSplittingFactor = _shadowCascadeSplittingFactor;
    l->_forcesBackFaceCasters = _forcesBackFaceCasters;
    l->_sampleDistributedShadowMaps = _sampleDistributedShadowMaps;
    l->_shadowMapSize = _shadowMapSize;
    l->_shadowMode = _shadowMode;
    l->_parallaxExtentsFactor = _parallaxExtentsFactor;
    l->_parallaxCenterOffset = _parallaxCenterOffset;
    return l;
}
- (void)_finchCollect:(FSCNFrameUpdate *)update paused:(BOOL)paused
{
    [update collect:_gobo paused:paused];
    [update collect:_probeEnvironment paused:paused];
}
- (void)_finchCompose
{
    SCNMaterialProperty *gobo = _gobo ? FSCNPresented(_gobo) : nil, *environment = _probeEnvironment ? FSCNPresented(_probeEnvironment) : nil;
    if (gobo == _gobo && environment == _probeEnvironment) return;
    if (!_animations->shown) _animations->shown = [self _finchShownCopy];
    SCNLight *l = _animations->shown;
    l->_gobo = gobo;
    l->_probeEnvironment = environment;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p%@ | type=%@>", self.class, self, _name ? [NSString stringWithFormat:@" '%@'", _name] : @"", _type];
}

static void EncodeColor(NSCoder *c, NSColor *color, NSString *key, NSString *plain)
{
    simd_float4 v = FSCNColorSRGB(color);
    FSCNEncodeFloats(c, plain, (const float *)&v, 4);
    [c encodeObject:[NSKeyedArchiver archivedDataWithRootObject:color requiringSecureCoding:YES error:NULL] forKey:key];
}
static NSColor *DecodeColor(NSCoder *c, NSString *key, NSString *plain)
{
    NSData *data = FSCNTake(c, NSData.class, key);
    NSColor *color = [data isKindOfClass:NSData.class] ? [NSKeyedUnarchiver unarchivedObjectOfClass:NSColor.class fromData:data error:NULL] : nil;
    simd_float4 v;
    if (!color && FSCNDecodeFloats(c, plain, (float *)&v, 4)) color = FSCNExtendedSRGB(v.x, v.y, v.z);
    return color;
}
static void Encode3(NSCoder *c, NSString *name, simd_float3 v)
{
    [c encodeDouble:v.x forKey:[name stringByAppendingString:@"X"]];
    [c encodeDouble:v.y forKey:[name stringByAppendingString:@"Y"]];
    [c encodeDouble:v.z forKey:[name stringByAppendingString:@"Z"]];
}
static void Decode3(NSCoder *c, NSString *name, simd_float3 *v)
{
    if (![c containsValueForKey:[name stringByAppendingString:@"X"]]) return;
    v->x = (float)[c decodeDoubleForKey:[name stringByAppendingString:@"X"]];
    v->y = (float)[c decodeDoubleForKey:[name stringByAppendingString:@"Y"]];
    v->z = (float)[c decodeDoubleForKey:[name stringByAppendingString:@"Z"]];
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    FSCNEncodeAnimations(c, self, nil);
    FSCNEncodeFields(c, self, lightFields, COUNT(lightFields));
    [c encodeInteger:1 forKey:@"version"];
    EncodeColor(c, _color, @"color", @"scncolor");
    EncodeColor(c, _shadowColor, @"shadowColor", @"scnShadowColor");
    [c encodeObject:[NSValue valueWithSize:_shadowMapSize] forKey:@"shadowMapSize"];
    [c encodeInteger:(NSInteger)(_shadowSampleCount ?: 16) forKey:@"shadowSampleCount"];
    [c encodeInteger:(NSInteger)_shadowSampleCount forKey:@"shadowSampleCount2"];
    [c encodeBool:_shadowMode == SCNShadowModeDeferred forKey:@"usesDeferredShadows"];
    [c encodeBool:_shadowMode == SCNShadowModeModulated forKey:@"usesModulatedMode"];
    [c encodeDouble:1 forKey:@"spotFallOffExponent"];
    for (NSString *key in @[ @"baked", @"shouldBakeDirectLighting", @"shouldBakeIndirectLighting" ]) [c encodeBool:NO forKey:key];
    Encode3(c, @"areaExtents", _areaExtents);
    [c encodeObject:_areaPolygonVertices forKey:@"areaPolygonVertices"];
    if (_IESProfileURL) [c encodeObject:_IESProfileURL forKey:@"IESProfileURL"];
    if ([_type isEqualToString:SCNLightTypeProbe]) {
        Encode3(c, @"probeExtents", _probeExtents);
        if (simd_length_squared(_probeOffset) > 0) Encode3(c, @"probeOffset", _probeOffset);
        [c encodeInteger:_probeType forKey:@"probeType"];
        [c encodeInteger:_probeUpdateType forKey:@"probeUpdateType"];
        [c encodeBool:_parallaxCorrectionEnabled forKey:@"parallaxCorrectionEnabled"];
        if (_parallaxCorrectionEnabled) {
            Encode3(c, @"parallaxExtentsFactor", _parallaxExtentsFactor);
            Encode3(c, @"parallaxCenterOffset", _parallaxCenterOffset);
        }
    }
    if (_gobo) [c encodeObject:_gobo forKey:@"gobo"];
    if (_probeEnvironment) [c encodeObject:_probeEnvironment forKey:@"probeEnvironment"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    FSCNDecodeFields(c, self, lightFields, COUNT(lightFields));
    _color = DecodeColor(c, @"color", @"scncolor") ?: _color;
    _shadowColor = DecodeColor(c, @"shadowColor", @"scnShadowColor") ?: _shadowColor;
    NSValue *size = FSCNTake(c, NSValue.class, @"shadowMapSize");
    if ([size isKindOfClass:NSValue.class] && !strcmp(size.objCType, @encode(NSSize))) _shadowMapSize = size.sizeValue;
    if ([c containsValueForKey:@"shadowSampleCount2"]) _shadowSampleCount = (NSUInteger)[c decodeIntegerForKey:@"shadowSampleCount2"];
    else if ([c containsValueForKey:@"shadowSampleCount"]) _shadowSampleCount = (NSUInteger)[c decodeIntegerForKey:@"shadowSampleCount"];
    _shadowMode = [c decodeBoolForKey:@"usesDeferredShadows"] ? SCNShadowModeDeferred : [c decodeBoolForKey:@"usesModulatedMode"] ? SCNShadowModeModulated : SCNShadowModeForward;
    Decode3(c, @"areaExtents", &_areaExtents);
    NSArray *vertices = FSCNTakeList(c, NSValue.class, @"areaPolygonVertices");
    if ([vertices isKindOfClass:NSArray.class]) {
        for (id v in vertices) if (![v isKindOfClass:NSValue.class] || strcmp([v objCType], @encode(NSPoint))) return nil;
        _areaPolygonVertices = [vertices copy];
    }
    _IESProfileURL = FSCNTake(c, NSURL.class, @"IESProfileURL");
    Decode3(c, @"probeExtents", &_probeExtents);
    Decode3(c, @"probeOffset", &_probeOffset);
    _probeType = [c decodeIntegerForKey:@"probeType"];
    _probeUpdateType = [c decodeIntegerForKey:@"probeUpdateType"];
    _parallaxCorrectionEnabled = [c decodeBoolForKey:@"parallaxCorrectionEnabled"];
    Decode3(c, @"parallaxExtentsFactor", &_parallaxExtentsFactor);
    Decode3(c, @"parallaxCenterOffset", &_parallaxCenterOffset);
    _gobo = FSCNTake(c, SCNMaterialProperty.class, @"gobo");
    _probeEnvironment = FSCNTake(c, SCNMaterialProperty.class, @"probeEnvironment");
    FSCNDecodeAnimations(c, self, nil);
    return self;
}
@end

#pragma mark - Cameras

@implementation SCNCamera {
    CGFloat _fieldOfView;
    double _xFov, _yFov;        /* what the angles were last set to, by way of the old names too */
    BOOL _hasProjection;
    SCNMatrix4 _projection;
    SCNMaterialProperty *_colorGrading;
    FSCNAnimations *_animations;
}
FSCN_ANIMATABLE
@synthesize name = _name, projectionDirection = _projectionDirection, sensorHeight = _sensorHeight, zNear = _zNear, zFar = _zFar, automaticallyAdjustsZRange = _automaticallyAdjustsZRange;
@synthesize usesOrthographicProjection = _usesOrthographicProjection, orthographicScale = _orthographicScale, wantsDepthOfField = _wantsDepthOfField, focusDistance = _focusDistance;
@synthesize focalBlurSampleCount = _focalBlurSampleCount, fStop = _fStop, apertureBladeCount = _apertureBladeCount, motionBlurIntensity = _motionBlurIntensity;
@synthesize screenSpaceAmbientOcclusionIntensity = _screenSpaceAmbientOcclusionIntensity, screenSpaceAmbientOcclusionRadius = _screenSpaceAmbientOcclusionRadius;
@synthesize screenSpaceAmbientOcclusionBias = _screenSpaceAmbientOcclusionBias, screenSpaceAmbientOcclusionDepthThreshold = _screenSpaceAmbientOcclusionDepthThreshold;
@synthesize screenSpaceAmbientOcclusionNormalThreshold = _screenSpaceAmbientOcclusionNormalThreshold, wantsHDR = _wantsHDR, exposureOffset = _exposureOffset, averageGray = _averageGray;
@synthesize whitePoint = _whitePoint, wantsExposureAdaptation = _wantsExposureAdaptation, exposureAdaptationBrighteningSpeedFactor = _exposureAdaptationBrighteningSpeedFactor;
@synthesize exposureAdaptationDarkeningSpeedFactor = _exposureAdaptationDarkeningSpeedFactor, minimumExposure = _minimumExposure, maximumExposure = _maximumExposure;
@synthesize bloomThreshold = _bloomThreshold, bloomIterationCount = _bloomIterationCount, bloomIterationSpread = _bloomIterationSpread, bloomIntensity = _bloomIntensity;
@synthesize bloomBlurRadius = _bloomBlurRadius, vignettingPower = _vignettingPower, vignettingIntensity = _vignettingIntensity, colorFringeStrength = _colorFringeStrength;
@synthesize colorFringeIntensity = _colorFringeIntensity, saturation = _saturation, contrast = _contrast, grainIntensity = _grainIntensity, grainScale = _grainScale;
@synthesize grainIsColored = _grainIsColored, whiteBalanceTemperature = _whiteBalanceTemperature, whiteBalanceTint = _whiteBalanceTint, categoryBitMask = _categoryBitMask;

static const FSCNField cameraFields[] = {
    { "name", NULL, 's' }, { "sensorHeight", "sensorSize", 'f' }, { "projectionDirection", NULL, 'i' }, { "zNear", NULL, 'f' }, { "zFar", NULL, 'f' },
    { "automaticallyAdjustsZRange", NULL, 'b' }, { "usesOrthographicProjection", NULL, 'b' }, { "orthographicScale", NULL, 'f' }, { "wantsDepthOfField", "dofIntensity", 'f' },
    { "focusDistance", NULL, 'f' }, { "focalBlurSampleCount", NULL, 'i' }, { "fStop", NULL, 'f' }, { "apertureBladeCount", "bladeCount", 'i' }, { "motionBlurIntensity", NULL, 'f' },
    { "screenSpaceAmbientOcclusionIntensity", NULL, 'f' }, { "screenSpaceAmbientOcclusionRadius", NULL, 'f' }, { "screenSpaceAmbientOcclusionBias", NULL, 'f' },
    { "screenSpaceAmbientOcclusionDepthThreshold", NULL, 'f' }, { "screenSpaceAmbientOcclusionNormalThreshold", NULL, 'f' }, { "wantsHDR", NULL, 'b' }, { "exposureOffset", NULL, 'f' },
    { "averageGray", NULL, 'f' }, { "whitePoint", NULL, 'f' }, { "wantsExposureAdaptation", NULL, 'b' }, { "exposureAdaptationBrighteningSpeedFactor", NULL, 'f' },
    { "exposureAdaptationDarkeningSpeedFactor", NULL, 'f' }, { "minimumExposure", NULL, 'f' }, { "maximumExposure", NULL, 'f' }, { "bloomThreshold", NULL, 'f' },
    { "bloomIterationCount", "bloomIteration", 'i' }, { "bloomIterationSpread", NULL, 'f' }, { "bloomIntensity", NULL, 'f' }, { "bloomBlurRadius", NULL, 'f' }, { "vignettingPower", NULL, 'f' },
    { "vignettingIntensity", NULL, 'f' }, { "colorFringeStrength", NULL, 'f' }, { "colorFringeIntensity", NULL, 'f' }, { "saturation", NULL, 'f' }, { "contrast", NULL, 'f' },
    { "grainIntensity", NULL, 'f' }, { "grainScale", NULL, 'f' }, { "grainIsColored", NULL, 'b' }, { "whiteBalanceTemperature", NULL, 'f' }, { "whiteBalanceTint", NULL, 'f' },
    { "categoryBitMask", NULL, 'i' },
};
+ (instancetype)camera { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) {
        _fieldOfView = _yFov = 60;
        _sensorHeight = 24;
        _zNear = _orthographicScale = _whitePoint = _vignettingIntensity = _colorFringeIntensity = _saturation = _grainScale = 1;
        _zFar = 100;
        _focusDistance = 2.5;
        _focalBlurSampleCount = 25;
        _fStop = 5.6;
        _apertureBladeCount = 6;
        _screenSpaceAmbientOcclusionRadius = 5;
        _screenSpaceAmbientOcclusionBias = 0.03;
        _screenSpaceAmbientOcclusionDepthThreshold = 0.2;
        _screenSpaceAmbientOcclusionNormalThreshold = 0.3;
        _averageGray = 0.18;
        _wantsExposureAdaptation = YES;
        _exposureAdaptationBrighteningSpeedFactor = 0.4;
        _exposureAdaptationDarkeningSpeedFactor = 0.6;
        _minimumExposure = -15;
        _maximumExposure = 15;
        _bloomThreshold = 0.5;
        _bloomIterationCount = 1;
        _bloomBlurRadius = 4;
        _categoryBitMask = NSUIntegerMax;
    }
    return self;
}
/* The lens keeps its focal length when the sensor changes. */
- (CGFloat)fieldOfView { return _fieldOfView; }
- (void)setFieldOfView:(CGFloat)angle
{
    _fieldOfView = angle;
    _hasProjection = NO;
    *(_projectionDirection == SCNCameraProjectionDirectionHorizontal ? &_xFov : &_yFov) = angle;
}
/* The names from before macOS 10.13: an angle and the way it goes in one. 0 changes nothing. */
- (double)xFov { return _xFov; }
- (double)yFov { return _yFov; }
- (void)setXFov:(double)angle { [self _finchAngle:angle across:YES]; }
- (void)setYFov:(double)angle { [self _finchAngle:angle across:NO]; }
- (void)_finchAngle:(double)angle across:(BOOL)across
{
    *(across ? &_xFov : &_yFov) = angle;
    if (angle == 0) return;
    self.projectionDirection = across ? SCNCameraProjectionDirectionHorizontal : SCNCameraProjectionDirectionVertical;
    self.fieldOfView = angle;
}
- (CGFloat)focalLength { return _sensorHeight / 2 / tan(_fieldOfView * M_PI / 360); }
- (void)setFocalLength:(CGFloat)length
{
    _fieldOfView = 2 * atan(_sensorHeight / 2 / length) * 180 / M_PI;
    _hasProjection = NO;
}
- (void)setSensorHeight:(CGFloat)height
{
    CGFloat length = self.focalLength;
    _sensorHeight = height;
    self.focalLength = length;
}
#define PROJECTS(type, setter, ivar) - (void)setter:(type)value { ivar = value; _hasProjection = NO; }
PROJECTS(SCNCameraProjectionDirection, setProjectionDirection, _projectionDirection)
PROJECTS(double, setZNear, _zNear)
PROJECTS(double, setZFar, _zFar)
PROJECTS(BOOL, setUsesOrthographicProjection, _usesOrthographicProjection)
PROJECTS(double, setOrthographicScale, _orthographicScale)
- (SCNMatrix4)projectionTransform { return [self projectionTransformWithViewportSize:CGSizeMake(1, 1)]; }
- (void)setProjectionTransform:(SCNMatrix4)projection { _projection = projection; _hasProjection = YES; }
- (SCNMatrix4)projectionTransformWithViewportSize:(CGSize)size
{
    if (_hasProjection) return _projection;
    double aspect = size.width > 0 && size.height > 0 ? size.width / size.height : 1, depth = _zFar - _zNear;
    double scale = _usesOrthographicProjection ? 1 / _orthographicScale : 1 / tan(self.fieldOfView * M_PI / 360);
    BOOL across = _projectionDirection == SCNCameraProjectionDirectionHorizontal;
    SCNMatrix4 m = { 0 };
    m.m11 = (float)(across ? scale : scale / aspect);
    m.m22 = (float)(across ? scale * aspect : scale);
    if (_usesOrthographicProjection) {
        m.m33 = (float)(-2 / depth);
        m.m43 = (float)(-(_zFar + _zNear) / depth);
        m.m44 = 1;
    } else {
        m.m33 = (float)(-(_zFar + _zNear) / depth);
        m.m34 = -1;
        m.m43 = (float)(-2 * _zFar * _zNear / depth);
    }
    return m;
}
- (SCNMaterialProperty *)colorGrading { return _colorGrading ?: (_colorGrading = [[SCNMaterialProperty alloc] initFinchFor:self type:FSCNColorGrading]); }
- (id)copyWithZone:(NSZone *)zone
{
    SCNCamera *k = [[self.class alloc] init];
    FSCNCopyFields(self, k, cameraFields, COUNT(cameraFields));
    k->_projectionDirection = _projectionDirection;
    k->_xFov = k->_yFov = 0;
    k.fieldOfView = _fieldOfView;
    /* A projection of the app's own and the color grading stay behind, as on macOS. */
    return k;
}
- (id)_finchShownCopy
{
    SCNCamera *k = [self copy];
    k->_hasProjection = _hasProjection;
    k->_projection = _projection;
    k->_colorGrading = _colorGrading;
    return k;
}
- (void)_finchCollect:(FSCNFrameUpdate *)update paused:(BOOL)paused { [update collect:_colorGrading paused:paused]; }
- (void)_finchCompose
{
    if (!_colorGrading || FSCNPresented(_colorGrading) == _colorGrading) return;
    if (!_animations->shown) _animations->shown = [self _finchShownCopy];
    ((SCNCamera *)_animations->shown)->_colorGrading = FSCNPresented(_colorGrading);
}
- (NSString *)description
{
    return _name ? [NSString stringWithFormat:@"<%@: %p '%@'>", self.class, self, _name] : [NSString stringWithFormat:@"<%@: %p>", self.class, self];
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    FSCNEncodeAnimations(c, self, nil);
    FSCNEncodeFields(c, self, cameraFields, COUNT(cameraFields));
    [c encodeDouble:self.fieldOfView forKey:@"fov"];
    [c encodeDouble:self.fieldOfView forKey:@"yFov"];
    if (_hasProjection) {
        float values[16];
        for (int i = 0; i < 16; i++) values[i] = (float)(&_projection.m11)[i];
        FSCNEncodeFloats(c, @"projectionTransform", values, 16);
    }
    /* what macOS's cameras have besides */
    [c encodeInteger:0 forKey:@"fillMode"];
    [c encodeInteger:2 forKey:@"screenSpaceAmbientOcclusionDownSample"];
    [c encodeInteger:9 forKey:@"screenSpaceAmbientOcclusionSampleCount"];
    [c encodeInteger:0 forKey:@"exposureAdaptationMode"];
    [c encodeDouble:1 forKey:@"exposureAdaptationDuration"];
    [c encodeDouble:0.7 forKey:@"exposureAdaptationHistogramRangeLowProbability"];
    [c encodeDouble:0.95 forKey:@"exposureAdaptationHistogramRangeHighProbability"];
    if (_colorGrading) [c encodeObject:_colorGrading forKey:@"colorGrading"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    FSCNDecodeFields(c, self, cameraFields, COUNT(cameraFields));
    if ([c containsValueForKey:@"fov"]) _fieldOfView = [c decodeDoubleForKey:@"fov"];
    else {      /* a file from before 10.13 */
        self.yFov = [c decodeDoubleForKey:@"yFov"];
        self.xFov = [c decodeDoubleForKey:@"xFov"];
    }
    float values[16];
    _hasProjection = FSCNDecodeFloats(c, @"projectionTransform", values, 16);
    for (int i = 0; _hasProjection && i < 16; i++) (&_projection.m11)[i] = values[i];
    _colorGrading = FSCNTake(c, SCNMaterialProperty.class, @"colorGrading");
    FSCNDecodeAnimations(c, self, nil);
    return self;
}
@end
