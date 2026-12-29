/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: a scene as a COLLADA 1.4.1 file (docs/design/SCENEKIT.md). What COLLADA has no words for is in <extra>, under the
 * names that macOS uses. Animations are written as what they do to the nodes' places, frame by frame where that isn't straight.
 */
#import "SCN_Finch.h"
#include <xlocale.h>

enum { framesPerSecond = 30, mostFrames = 1 << 14, mostWeights = 32 };

static NSString *Escaped(NSString *s)
{
    NSMutableString *m = [NSMutableString new];
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '&') [m appendString:@"&amp;"];
        else if (c == '<') [m appendString:@"&lt;"];
        else if (c == '>') [m appendString:@"&gt;"];
        else if (c == '"') [m appendString:@"&quot;"];
        else if (c >= ' ' && c < 0xfffe) [m appendFormat:@"%C", c];
    }
    return m;
}
/* The shortest text that gives the same float again; 0 for what isn't a number. */
static NSString *Number(double value)
{
    char text[32];
    float f = isfinite(value) ? (float)value : 0;
    for (int digits = 6; digits <= 9; digits++) {
        snprintf_l(text, sizeof text, NULL, "%.*g", digits, f);
        if (strtof_l(text, NULL, NULL) == f) break;
    }
    return @(text);
}
/* Letters, digits, - and _ stay (and other alphabets'); the rest would break a name, a reference or a key path. */
static NSString *Named(NSString *name)
{
    NSMutableString *m = [NSMutableString new];
    [name enumerateSubstringsInRange:NSMakeRange(0, name.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *one, NSRange r, NSRange all, BOOL *stop) {
        BOOL plain = one.length && ([NSCharacterSet.alphanumericCharacterSet characterIsMember:[one characterAtIndex:0]] || [one isEqualToString:@"-"] || [one isEqualToString:@"_"] || [one isEqualToString:@"."]);
        [m appendString:plain ? one : @"_"];
    }];
    return m;
}

@interface FSCNColladaOut : NSObject @end
@implementation FSCNColladaOut {
    NSMutableString *_text;
    NSMutableArray<NSString *> *_open;
    SCNScene *_scene;
    NSURL *_place;                  /* where the file will be read */
    NSURL *_written;
    id<SCNSceneExportDelegate> _delegate;
    NSMutableSet<NSString *> *_taken;
    NSUInteger _number, _pictures;
    NSArray<SCNNode *> *_top;
    NSMutableArray<SCNNode *> *_nodes;
    NSMapTable<id, NSString *> *_ids;       /* objects' identifiers, by the objects themselves */
    NSMapTable<SCNNode *, NSString *> *_bones, *_moving;
    NSMapTable<SCNNode *, NSString *> *_controllers;
}

#pragma mark Elements

- (void)line:(NSString *)s { for (NSUInteger i = 0; i < _open.count; i++) [_text appendString:@" "]; [_text appendString:s]; [_text appendString:@"\n"]; }
- (void)open:(NSString *)element { [self line:[NSString stringWithFormat:@"<%@>", element]]; [_open addObject:[element componentsSeparatedByString:@" "][0]]; }
- (void)close { NSString *e = _open.lastObject; [_open removeLastObject]; [self line:[NSString stringWithFormat:@"</%@>", e]]; }
- (void)put:(NSString *)element text:(NSString *)text { [self line:[NSString stringWithFormat:@"<%@>%@</%@>", element, Escaped(text), [element componentsSeparatedByString:@" "][0]]]; }
- (void)put:(NSString *)element number:(double)n { [self put:element text:Number(n)]; }
- (void)in:(NSString *)element do:(void (NS_NOESCAPE ^)(void))inside { [self open:element]; inside(); [self close]; }
- (void)extra:(void (NS_NOESCAPE ^)(void))inside { [self in:@"extra" do:^{ [self in:@"technique profile=\"SceneKit\"" do:inside]; }]; }
/* An identifier that nothing else has: the name it wants, or a number. */
- (NSString *)identifier:(NSString *)wanted else:(NSString *)kind
{
    NSString *s = Named(wanted);
    unichar first = s.length ? [s characterAtIndex:0] : 0;
    if (!s.length || first == '-' || first == '.' || [NSCharacterSet.decimalDigitCharacterSet characterIsMember:first] || [_taken containsObject:s])
        do s = [NSString stringWithFormat:@"%@%lu", kind, (unsigned long)++_number]; while ([_taken containsObject:s]);
    [_taken addObject:s];
    return s;
}
- (NSString *)identifier:(NSString *)id named:(NSString *)name { return name.length ? [NSString stringWithFormat:@"id=\"%@\" name=\"%@\"", id, Named(name)] : [NSString stringWithFormat:@"id=\"%@\"", id]; }

/* A <source> of numbers. */
- (NSString *)source:(NSData *)floats each:(NSUInteger)each params:(NSArray<NSString *> *)params type:(NSString *)type
{
    NSString *name = [self identifier:nil else:@"source"];
    const float *f = floats.bytes;
    NSUInteger n = floats.length / 4;
    NSMutableString *all = [NSMutableString new];
    for (NSUInteger i = 0; i < n; i++) {
        if (i) [all appendString:@" "];
        [all appendString:Number(f[i])];
    }
    [self source:name array:@"float_array" count:n text:all each:each params:params type:type];
    return name;
}
- (void)source:(NSString *)name array:(NSString *)array count:(NSUInteger)count text:(NSString *)text each:(NSUInteger)each params:(NSArray<NSString *> *)params type:(NSString *)type
{
    [self in:[NSString stringWithFormat:@"source id=\"%@\"", name] do:^{
        [self put:[NSString stringWithFormat:@"%@ id=\"%@-array\" count=\"%lu\"", array, name, (unsigned long)count] text:text];
        [self in:@"technique_common" do:^{
            [self in:[NSString stringWithFormat:@"accessor source=\"#%@-array\" count=\"%lu\" stride=\"%lu\"", name, (unsigned long)(count / each), (unsigned long)each] do:^{
                for (NSString *p in params) [self line:[NSString stringWithFormat:@"<param name=\"%@\" type=\"%@\"/>", p, type]];
            }];
        }];
    }];
}
- (void)input:(NSString *)semantic source:(NSString *)source rest:(NSString *)rest { [self line:[NSString stringWithFormat:@"<input semantic=\"%@\" source=\"#%@\"%@/>", semantic, source, rest ?: @""]]; }
static void AddRows(NSMutableData *to, simd_float4x4 m)
{
    for (int row = 0; row < 4; row++) for (int column = 0; column < 4; column++) { float f = m.columns[column][row]; [to appendBytes:&f length:4]; }
}
static NSString *Rows(simd_float4x4 m)
{
    NSMutableArray *all = [NSMutableArray new];
    for (int row = 0; row < 4; row++) for (int column = 0; column < 4; column++) [all addObject:Number(m.columns[column][row])];
    return [all componentsJoinedByString:@" "];
}

#pragma mark Animations

/* What a node's animation does to the nodes from it down: matrices for the times at which they can't be had by going straight. */
- (void)animation:(CAAnimation *)animation of:(SCNNode *)node key:(NSString *)key
{
    SCNNode *twin = [node clone];
    NSMutableArray<SCNNode *> *from = [NSMutableArray new], *moved = [NSMutableArray new];
    [node enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) { [from addObject:n]; }];
    [twin enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) {
        [moved addObject:n];
        n.constraints = nil;
        n.paused = NO;
        [n removeAllAnimations];
        [n removeAllActions];
    }];
    if (from.count != moved.count) return;
    CAAnimation *one = [animation copy];
    one.beginTime = 0;
    one.speed = 1;
    one.fadeInDuration = one.fadeOutDuration = 0;
    one.fillMode = kCAFillModeBoth;
    one.removedOnCompletion = NO;
    double length = (one.duration > 0 ? one.duration : .25) * (one.autoreverses ? 2 : 1);
    if (!isfinite(length)) return;
    NSUInteger frames = (NSUInteger)MIN(ceil(length * framesPerSecond - 1e-4), (double)mostFrames);
    one.repeatCount = 1;
    [twin addAnimation:one forKey:@"animation"];
    NSMutableData *all = [NSMutableData dataWithLength:(frames + 1) * moved.count * sizeof(simd_float4x4)], *times = [NSMutableData dataWithLength:(frames + 1) * 4];
    simd_float4x4 *m = all.mutableBytes;
    float *t = times.mutableBytes;
    for (NSUInteger i = 0; i <= frames; i++) {
        double now = frames ? MIN((double)i / framesPerSecond, length) : 0;
        if (i == frames) now = length;
        t[i] = (float)now;
        FSCNLock();
        int quiet = FSCNQuiet(FSCNDepth());
        FSCNCommitNow();
        FSCNFrameUpdate *update = [FSCNFrameUpdate new];
        update->time = 1 + now;
        [update collect:(id)twin paused:NO];
        [update run];
        FSCNQuiet(quiet);
        for (NSUInteger k = 0; k < moved.count; k++) m[i * moved.count + k] = [moved[k].presentationNode _finchLocal];
        FSCNUnlock();
    }
    NSUInteger count = moved.count;
    BOOL opened = NO;
    NSMutableArray<NSString *> *channels = [NSMutableArray new];
    for (NSUInteger k = 0; k < count; k++) {
        BOOL still = YES;
        for (NSUInteger i = 0; i <= frames && still; i++) still = simd_almost_equal_elements(m[i * count + k], [from[k] _finchLocal], 1e-6f);
        if (still) continue;
        /* a frame that is where the straight way from the last one kept to a later one goes by isn't needed */
        NSMutableIndexSet *kept = [NSMutableIndexSet indexSetWithIndex:0];
        for (NSUInteger last = 0, next = 1; next <= frames; next++) {
            BOOL straight = next < frames && next - last < 600;
            for (NSUInteger i = last + 1; i <= next && straight; i++) {
                float x = (t[i] - t[last]) / (t[next + 1] - t[last]);
                simd_float4x4 a = m[last * count + k], b = m[(next + 1) * count + k];
                straight = simd_almost_equal_elements(simd_add(simd_mul(1 - x, a), simd_mul(x, b)), m[i * count + k], 1e-5f * MAX(1, simd_length(b.columns[3].xyz)));
            }
            if (!straight) [kept addIndex:last = next];
        }
        if (!opened) [self open:[NSString stringWithFormat:@"animation id=\"%@\"", [self identifier:key else:@"animation"]]];
        opened = YES;
        NSMutableData *at = [NSMutableData new], *values = [NSMutableData new];
        [kept enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { [at appendBytes:t + i length:4]; AddRows(values, m[i * count + k]); }];
        NSString *input = [self source:at each:1 params:@[ @"TIME" ] type:@"float"], *output = [self source:values each:16 params:@[ @"TRANSFORM" ] type:@"float4x4"], *way = [self identifier:nil else:@"source"], *sampler = [self identifier:nil else:@"sampler"];
        NSMutableArray *linear = [NSMutableArray new];
        for (NSUInteger i = 0; i < kept.count; i++) [linear addObject:@"LINEAR"];
        [self source:way array:@"Name_array" count:kept.count text:[linear componentsJoinedByString:@" "] each:1 params:@[ @"INTERPOLATION" ] type:@"name"];
        [self in:[NSString stringWithFormat:@"sampler id=\"%@\"", sampler] do:^{
            [self input:@"INPUT" source:input rest:nil];
            [self input:@"OUTPUT" source:output rest:nil];
            [self input:@"INTERPOLATION" source:way rest:nil];
        }];
        [channels addObject:[NSString stringWithFormat:@"<channel source=\"#%@\" target=\"%@/transform\"/>", sampler, [_ids objectForKey:from[k]]]];
        [_moving setObject:@"transform" forKey:from[k]];
    }
    for (NSString *c in channels) [self line:c];
    if (opened) [self close];
}
- (void)animations
{
    BOOL any = NO;
    for (SCNNode *n in _nodes) any |= n.animationKeys.count > 0;
    if (!any) return;
    NSUInteger start = _text.length;
    [self open:@"library_animations"];
    NSUInteger inside = _text.length;
    for (SCNNode *n in _nodes) for (NSString *key in n.animationKeys) @autoreleasepool { [self animation:[n animationForKey:key] of:n key:key]; }
    if (_text.length > inside) return [self close];
    [_open removeLastObject];
    [_text deleteCharactersInRange:NSMakeRange(start, _text.length - start)];
}

#pragma mark Cameras and lights

static NSString *Color(id color)
{
    simd_float4 c = FSCNColorSRGB(color);
    return [NSString stringWithFormat:@"%@ %@ %@", Number(c.x), Number(c.y), Number(c.z)];
}
/* The objects of a kind that the nodes have, each once, with an identifier. */
- (NSArray *)each:(NSString *)property kind:(NSString *)kind
{
    NSMutableArray *all = [NSMutableArray new];
    for (SCNNode *n in _nodes) {
        id one = [n valueForKey:property];
        if (!one || [_ids objectForKey:one]) continue;
        [_ids setObject:[self identifier:[one name] else:kind] forKey:one];
        [all addObject:one];
    }
    return all;
}
- (void)cameras
{
    NSArray<SCNCamera *> *all = [self each:@"camera" kind:@"camera"];
    if (!all.count) return;
    [self in:@"library_cameras" do:^{
        for (SCNCamera *c in all)
            [self in:[@"camera " stringByAppendingString:[self identifier:[_ids objectForKey:c] named:c.name]] do:^{ [self in:@"optics" do:^{ [self in:@"technique_common" do:^{
                [self in:c.usesOrthographicProjection ? @"orthographic" : @"perspective" do:^{
                    if (c.usesOrthographicProjection) [self put:@"xmag" number:c.orthographicScale];
                    else [self put:c.projectionDirection == SCNCameraProjectionDirectionHorizontal ? @"xfov" : @"yfov" number:c.fieldOfView];
                    [self put:@"znear" number:c.zNear];
                    [self put:@"zfar" number:c.zFar];
                }];
            }]; }]; }];
    }];
}
- (void)lights
{
    NSArray<SCNLight *> *all = [self each:@"light" kind:@"light"];
    if (!all.count) return;
    [self in:@"library_lights" do:^{
        for (SCNLight *l in all) {
            BOOL spot = [l.type isEqualToString:SCNLightTypeSpot], directional = [l.type isEqualToString:SCNLightTypeDirectional], around = [l.type isEqualToString:SCNLightTypeAmbient] || [l.type isEqualToString:SCNLightTypeProbe];
            [self in:[@"light " stringByAppendingString:[self identifier:[_ids objectForKey:l] named:l.name]] do:^{
                [self in:@"technique_common" do:^{ [self in:spot ? @"spot" : directional ? @"directional" : around ? @"ambient" : @"point" do:^{
                    [self put:@"color" text:Color(l.color)];
                    if (directional || around) return;
                    [self put:@"constant_attenuation" number:0];
                    [self put:@"linear_attenuation" number:0];
                    [self put:@"quadratic_attenuation" number:1];
                    if (!spot) return;
                    [self put:@"falloff_angle" number:l.spotOuterAngle];
                    [self put:@"falloff_exponent" number:1];
                }]; }];
                [self extra:^{
                    [self put:@"attenuationStart" number:l.attenuationStartDistance];
                    [self put:@"attenuationEnd" number:l.attenuationEndDistance];
                    [self put:@"attenuationFalloffExponent" number:l.attenuationFalloffExponent];
                    [self put:@"intensity" number:l.intensity];
                    if (spot || directional) [self in:@"shadow" do:^{
                        simd_float4 c = FSCNColorSRGB(l.shadowColor);
                        [self put:@"enable" number:l.castsShadow];
                        [self put:@"color" text:[NSString stringWithFormat:@"%@ %@", Color(l.shadowColor), Number(c.w)]];
                        [self put:@"shadowRadius" number:l.shadowRadius];
                        [self put:@"zNear" number:l.zNear];
                        [self put:@"zFar" number:l.zFar];
                        [self put:@"orthographicScale" number:l.orthographicScale];
                    }];
                    if (spot) [self in:@"spotParameters" do:^{
                        [self put:@"outerAngle" number:l.spotOuterAngle];
                        [self put:@"falloffExponent" number:1];
                        [self put:@"innerAngle" number:l.spotInnerAngle];
                    }];
                }];
            }];
        }
    }];
}

#pragma mark Materials

static NSString *Relative(NSURL *url, NSURL *document)
{
    NSArray<NSString *> *to = url.URLByStandardizingPath.pathComponents, *from = document.URLByStandardizingPath.URLByDeletingLastPathComponent.pathComponents;
    NSUInteger same = 0;
    while (same < from.count && same + 1 < to.count && [from[same] isEqualToString:to[same]]) same++;
    NSMutableArray *way = [NSMutableArray new];
    for (NSUInteger i = same; i < from.count; i++) [way addObject:@".."];
    [way addObjectsFromArray:[to subarrayWithRange:NSMakeRange(same, to.count - same)]];
    return [way componentsJoinedByString:@"/"];
}
/* What the file says of a picture: a name relative to it, of the file it's in, of the one that the delegate made, or of a new one. */
- (NSString *)picture:(id)contents
{
    NSURL *url = [contents isKindOfClass:NSURL.class] ? contents : [contents isKindOfClass:NSString.class] ? [NSURL fileURLWithPath:contents] : nil;
    NSImage *image = [contents isKindOfClass:NSImage.class] ? contents : nil;
    NSString *said = nil;
    if (url) {
        if (!url.isFileURL) said = url.absoluteString;
        else if (![NSFileManager.defaultManager fileExistsAtPath:url.path]) said = url.path;
    } else if (!image) {
        if (!contents || CFGetTypeID((__bridge CFTypeRef)contents) != CGImageGetTypeID()) return nil;
        image = [[NSImage alloc] initWithCGImage:(__bridge CGImageRef)contents size:NSZeroSize];
    }
    if (!said) {
        if ([_delegate respondsToSelector:@selector(writeImage:withSceneDocumentURL:originalImageURL:)]) {
            NSImage *shown = image ?: [[NSImage alloc] initWithContentsOfURL:url];
            NSURL *made = shown ? [_delegate writeImage:shown withSceneDocumentURL:_written originalImageURL:url] : nil;
            if (made) url = made;
        }
        if (!url) {
            CGImageRef pixels = [image CGImageForProposedRect:NULL context:nil hints:nil];
            NSData *png = pixels ? [[[NSBitmapImageRep alloc] initWithCGImage:pixels] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] : nil;
            NSString *base = _place.lastPathComponent.stringByDeletingPathExtension, *folder = [base stringByAppendingString:@"_textures"], *name = [NSString stringWithFormat:@"%@_texture%lu.png", base, (unsigned long)++_pictures];
            NSURL *where = [[_written URLByDeletingLastPathComponent] URLByAppendingPathComponent:folder isDirectory:YES];
            if (!png || ![NSFileManager.defaultManager createDirectoryAtURL:where withIntermediateDirectories:YES attributes:nil error:NULL] || ![png writeToURL:[where URLByAppendingPathComponent:name] atomically:YES]) return nil;
            said = [NSString stringWithFormat:@"%@/%@", folder, name];
        } else said = Relative(url, _place);
    }
    return url && !url.isFileURL ? said : [said stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
}
static NSString *WrapName(SCNWrapMode m) { return m == SCNWrapModeRepeat ? @"WRAP" : m == SCNWrapModeMirror ? @"MIRROR" : m == SCNWrapModeClampToBorder ? @"BORDER" : @"CLAMP"; }
static NSString *FilterName(SCNFilterMode m) { return m == SCNFilterModeNearest ? @"NEAREST" : m == SCNFilterModeNone ? @"NONE" : @"LINEAR"; }
static NSDictionary<NSString *, SCNMaterialProperty *> *PropertiesOf(SCNMaterial *m)
{
    return @{ @"emission": m.emission, @"ambient": m.ambient, @"diffuse": m.diffuse, @"specular": m.specular, @"reflective": m.reflective, @"transparent": m.transparent, @"multiply": m.multiply, @"bump": m.normal };
}
static BOOL IsColor(id c) { return [c isKindOfClass:NSColor.class] || (c && CFGetTypeID((__bridge CFTypeRef)c) == CGColorGetTypeID()); }
- (void)property:(NSString *)name of:(SCNMaterial *)m sampler:(NSString *)sampler
{
    SCNMaterialProperty *p = PropertiesOf(m)[name];
    id contents = p.contents;
    BOOL transparent = [name isEqualToString:@"transparent"];
    NSString *element = transparent && m.transparencyMode == SCNTransparencyModeRGBZero ? @"transparent opaque=\"RGB_ZERO\"" : name;
    if (sampler) return [self in:element do:^{ [self line:[NSString stringWithFormat:@"<texture texture=\"%@\" texcoord=\"CHANNEL%ld\"/>", sampler, (long)p.mappingChannel]]; }];
    if ([contents isKindOfClass:NSNumber.class]) contents = [NSColor colorWithWhite:[contents doubleValue] alpha:1];
    if (!IsColor(contents)) return;
    static SCNMaterial *plain;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ plain = [SCNMaterial material]; });
    simd_float4 c = FSCNColorSRGB(contents);
    BOOL needed = [m.lightingModelName isEqualToString:SCNLightingModelConstant] && [name isEqualToString:@"diffuse"];
    if (!needed && simd_distance(c, FSCNColorSRGB(PropertiesOf(plain)[name].contents)) < 1e-4f) return;       /* as it is anyway */
    if (transparent) for (int i = 0; i < 3; i++) c[i] = c[i] <= .04045f ? c[i] / 12.92f : powf((c[i] + .055f) / 1.055f, 2.4f);
    [self in:element do:^{ [self put:@"color" text:[NSString stringWithFormat:@"%@ %@ %@ %@", Number(c.x), Number(c.y), Number(c.z), Number(c.w)]]; }];
}
- (void)effect:(SCNMaterial *)m samplers:(NSDictionary<NSString *, NSString *> *)images
{
    NSString *model = [m.lightingModelName isEqualToString:SCNLightingModelBlinn] ? @"blinn" : [m.lightingModelName isEqualToString:SCNLightingModelLambert] ? @"lambert" : [m.lightingModelName isEqualToString:SCNLightingModelConstant] ? @"constant" : @"phong";
    BOOL shines = [@[ SCNLightingModelBlinn, SCNLightingModelPhong ] containsObject:m.lightingModelName];
    NSMutableDictionary<NSString *, NSString *> *samplers = [NSMutableDictionary new];
    NSArray *order = @[ @"emission", @"ambient", @"diffuse", @"specular", @"reflective", @"transparent", @"multiply", @"bump" ];
    [self in:[NSString stringWithFormat:@"effect id=\"effect_%@\"", [_ids objectForKey:m]] do:^{
        [self in:@"profile_COMMON" do:^{
            for (NSString *name in order) {
                if (!images[name]) continue;
                SCNMaterialProperty *p = PropertiesOf(m)[name];
                NSString *sampler = samplers[name] = [name stringByAppendingString:@"_sampler"], *surface = [name stringByAppendingString:@"_surface"];
                [self in:[NSString stringWithFormat:@"newparam sid=\"%@\"", surface] do:^{ [self in:@"surface type=\"2D\"" do:^{ [self put:@"init_from" text:images[name]]; }]; }];
                [self in:[NSString stringWithFormat:@"newparam sid=\"%@\"", sampler] do:^{ [self in:@"sampler2D" do:^{
                    [self put:@"source" text:surface];
                    [self put:@"wrap_s" text:WrapName(p.wrapS)];
                    [self put:@"wrap_t" text:WrapName(p.wrapT)];
                    [self put:@"minfilter" text:FilterName(p.minificationFilter)];
                    [self put:@"magfilter" text:FilterName(p.magnificationFilter)];
                    [self put:@"mipfilter" text:FilterName(p.mipFilter)];
                }]; }];
            }
            [self in:@"technique sid=\"common\"" do:^{
                [self in:model do:^{
                    for (NSString *name in @[ @"emission", @"ambient", @"diffuse", @"specular" ]) [self property:name of:m sampler:samplers[name]];
                    if (shines) [self in:@"shininess" do:^{ [self put:@"float" number:[model isEqualToString:@"blinn"] && m.shininess <= 1 ? .64893 * exp(-3.3611 * m.shininess) : m.shininess * 100]; }];
                    for (NSString *name in @[ @"reflective", @"transparent" ]) [self property:name of:m sampler:samplers[name]];
                    [self in:@"transparency" do:^{ [self put:@"float" number:m.transparency]; }];
                }];
                [self extra:^{ for (NSString *name in @[ @"multiply", @"bump" ]) if (samplers[name] || [name isEqualToString:@"multiply"]) [self property:name of:m sampler:samplers[name]]; }];
            }];
        }];
        [self extra:^{
            [self put:@"double_sided" number:m.doubleSided];
            [self put:@"litPerPixel" number:m.litPerPixel];
            [self put:@"ambient_diffuse_lock" number:m.locksAmbientWithDiffuse];
            if (m.fresnelExponent != 0) [self in:@"fresnelExponent" do:^{ [self put:@"float" number:m.fresnelExponent]; }];
            NSDictionary<NSString *, SCNMaterialProperty *> *all = PropertiesOf(m);
            NSMutableArray *strong = [NSMutableArray new];
            for (NSString *name in order) if (all[name].intensity != 1) [strong addObject:name];
            if (strong.count) [self in:@"intensities" do:^{ for (NSString *name in strong) [self in:name do:^{ [self put:@"float" number:all[name].intensity]; }]; }];
        }];
    }];
}
- (void)materials
{
    NSMutableArray<SCNMaterial *> *all = [NSMutableArray new];
    for (SCNNode *n in _nodes)
        for (SCNMaterial *m in n.geometry.materials) {
            if ([_ids objectForKey:m]) continue;
            [_ids setObject:[self identifier:m.name else:@"material"] forKey:m];
            [all addObject:m];
        }
    if (!all.count) return;
    NSMutableArray<NSDictionary *> *images = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSString *> *files = [NSMutableDictionary new];
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (SCNMaterial *m in all) {
        NSMutableDictionary *own = [NSMutableDictionary new];
        NSDictionary<NSString *, SCNMaterialProperty *> *properties = PropertiesOf(m);
        for (NSString *name in properties) {
            id contents = properties[name].contents;
            NSString *path = IsColor(contents) || [contents isKindOfClass:NSNumber.class] ? nil : [self picture:contents];
            if (!path) continue;
            if (!files[path]) {
                files[path] = [self identifier:nil else:@"image"];
                [paths addObject:path];
            }
            own[name] = files[path];
        }
        [images addObject:own];
    }
    if (paths.count) [self in:@"library_images" do:^{ for (NSString *path in paths) [self in:[NSString stringWithFormat:@"image id=\"%@\"", files[path]] do:^{ [self put:@"init_from" text:path]; }]; }];
    [self in:@"library_materials" do:^{
        for (SCNMaterial *m in all) [self in:[@"material " stringByAppendingString:[self identifier:[_ids objectForKey:m] named:m.name]] do:^{ [self line:[NSString stringWithFormat:@"<instance_effect url=\"#effect_%@\"/>", [_ids objectForKey:m]]]; }];
    }];
    [self in:@"library_effects" do:^{ for (NSUInteger i = 0; i < all.count; i++) [self effect:all[i] samplers:images[i]]; }];
}

#pragma mark Geometry

/* An element's corners: how many each of its primitives has, and where they are among the indices. */
static BOOL Corners(SCNGeometryElement *e, NSMutableArray<NSNumber *> *sizes, NSInteger *first, NSInteger *total)
{
    NSInteger n = e.primitiveCount;
    *first = 0;
    if (n < 1 || n > INT_MAX) return NO;
    switch (e.primitiveType) {
    case SCNGeometryPrimitiveTypeTriangles: *total = n * 3; return YES;
    case SCNGeometryPrimitiveTypeTriangleStrip: *total = n + 2; return YES;
    case SCNGeometryPrimitiveTypeLine: *total = n * 2; return YES;
    case SCNGeometryPrimitiveTypePolygon:
        *first = n;
        *total = 0;
        for (NSInteger i = 0; i < n; i++) {
            int64_t size = FSCNElementIndex(e, i);
            if (size < 0 || e.data.length == 0) return NO;
            [sizes addObject:@(size)];
            *total += size;
        }
        return YES;
    default: return NO;     /* COLLADA has no points */
    }
}
- (NSString *)symbol:(NSUInteger)element of:(SCNGeometry *)g { return [NSString stringWithFormat:@"%@-element%lu", [_ids objectForKey:g], (unsigned long)element]; }
- (void)geometry:(SCNGeometry *)g
{
    NSArray *semantics = @[ SCNGeometrySourceSemanticVertex, SCNGeometrySourceSemanticNormal, SCNGeometrySourceSemanticColor, SCNGeometrySourceSemanticTexcoord ], *words = @[ @"VERTEX", @"NORMAL", @"COLOR", @"TEXCOORD" ];
    NSArray *params = @[ @[ @"X", @"Y", @"Z" ], @[ @"X", @"Y", @"Z" ], @[ @"R", @"G", @"B", @"A" ], @[ @"S", @"T" ] ];
    NSArray<SCNGeometrySource *> *sources = g.geometrySources;
    NSArray<NSNumber *> *channels = g.geometrySourceChannels;
    [self in:[@"geometry " stringByAppendingString:[self identifier:[_ids objectForKey:g] named:g.name]] do:^{ [self in:@"mesh" do:^{
        NSMutableArray<NSArray *> *inputs = [NSMutableArray new];       /* semantic, source, set, channel, count */
        NSString *vertices = nil;
        NSUInteger set = 0;
        for (NSUInteger i = 0; i < sources.count; i++) {
            SCNGeometrySource *s = sources[i];
            NSUInteger kind = [semantics indexOfObject:s.semantic];
            if (kind == NSNotFound || (kind == 0 && vertices)) continue;
            NSUInteger width = [params[kind] count];
            NSMutableData *d = [NSMutableData new];
            simd_float4 v;
            for (NSInteger k = 0; k < s.vectorCount && FSCNSourceVector(s, k, &v); k++) {
                if (kind == 2 && !s.floatComponents) v.xyz /= s.bytesPerComponent == 1 ? 255 : s.bytesPerComponent == 2 ? 65535 : 4294967295.f;
                if (kind == 3) v.y = 1 - v.y;
                [d appendBytes:&v length:width * 4];
            }
            if (!d.length) continue;
            NSString *name = [self source:d each:width params:params[kind] type:@"float"];
            NSUInteger channel = i < channels.count ? (NSUInteger)MAX(channels[i].integerValue, 0) : 0;
            if (kind == 0) name = [vertices = name stringByAppendingString:@"-vertices"];
            [inputs addObject:@[ words[kind], name, kind == 3 ? [NSString stringWithFormat:@" set=\"%lu\"", (unsigned long)set++] : @"", @(channel), @(d.length / 4 / width) ]];
        }
        if (!vertices) return;
        [self in:[NSString stringWithFormat:@"vertices id=\"%@-vertices\"", vertices] do:^{ [self input:@"POSITION" source:vertices rest:nil]; }];
        [g.geometryElements enumerateObjectsUsingBlock:^(SCNGeometryElement *e, NSUInteger at, BOOL *stop) {
            NSMutableArray<NSNumber *> *sizes = [NSMutableArray new];
            NSInteger first, total, wide = MAX(e.indicesChannelCount, 1);
            if (wide > 64 || !Corners(e, sizes, &first, &total) || total < 1 || total > INT_MAX / wide) return;
            NSUInteger limits[64];
            for (NSInteger c = 0; c < wide; c++) limits[c] = NSUIntegerMax;
            for (NSArray *i in inputs) if ([i[3] integerValue] < wide) limits[[i[3] integerValue]] = MIN(limits[[i[3] integerValue]], [i[4] unsignedIntegerValue]);
            NSMutableString *p = [NSMutableString new];
            for (NSInteger k = 0; k < total; k++)
                for (NSInteger c = 0; c < wide; c++) {
                    int64_t index = FSCNElementIndex(e, first + (e.interleavedIndicesChannels ? k * wide + c : c * total + k));
                    if (index < 0) return;      /* its data ends too soon */
                    if ((uint64_t)index >= limits[c]) {
                        if (limits[c] != NSUIntegerMax) return;
                        index = 0;
                    }
                    [p appendFormat:k || c ? @" %lld" : @"%lld", index];
                }
            NSString *kind = @[ @"triangles", @"tristrips", @"lines", @"", @"polylist" ][(NSUInteger)e.primitiveType];
            [self in:[NSString stringWithFormat:@"%@ count=\"%ld\" material=\"%@\"", kind, e.primitiveType == SCNGeometryPrimitiveTypeTriangleStrip ? 1 : (long)e.primitiveCount, [self symbol:at of:g]] do:^{
                for (NSArray *i in inputs) if ([i[3] integerValue] < wide) [self input:i[0] source:i[1] rest:[NSString stringWithFormat:@" offset=\"%@\"%@", i[3], i[2]]];
                if (e.primitiveType == SCNGeometryPrimitiveTypePolygon) [self put:@"vcount" text:[sizes componentsJoinedByString:@" "]];
                [self put:@"p" text:p];
            }];
        }];
    }]; }];
}
- (void)geometries
{
    NSMutableArray<SCNGeometry *> *all = [NSMutableArray new];
    void (^add)(SCNGeometry *) = ^(SCNGeometry *g) {
        if (!g || [self->_ids objectForKey:g]) return;
        [self->_ids setObject:[self identifier:g.name else:@"geometry"] forKey:g];
        [all addObject:g];
    };
    for (SCNNode *n in _nodes) {
        add(n.geometry);
        if (n.geometry) for (SCNGeometry *g in n.morpher.targets) add(g);
    }
    if (all.count) [self in:@"library_geometries" do:^{ for (SCNGeometry *g in all) @autoreleasepool { [self geometry:g]; } }];
}

#pragma mark Controllers

- (void)morph:(SCNMorpher *)m of:(SCNNode *)n name:(NSString *)name
{
    [self in:[NSString stringWithFormat:@"controller id=\"%@\"", name] do:^{
        [self in:[NSString stringWithFormat:@"morph source=\"#%@\" method=\"%@\"", [_ids objectForKey:n.geometry], m.calculationMode == SCNMorpherCalculationModeAdditive ? @"RELATIVE" : @"NORMALIZED"] do:^{
            NSMutableArray *names = [NSMutableArray new];
            NSMutableData *weights = [NSMutableData new];
            for (NSUInteger i = 0; i < m.targets.count; i++) {
                float w = (float)[m weightForTargetAtIndex:i];
                [names addObject:[_ids objectForKey:m.targets[i]]];
                [weights appendBytes:&w length:4];
            }
            NSString *targets = [name stringByAppendingString:@"-targets"];
            [self source:targets array:@"IDREF_array" count:names.count text:[names componentsJoinedByString:@" "] each:1 params:@[ @"MORPH_TARGET" ] type:@"IDREF"];
            NSString *w = [self source:weights each:1 params:@[ @"MORPH_WEIGHT" ] type:@"float"];
            [self in:@"targets" do:^{
                [self input:@"MORPH_TARGET" source:targets rest:nil];
                [self input:@"MORPH_WEIGHT" source:w rest:nil];
            }];
        }];
    }];
}
/* One component of each vector: 0 where there's none. */
static float Part(SCNGeometrySource *s, NSInteger index, NSInteger component)
{
    SCNGeometrySource *part = component < 4 ? s : [SCNGeometrySource geometrySourceWithData:s.data semantic:s.semantic vectorCount:s.vectorCount floatComponents:s.floatComponents componentsPerVector:1 bytesPerComponent:s.bytesPerComponent
                                                                                 dataOffset:s.dataOffset + component * s.bytesPerComponent dataStride:s.dataStride];
    simd_float4 v;
    if (component >= s.componentsPerVector || !FSCNSourceVector(part, index, &v)) return 0;
    return v[component < 4 ? component : 0];
}
- (void)skin:(SCNSkinner *)s from:(NSString *)source name:(NSString *)name
{
    [self in:[NSString stringWithFormat:@"controller id=\"%@\"", name] do:^{ [self in:[NSString stringWithFormat:@"skin source=\"#%@\"", source] do:^{
        [self put:@"bind_shape_matrix" text:Rows(SCNMatrix4ToMat4(s.baseGeometryBindTransform))];
        NSArray<SCNNode *> *bones = s.bones;
        NSMutableArray *sids = [NSMutableArray new];
        NSMutableData *binds = [NSMutableData new], *weights = [NSMutableData new];
        for (NSUInteger i = 0; i < bones.count; i++) {
            [sids addObject:[_bones objectForKey:bones[i]]];
            AddRows(binds, i < s.boneInverseBindTransforms.count ? SCNMatrix4ToMat4(s.boneInverseBindTransforms[i].SCNMatrix4Value) : matrix_identity_float4x4);
        }
        NSString *joints = [name stringByAppendingString:@"-joints"];
        [self source:joints array:@"Name_array" count:sids.count text:[sids componentsJoinedByString:@" "] each:1 params:@[ @"JOINT" ] type:@"name"];
        NSString *inverse = [self source:binds each:16 params:@[ @"TRANSFORM" ] type:@"float4x4"];
        NSMutableString *counts = [NSMutableString new], *pairs = [NSMutableString new];
        NSInteger vertices = s.boneWeights.vectorCount, most = MIN(s.boneWeights.componentsPerVector, mostWeights);
        for (NSInteger i = 0; i < vertices; i++) @autoreleasepool {
            NSUInteger count = 0;
            for (NSInteger k = 0; k < most; k++) {
                float w = Part(s.boneWeights, i, k), bone = Part(s.boneIndices, i, k);
                if (!(w > 0) || !(bone >= 0 && bone < bones.count)) continue;
                [pairs appendFormat:@"%s%u %lu", pairs.length ? " " : "", (unsigned)bone, (unsigned long)(weights.length / 4)];
                [weights appendBytes:&w length:4];
                count++;
            }
            [counts appendFormat:@"%s%lu", i ? " " : "", (unsigned long)count];
        }
        NSString *w = [self source:weights each:1 params:@[ @"WEIGHT" ] type:@"float"];
        [self in:@"joints" do:^{
            [self input:@"JOINT" source:joints rest:nil];
            [self input:@"INV_BIND_MATRIX" source:inverse rest:nil];
        }];
        [self in:[NSString stringWithFormat:@"vertex_weights count=\"%ld\"", (long)vertices] do:^{
            [self input:@"JOINT" source:joints rest:@" offset=\"0\""];
            [self input:@"WEIGHT" source:w rest:@" offset=\"1\""];
            [self put:@"vcount" text:counts];
            [self put:@"v" text:pairs];
        }];
    }]; }];
}
/* A skin whose bones are all in this file. */
- (BOOL)hasBones:(SCNSkinner *)s
{
    if (!s.bones.count || s.boneWeights.vectorCount < 1) return NO;
    for (SCNNode *b in s.bones) if (![_bones objectForKey:b]) return NO;
    return YES;
}
- (void)controllers
{
    NSUInteger start = _text.length;
    [self open:@"library_controllers"];
    NSUInteger inside = _text.length;
    for (SCNNode *n in _nodes) {
        if (!n.geometry) continue;
        NSString *source = [_ids objectForKey:n.geometry];
        if (n.morpher.targets.count) {
            NSString *name = [self identifier:nil else:@"morph"];
            [self morph:n.morpher of:n name:name];
            [_controllers setObject:source = name forKey:n];
        }
        if ([self hasBones:n.skinner]) {
            NSString *name = [self identifier:nil else:@"skin"];
            [self skin:n.skinner from:source name:name];
            [_controllers setObject:name forKey:n];
        }
    }
    if (_text.length > inside) return [self close];
    [_open removeLastObject];
    [_text deleteCharactersInRange:NSMakeRange(start, _text.length - start)];
}

#pragma mark Nodes

- (void)materialsOf:(SCNGeometry *)g
{
    NSArray<SCNMaterial *> *materials = g.materials;
    if (!materials.count) return;
    NSUInteger sets = [g geometrySourcesForSemantic:SCNGeometrySourceSemanticTexcoord].count;
    [self in:@"bind_material" do:^{ [self in:@"technique_common" do:^{
        for (NSUInteger i = 0; i < g.geometryElements.count; i++) {
            SCNMaterial *m = materials[i % materials.count];
            NSMutableIndexSet *used = [NSMutableIndexSet new];
            for (SCNMaterialProperty *p in PropertiesOf(m).allValues) if (p.contents && !IsColor(p.contents) && p.mappingChannel >= 0 && (NSUInteger)p.mappingChannel < sets) [used addIndex:(NSUInteger)p.mappingChannel];
            NSString *element = [NSString stringWithFormat:@"instance_material symbol=\"%@\" target=\"#%@\"", [self symbol:i of:g], [_ids objectForKey:m]];
            if (!used.count) [self line:[NSString stringWithFormat:@"<%@/>", element]];
            else [self in:element do:^{ [used enumerateIndexesUsingBlock:^(NSUInteger set, BOOL *stop) { [self line:[NSString stringWithFormat:@"<bind_vertex_input semantic=\"CHANNEL%lu\" input_semantic=\"TEXCOORD\" input_set=\"%lu\"/>", (unsigned long)set, (unsigned long)set]]; }]; }];
        }
    }]; }];
}
- (void)node:(SCNNode *)n
{
    NSString *bone = [_bones objectForKey:n], *element = [@"node " stringByAppendingString:[self identifier:[_ids objectForKey:n] named:n.name]];
    if (bone) element = [element stringByAppendingFormat:@" sid=\"%@\" type=\"JOINT\"", bone];
    [self in:element do:^{
        simd_float4x4 m = [n _finchLocal];
        if ([_moving objectForKey:n]) [self put:@"matrix sid=\"transform\"" text:Rows(m)];
        else if (!simd_equal(m, matrix_identity_float4x4)) [self put:@"matrix" text:Rows(m)];
        if (n.camera) [self line:[NSString stringWithFormat:@"<instance_camera url=\"#%@\"/>", [_ids objectForKey:n.camera]]];
        NSString *controller = [_controllers objectForKey:n];
        if (controller) [self in:[NSString stringWithFormat:@"instance_controller url=\"#%@\"", controller] do:^{
            SCNNode *skeleton = n.skinner.skeleton;
            if ([self hasBones:n.skinner] && [_ids objectForKey:skeleton]) [self put:@"skeleton" text:[@"#" stringByAppendingString:[_ids objectForKey:skeleton]]];
            [self materialsOf:n.geometry];
        }];
        else if (n.geometry) [self in:[NSString stringWithFormat:@"instance_geometry url=\"#%@\"", [_ids objectForKey:n.geometry]] do:^{ [self materialsOf:n.geometry]; }];
        if (n.light) [self line:[NSString stringWithFormat:@"<instance_light url=\"#%@\"/>", [_ids objectForKey:n.light]]];
        for (SCNNode *child in n.childNodes) [self node:child];
        if (n.hidden || n.opacity != 1) [self extra:^{
            if (n.hidden) [self put:@"visibility" number:0];
            if (n.opacity != 1) [self put:@"opacity" number:n.opacity];
        }];
    }];
}

#pragma mark A file

static void Gather(SCNNode *n, NSMutableArray *all)
{
    [all addObject:n];
    for (SCNNode *child in n.childNodes) Gather(child, all);
}
- (NSData *)dataOf:(SCNScene *)scene for:(NSURL *)written at:(NSURL *)place delegate:(id<SCNSceneExportDelegate>)delegate progress:(void (NS_NOESCAPE ^)(float))progress
{
    _text = [NSMutableString stringWithString:@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"];
    _open = [NSMutableArray new];
    _taken = [NSMutableSet setWithObject:@"scene"];
    _scene = scene;
    _written = written;
    _place = place;
    _delegate = delegate;
    _nodes = [NSMutableArray new];
    NSMapTable *(^table)(void) = ^{ return [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality valueOptions:NSPointerFunctionsStrongMemory]; };
    _ids = table();
    _bones = table();
    _moving = table();
    _controllers = table();
    SCNNode *root = scene.rootNode;
    BOOL plain = !root.geometry && !root.light && !root.camera && !root.animationKeys.count && !root.hidden && root.opacity == 1 && simd_equal([root _finchLocal], matrix_identity_float4x4);
    _top = plain ? root.childNodes : @[ root ];
    for (SCNNode *n in _top) Gather(n, _nodes);
    for (SCNNode *n in _nodes) [_ids setObject:[self identifier:n.name else:@"node"] forKey:n];
    for (SCNNode *n in _nodes) for (SCNNode *b in n.skinner.bones) if ([_ids objectForKey:b] && ![_bones objectForKey:b]) [_bones setObject:[NSString stringWithFormat:@"joint%lu", (unsigned long)_bones.count + 1] forKey:b];
    void (^told)(const float *, int) = ^(const float *p, int n) { for (int i = 0; i < n; i++) progress(p[i]); };
    [self in:@"COLLADA xmlns=\"http://www.collada.org/2005/11/COLLADASchema\" version=\"1.4.1\"" do:^{
        [self in:@"asset" do:^{
            [self in:@"contributor" do:^{ [self put:@"authoring_tool" text:@"Finch SceneKit"]; }];
            NSString *now = [[NSISO8601DateFormatter new] stringFromDate:NSDate.date];
            [self put:@"created" text:now];
            [self put:@"modified" text:now];
            [self line:@"<unit meter=\"1\"/>"];
            NSValue *up = [scene attributeForKey:SCNSceneUpAxisAttributeKey];
            SCNVector3 v = [up isKindOfClass:NSValue.class] && ![up isKindOfClass:NSNumber.class] ? up.SCNVector3Value : SCNVector3Make(0, 1, 0);
            [self put:@"up_axis" text:v.x > MAX(v.y, v.z) ? @"X_UP" : v.z > v.y ? @"Z_UP" : @"Y_UP"];
        }];
        told((float[]){ .2f, .3f }, 2);
        [self animations];
        told((float[]){ .35f, .4f }, 2);
        [self cameras];
        told((float[]){ .45f }, 1);
        [self lights];
        told((float[]){ .5f, .55f }, 2);
        [self materials];
        told((float[]){ .6f, .65f }, 2);
        [self geometries];
        told((float[]){ .7f }, 1);
        [self controllers];
        told((float[]){ .8f }, 1);
        [self in:@"library_visual_scenes" do:^{ [self in:@"visual_scene id=\"scene\"" do:^{ for (SCNNode *n in _top) [self node:n]; }]; }];
        [self in:@"scene" do:^{ [self line:@"<instance_visual_scene url=\"#scene\"/>"]; }];
        told((float[]){ .9f }, 1);
    }];
    return [_text dataUsingEncoding:NSUTF8StringEncoding];
}
@end

BOOL FSCNWriteCollada(SCNScene *scene, NSURL *url, NSDictionary *options, id<SCNSceneExportDelegate> delegate, SCNSceneExportProgressHandler handler)
{
    __block BOOL stop = NO;        /* (macOS writes the file all the same) */
    void (^tell)(float) = ^(float p) { if (handler) handler(p, nil, &stop); };
    NSURL *place = [options[SCNSceneExportDestinationURL] isKindOfClass:NSURL.class] ? options[SCNSceneExportDestinationURL] : url;
    BOOL folder = NO;
    tell(0);
    tell(.1f);
    if (!url.isFileURL || ![NSFileManager.defaultManager fileExistsAtPath:url.URLByDeletingLastPathComponent.path isDirectory:&folder] || !folder) {
        if (handler) handler(.1f, [NSError errorWithDomain:@"SCNKitErrorDomain" code:0 userInfo:@{ NSLocalizedDescriptionKey: @"The folder doesn't exist." }], &stop);
        tell(1);
        return NO;
    }
    NSError *error = nil;
    @autoreleasepool {
        NSData *data = [[FSCNColladaOut new] dataOf:scene for:url at:place delegate:delegate progress:tell];
        [data writeToURL:url options:NSDataWritingAtomic error:&error];
    }
    if (handler) handler(1, error, &stop);
    return !error;
}
