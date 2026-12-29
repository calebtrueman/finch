/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* SceneKit: materials, their properties, and what apps give for the shader. */
#import "SCN_Finch.h"
#import <Metal/Metal.h>

SCNLightingModel const SCNLightingModelPhong = @"SCNLightingModelPhong";
SCNLightingModel const SCNLightingModelBlinn = @"SCNLightingModelBlinn";
SCNLightingModel const SCNLightingModelLambert = @"SCNLightingModelLambert";
SCNLightingModel const SCNLightingModelConstant = @"SCNLightingModelConstant";
SCNLightingModel const SCNLightingModelPhysicallyBased = @"SCNLightingModelPhysicallyBased";
SCNLightingModel const SCNLightingModelShadowOnly = @"SCNLightingModelShadowOnly";
SCNShaderModifierEntryPoint const SCNShaderModifierEntryPointGeometry = @"SCNShaderModifierEntryPointGeometry";
SCNShaderModifierEntryPoint const SCNShaderModifierEntryPointSurface = @"SCNShaderModifierEntryPointSurface";
SCNShaderModifierEntryPoint const SCNShaderModifierEntryPointLightingModel = @"SCNShaderModifierEntryPointLightingModel";
SCNShaderModifierEntryPoint const SCNShaderModifierEntryPointFragment = @"SCNShaderModifierEntryPointFragment";
NSString * const SCNProgramMappingChannelKey = @"mappingChannel";

#pragma mark - Archives by a table

void FSCNEncodeFields(NSCoder *c, id object, const FSCNField *fields, size_t count)
{
    for (size_t i = 0; i < count; i++) {
        id value = [object valueForKey:@(fields[i].property)];
        NSString *key = @(fields[i].key ?: fields[i].property);
        if (fields[i].kind == 'f') [c encodeDouble:[value doubleValue] forKey:key];
        else if (fields[i].kind == 'i') [c encodeInteger:[value integerValue] forKey:key];
        else if (fields[i].kind == 'b') [c encodeBool:[value boolValue] forKey:key];
        else if (value) [c encodeObject:value forKey:key];
    }
}
void FSCNDecodeFields(NSCoder *c, id object, const FSCNField *fields, size_t count)
{
    for (size_t i = 0; i < count; i++) {
        NSString *key = @(fields[i].key ?: fields[i].property);
        if (![c containsValueForKey:key]) continue;
        id value;
        if (fields[i].kind == 'f') value = @([c decodeDoubleForKey:key]);
        else if (fields[i].kind == 'i') value = @([c decodeIntegerForKey:key]);
        else if (fields[i].kind == 'b') value = @([c decodeBoolForKey:key]);
        else value = FSCNTake(c, NSString.class, key);
        [object setValue:value forKey:@(fields[i].property)];
    }
}
void FSCNCopyFields(id from, id to, const FSCNField *fields, size_t count)
{
    for (size_t i = 0; i < count; i++) [to setValue:[from valueForKey:@(fields[i].property)] forKey:@(fields[i].property)];
}
#define COUNT(array) (sizeof(array) / sizeof *(array))

#pragma mark - Colors

NSColor *FSCNColor(id color)
{
    if ([color isKindOfClass:NSColor.class]) return color;
    if (color && CFGetTypeID((__bridge CFTypeRef)color) == CGColorGetTypeID()) return [NSColor colorWithCGColor:(__bridge CGColorRef)color];
    return nil;
}
simd_float4 FSCNColorSRGB(id color)
{
    NSColor *c = [FSCNColor(color) colorUsingColorSpace:NSColorSpace.extendedSRGBColorSpace];
    if (!c) return simd_make_float4(0, 0, 0, 1);
    return simd_make_float4((float)c.redComponent, (float)c.greenComponent, (float)c.blueComponent, (float)c.alphaComponent);
}
NSColor *FSCNExtendedSRGB(float r, float g, float b)
{
    return FSCNExtendedSRGBA(simd_make_float4(r, g, b, 1));
}
NSColor *FSCNExtendedSRGBA(simd_float4 color)
{
    CGFloat parts[4] = { color.x, color.y, color.z, color.w };
    return [NSColor colorWithColorSpace:NSColorSpace.extendedSRGBColorSpace components:parts count:4];
}

#pragma mark - Material properties

@implementation SCNMaterialProperty {
    FSCNAnimations *_animations;
    __weak id _parent;
    BOOL _hasTransform;
    SCNMatrix4 _transform;
}
/* What macOS writes before the key path of a property's animation. */
- (NSString *)_finchKeyPrefix
{
    static NSString *const names[] = { @"emission", @"ambient", @"diffuse", @"specular", @"reflective", @"transparent", @"multiply", @"normal", @"ambientOcclusion", @"selfIllumination", @"metalness", @"roughness" };
    NSString *name = (NSUInteger)self._finchType < sizeof names / sizeof *names ? names[self._finchType] : self._finchType == FSCNDisplacement ? @"displacement"
                   : self._finchType == FSCNClearCoat ? @"clearCoat" : self._finchType == FSCNClearCoatRoughness ? @"clearCoatRoughness" : self._finchType == FSCNClearCoatNormal ? @"clearCoatNormal" : nil;
    if (self._finchType == FSCNBackground) return @"background.";
    return name ? [NSString stringWithFormat:@"commonProfile.%@.", name] : nil;
}
@synthesize contents = _contents, intensity = _intensity, minificationFilter = _minificationFilter, magnificationFilter = _magnificationFilter, mipFilter = _mipFilter;
@synthesize wrapS = _wrapS, wrapT = _wrapT, mappingChannel = _mappingChannel, textureComponents = _textureComponents, maxAnisotropy = _maxAnisotropy, _finchType = _type;

static const FSCNField propertyFields[] = {
    { "intensity", NULL, 'f' }, { "minificationFilter", NULL, 'i' }, { "magnificationFilter", NULL, 'i' }, { "mipFilter", NULL, 'i' },
    { "wrapS", NULL, 'i' }, { "wrapT", NULL, 'i' }, { "mappingChannel", NULL, 'i' }, { "maxAnisotropy", NULL, 'f' },
};
FSCN_ANIMATABLE
- (id)_finchShownCopy { return [self _finchCopyFor:_parent]; }
+ (instancetype)materialPropertyWithContents:(id)contents
{
    SCNMaterialProperty *p = [[self alloc] initFinchFor:nil type:FSCNOwnProperty];
    p.contents = contents;
    return p;
}
- (instancetype)init { return [self initFinchFor:nil type:FSCNOwnProperty]; }
- (instancetype)initFinchFor:(id)parent type:(FSCNPropertyType)type
{
    if (!(self = [super init])) return nil;
    _parent = parent;
    _type = type;
    _intensity = 1;
    _minificationFilter = _magnificationFilter = SCNFilterModeLinear;
    _mipFilter = type == FSCNOwnProperty ? SCNFilterModeNone : SCNFilterModeNearest;
    _wrapS = _wrapT = SCNWrapModeClamp;
    _textureComponents = type == FSCNDisplacement ? SCNColorMaskRed : SCNColorMaskAll;
    _maxAnisotropy = FLT_MAX;
    _transform = SCNMatrix4Identity;
    switch (type) {
        case FSCNDiffuse: case FSCNTransparent: case FSCNMultiply: case FSCNNormal: case FSCNAmbientOcclusion: case FSCNClearCoatNormal: _contents = FSCNExtendedSRGB(1, 1, 1); break;
        case FSCNAmbient: case FSCNRoughness: _contents = FSCNExtendedSRGB(0.484529f, 0.484529f, 0.484529f); break;     /* a fifth of the light */
        case FSCNProbeEnvironment: case FSCNGobo: case FSCNBackground: case FSCNOwnProperty: case FSCNColorGrading: break;
        default: _contents = FSCNExtendedSRGB(0, 0, 0);
    }
    return self;
}
- (void)setContents:(id)contents { _contents = FSCNColor(contents) ?: contents; }
- (SCNMatrix4)contentsTransform { return _transform; }
- (void)setContentsTransform:(SCNMatrix4)transform
{
    _transform = transform;
    _hasTransform = !SCNMatrix4IsIdentity(transform);
}
- (SCNMaterialProperty *)_finchCopyFor:(id)parent
{
    SCNMaterialProperty *p = [[SCNMaterialProperty alloc] initFinchFor:parent type:_type];
    FSCNCopyFields(self, p, propertyFields, COUNT(propertyFields));
    p->_contents = _contents;
    p->_textureComponents = _textureComponents;
    p.contentsTransform = _transform;
    return p;
}
/* Whether anything is set. */
- (BOOL)_finchIsSet
{
    SCNMaterialProperty *fresh = [[SCNMaterialProperty alloc] initFinchFor:nil type:_type];
    for (size_t i = 0; i < COUNT(propertyFields); i++)
        if (![[self valueForKey:@(propertyFields[i].property)] isEqual:[fresh valueForKey:@(propertyFields[i].property)]]) return YES;
    if (_hasTransform || _textureComponents != fresh->_textureComponents) return YES;
    if ([_contents isKindOfClass:NSColor.class] && fresh->_contents) return !simd_equal(FSCNColorSRGB(_contents), FSCNColorSRGB(fresh->_contents));
    return _contents != fresh->_contents;
}
- (NSString *)description
{
    if ([_contents isKindOfClass:NSData.class]) return [NSString stringWithFormat:@"<%@: %p | contents=<data %p>>", self.class, self, _contents];
    return [NSString stringWithFormat:@"<%@: %p | contents=%@>", self.class, self, _contents];
}

+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    FSCNEncodeAnimations(c, self, self._finchKeyPrefix);
    FSCNEncodeFields(c, self, propertyFields, COUNT(propertyFields));
    [c encodeInteger:_type forKey:@"propertyType"];
    [c encodeBool:_type <= FSCNRoughness || _type == FSCNDisplacement || _type >= FSCNClearCoat forKey:@"isCommonProfileProperty"];
    if (_type == FSCNOwnProperty) [c encodeBool:YES forKey:@"sRGB"];
    id parent = _parent;
    if (parent) [c encodeObject:parent forKey:@"parent"];
    if (_textureComponents != SCNColorMaskAll) [c encodeInteger:_textureComponents forKey:@"textureComponents"];
    if (_hasTransform) {
        float values[16];
        for (int i = 0; i < 16; i++) values[i] = (float)(&_transform.m11)[i];
        FSCNEncodeFloats(c, @"contentsTransform", values, 16);
    }
    /* Textures, layers and scenes of the app's aren't in archives, as on macOS. */
    if ([_contents isKindOfClass:NSColor.class]) [c encodeObject:_contents forKey:@"color"];
    else if ([_contents isKindOfClass:NSNumber.class]) [c encodeDouble:[_contents doubleValue] forKey:@"float"];
    else if ([_contents isKindOfClass:NSString.class]) [c encodeObject:@{ @"path": _contents } forKey:@"image"];
    else if ([_contents isKindOfClass:NSURL.class]) [c encodeObject:@{ @"URL": _contents } forKey:@"image"];
    else if ([_contents isKindOfClass:NSData.class]) [c encodeObject:@{ @"data": _contents } forKey:@"image"];
    else if ([_contents isKindOfClass:NSImage.class]) {
        CGImageRef image = [_contents CGImageForProposedRect:NULL context:nil hints:nil];
        NSData *png = image ? [[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] : nil;
        if (png) [c encodeObject:@{ @"data": png } forKey:@"image"];
    }
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self initFinchFor:nil type:[c decodeIntegerForKey:@"propertyType"]])) return nil;
    FSCNDecodeFields(c, self, propertyFields, COUNT(propertyFields));
    _parent = FSCNTakeAny(c, [NSSet setWithObjects:SCNMaterial.class, SCNLight.class, SCNCamera.class, SCNScene.class, nil], @"parent");
    if ([c containsValueForKey:@"textureComponents"]) _textureComponents = (SCNColorMask)[c decodeIntegerForKey:@"textureComponents"];
    float values[16];
    if (FSCNDecodeFloats(c, @"contentsTransform", values, 16)) {
        for (int i = 0; i < 16; i++) (&_transform.m11)[i] = values[i];
        _hasTransform = YES;
    }
    if ([c containsValueForKey:@"color"]) {
        id color = FSCNTakeAny(c, [NSSet setWithObjects:NSColor.class, NSData.class, nil], @"color");
        if ([color isKindOfClass:NSData.class]) color = [NSKeyedUnarchiver unarchivedObjectOfClass:NSColor.class fromData:color error:NULL];
        _contents = color;
    } else if ([c containsValueForKey:@"float"]) _contents = @([c decodeDoubleForKey:@"float"]);
    else if ([c containsValueForKey:@"image"]) {
        NSDictionary *image = FSCNTakeAny(c, [NSSet setWithObjects:NSDictionary.class, NSString.class, NSURL.class, NSData.class, NSNumber.class, NSArray.class, nil], @"image");
        if ([image isKindOfClass:NSDictionary.class]) {
            id path = image[@"path"], url = image[@"URL"], data = image[@"data"];
            _contents = [url isKindOfClass:NSURL.class] ? url : [path isKindOfClass:NSString.class] ? path : [data isKindOfClass:NSData.class] ? data : nil;
        }
    }
    FSCNDecodeAnimations(c, self, self._finchKeyPrefix);
    return self;
}
@end

#pragma mark - Programs

@implementation SCNShadableHelper { NSMutableDictionary *_bindings, *_unbindings; }
@synthesize owner = _owner, shaderModifiers = _shaderModifiers, program = _program, minimumLanguageVersion = _minimumLanguageVersion;
/* A program does everything itself, so there's either a program or modifiers: the first one stays, as on macOS. */
- (void)setProgram:(SCNProgram *)program { if (!program || !_shaderModifiers) _program = program; }
- (void)setShaderModifiers:(NSDictionary *)modifiers { if (!modifiers || !_program) _shaderModifiers = [modifiers copy]; }
- (NSMutableDictionary *)bindings { return _bindings ?: (_bindings = [NSMutableDictionary new]); }
- (NSMutableDictionary *)unbindings { return _unbindings ?: (_unbindings = [NSMutableDictionary new]); }
- (SCNShadableHelper *)_finchCopyFor:(id)owner
{
    SCNShadableHelper *h = [SCNShadableHelper new];
    h.owner = owner;
    h.shaderModifiers = _shaderModifiers;
    h.program = _program;
    h.minimumLanguageVersion = _minimumLanguageVersion;
    h->_bindings = [_bindings mutableCopy];
    h->_unbindings = [_unbindings mutableCopy];
    return h;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    id owner = _owner;
    if (owner) [c encodeObject:owner forKey:@"owner"];
    if (_shaderModifiers) [c encodeObject:_shaderModifiers forKey:@"shaderModifiers"];
    if (_program) [c encodeObject:_program forKey:@"program"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super init])) return nil;
    _owner = FSCNTakeAny(c, [NSSet setWithObjects:SCNMaterial.class, SCNGeometry.class, nil], @"owner");
    NSDictionary *modifiers = FSCNTakeAny(c, [NSSet setWithObjects:NSDictionary.class, NSString.class, nil], @"shaderModifiers");
    if ([modifiers isKindOfClass:NSDictionary.class]) {
        for (id key in modifiers) if (![key isKindOfClass:NSString.class] || ![modifiers[key] isKindOfClass:NSString.class]) return nil;
        _shaderModifiers = [modifiers copy];
    }
    _program = FSCNTake(c, SCNProgram.class, @"program");
    return self;
}
@end

/* A symbol's meaning; the name is that of macOS's archives. */
@interface SCNProgramSemanticInfo : NSObject <NSSecureCoding> {
@public
    NSString *semantic;
    NSDictionary *options;
}
@end
@implementation SCNProgramSemanticInfo
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    if (semantic) [c encodeObject:semantic forKey:@"semantic"];
    if (options) [c encodeObject:options forKey:@"options"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super init])) return nil;
    semantic = FSCNTake(c, NSString.class, @"semantic");
    options = FSCNTakeAny(c, FSCNAttributeClasses(), @"options");
    if (![options isKindOfClass:NSDictionary.class]) options = nil;
    return self;
}
@end

@implementation SCNProgram {
    NSMutableDictionary<NSString *, SCNProgramSemanticInfo *> *_semantics;
    NSMutableDictionary<NSString *, NSArray *> *_buffers;
}
@synthesize vertexShader = _vertexShader, fragmentShader = _fragmentShader, tessellationControlShader = _tessellationControlShader;
@synthesize tessellationEvaluationShader = _tessellationEvaluationShader, geometryShader = _geometryShader;
@synthesize vertexFunctionName = _vertexFunctionName, fragmentFunctionName = _fragmentFunctionName, opaque = _opaque, delegate = _delegate, library = _library;
static const FSCNField programFields[] = {
    { "vertexShader", NULL, 's' }, { "fragmentShader", NULL, 's' }, { "tessellationControlShader", NULL, 's' }, { "tessellationEvaluationShader", NULL, 's' },
    { "geometryShader", NULL, 's' }, { "vertexFunctionName", NULL, 's' }, { "fragmentFunctionName", NULL, 's' }, { "opaque", NULL, 'b' },
};
+ (instancetype)program { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) {
        _opaque = YES;
        _semantics = [NSMutableDictionary new];
        _buffers = [NSMutableDictionary new];
    }
    return self;
}
- (void)handleBindingOfBufferNamed:(NSString *)name frequency:(SCNBufferFrequency)frequency usingBlock:(SCNBufferBindingBlock)block
{
    if (name) _buffers[name] = block ? @[ @(frequency), [block copy] ] : nil;
}
- (SCNBufferBindingBlock)_finchBlockForBuffer:(NSString *)name frequency:(SCNBufferFrequency *)frequency
{
    NSArray *buffer = _buffers[name];
    if (buffer) *frequency = [buffer[0] integerValue];
    return buffer[1];
}
- (void)setSemantic:(NSString *)semantic forSymbol:(NSString *)symbol options:(NSDictionary<NSString *, id> *)options
{
    SCNProgramSemanticInfo *info = semantic ? [SCNProgramSemanticInfo new] : nil;
    if (info) {
        info->semantic = [semantic copy];
        info->options = [options copy];
    }
    if (symbol) _semantics[symbol] = info;
}
- (NSString *)semanticForSymbol:(NSString *)symbol
{
    SCNProgramSemanticInfo *info = _semantics[symbol];
    return info ? info->semantic : nil;
}
- (id)copyWithZone:(NSZone *)zone
{
    SCNProgram *p = [SCNProgram new];
    FSCNCopyFields(self, p, programFields, COUNT(programFields));
    p->_semantics = [_semantics mutableCopy];
    p->_buffers = [_buffers mutableCopy];
    p->_library = _library;
    p->_delegate = _delegate;
    return p;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    FSCNEncodeFields(c, self, programFields, COUNT(programFields));
    if (_semantics.count) [c encodeObject:_semantics forKey:@"semanticInfos"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    FSCNDecodeFields(c, self, programFields, COUNT(programFields));
    NSDictionary *semantics = FSCNTakeAny(c, [NSSet setWithObjects:NSDictionary.class, NSString.class, SCNProgramSemanticInfo.class, nil], @"semanticInfos");
    if ([semantics isKindOfClass:NSDictionary.class])
        for (id key in semantics) if ([key isKindOfClass:NSString.class] && [semantics[key] isKindOfClass:SCNProgramSemanticInfo.class]) _semantics[key] = semantics[key];
    return self;
}
@end

#pragma mark - Materials

@implementation SCNMaterial {
    NSMutableDictionary<NSString *, SCNMaterialProperty *> *_properties;
    SCNShadableHelper *_shadable;
    NSMutableDictionary<NSString *, id> *_attributes;
    FSCNAnimations *_animations;
}
FSCN_ANIMATABLE
@synthesize name = _name, shininess = _shininess, transparency = _transparency, lightingModelName = _lightingModelName, litPerPixel = _litPerPixel, doubleSided = _doubleSided;
@synthesize fillMode = _fillMode, cullMode = _cullMode, transparencyMode = _transparencyMode, locksAmbientWithDiffuse = _locksAmbientWithDiffuse;
@synthesize writesToDepthBuffer = _writesToDepthBuffer, colorBufferWriteMask = _colorBufferWriteMask, readsFromDepthBuffer = _readsFromDepthBuffer;
@synthesize fresnelExponent = _fresnelExponent, blendMode = _blendMode;

static const FSCNField materialFields[] = {
    { "name", NULL, 's' }, { "shininess", NULL, 'f' }, { "transparency", NULL, 'f' }, { "lightingModelName", NULL, 's' }, { "litPerPixel", NULL, 'b' },
    { "doubleSided", NULL, 'b' }, { "cullMode", NULL, 'i' }, { "transparencyMode", NULL, 'i' }, { "locksAmbientWithDiffuse", NULL, 'b' },
    { "writesToDepthBuffer", NULL, 'b' }, { "colorBufferWriteMask", NULL, 'i' }, { "readsFromDepthBuffer", NULL, 'b' }, { "fresnelExponent", NULL, 'f' },
    { "blendMode", NULL, 'i' },
};
+ (instancetype)material { return [self new]; }
- (instancetype)init
{
    if ((self = [super init])) {
        _properties = [NSMutableDictionary new];
        _shininess = _transparency = 1;
        _lightingModelName = SCNLightingModelBlinn;
        _litPerPixel = _locksAmbientWithDiffuse = _writesToDepthBuffer = _readsFromDepthBuffer = YES;
        _colorBufferWriteMask = SCNColorMaskAll;
    }
    return self;
}

/* The properties are made when they're first asked for. */
static NSDictionary<NSString *, NSNumber *> *Types(void)
{
    static NSDictionary *types;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        types = @{ @"diffuse": @(FSCNDiffuse), @"ambient": @(FSCNAmbient), @"specular": @(FSCNSpecular), @"emission": @(FSCNEmission), @"transparent": @(FSCNTransparent),
                   @"reflective": @(FSCNReflective), @"multiply": @(FSCNMultiply), @"normal": @(FSCNNormal), @"displacement": @(FSCNDisplacement),
                   @"ambientOcclusion": @(FSCNAmbientOcclusion), @"selfIllumination": @(FSCNSelfIllumination), @"metalness": @(FSCNMetalness), @"roughness": @(FSCNRoughness),
                   @"clearCoat": @(FSCNClearCoat), @"clearCoatRoughness": @(FSCNClearCoatRoughness), @"clearCoatNormal": @(FSCNClearCoatNormal) };
    });
    return types;
}
- (SCNMaterialProperty *)_finchProperty:(NSString *)name
{
    @synchronized (_properties) {
        SCNMaterialProperty *p = _properties[name];
        if (!p) p = _properties[name] = [[SCNMaterialProperty alloc] initFinchFor:self type:Types()[name].integerValue];
        return p;
    }
}
#define PROPERTY(property) - (SCNMaterialProperty *)property { return [self _finchProperty:@#property]; }
PROPERTY(diffuse)
PROPERTY(ambient)
PROPERTY(specular)
PROPERTY(emission)
PROPERTY(transparent)
PROPERTY(reflective)
PROPERTY(multiply)
PROPERTY(normal)
PROPERTY(displacement)
PROPERTY(ambientOcclusion)
PROPERTY(selfIllumination)
PROPERTY(metalness)
PROPERTY(roughness)
PROPERTY(clearCoat)
PROPERTY(clearCoatRoughness)
PROPERTY(clearCoatNormal)
FSCN_SHADABLE

/* Any other key is a value for the app's shaders. */
- (id)valueForUndefinedKey:(NSString *)key { return _attributes[key]; }
- (void)setValue:(id)value forUndefinedKey:(NSString *)key
{
    FSCNWillChange(self, key);
    if (!_attributes) _attributes = [NSMutableDictionary new];
    _attributes[key] = value;
}

- (id)copyWithZone:(NSZone *)zone
{
    SCNMaterial *m = [[self.class alloc] init];
    FSCNCopyFields(self, m, materialFields, COUNT(materialFields));
    m->_fillMode = _fillMode;
    @synchronized (_properties) {
        for (NSString *name in _properties) m->_properties[name] = [_properties[name] _finchCopyFor:m];
    }
    m->_shadable = [_shadable _finchCopyFor:m];
    m->_attributes = [_attributes mutableCopy];
    return m;
}
- (id)_finchShownCopy { return [self copy]; }
- (void)_finchCollect:(FSCNFrameUpdate *)update paused:(BOOL)paused
{
    @synchronized (_properties) {
        for (NSString *name in _properties) [update collect:_properties[name] paused:paused];
    }
    for (NSString *name in _attributes) if ([_attributes[name] isKindOfClass:SCNMaterialProperty.class]) [update collect:_attributes[name] paused:paused];
}
- (void)_finchCompose
{
    @synchronized (_properties) {
        for (NSString *name in _properties) {
            SCNMaterialProperty *p = FSCNPresented(_properties[name]);
            if (p == _properties[name]) continue;
            if (!_animations->shown) _animations->shown = [self copy];
            ((SCNMaterial *)_animations->shown)->_properties[name] = p;
        }
    }
    for (NSString *name in _attributes) {
        if (![_attributes[name] isKindOfClass:SCNMaterialProperty.class]) continue;
        id p = FSCNPresented(_attributes[name]);
        if (p == _attributes[name]) continue;
        if (!_animations->shown) _animations->shown = [self copy];
        ((SCNMaterial *)_animations->shown)->_attributes[name] = p;
    }
}
- (NSString *)description
{
    NSMutableString *text = [NSMutableString stringWithFormat:@"<%@: %p", self.class, self], *lines = [NSMutableString new];
    if (_name) [text appendFormat:@" '%@'", _name];
    @synchronized (_properties) {
        for (NSString *name in @[ @"ambient", @"diffuse", @"specular", @"emission", @"transparent", @"reflective", @"multiply", @"normal", @"ambientOcclusion",
                                  @"selfIllumination", @"metalness", @"roughness", @"displacement", @"clearCoat", @"clearCoatRoughness", @"clearCoatNormal" ])
            if (_properties[name]._finchIsSet) [lines appendFormat:@"  %@=%@\n", name, _properties[name]];
    }
    if (lines.length) [text appendFormat:@"\n%@", lines];
    [text appendString:@">"];
    return text;
}
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    FSCNEncodeAnimations(c, self, nil);
    FSCNEncodeFields(c, self, materialFields, COUNT(materialFields));
    [c encodeInteger:_fillMode == SCNFillModeLines ? 1 : 2 forKey:@"fillMode"];
    [c encodeDouble:1 forKey:@"indexOfRefraction"];
    [c encodeDouble:0 forKey:@"selfIlluminationOcclusion"];
    [c encodeBool:NO forKey:@"avoidsOverLighting"];
    @synchronized (_properties) {
        for (NSString *name in _properties) [c encodeObject:_properties[name] forKey:name];
    }
    if (_shadable) [c encodeObject:_shadable forKey:@"shadableHelper"];
    if (_attributes.count) [c encodeObject:_attributes forKey:@"valuesForUndefinedKeys"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [self init])) return nil;
    FSCNDecodeFields(c, self, materialFields, COUNT(materialFields));
    _fillMode = [c decodeIntegerForKey:@"fillMode"] == 1 ? SCNFillModeLines : SCNFillModeFill;
    for (NSString *name in Types()) {
        SCNMaterialProperty *p = FSCNTake(c, SCNMaterialProperty.class, name);
        if (p) _properties[name] = p;
    }
    _shadable = FSCNTake(c, SCNShadableHelper.class, @"shadableHelper");
    NSDictionary *attributes = FSCNTakeAny(c, FSCNAttributeClasses(), @"valuesForUndefinedKeys");
    if ([attributes isKindOfClass:NSDictionary.class]) _attributes = [attributes mutableCopy];
    FSCNDecodeAnimations(c, self, nil);
    return self;
}
@end
