/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: COLLADA 1.4 files read (docs/design/SCENEKIT.md). What macOS makes of a file was measured; this makes the same.
 *
 * A file may come from anywhere. It may not define entities or load anything while it is parsed; every count, offset and index is
 * checked against the numbers that are there; nodes and controllers that refer to themselves are cut off, and so is a small file
 * that would make a scene without end.
 */
#import "SCN_Finch.h"
#include <libxml/parser.h>
#include <libxml/parserInternals.h>
#include <libxml/tree.h>
#include <xlocale.h>

enum { mostNodes = 200000, mostNested = 200, mostCorners = 1 << 26, mostInfluences = 32, framesPerSecond = 30, mostSamples = 1 << 16 };

#pragma mark - XML

static BOOL Is(xmlNodePtr n, const char *name) { return n->type == XML_ELEMENT_NODE && !strcmp((const char *)n->name, name); }
static xmlNodePtr Child(xmlNodePtr n, const char *name)
{
    for (n = n ? n->children : NULL; n; n = n->next) if (Is(n, name)) return n;
    return NULL;
}
static xmlNodePtr Path(xmlNodePtr n, const char *a, const char *b) { return Child(Child(n, a), b); }
static NSString *Attribute(xmlNodePtr n, const char *name)
{
    xmlChar *v = n ? xmlGetNoNsProp(n, (const xmlChar *)name) : NULL;
    if (!v) return nil;
    NSString *s = @((const char *)v);
    xmlFree(v);
    return s;
}
/* An element's name: its first word. */
static NSString *Name(xmlNodePtr n)
{
    NSString *s = Attribute(n, "name");
    NSRange space = [s rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return !s || space.location == NSNotFound ? s : [s substringToIndex:space.location];
}
/* A node's has no dots, which would cut it in a key path. */
static NSString *NodeName(xmlNodePtr n) { return [Name(n) stringByReplacingOccurrencesOfString:@"." withString:@"-"]; }
static NSInteger Whole(xmlNodePtr n, const char *name, NSInteger other)
{
    NSString *s = Attribute(n, name);
    return s ? s.integerValue : other;
}
/* What a reference names, in this file: "#name". */
static NSString *Reference(xmlNodePtr n, const char *name)
{
    NSString *s = Attribute(n, name);
    return [s hasPrefix:@"#"] ? [s substringFromIndex:1] : nil;
}
static NSString *Text(xmlNodePtr n)
{
    xmlChar *v = n ? xmlNodeGetContent(n) : NULL;
    if (!v) return nil;
    NSString *s = [@((const char *)v) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    xmlFree(v);
    return s;
}
static NSArray<NSString *> *Words(xmlNodePtr n)
{
    NSMutableArray *all = [NSMutableArray new];
    for (NSString *s in [Text(n) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) if (s.length) [all addObject:s];
    return all;
}
/* An element's numbers. One that isn't finite is 0. */
static NSData *Floats(xmlNodePtr n)
{
    NSMutableData *all = [NSMutableData new];
    xmlChar *v = n ? xmlNodeGetContent(n) : NULL;
    for (char *p = (char *)v, *end; p && *p; p = end) {
        float f = strtof_l(p, &end, NULL);
        if (end == p) break;
        if (!isfinite(f)) f = 0;
        [all appendBytes:&f length:sizeof f];
    }
    if (v) xmlFree(v);
    return all;
}
/* Indexes: -1 for one that can't be right. */
static NSData *Indexes(xmlNodePtr n)
{
    NSMutableData *all = [NSMutableData new];
    xmlChar *v = n ? xmlNodeGetContent(n) : NULL;
    for (char *p = (char *)v, *end; p && *p; p = end) {
        long long i = strtoll_l(p, &end, 10, NULL);
        if (end == p) break;
        int32_t one = i < 0 || i > INT32_MAX ? -1 : (int32_t)i;
        [all appendBytes:&one length:sizeof one];
    }
    if (v) xmlFree(v);
    return all;
}
static NSUInteger Some(xmlNodePtr n, float *to, NSUInteger most)
{
    NSData *d = Floats(n);
    NSUInteger count = MIN(d.length / 4, most);
    memcpy(to, d.bytes, count * 4);
    return count;
}
static float Number(xmlNodePtr n, float other)
{
    float f;
    return Some(n, &f, 1) ? f : other;
}
static BOOL Truth(xmlNodePtr n) { NSString *s = Text(n).lowercaseString; return s.integerValue != 0 || [s isEqualToString:@"true"]; }
/* What some program added to an element: SceneKit's own, or anybody's. */
static xmlNodePtr Extra(xmlNodePtr n, const char *profile, const char *name)
{
    for (xmlNodePtr e = n ? n->children : NULL; e; e = e->next)
        if (Is(e, "extra"))
            for (xmlNodePtr t = e->children; t; t = t->next)
                if (Is(t, "technique") && (!profile || [Attribute(t, "profile") isEqualToString:@(profile)])) {
                    xmlNodePtr found = Child(t, name);
                    if (found) return found;
                }
    return NULL;
}

static void NoSubset(void *context, const xmlChar *name, const xmlChar *external, const xmlChar *system) { xmlStopParser(context); }
static void Quiet(void *context, const char *message, ...) {}
static xmlDocPtr Parsed(NSData *data)
{
    if (!data.length || data.length > INT_MAX) return NULL;
    xmlParserCtxtPtr c = xmlCreateMemoryParserCtxt(data.bytes, (int)data.length);
    if (!c) return NULL;
    xmlCtxtUseOptions(c, XML_PARSE_NONET | XML_PARSE_NOBLANKS | XML_PARSE_NOCDATA | XML_PARSE_HUGE | XML_PARSE_NOERROR | XML_PARSE_NOWARNING);
    c->sax->internalSubset = NoSubset;
    c->sax->externalSubset = NoSubset;
    c->sax->error = Quiet;
    c->sax->warning = Quiet;
    c->sax->serror = NULL;
    xmlParseDocument(c);
    xmlDocPtr doc = c->myDoc;
    BOOL right = c->wellFormed && doc && !doc->intSubset;
    c->myDoc = NULL;
    xmlFreeParserCtxt(c);
    if (right) return doc;
    if (doc) xmlFreeDoc(doc);
    return NULL;
}

#pragma mark - Sources and meshes

/* A source's numbers, those of one value beside each other. */
@interface FSCNColladaNumbers : NSObject { @public NSData *data; NSUInteger count, each; } @end
@implementation FSCNColladaNumbers @end

/* What a mesh's corners are made of: positions, normals, colors, texture coordinates. */
@interface FSCNChannel : NSObject { @public NSString *semantic; NSInteger set; FSCNColladaNumbers *numbers; NSUInteger offset; } @end
@implementation FSCNChannel @end

/* A mesh with one index for each corner; from: the position that each vertex was made of. */
@interface FSCNColladaMesh : NSObject {
@public
    NSArray<SCNGeometrySource *> *sources;
    NSArray<SCNGeometryElement *> *elements;
    NSArray<NSString *> *symbols;
    NSDictionary<NSString *, NSNumber *> *channels;     /* "TEXCOORD1": 0 */
    NSData *from;
    NSString *name;
}
@end
@implementation FSCNColladaMesh @end

/* A set of numbers for each corner, given an index when it's first seen. */
typedef struct { int32_t *rows; uint32_t *table; size_t width, count, room, size; } FSCNCorners;
static uint32_t Corner(FSCNCorners *c, const int32_t *row)
{
    if (c->count * 2 >= c->size) {
        size_t size = c->size ? c->size * 2 : 1024;
        uint32_t *table = calloc(size, sizeof *table);
        if (!table) abort();
        for (size_t i = 0; i < c->count; i++) {
            uint64_t h = 14695981039346656037ull;
            for (size_t k = 0; k < c->width; k++) h = (h ^ (uint32_t)c->rows[i * c->width + k]) * 1099511628211ull;
            size_t at = (h ^ h >> 32) & (size - 1);
            while (table[at]) at = (at + 1) & (size - 1);
            table[at] = (uint32_t)i + 1;
        }
        free(c->table);
        c->table = table;
        c->size = size;
    }
    uint64_t h = 14695981039346656037ull;
    for (size_t k = 0; k < c->width; k++) h = (h ^ (uint32_t)row[k]) * 1099511628211ull;
    size_t at = (h ^ h >> 32) & (c->size - 1);
    for (; c->table[at]; at = (at + 1) & (c->size - 1))
        if (!memcmp(c->rows + (c->table[at] - 1) * c->width, row, c->width * sizeof *row)) return c->table[at] - 1;
    if (c->count == c->room) {
        c->room = c->room ? c->room * 2 : 256;
        c->rows = reallocf(c->rows, c->room * c->width * sizeof *row);
        if (!c->rows) abort();
    }
    memcpy(c->rows + c->count * c->width, row, c->width * sizeof *row);
    c->table[at] = (uint32_t)++c->count;
    return (uint32_t)c->count - 1;
}

#pragma mark - Movements

/* One property's values over time; member: the part of it, -1 for all. */
@interface FSCNChannelOfTime : NSObject {
@public
    xmlNodePtr element;             /* what moves: a node's <translate>, <rotate>, … */
    NSInteger member;
    NSData *times;                  /* seconds, rising */
    FSCNColladaNumbers *values;
}
@end
@implementation FSCNChannelOfTime
- (void)get:(float *)to at:(double)time
{
    const float *t = times.bytes, *v = values->data.bytes;
    NSUInteger n = times.length / 4, i = 0, after = n, each = values->each;
    while (i < after) {     /* the first that is later */
        NSUInteger middle = (i + after) / 2;
        if (t[middle] <= time) i = middle + 1; else after = middle;
    }
    if (!i || i == n) memcpy(to, v + (i ? n - 1 : 0) * each, each * 4);
    else {
        double x = t[i] > t[i - 1] ? (time - t[i - 1]) / (t[i] - t[i - 1]) : 1;
        for (NSUInteger k = 0; k < each; k++) to[k] = (float)(v[(i - 1) * each + k] * (1 - x) + v[i * each + k] * x);
    }
}
@end

static simd_float4x4 Rows(const float *m) { return simd_matrix_from_rows(simd_make_float4(m[0], m[1], m[2], m[3]), simd_make_float4(m[4], m[5], m[6], m[7]), simd_make_float4(m[8], m[9], m[10], m[11]), simd_make_float4(m[12], m[13], m[14], m[15])); }
static SCNMatrix4 Matrix4(simd_float4x4 m) { return SCNMatrix4FromMat4(m); }
static simd_float4x4 Rotation(simd_float3 axis, float degrees)
{
    return simd_length(axis) > 0 ? simd_matrix4x4(simd_quaternion(degrees * (float)M_PI / 180, simd_normalize(axis))) : matrix_identity_float4x4;
}
static const struct { const char *name; NSUInteger count; } steps[] = { { "translate", 3 }, { "rotate", 4 }, { "scale", 3 }, { "matrix", 16 }, { "lookat", 9 }, { "skew", 7 } };
static NSInteger StepOf(xmlNodePtr n)
{
    for (size_t i = 0; i < sizeof steps / sizeof *steps; i++) if (Is(n, steps[i].name)) return (NSInteger)i;
    return -1;
}
static simd_float4x4 Step(NSInteger kind, const float *v)
{
    simd_float4x4 m = matrix_identity_float4x4;
    simd_float3 a = simd_make_float3(v[0], v[1], v[2]);
    switch (kind) {
    case 0: m.columns[3] = simd_make_float4(a, 1); break;
    case 1: return Rotation(a, v[3]);
    case 2: return simd_diagonal_matrix(simd_make_float4(a, 1));
    case 3: return Rows(v);
    case 4: {       /* from the eye to what it looks at, up */
        simd_float3 back = a - simd_make_float3(v[3], v[4], v[5]), right = simd_cross(simd_make_float3(v[6], v[7], v[8]), back);
        if (simd_length(back) > 0 && simd_length(right) > 0) {
            back = simd_normalize(back);
            right = simd_normalize(right);
            m = simd_matrix(simd_make_float4(right, 0), simd_make_float4(simd_cross(back, right), 0), simd_make_float4(back, 0), simd_make_float4(a, 1));
        }
        break;
    }
    case 5: break;      /* macOS leaves a skew out */
    }
    return m;
}

#pragma mark - A file

@interface FSCNPending : NSObject { @public SCNNode *node; xmlNodePtr instance, skin; FSCNColladaMesh *mesh; SCNGeometry *geometry; } @end
@implementation FSCNPending @end

@interface FSCNCollada ()
@property (nonatomic, readonly) SCNScene *library;
@property (nonatomic, readonly) SCNVector3 up;
@end
@implementation FSCNCollada {
    xmlDocPtr _doc;
    xmlNodePtr _root;
    NSURL *_url;
    NSDictionary *_options;
    NSMapTable<NSString *, NSValue *> *_named;
    NSMutableDictionary<NSString *, FSCNColladaMesh *> *_meshes;
    NSMutableDictionary<NSString *, id> *_numbers;
    /* one scene's */
    NSMutableDictionary<NSString *, SCNMaterial *> *_materials;
    NSMutableDictionary<NSString *, SCNNode *> *_nodes;
    NSMutableArray<FSCNPending *> *_pending;
    NSMapTable<NSValue *, SCNNode *> *_ofElement;       /* the first node made of a <node> */
    NSUInteger _made;
    simd_float4x4 _turn;        /* from the file's axes to the scene's */
    float _unit;
    BOOL _turned;
    /* the entries */
    SCNScene *_library;
    NSMutableDictionary<NSString *, id> *_entries;
    NSDictionary *_libraryNodes;
}

- (instancetype)initWithData:(NSData *)data url:(NSURL *)url options:(NSDictionary *)options
{
    if (!(self = [super init]) || !(_doc = Parsed(data))) return nil;
    _root = xmlDocGetRootElement(_doc);
    if (!_root || !Is(_root, "COLLADA")) return nil;
    _url = url;
    _named = [NSMapTable strongToStrongObjectsMapTable];
    _meshes = [NSMutableDictionary new];
    _numbers = [NSMutableDictionary new];
    _entries = [NSMutableDictionary new];
    for (xmlNodePtr n = _root; n; ) {
        if (n->type == XML_ELEMENT_NODE) {
            NSString *name = Attribute(n, "id");
            if (name.length && ![_named objectForKey:name]) [_named setObject:[NSValue valueWithPointer:n] forKey:name];
        }
        if (n->children && n->type == XML_ELEMENT_NODE) n = n->children;
        else {
            while (n && n != _root && !n->next) n = n->parent;
            n = !n || n == _root ? NULL : n->next;
        }
    }
    [self setOptions:options];
    return self;
}
- (void)dealloc { if (_doc) xmlFreeDoc(_doc); }
- (void)setOptions:(NSDictionary *)options
{
    _options = [options copy];
    xmlNodePtr asset = Child(_root, "asset");
    NSString *up = Text(Child(asset, "up_axis"));
    _turn = matrix_identity_float4x4;
    _turned = NO;
    if ([_options[SCNSceneSourceConvertToYUpKey] respondsToSelector:@selector(boolValue)] && [_options[SCNSceneSourceConvertToYUpKey] boolValue]) {
        _turned = [up isEqualToString:@"Z_UP"] || [up isEqualToString:@"X_UP"];
        if ([up isEqualToString:@"Z_UP"]) _turn = simd_matrix(simd_make_float4(1, 0, 0, 0), simd_make_float4(0, 0, -1, 0), simd_make_float4(0, 1, 0, 0), simd_make_float4(0, 0, 0, 1));
        else if (_turned) _turn = simd_matrix(simd_make_float4(0, 1, 0, 0), simd_make_float4(-1, 0, 0, 0), simd_make_float4(0, 0, 1, 0), simd_make_float4(0, 0, 0, 1));
    }
    _unit = 1;
    NSNumber *wanted = _options[SCNSceneSourceConvertUnitsToMetersKey];
    if ([wanted respondsToSelector:@selector(doubleValue)] && wanted.doubleValue > 0) {
        double meter = [Attribute(Child(asset, "unit"), "meter") doubleValue];
        if (meter > 0 && isfinite(meter / wanted.doubleValue)) _unit = (float)(meter / wanted.doubleValue);
    }
    [_meshes removeAllObjects];
}
- (BOOL)option:(NSString *)key or:(BOOL)other
{
    id v = _options[key];
    return [v respondsToSelector:@selector(boolValue)] ? [v boolValue] : other;
}
/* The element of that name; nil if there's none, or it's something else. */
- (xmlNodePtr)find:(NSString *)name kind:(const char *)kind
{
    xmlNodePtr n = name ? [_named objectForKey:name].pointerValue : NULL;
    return n && Is(n, kind) ? n : NULL;
}

#pragma mark Numbers

- (FSCNColladaNumbers *)numbers:(NSString *)name
{
    if (!name) return nil;
    id known = _numbers[name];
    if (!known) _numbers[name] = known = [self readNumbers:name] ?: (id)NSNull.null;
    return known == NSNull.null ? nil : known;
}
- (FSCNColladaNumbers *)readNumbers:(NSString *)name
{
    xmlNodePtr source = [self find:name kind:"source"], accessor = Path(source, "technique_common", "accessor");
    if (!accessor) return nil;
    xmlNodePtr array = [self find:Reference(accessor, "source") kind:"float_array"];
    NSData *all = Floats(array);
    NSInteger count = Whole(accessor, "count", 0), stride = Whole(accessor, "stride", 1), offset = Whole(accessor, "offset", 0), there = (NSInteger)(all.length / 4);
    NSMutableIndexSet *taken = [NSMutableIndexSet new];
    NSInteger at = 0, width = 0;
    for (xmlNodePtr p = accessor->children; p && at < 64; p = p->next) {
        if (!Is(p, "param")) continue;
        NSInteger more = [Attribute(p, "type") isEqualToString:@"float4x4"] ? 16 : 1;
        [taken addIndexesInRange:NSMakeRange((NSUInteger)at, (NSUInteger)more)];
        width = at += more;
    }
    if (!taken.count || stride < width || stride > 1024 || offset < 0 || offset > there || count < 1) return nil;
    count = MIN(count, (there - offset - width) / stride + 1);
    if (there - offset < width || count < 1) return nil;
    FSCNColladaNumbers *n = [FSCNColladaNumbers new];
    n->count = (NSUInteger)count;
    n->each = taken.count;
    NSMutableData *d = [NSMutableData dataWithLength:n->count * n->each * 4];
    float *to = d.mutableBytes;
    const float *from = (const float *)all.bytes + offset;
    for (NSInteger i = 0; i < count; i++, from += stride)
        for (NSUInteger k = taken.firstIndex; k != NSNotFound; k = [taken indexGreaterThanIndex:k]) *to++ = from[k];
    n->data = d;
    return n;
}
- (NSArray<NSString *> *)words:(NSString *)name
{
    xmlNodePtr source = [self find:name kind:"source"], accessor = Path(source, "technique_common", "accessor"), array = NULL;
    NSString *in = Reference(accessor, "source");
    for (const char *const *kind = (const char *const[]){ "Name_array", "IDREF_array", NULL }; *kind && !array; kind++) array = [self find:in kind:*kind];
    return array ? Words(array) : nil;
}
static NSString *InputNamed(xmlNodePtr n, NSString *semantic, xmlNodePtr *found)
{
    for (n = n ? n->children : NULL; n; n = n->next)
        if (Is(n, "input") && [Attribute(n, "semantic") isEqualToString:semantic]) {
            if (found) *found = n;
            return Reference(n, "source");
        }
    return nil;
}

#pragma mark Meshes

- (void)channels:(NSMutableArray<FSCNChannel *> *)all of:(xmlNodePtr)owner offset:(NSInteger)forced positions:(NSString *)positions
{
    for (xmlNodePtr n = owner->children; n && all.count < 32; n = n->next) {
        if (!Is(n, "input")) continue;
        NSString *semantic = Attribute(n, "semantic"), *source = Reference(n, "source");
        NSInteger offset = forced >= 0 ? forced : Whole(n, "offset", 0);
        if (offset < 0 || offset > 64) continue;
        if ([semantic isEqualToString:@"VERTEX"] && forced < 0) {
            xmlNodePtr vertices = [self find:source kind:"vertices"];
            if (vertices) [self channels:all of:vertices offset:offset positions:positions];
            continue;
        }
        if (![@[ @"POSITION", @"NORMAL", @"COLOR", @"TEXCOORD" ] containsObject:semantic]) continue;
        FSCNChannel *c = [FSCNChannel new];
        c->semantic = semantic;
        c->set = [semantic isEqualToString:@"TEXCOORD"] ? Whole(n, "set", 0) : 0;
        c->offset = (NSUInteger)offset;
        c->numbers = [self numbers:source];
        if (!c->numbers || (![semantic isEqualToString:@"TEXCOORD"] && c->numbers->each < 3) || c->numbers->each < 2) continue;
        NSUInteger same = [all indexOfObjectPassingTest:^BOOL(FSCNChannel *one, NSUInteger i, BOOL *stop) { return [one->semantic isEqualToString:c->semantic] && one->set == c->set; }];
        if (same == NSNotFound) [all addObject:c];
        else if (forced < 0) all[same] = c;       /* the primitive's own go before the vertices' */
    }
}
static NSData *Packed(NSData *counts, NSData *indexes, uint32_t highest, NSInteger *size)
{
    *size = highest <= UINT8_MAX ? 1 : highest <= UINT16_MAX ? 2 : 4;
    NSMutableData *d = [NSMutableData dataWithLength:(counts.length + indexes.length) / 4 * (NSUInteger)*size];
    uint8_t *to = d.mutableBytes;
    for (NSData *part in @[ counts, indexes ]) {
        const uint32_t *from = part.bytes;
        for (NSUInteger i = 0; i < part.length / 4; i++, to += *size) {
            if (*size == 1) *to = (uint8_t)from[i];
            else if (*size == 2) *(uint16_t *)to = (uint16_t)from[i];
            else *(uint32_t *)to = from[i];
        }
    }
    return d;
}
/* One that has only fans or strips of lines: its positions, and nothing that is drawn, as on macOS. */
- (FSCNColladaMesh *)pointsOf:(xmlNodePtr)mesh geometry:(xmlNodePtr)geometry name:(NSString *)name
{
    FSCNColladaNumbers *positions = [self numbers:InputNamed(Child(mesh, "vertices"), @"POSITION", NULL)];
    if (!positions || positions->each != 3) return nil;
    NSMutableData *from = [NSMutableData dataWithLength:positions->count * 4], *all = [positions->data mutableCopy];
    for (NSUInteger i = 0; i < positions->count; i++) {
        float *v = (float *)all.mutableBytes + i * 3;
        simd_float3 p = simd_mul(_turn, simd_make_float4(v[0], v[1], v[2], 0)).xyz * _unit;
        memcpy(v, &p, 12);
        ((int32_t *)from.mutableBytes)[i] = (int32_t)i;
    }
    FSCNColladaMesh *made = [FSCNColladaMesh new];
    made->sources = @[ [SCNGeometrySource geometrySourceWithData:all semantic:SCNGeometrySourceSemanticVertex vectorCount:(NSInteger)positions->count floatComponents:YES componentsPerVector:3 bytesPerComponent:4 dataOffset:0 dataStride:12] ];
    made->elements = @[];
    made->symbols = @[];
    made->channels = @{};
    made->from = from;
    made->name = Name(geometry);
    return _meshes[name] = made;
}
- (FSCNColladaMesh *)mesh:(NSString *)name
{
    if (!name) return nil;
    if (_meshes[name]) return _meshes[name];
    xmlNodePtr geometry = [self find:name kind:"geometry"], mesh = Child(geometry, "mesh") ?: Child(geometry, "convex_mesh");
    if (!mesh) return nil;
    /* in macOS's order, whatever the file's is; fans and strips of lines are left out there too */
    static const char *const kinds[] = { "lines", "polylist", "triangles", "polygons", "tristrips" };
    enum { lines, polylist, triangles, polygons, tristrips, kindCount };
    NSMutableArray<FSCNChannel *> *all = [NSMutableArray new];
    NSMutableArray<NSArray *> *of = [NSMutableArray new];       /* each primitive's own channels */
    BOOL any = NO;
    for (int k = 0; k < kindCount; k++)
        for (xmlNodePtr p = mesh->children; p; p = p->next)
            if (Is(p, kinds[k])) {
                NSMutableArray<FSCNChannel *> *own = [NSMutableArray new];
                [self channels:own of:p offset:-1 positions:nil];
                [of addObject:own];
                any |= Child(p, "p") != NULL;
                for (FSCNChannel *c in own)
                    if ([all indexOfObjectPassingTest:^BOOL(FSCNChannel *one, NSUInteger i, BOOL *stop) { return [one->semantic isEqualToString:c->semantic] && one->set == c->set; }] == NSNotFound) [all addObject:c];
            }
    if (!any) return Child(mesh, "trifans") || Child(mesh, "linestrips") ? [self pointsOf:mesh geometry:geometry name:name] : nil;
    NSArray *order = @[ @"POSITION", @"NORMAL", @"COLOR", @"TEXCOORD" ];
    [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(FSCNChannel *a, FSCNChannel *b) {
        NSUInteger x = [order indexOfObject:a->semantic], y = [order indexOfObject:b->semantic];
        return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame;
    }];
    if (!all.count || ![all[0]->semantic isEqualToString:@"POSITION"]) return nil;
    FSCNCorners corners = { .width = all.count };
    NSMutableArray *elements = [NSMutableArray new], *symbols = [NSMutableArray new];
    BOOL keep = [self option:SCNSceneSourceLoadingOptionPreserveOriginalTopology or:YES];
    NSUInteger which = 0, total = 0;
    for (int kind = 0; kind < kindCount; kind++) for (xmlNodePtr p = mesh->children; p; p = p->next) {
        if (!Is(p, kinds[kind])) continue;
        NSArray<FSCNChannel *> *own = of[which++];
        NSUInteger stride = 0;
        for (xmlNodePtr i = p->children; i; i = i->next) if (Is(i, "input")) stride = MAX(stride, (NSUInteger)MIN(MAX(Whole(i, "offset", 0), 0), 64) + 1);
        if (!stride || !own.count) continue;
        /* the channel of its own that stands for each of the mesh's */
        FSCNChannel *__unsafe_unretained stands[32] = { nil };
        for (NSUInteger c = 0; c < all.count && c < 32; c++)
            for (FSCNChannel *one in own) if ([one->semantic isEqualToString:all[c]->semantic] && one->set == all[c]->set) stands[c] = one;
        /* (each primitive has sources of its own; they're all alike in the files there are, and must be for one list of vertices) */
        NSMutableData *counts = [NSMutableData new], *indexes = [NSMutableData new];
        uint32_t highest = 0;
        BOOL right = YES, whole = kind == polylist && keep;
        SCNGeometryPrimitiveType type = kind == lines ? SCNGeometryPrimitiveTypeLine : whole ? SCNGeometryPrimitiveTypePolygon : SCNGeometryPrimitiveTypeTriangles;
        NSData *sizes = kind == polylist ? Indexes(Child(p, "vcount")) : nil;
        NSUInteger strips = 0;
        for (xmlNodePtr q = p->children; q; q = q->next) strips += Is(q, "p");
        if (kind == tristrips && strips == 1) type = SCNGeometryPrimitiveTypeTriangleStrip;
        for (xmlNodePtr q = p->children; q && right; q = q->next) {
            if (!Is(q, "p")) continue;
            NSData *raw = Indexes(q);
            const int32_t *r = raw.bytes;
            NSUInteger n = raw.length / 4 / stride;
            if ((total += n) > mostCorners) { right = NO; break; }
            NSMutableData *made = [NSMutableData dataWithLength:n * 4];
            uint32_t *m = made.mutableBytes;
            for (NSUInteger i = 0; i < n && right; i++) {
                int32_t row[32];
                for (NSUInteger c = 0; c < corners.width; c++) {
                    row[c] = stands[c] ? r[i * stride + stands[c]->offset] : -1;
                    if (stands[c] && (row[c] < 0 || (NSUInteger)row[c] >= all[c]->numbers->count)) right = NO;
                }
                if (right) highest = MAX(highest, m[i] = Corner(&corners, row));
            }
            if (!right) break;
            void (^add)(NSUInteger, NSUInteger, NSUInteger) = ^(NSUInteger a, NSUInteger b, NSUInteger c) { [indexes appendBytes:(uint32_t[]){ m[a], m[b], m[c] } length:12]; };
            switch (kind) {
            case triangles: [indexes appendBytes:m length:n / 3 * 12]; break;
            case lines: [indexes appendBytes:m length:n / 2 * 8]; break;
            case polygons: for (NSUInteger i = 2; i < n; i++) add(0, i - 1, i); break;
            case tristrips:
                if (strips == 1) [indexes appendBytes:m length:n * 4];
                else for (NSUInteger i = 2; i < n; i++) add(i - 2 + (i & 1), i - 1 - (i & 1), i);
                break;
            case polylist: {
                const int32_t *s = sizes.bytes;
                for (NSUInteger i = 0, at = 0; i < sizes.length / 4; at += (NSUInteger)s[i++]) {
                    if (s[i] < 0 || (NSUInteger)s[i] > n - at) { right = NO; break; }
                    if (s[i] < 3) continue;
                    if (whole) {
                        [counts appendBytes:s + i length:4];
                        highest = MAX(highest, (uint32_t)s[i]);
                        [indexes appendBytes:m + at length:(NSUInteger)s[i] * 4];
                    } else for (NSUInteger k = 2; k < (NSUInteger)s[i]; k++) add(at, at + k - 1, at + k);
                }
                break;
            }
            }
        }
        NSUInteger n = indexes.length / 4;
        NSInteger count = type == SCNGeometryPrimitiveTypePolygon ? (NSInteger)counts.length / 4 : type == SCNGeometryPrimitiveTypeLine ? (NSInteger)n / 2 : type == SCNGeometryPrimitiveTypeTriangleStrip ? (NSInteger)n - 2 : (NSInteger)n / 3, size;
        if (!right || count < 1) continue;
        NSData *packed = Packed(counts, indexes, highest, &size);
        [elements addObject:[SCNGeometryElement geometryElementWithData:packed primitiveType:type primitiveCount:count bytesPerIndex:size]];
        [symbols addObject:Attribute(p, "material") ?: @""];
    }
    FSCNColladaMesh *made = [FSCNColladaMesh new];
    NSMutableArray *sources = [NSMutableArray new];
    NSMutableDictionary *places = [NSMutableDictionary new];
    NSInteger coordinates = 0;
    BOOL normals = NO;
    for (NSUInteger c = 0; c < all.count && corners.count; c++) {
        FSCNChannel *one = all[c];
        BOOL position = [one->semantic isEqualToString:@"POSITION"], normal = [one->semantic isEqualToString:@"NORMAL"], color = [one->semantic isEqualToString:@"COLOR"];
        NSUInteger each = one->numbers->each, width = color ? 4 : position || normal ? 3 : 2;
        NSMutableData *d = [NSMutableData dataWithLength:corners.count * width * 4];
        float *to = d.mutableBytes;
        const float *from = one->numbers->data.bytes;
        for (size_t i = 0; i < corners.count; i++, to += width) {
            int32_t at = corners.rows[i * corners.width + c];
            if (at < 0) continue;
            const float *v = from + (size_t)at * each;
            if (color) { memcpy(to, v, 12); to[3] = each > 3 ? v[3] : 1; }
            else if (position || normal) {
                simd_float3 p = simd_mul(_turn, simd_make_float4(v[0], v[1], v[2], 0)).xyz * (position ? _unit : 1);
                memcpy(to, &p, 12);
            } else { to[0] = v[0]; to[1] = 1 - v[1]; }
        }
        normals |= normal;
        if (!position && !normal && !color) places[[NSString stringWithFormat:@"TEXCOORD%ld", (long)one->set]] = @(coordinates++);
        [sources addObject:[SCNGeometrySource geometrySourceWithData:d semantic:position ? SCNGeometrySourceSemanticVertex : normal ? SCNGeometrySourceSemanticNormal : color ? SCNGeometrySourceSemanticColor : SCNGeometrySourceSemanticTexcoord
                                                         vectorCount:(NSInteger)corners.count floatComponents:YES componentsPerVector:(NSInteger)width bytesPerComponent:4 dataOffset:0 dataStride:(NSInteger)width * 4]];
    }
    NSMutableData *back = [NSMutableData dataWithLength:corners.count * 4];
    for (size_t i = 0; i < corners.count; i++) ((int32_t *)back.mutableBytes)[i] = corners.rows[i * corners.width];
    free(corners.rows);
    free(corners.table);
    if (!sources.count) return nil;
    made->from = back;
    if (!normals && [self option:SCNSceneSourceCreateNormalsIfAbsentKey or:NO]) {
        SCNGeometrySource *smooth = [self normalsFor:sources[0] from:back elements:elements];
        if (smooth) [sources insertObject:smooth atIndex:1];
    }
    made->sources = sources;
    made->elements = elements;
    made->symbols = symbols;
    made->channels = places;
    made->name = Name(geometry);
    _meshes[name] = made;
    return made;
}
/* Each position's normal: those of the triangles around it, the larger ones counting for more. */
- (SCNGeometrySource *)normalsFor:(SCNGeometrySource *)vertices from:(NSData *)from elements:(NSArray<SCNGeometryElement *> *)elements
{
    NSUInteger n = (NSUInteger)vertices.vectorCount;
    const float *v = vertices.data.bytes;
    const int32_t *f = from.bytes;
    int32_t last = 0;
    for (NSUInteger i = 0; i < n; i++) last = MAX(last, f[i]);
    NSMutableData *sums = [NSMutableData dataWithLength:((NSUInteger)last + 1) * sizeof(simd_float3)], *d = [NSMutableData dataWithLength:n * 12];
    simd_float3 *sum = sums.mutableBytes;
    void (^face)(uint32_t, uint32_t, uint32_t) = ^(uint32_t a, uint32_t b, uint32_t c) {
        simd_float3 p = simd_make_float3(v[a * 3], v[a * 3 + 1], v[a * 3 + 2]), q = simd_make_float3(v[b * 3], v[b * 3 + 1], v[b * 3 + 2]), r = simd_make_float3(v[c * 3], v[c * 3 + 1], v[c * 3 + 2]), up = simd_cross(q - p, r - p);
        sum[f[a]] += up;
        sum[f[b]] += up;
        sum[f[c]] += up;
    };
    for (SCNGeometryElement *e in elements) {
        const uint8_t *bytes = e.data.bytes;
        NSInteger size = e.bytesPerIndex;
        uint32_t (^at)(NSUInteger) = ^uint32_t(NSUInteger i) { return size == 1 ? bytes[i] : size == 2 ? ((const uint16_t *)(const void *)bytes)[i] : ((const uint32_t *)(const void *)bytes)[i]; };
        NSUInteger count = (NSUInteger)e.primitiveCount;
        if (e.primitiveType == SCNGeometryPrimitiveTypeTriangles) for (NSUInteger i = 0; i < count; i++) face(at(i * 3), at(i * 3 + 1), at(i * 3 + 2));
        else if (e.primitiveType == SCNGeometryPrimitiveTypeTriangleStrip) for (NSUInteger i = 0; i < count; i++) face(at(i + (i & 1)), at(i + 1 - (i & 1)), at(i + 2));
        else if (e.primitiveType == SCNGeometryPrimitiveTypePolygon)
            for (NSUInteger i = 0, start = count; i < count; start += at(i++)) for (NSUInteger k = 2; k < at(i); k++) face(at(start), at(start + k - 1), at(start + k));
        else return nil;
    }
    float *to = d.mutableBytes;
    for (NSUInteger i = 0; i < n; i++, to += 3) {
        simd_float3 up = sum[f[i]];
        if (simd_length(up) > 0) up = simd_normalize(up);
        memcpy(to, &up, 12);
    }
    return [SCNGeometrySource geometrySourceWithData:d semantic:SCNGeometrySourceSemanticNormal vectorCount:(NSInteger)n floatComponents:YES componentsPerVector:3 bytesPerComponent:4 dataOffset:0 dataStride:12];
}

#pragma mark Materials

/* Where an image is: as the file says, or, if nothing is there, by its name beside the file or in the folders that were given. */
- (NSURL *)imageURL:(xmlNodePtr)image
{
    NSString *said = Text(Child(image, "init_from"));
    if (!said.length) return nil;
    NSURL *url = [NSURL URLWithString:said relativeToURL:_url] ?: [NSURL URLWithString:[said stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] relativeToURL:_url];
    if (!url.scheme) url = [NSURL fileURLWithPath:url.path ?: said];
    url = url.absoluteURL;
    NSArray *folders = _options[SCNSceneSourceAssetDirectoryURLsKey];
    if (![folders isKindOfClass:NSArray.class]) folders = @[];
    BOOL there = url.isFileURL && [NSFileManager.defaultManager fileExistsAtPath:url.path], first = [self option:SCNSceneSourceOverrideAssetURLsKey or:NO];
    if (there && !first) return url;
    if (_url && !first) folders = [@[ _url.URLByDeletingLastPathComponent ] arrayByAddingObjectsFromArray:folders];
    for (NSURL *folder in folders) {
        NSURL *one = [folder isKindOfClass:NSURL.class] && folder.isFileURL && url.lastPathComponent.length ? [folder URLByAppendingPathComponent:url.lastPathComponent] : nil;
        if (one && [NSFileManager.defaultManager fileExistsAtPath:one.path]) return one;
    }
    return url;
}
static xmlNodePtr Parameter(xmlNodePtr profile, xmlNodePtr technique, NSString *name)
{
    for (int i = 0; i < 2; i++)
        for (xmlNodePtr n = (i ? technique : profile) ? (i ? technique : profile)->children : NULL; n; n = n->next)
            if (Is(n, "newparam") && [Attribute(n, "sid") isEqualToString:name]) return n;
    return NULL;
}
static SCNFilterMode FilterOf(NSString *s) { return [s hasPrefix:@"NEAREST"] ? SCNFilterModeNearest : [s isEqualToString:@"NONE"] ? SCNFilterModeNone : SCNFilterModeLinear; }
static SCNWrapMode WrapOf(NSString *s) { return [s isEqualToString:@"CLAMP"] ? SCNWrapModeClamp : [s isEqualToString:@"MIRROR"] ? SCNWrapModeMirror : [s isEqualToString:@"BORDER"] ? SCNWrapModeClampToBorder : SCNWrapModeRepeat; }
- (void)property:(SCNMaterialProperty *)p from:(xmlNodePtr)n profile:(xmlNodePtr)profile technique:(xmlNodePtr)technique linear:(BOOL)linear coordinates:(NSDictionary<NSString *, NSNumber *> *)coordinates
{
    if (!n) return;
    float c[4] = { 0, 0, 0, 1 };
    xmlNodePtr color = Child(n, "color"), texture = Child(n, "texture"), parameter = Child(n, "param");
    if (parameter) {
        parameter = Parameter(profile, technique, Attribute(parameter, "ref"));
        color = Child(parameter, "float4") ?: Child(parameter, "float3");
    }
    if (color) {
        if (Some(color, c, 4) < 3) return;
        simd_float4 v = simd_make_float4(c[0], c[1], c[2], c[3]);
        if (linear) for (int i = 0; i < 3; i++) v[i] = v[i] <= .0031308f ? v[i] * 12.92f : 1.055f * powf(v[i], 1 / 2.4f) - .055f;
        p.contents = FSCNExtendedSRGBA(v);
        p.mipFilter = SCNFilterModeNone;
        return;
    }
    if (!texture) return;
    NSString *name = Attribute(texture, "texture");
    xmlNodePtr sampler = Child(Parameter(profile, technique, name), "sampler2D");
    NSString *surface = Text(Child(sampler, "source")), *image = Text(Child(Child(Parameter(profile, technique, surface), "surface"), "init_from")) ?: Reference(Child(sampler, "instance_image"), "url") ?: name;
    p.contents = [self imageURL:[self find:image kind:"image"]];
    p.wrapS = WrapOf(Text(Child(sampler, "wrap_s")));
    p.wrapT = WrapOf(Text(Child(sampler, "wrap_t")));
    NSString *small = Text(Child(sampler, "minfilter")), *between = Text(Child(sampler, "mipfilter"));
    p.minificationFilter = FilterOf(small);
    p.magnificationFilter = FilterOf(Text(Child(sampler, "magfilter")));
    p.mipFilter = between ? FilterOf(between) : [small hasSuffix:@"MIPMAP_NEAREST"] ? SCNFilterModeNearest : SCNFilterModeLinear;
    p.mappingChannel = coordinates[Attribute(texture, "texcoord") ?: @""].integerValue;
}
- (SCNMaterial *)material:(NSString *)name coordinates:(NSDictionary *)coordinates
{
    xmlNodePtr n = [self find:name kind:"material"], effect = [self find:Reference(Child(n, "instance_effect"), "url") kind:"effect"], profile = Child(effect, "profile_COMMON"), technique = Child(profile, "technique");
    if (!n) return nil;
    NSString *key = [NSString stringWithFormat:@"%@ %@", name, coordinates.count ? coordinates : @""];
    if (_materials[key]) return _materials[key];
    SCNMaterial *m = [SCNMaterial material];
    m.name = Name(n);
    m.locksAmbientWithDiffuse = NO;
    xmlNodePtr model = NULL;
    NSDictionary *models = @{ @"phong": SCNLightingModelPhong, @"blinn": SCNLightingModelBlinn, @"lambert": SCNLightingModelLambert, @"constant": SCNLightingModelConstant };
    for (xmlNodePtr c = technique ? technique->children : NULL; c && !model; c = c->next)
        if (c->type == XML_ELEMENT_NODE && models[@((const char *)c->name)]) m.lightingModelName = models[@((const char *)(model = c)->name)];
    NSDictionary *properties = @{ @"emission": m.emission, @"ambient": m.ambient, @"diffuse": m.diffuse, @"specular": m.specular, @"transparent": m.transparent };
    for (NSString *which in properties) [self property:properties[which] from:Child(model, which.UTF8String) profile:profile technique:technique linear:[which isEqualToString:@"transparent"] coordinates:coordinates];
    if (model && Is(model, "constant") && !Child(model, "diffuse")) {      /* it shines, and nothing lights it */
        m.diffuse.contents = NSColor.blackColor;
        m.diffuse.mipFilter = SCNFilterModeNone;
    }
    if (Path(model, "reflective", "texture")) [self property:m.reflective from:Child(model, "reflective") profile:profile technique:technique linear:NO coordinates:coordinates];
    if ([Attribute(Child(model, "transparent"), "opaque") isEqualToString:@"RGB_ZERO"]) m.transparencyMode = SCNTransparencyModeRGBZero;
    xmlNodePtr transparency = Path(model, "transparency", "float"), shine = Path(model, "shininess", "float");
    if (transparency) m.transparency = Number(transparency, 1);
    if (shine) {        /* Blinn's is written as the highlight's width, phong's as an exponent */
        double x = Number(shine, 0), y = x > 1 || Is(model, "phong") ? x / 100 : x > 0 ? -log(x / .64893) / 3.3611 : 1;
        if (Is(model, "blinn") && x <= 1 && !(y > 0 && y < 1)) y = 1;
        m.shininess = x > 0 ? y : 1;
    }
    m.doubleSided = Truth(Extra(effect, NULL, "double_sided") ?: Extra(profile, NULL, "double_sided") ?: Extra(technique, NULL, "double_sided") ?: Extra(n, NULL, "double_sided"));
    /* what SceneKit writes beside COLLADA's own */
    xmlNodePtr lit = Extra(effect, "SceneKit", "litPerPixel"), locked = Extra(effect, "SceneKit", "ambient_diffuse_lock"), fresnel = Extra(effect, "SceneKit", "fresnelExponent"), strength = Extra(effect, "SceneKit", "intensities");
    if (lit) m.litPerPixel = Truth(lit);
    if (locked) m.locksAmbientWithDiffuse = Truth(locked);
    if (fresnel) m.fresnelExponent = Number(Child(fresnel, "float") ?: fresnel, 0);
    [self property:m.multiply from:Extra(technique, "SceneKit", "multiply") profile:profile technique:technique linear:NO coordinates:coordinates];
    [self property:m.normal from:Extra(technique, NULL, "bump") profile:profile technique:technique linear:NO coordinates:coordinates];
    NSDictionary *all = @{ @"emission": m.emission, @"ambient": m.ambient, @"diffuse": m.diffuse, @"specular": m.specular, @"transparent": m.transparent, @"reflective": m.reflective, @"multiply": m.multiply, @"bump": m.normal };
    for (NSString *which in all) {
        xmlNodePtr v = Path(strength, which.UTF8String, "float");
        if (v) [all[which] setIntensity:Number(v, 1)];
    }
    return _materials[key] = m;
}
/* A mesh as a geometry, with the materials that this use of it has. */
- (SCNGeometry *)geometry:(FSCNColladaMesh *)mesh instance:(xmlNodePtr)instance
{
    SCNGeometry *g = [SCNGeometry geometryWithSources:mesh->sources elements:mesh->elements];
    g.name = mesh->name;
    NSMutableDictionary<NSString *, SCNMaterial *> *bound = [NSMutableDictionary new];
    xmlNodePtr common = Path(instance, "bind_material", "technique_common");
    for (xmlNodePtr n = common ? common->children : NULL; n; n = n->next) {
        if (!Is(n, "instance_material")) continue;
        NSMutableDictionary *coordinates = [NSMutableDictionary new];
        for (xmlNodePtr v = n->children; v; v = v->next)
            if (Is(v, "bind_vertex_input") || Is(v, "bind")) coordinates[Attribute(v, "semantic") ?: @""] = mesh->channels[[NSString stringWithFormat:@"TEXCOORD%ld", (long)Whole(v, "input_set", 0)]];
        bound[Attribute(n, "symbol") ?: @""] = [self material:Reference(n, "target") coordinates:coordinates];
    }
    NSMutableArray *materials = [NSMutableArray new];
    if (bound.count) for (NSString *symbol in mesh->symbols) [materials addObject:bound[symbol] ?: [SCNMaterial material]];
    g.materials = materials;
    return g;
}

#pragma mark Cameras and lights

- (SCNCamera *)camera:(NSString *)name
{
    xmlNodePtr n = [self find:name kind:"camera"], common = Path(n, "optics", "technique_common"), way = Child(common, "perspective"), flat = Child(common, "orthographic");
    if (!n) return nil;
    SCNCamera *c = [SCNCamera camera];
    c.name = Name(n);
    c.zNear = Number(Child(way ?: flat, "znear"), 1) * _unit;
    c.zFar = Number(Child(way ?: flat, "zfar"), 100) * _unit;
    xmlNodePtr across = Child(way, "xfov"), up = Child(way, "yfov");
    if (flat) {
        c.usesOrthographicProjection = YES;
        c.orthographicScale = Number(Child(flat, "xmag"), 1) * Number(Child(flat, "ymag"), 1) * _unit;      /* (macOS: one times the other) */
    } else if (across) c.xFov = Number(across, 60);
    else if (up) c.yFov = Number(up, 60);
    return c;
}
- (SCNLight *)light:(NSString *)name
{
    xmlNodePtr n = [self find:name kind:"light"], common = Child(n, "technique_common"), kind = common ? common->children : NULL;
    if (!n) return nil;
    while (kind && kind->type != XML_ELEMENT_NODE) kind = kind->next;
    SCNLight *l = [SCNLight light];
    l.name = Name(n);
    l.type = !kind || Is(kind, "point") ? SCNLightTypeOmni : Is(kind, "ambient") ? SCNLightTypeAmbient : Is(kind, "directional") ? SCNLightTypeDirectional : Is(kind, "spot") ? SCNLightTypeSpot : SCNLightTypeOmni;
    float c[3];
    if (Some(Child(kind, "color") ?: Child(common, "color"), c, 3) == 3) l.color = FSCNExtendedSRGBA(simd_make_float4(simd_clamp(simd_make_float3(c[0], c[1], c[2]), 0, 1), 1));
    l.spotOuterAngle = Number(Child(kind, "falloff_angle"), (float)l.spotOuterAngle);
    xmlNodePtr v, shadow = Extra(n, "SceneKit", "shadow"), spot = Extra(n, "SceneKit", "spotParameters");
    if ((v = Extra(n, "SceneKit", "attenuationStart"))) l.attenuationStartDistance = Number(v, 0) * _unit;
    if ((v = Extra(n, "SceneKit", "attenuationEnd"))) l.attenuationEndDistance = Number(v, 0) * _unit;
    if ((v = Extra(n, "SceneKit", "attenuationFalloffExponent"))) l.attenuationFalloffExponent = Number(v, 2);
    if ((v = Extra(n, "SceneKit", "intensity"))) l.intensity = Number(v, 1000);
    if (spot) {
        l.spotOuterAngle = Number(Child(spot, "outerAngle"), (float)l.spotOuterAngle);
        l.spotInnerAngle = Number(Child(spot, "innerAngle"), (float)l.spotInnerAngle);
    }
    if (shadow) {
        float s[4];
        l.castsShadow = Truth(Child(shadow, "enable"));
        if (Some(Child(shadow, "color"), s, 4) == 4) l.shadowColor = FSCNExtendedSRGBA(simd_make_float4(s[0], s[1], s[2], s[3]));
        l.shadowRadius = Number(Child(shadow, "shadowRadius"), (float)l.shadowRadius);
        l.zNear = Number(Child(shadow, "zNear"), (float)l.zNear) * _unit;
        l.zFar = Number(Child(shadow, "zFar"), (float)l.zFar) * _unit;
        l.orthographicScale = Number(Child(shadow, "orthographicScale"), (float)l.orthographicScale) * _unit;
    }
    return l;
}

#pragma mark Nodes

/* A place in the file's axes and units, in the scene's. A camera and a light look along their own -Z in both: only the way to
 * them is turned. */
- (simd_float4x4)placed:(simd_float4x4)m looks:(BOOL)looks inside:(BOOL)inside
{
    m.columns[3].xyz *= _unit;
    if (!_turned) return m;
    if (!inside) m = simd_mul(_turn, m);
    return looks ? m : simd_mul(m, simd_transpose(_turn));
}
static BOOL Looks(xmlNodePtr n) { return Child(n, "instance_camera") || Child(n, "instance_light"); }
- (simd_float4x4)transformOf:(xmlNodePtr)n moving:(NSArray<FSCNChannelOfTime *> *)moving at:(double)time
{
    simd_float4x4 m = matrix_identity_float4x4;
    for (xmlNodePtr c = n->children; c; c = c->next) {
        NSInteger kind = StepOf(c);
        float v[16] = { 0 };
        if (kind < 0 || Some(c, v, steps[kind].count) < steps[kind].count) continue;
        for (FSCNChannelOfTime *one in moving) {
            if (one->element != c) continue;
            float now[64];
            [one get:now at:time];
            if (one->member >= 0) v[one->member] = now[0];
            else memcpy(v, now, MIN(steps[kind].count, one->values->each) * 4);
        }
        m = simd_mul(m, Step(kind, v));
    }
    return m;
}
- (void)attach:(id)what to:(SCNNode *)node alone:(BOOL)alone name:(NSString *)name
{
    SCNNode *at = node;
    if (!alone) {
        at = [SCNNode node];
        at.name = [what name] ?: name;
        [node addChildNode:at];
    }
    if ([what isKindOfClass:SCNCamera.class]) at.camera = what;
    else if ([what isKindOfClass:SCNLight.class]) at.light = what;
    else if ([what isKindOfClass:SCNGeometry.class]) at.geometry = what;
}
/* A controller's geometry, morphed and with bones, on a node. */
- (void)controller:(xmlNodePtr)instance on:(SCNNode *)node
{
    xmlNodePtr controller = [self find:Reference(instance, "url") kind:"controller"], skin = NULL, morph = NULL;
    NSString *base = nil;
    for (int deep = 0; controller && deep < 4; deep++) {
        xmlNodePtr own = Child(controller, "skin");
        if (own) skin = skin ?: own;
        else if ((own = Child(controller, "morph"))) morph = morph ?: own;
        base = Reference(own, "source");
        controller = [self find:base kind:"controller"];
    }
    FSCNColladaMesh *mesh = [self mesh:base];
    if (!mesh) return;
    SCNGeometry *geometry = [self geometry:mesh instance:instance];
    node.geometry = geometry;
    if (morph) {
        xmlNodePtr targets = Child(morph, "targets");
        NSArray *names = [self words:InputNamed(targets, @"MORPH_TARGET", NULL)];
        FSCNColladaNumbers *weights = [self numbers:InputNamed(targets, @"MORPH_WEIGHT", NULL)];
        NSMutableArray *all = [NSMutableArray new], *w = [NSMutableArray new];
        NSUInteger i = 0;
        for (NSString *name in names) {
            float weight = weights && i < weights->count ? ((const float *)weights->data.bytes)[i * weights->each] : 0;
            i++;
            SCNGeometry *target = [self target:name for:mesh];
            if (!target) continue;
            [all addObject:target];
            [w addObject:@(weight)];
        }
        if (all.count) {
            SCNMorpher *m = [SCNMorpher new];
            m.targets = all;
            m.calculationMode = [Attribute(morph, "method") isEqualToString:@"RELATIVE"] ? SCNMorpherCalculationModeAdditive : SCNMorpherCalculationModeNormalized;
            for (NSUInteger k = 0; k < w.count; k++) [m setWeight:[w[k] doubleValue] forTargetAtIndex:k];
            node.morpher = m;
        }
    }
    if (!skin) return;
    FSCNPending *p = [FSCNPending new];
    p->node = node;
    p->instance = instance;
    p->skin = skin;
    p->mesh = mesh;
    p->geometry = geometry;
    [_pending addObject:p];
}
/* Another mesh's positions, for the vertices of the one that it is a form of. */
- (SCNGeometry *)target:(NSString *)name for:(FSCNColladaMesh *)base
{
    xmlNodePtr geometry = [self find:name kind:"geometry"], mesh = Child(geometry, "mesh");
    FSCNColladaNumbers *positions = [self numbers:InputNamed(Child(mesh, "vertices"), @"POSITION", NULL)];
    if (!positions || positions->each != 3) return nil;
    NSUInteger n = base->from.length / 4;
    const int32_t *from = base->from.bytes;
    const float *v = positions->data.bytes;
    NSMutableData *d = [NSMutableData dataWithLength:n * 12];
    float *to = d.mutableBytes;
    for (NSUInteger i = 0; i < n; i++, to += 3) {
        if ((NSUInteger)from[i] >= positions->count) return nil;
        simd_float3 p = simd_mul(_turn, simd_make_float4(v[from[i] * 3], v[from[i] * 3 + 1], v[from[i] * 3 + 2], 0)).xyz * _unit;
        memcpy(to, &p, 12);
    }
    SCNGeometry *g = [SCNGeometry geometryWithSources:@[ [SCNGeometrySource geometrySourceWithData:d semantic:SCNGeometrySourceSemanticVertex vectorCount:(NSInteger)n floatComponents:YES componentsPerVector:3 bytesPerComponent:4 dataOffset:0 dataStride:12] ] elements:nil];
    g.materials = @[];
    g.name = Name(geometry);
    return g;
}
- (SCNNode *)node:(xmlNodePtr)n in:(BOOL)inside deep:(int)deep open:(NSMutableArray<NSValue *> *)open
{
    NSValue *this = [NSValue valueWithPointer:n];
    if (deep > mostNested || ++_made > mostNodes || [open containsObject:this]) return nil;
    [open addObject:this];
    SCNNode *node = [SCNNode node];
    NSString *name = Attribute(n, "id");
    node.name = NodeName(n);
    node._finchIdentifier = name;
    if (name && !_nodes[name]) _nodes[name] = node;
    if (![_ofElement objectForKey:this]) [_ofElement setObject:node forKey:this];
    BOOL looks = Looks(n);
    node.simdTransform = [self placed:[self transformOf:n moving:nil at:0] looks:looks inside:inside];
    xmlNodePtr v;
    if ((v = Extra(n, "SceneKit", "opacity"))) node.opacity = Number(v, 1);
    if ((v = Extra(n, "SceneKit", "visibility"))) node.hidden = !Truth(v);
    NSUInteger cameras = 0, lights = 0, geometries = 0;
    for (v = n->children; v; v = v->next) {
        cameras += Is(v, "instance_camera");
        lights += Is(v, "instance_light");
        geometries += Is(v, "instance_geometry") || Is(v, "instance_controller");
    }
    for (v = n->children; v; v = v->next) {
        NSString *what = Reference(v, "url");
        SCNNode *below = nil;
        id one = nil;
        if (Is(v, "instance_camera") && (one = [self camera:what])) [self attach:one to:node alone:cameras == 1 name:what];
        else if (Is(v, "instance_light") && (one = [self light:what])) [self attach:one to:node alone:lights == 1 name:what];
        else if (Is(v, "instance_geometry")) {
            FSCNColladaMesh *mesh = [self mesh:what];
            if (mesh) [self attach:[self geometry:mesh instance:v] to:node alone:geometries == 1 name:what];
        } else if (Is(v, "instance_controller")) {
            SCNNode *at = node;
            if (geometries > 1) {
                at = [SCNNode node];
                at.name = what;
                [node addChildNode:at];
            }
            [self controller:v on:at];
        } else if (Is(v, "instance_node")) below = [self find:what kind:"node"] ? [self node:[self find:what kind:"node"] in:looks deep:deep + 1 open:open] : nil;
        else if (Is(v, "node")) below = [self node:v in:looks deep:deep + 1 open:open];
        if (below) [node addChildNode:below];
    }
    [open removeLastObject];
    return node;
}

#pragma mark Bones

/* The nodes from one down, by the names that skins have for them. */
static NSDictionary<NSString *, SCNNode *> *Joints(SCNNode *top, NSDictionary<NSString *, NSString *> *sids)
{
    NSMutableDictionary *all = [NSMutableDictionary new];
    [top enumerateHierarchyUsingBlock:^(SCNNode *n, BOOL *stop) {
        NSString *sid = n._finchIdentifier ? sids[n._finchIdentifier] : nil;
        if (sid && !all[sid]) all[sid] = n;
    }];
    return all;
}
- (void)skin:(FSCNPending *)p joints:(NSDictionary<NSString *, SCNNode *> *)everywhere sids:(NSDictionary *)sids
{
    xmlNodePtr joints = Child(p->skin, "joints"), weighted = Child(p->skin, "vertex_weights"), jointInput = NULL, weightInput = NULL;
    NSArray<NSString *> *names = [self words:InputNamed(joints, @"JOINT", NULL)];
    FSCNColladaNumbers *binds = [self numbers:InputNamed(joints, @"INV_BIND_MATRIX", NULL)];
    InputNamed(weighted, @"JOINT", &jointInput);
    FSCNColladaNumbers *weights = [self numbers:InputNamed(weighted, @"WEIGHT", &weightInput)];
    if (!names.count || names.count > UINT16_MAX || !binds || binds->each != 16 || binds->count < names.count || !weights || !jointInput) return;
    SCNNode *skeleton = nil;
    for (xmlNodePtr s = p->instance->children; s && !skeleton; s = s->next)
        if (Is(s, "skeleton")) {
            NSString *t = Text(s);
            if ([t hasPrefix:@"#"]) skeleton = _nodes[[t substringFromIndex:1]];
        }
    NSDictionary<NSString *, SCNNode *> *below = skeleton ? Joints(skeleton, sids) : nil;
    NSMutableArray *bones = [NSMutableArray new], *inverse = [NSMutableArray new];
    NSUInteger i = 0;
    for (NSString *name in names) {
        SCNNode *bone = below[name] ?: everywhere[name] ?: _nodes[name];
        if (!bone) return;
        [bones addObject:bone];
        simd_float4x4 m = Rows((const float *)binds->data.bytes + i++ * 16);
        [inverse addObject:[NSValue valueWithSCNMatrix4:Matrix4([self placed:m looks:NO inside:NO])]];
    }
    if (!skeleton) {        /* the bone that has none above it */
        skeleton = bones[0];
        NSSet *all = [NSSet setWithArray:bones];
        for (SCNNode *up = skeleton.parentNode; up; up = up.parentNode) if ([all containsObject:up]) skeleton = up;
    }
    /* each vertex's bones, as many as the vertex with the most has */
    NSInteger stride = 0, jointAt = Whole(jointInput, "offset", 0), weightAt = Whole(weightInput, "offset", 1);
    for (xmlNodePtr n = weighted->children; n; n = n->next) if (Is(n, "input")) stride = MAX(stride, Whole(n, "offset", 0) + 1);
    NSData *counts = Indexes(Child(weighted, "vcount")), *values = Indexes(Child(weighted, "v"));
    const int32_t *c = counts.bytes, *v = values.bytes, *from = p->mesh->from.bytes;
    NSUInteger given = counts.length / 4, total = values.length / 4, vertices = p->mesh->from.length / 4, most = 0;
    if (stride < 1 || stride > 64 || jointAt < 0 || weightAt < 0 || jointAt >= stride || weightAt >= stride) return;
    NSMutableData *starts = [NSMutableData dataWithLength:(given + 1) * sizeof(NSUInteger)];
    NSUInteger *start = starts.mutableBytes;
    for (NSUInteger k = 0; k < given; k++) {
        if (c[k] < 0 || (start[k + 1] = start[k] + (NSUInteger)c[k]) * (NSUInteger)stride > total) return;
        most = MAX(most, (NSUInteger)c[k]);
    }
    most = MIN(MAX(most, 1u), (NSUInteger)mostInfluences);
    NSMutableData *w = [NSMutableData dataWithLength:vertices * most * 4], *b = [NSMutableData dataWithLength:vertices * most * 2];
    for (NSUInteger k = 0; k < vertices; k++) {
        NSUInteger at = (NSUInteger)from[k];
        if (at >= given) return;
        float sum = 0, *ow = (float *)w.mutableBytes + k * most;
        uint16_t *ob = (uint16_t *)b.mutableBytes + k * most;
        for (NSUInteger one = 0; one < MIN((NSUInteger)c[at], most); one++) {
            const int32_t *pair = v + (start[at] + one) * (NSUInteger)stride;
            int32_t joint = pair[jointAt], weight = pair[weightAt];
            if (joint < 0 || weight < 0 || (NSUInteger)joint >= names.count || (NSUInteger)weight >= weights->count) continue;
            ob[one] = (uint16_t)joint;
            sum += ow[one] = MAX(((const float *)weights->data.bytes)[(NSUInteger)weight * weights->each], 0);
        }
        if (sum > 0) for (NSUInteger one = 0; one < most; one++) ow[one] /= sum;
    }
    SCNGeometrySource *ws = [SCNGeometrySource geometrySourceWithData:w semantic:SCNGeometrySourceSemanticBoneWeights vectorCount:(NSInteger)vertices floatComponents:YES componentsPerVector:(NSInteger)most bytesPerComponent:4 dataOffset:0 dataStride:(NSInteger)most * 4];
    SCNGeometrySource *bs = [SCNGeometrySource geometrySourceWithData:b semantic:SCNGeometrySourceSemanticBoneIndices vectorCount:(NSInteger)vertices floatComponents:NO componentsPerVector:(NSInteger)most bytesPerComponent:2 dataOffset:0 dataStride:(NSInteger)most * 2];
    SCNSkinner *skinner = [SCNSkinner skinnerWithBaseGeometry:p->geometry bones:bones boneInverseBindTransforms:inverse boneWeights:ws boneIndices:bs];
    float shape[16];
    if (Some(Child(p->skin, "bind_shape_matrix"), shape, 16) == 16) skinner.baseGeometryBindTransform = Matrix4([self placed:Rows(shape) looks:NO inside:NO]);
    skinner.skeleton = skeleton;
    p->node.skinner = skinner;
}

#pragma mark Animations

/* What a channel moves, by the way that its target gives: "node/sid.X", "node/sid(3)", "node/sid". */
- (FSCNChannelOfTime *)channel:(xmlNodePtr)channel node:(xmlNodePtr *)node
{
    NSArray<NSString *> *way = [Attribute(channel, "target") componentsSeparatedByString:@"/"];
    xmlNodePtr sampler = [self find:Reference(channel, "source") kind:"sampler"], n = way.count == 2 ? [self find:way[0] kind:"node"] : NULL;
    if (!sampler || !n) return nil;
    NSString *sid = way[1], *part = nil;
    NSRange cut = [sid rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@".("]];
    if (cut.location != NSNotFound) {
        part = [sid substringFromIndex:cut.location];
        sid = [sid substringToIndex:cut.location];
    }
    FSCNChannelOfTime *c = [FSCNChannelOfTime new];
    for (xmlNodePtr e = n->children; e && !c->element; e = e->next) if (StepOf(e) >= 0 && [Attribute(e, "sid") isEqualToString:sid]) c->element = e;
    if (!c->element) return nil;
    NSUInteger count = steps[StepOf(c->element)].count;
    c->member = -1;
    if ([part hasPrefix:@"."]) {
        c->member = [@[ @".X", @".Y", @".Z", @".ANGLE" ] indexOfObject:part.uppercaseString] == NSNotFound ? -2 : (NSInteger)[@[ @".X", @".Y", @".Z", @".ANGLE" ] indexOfObject:part.uppercaseString];
    } else if (part) {
        int row = -1, column = -1;
        int read = sscanf(part.UTF8String, "(%d)(%d)", &row, &column);
        c->member = read == 2 && row >= 0 && row < 4 && column >= 0 && column < 4 ? column * 4 + row : read == 1 && row >= 0 ? row : -2;      /* (COLLADA: a matrix's column comes first) */
    }
    if (c->member < -1 || c->member >= (NSInteger)count) return nil;
    FSCNColladaNumbers *times = [self numbers:InputNamed(sampler, @"INPUT", NULL)], *values = [self numbers:InputNamed(sampler, @"OUTPUT", NULL)];
    if (!times || !values || times->each != 1 || values->each > 64 || (c->member < 0 ? values->each < count : values->each < 1)) return nil;
    NSUInteger both = MIN(times->count, values->count);
    const float *t = times->data.bytes;
    for (NSUInteger i = 0; i < both; i++) if (t[i] < 0 || t[i] > 1e6f || (i && t[i] < t[i - 1])) return nil;
    c->times = [times->data subdataWithRange:NSMakeRange(0, both * 4)];
    c->values = values;
    *node = n;
    return c;
}
static NSString *NameInPath(xmlNodePtr n) { return NodeName(n) ?: Attribute(n, "id"); }
/* One node's movements as one animation: of the property that moves, or, if more than one does, of the whole transform. */
- (CAAnimation *)animate:(xmlNodePtr)n channels:(NSArray<FSCNChannelOfTime *> *)channels
{
    NSMutableIndexSet *kinds = [NSMutableIndexSet new];
    NSMutableOrderedSet<NSNumber *> *union_ = [NSMutableOrderedSet new];
    NSUInteger all = 0;
    double last = 0, from = INFINITY, to = 0;       /* the end, and the time in which something turns */
    for (FSCNChannelOfTime *c in channels) {
        NSInteger kind = StepOf(c->element);
        [kinds addIndex:(NSUInteger)kind];
        BOOL turns = kind == 1 || kind == 4;
        const float *t = c->times.bytes;
        for (NSUInteger i = 0; i < c->times.length / 4; i++) {
            if (turns) {
                from = MIN(from, t[i]);
                to = MAX(to, t[i]);
            }
            [union_ addObject:@(t[i])];
            last = MAX(last, t[i]);
        }
    }
    for (xmlNodePtr c = n->children; c; c = c->next) all += StepOf(c) >= 0 && [channels indexOfObjectPassingTest:^BOOL(FSCNChannelOfTime *one, NSUInteger i, BOOL *stop) { return StepOf(one->element) == StepOf(c); }] != NSNotFound;
    NSUInteger kind = kinds.count == 1 ? kinds.firstIndex : 3;
    BOOL oneElement = all == 1;
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithArray:[union_.array sortedArrayUsingSelector:@selector(compare:)]];
    if (to > from && (to - from) * framesPerSecond < mostSamples) {       /* turns don't go straight: they are given for each frame */
        for (NSUInteger i = 1; from + (double)i / framesPerSecond < to - 1e-4; i++) [times addObject:@(from + (double)i / framesPerSecond)];
        [times sortUsingSelector:@selector(compare:)];
        for (NSUInteger i = times.count; i-- > 1; ) if (times[i].doubleValue - times[i - 1].doubleValue < 1e-4) [times removeObjectAtIndex:i];
    }
    if (times.count > mostSamples) return nil;
    CAKeyframeAnimation *k = [CAKeyframeAnimation animation];
    NSString *path = @"transform", *parts = nil;
    if (kind == 0 && oneElement) path = @"translation";
    else if (kind == 2 && oneElement && !_turned) path = @"scale";
    else if (kind == 1 && !_turned) path = @"quaternion";
    else kind = 3;
    if (kind != 1 && kind != 3 && channels.count == 1 && channels[0]->member >= 0 && !_turned) parts = @[ @"x", @"y", @"z" ][(NSUInteger)MIN(channels[0]->member, 2)];
    BOOL looks = Looks(n);
    NSMutableArray *values = [NSMutableArray new], *at = [NSMutableArray new];
    for (NSNumber *time in times) {
        float v[64] = { 0 };
        if (kind == 0 || kind == 2) {
            Some(channels[0]->element, v, 3);
            for (FSCNChannelOfTime *c in channels) {
                float now[64];
                [c get:now at:time.doubleValue];
                if (c->member >= 0) v[c->member] = now[0];
                else memcpy(v, now, 12);
            }
            simd_float3 p = simd_make_float3(v[0], v[1], v[2]);
            if (kind == 0) p = simd_mul(_turn, simd_make_float4(p, 0)).xyz * _unit;
            [values addObject:parts ? @(p[channels[0]->member]) : [NSValue valueWithSCNVector3:SCNVector3Make(p.x, p.y, p.z)]];
        } else {
            simd_float4x4 m = [self placed:[self transformOf:n moving:channels at:time.doubleValue] looks:looks inside:Looks(n->parent)];
            if (kind == 1) {
                simd_float4 q = FSCNMatrixQuaternion(m);
                if (values.count && simd_dot(q, simd_make_float4((float)[values.lastObject SCNVector4Value].x, (float)[values.lastObject SCNVector4Value].y, (float)[values.lastObject SCNVector4Value].z, (float)[values.lastObject SCNVector4Value].w)) < 0) q = -q;
                [values addObject:[NSValue valueWithSCNVector4:SCNVector4Make(q.x, q.y, q.z, q.w)]];
            } else [values addObject:[NSValue valueWithSCNMatrix4:Matrix4(m)]];
        }
        [at addObject:@(last > 0 ? time.doubleValue / last : 0)];
    }
    NSString *name = NameInPath(n);
    k.keyPath = [NSString stringWithFormat:@"%@%@%@", name ? [NSString stringWithFormat:@"/%@.", name] : @"", path, parts ? [@"." stringByAppendingString:parts] : @""];
    k.values = values;
    k.keyTimes = at;
    k.duration = last;
    k.fillMode = kCAFillModeBoth;
    return k;
}
/* An <animation> and those in it. taken: the elements whose movements are in an animation already. */
- (CAAnimationGroup *)animation:(xmlNodePtr)n all:(NSMapTable<NSValue *, NSMutableArray *> *)all taken:(NSMutableSet<NSValue *> *)taken nodes:(NSMutableArray<NSValue *> *)nodes deep:(int)deep
{
    if (deep > mostNested) return nil;
    NSMutableArray<CAAnimation *> *parts = [NSMutableArray new];
    NSMutableOrderedSet<NSValue *> *moved = [NSMutableOrderedSet new];
    NSMapTable<NSValue *, NSMutableArray *> *own = [NSMapTable strongToStrongObjectsMapTable];
    for (xmlNodePtr c = n->children; c; c = c->next) {
        if (Is(c, "animation")) {
            CAAnimation *one = [self animation:c all:all taken:taken nodes:nodes deep:deep + 1];
            if (one) [parts addObject:one];
        } else if (Is(c, "channel")) {
            xmlNodePtr what = NULL;
            FSCNChannelOfTime *channel = [self channel:c node:&what];
            if (!channel) continue;
            NSValue *key = [NSValue valueWithPointer:what];
            [moved addObject:key];
            if (![own objectForKey:key]) [own setObject:[NSMutableArray new] forKey:key];
            [[own objectForKey:key] addObject:channel];
        }
    }
    for (NSValue *key in moved) {
        if ([taken containsObject:key]) continue;
        if (all) [taken addObject:key];
        CAAnimation *one = [self animate:key.pointerValue channels:[all objectForKey:key] ?: [own objectForKey:key]];
        if (!one) continue;
        [parts addObject:one];
        [nodes addObject:key];
    }
    if (all && !parts.count) return nil;
    CAAnimationGroup *g = [CAAnimationGroup animation];
    g.animations = parts;
    for (CAAnimation *one in parts) g.duration = MAX(g.duration, one.duration);
    g.fillMode = kCAFillModeBoth;
    return g;
}
- (void)gather:(xmlNodePtr)n into:(NSMapTable<NSValue *, NSMutableArray *> *)all deep:(int)deep
{
    for (xmlNodePtr c = n->children; c && deep <= mostNested; c = c->next) {
        if (Is(c, "animation")) [self gather:c into:all deep:deep + 1];
        else if (Is(c, "channel")) {
            xmlNodePtr what = NULL;
            FSCNChannelOfTime *channel = [self channel:c node:&what];
            if (!channel) continue;
            NSValue *key = [NSValue valueWithPointer:what];
            if (![all objectForKey:key]) [all setObject:[NSMutableArray new] forKey:key];
            [[all objectForKey:key] addObject:channel];
        }
    }
}
static NSString *UnnamedKey(void)
{
    static _Atomic unsigned count;
    return [NSString stringWithFormat:@"unnamed animation #%u", count++];
}
/* The lowest node that has both in it (or is one of them). */
- (SCNNode *)lowestOf:(SCNNode *)a and:(SCNNode *)b
{
    if (!a || !b) return a ?: b;
    while (a && ![self node:a has:b]) a = a.parentNode;
    return a;
}
- (void)animate:(SCNScene *)scene
{
    NSString *way = _options[SCNSceneSourceAnimationImportPolicyKey];
    if ([way isEqual:SCNSceneSourceAnimationImportPolicyDoNotPlay]) return;
    BOOL once = [way isEqual:SCNSceneSourceAnimationImportPolicyPlay], timed = [way isEqual:SCNSceneSourceAnimationImportPolicyPlayUsingSceneTimeBase];
    NSMapTable *all = [NSMapTable strongToStrongObjectsMapTable];
    for (xmlNodePtr l = _root->children; l; l = l->next) if (Is(l, "library_animations")) [self gather:l into:all deep:0];
    if (!all.count) return;
    NSMutableSet *taken = [NSMutableSet new];
    NSMutableArray<CAAnimationGroup *> *groups = [NSMutableArray new];
    NSMutableArray<SCNNode *> *on = [NSMutableArray new];       /* the lowest node that has all that each of them moves */
    NSMutableArray<NSString *> *keys = [NSMutableArray new];
    for (xmlNodePtr l = _root->children; l; l = l->next) {
        if (!Is(l, "library_animations")) continue;
        for (xmlNodePtr n = l->children; n; n = n->next) {
            if (!Is(n, "animation")) continue;
            NSMutableArray<NSValue *> *moved = [NSMutableArray new];
            CAAnimationGroup *g = [self animation:n all:all taken:taken nodes:moved deep:0];
            SCNNode *low = nil;
            for (NSValue *key in moved) low = [self lowestOf:low and:[_ofElement objectForKey:key]];
            if (!g || !low) continue;
            [groups addObject:g];
            [on addObject:low];
            [keys addObject:Attribute(n, "id") ?: UnnamedKey()];
        }
    }
    /* what moves one skeleton is one animation */
    NSMutableOrderedSet<SCNNode *> *skeletons = [NSMutableOrderedSet new];
    for (FSCNPending *p in _pending) if (p->node.skinner.skeleton) [skeletons addObject:p->node.skinner.skeleton];
    for (SCNNode *skeleton in skeletons) {
        NSIndexSet *its = [on indexesOfObjectsPassingTest:^BOOL(SCNNode *n, NSUInteger i, BOOL *stop) { return [self node:skeleton has:n]; }];
        if (its.count < 2) continue;
        CAAnimationGroup *g = [CAAnimationGroup animation];
        g.animations = [groups objectsAtIndexes:its];
        for (CAAnimation *one in g.animations) g.duration = MAX(g.duration, one.duration);
        g.fillMode = kCAFillModeBoth;
        SCNNode *low = nil;
        for (SCNNode *n in [on objectsAtIndexes:its]) low = [self lowestOf:low and:n];
        [groups removeObjectsAtIndexes:its];
        [on removeObjectsAtIndexes:its];
        [keys removeObjectsAtIndexes:its];
        [groups addObject:g];
        [on addObject:low];
        [keys addObject:UnnamedKey()];
    }
    double end = 0;
    for (NSUInteger i = 0; i < groups.count; i++) {
        CAAnimationGroup *g = groups[i];
        g.repeatCount = once || timed ? 0 : INFINITY;
        g.usesSceneTimeBase = timed;
        g.removedOnCompletion = !timed;
        end = MAX(end, g.duration);
        [on[i] addAnimation:g forKey:keys[i]];
    }
    if (timed) [scene setAttribute:@(end) forKey:SCNSceneEndTimeAttributeKey];
}
- (BOOL)node:(SCNNode *)top has:(SCNNode *)n
{
    while (n && n != top) n = n.parentNode;
    return n != nil;
}

#pragma mark Scenes

- (SCNVector3)up
{
    NSString *up = Text(Path(_root, "asset", "up_axis"));
    return _turned || ![@[ @"X_UP", @"Z_UP" ] containsObject:up ?: @""] ? SCNVector3Make(0, 1, 0) : [up isEqualToString:@"X_UP"] ? SCNVector3Make(1, 0, 0) : SCNVector3Make(0, 0, 1);
}
- (SCNScene *)scene
{
    xmlNodePtr visual = [self find:Reference(Path(_root, "scene", "instance_visual_scene"), "url") kind:"visual_scene"];
    if (!visual) return nil;
    _materials = [NSMutableDictionary new];
    _nodes = [NSMutableDictionary new];
    _pending = [NSMutableArray new];
    _ofElement = [NSMapTable strongToStrongObjectsMapTable];
    _made = 0;
    SCNScene *scene = [SCNScene scene];
    [scene setAttribute:[NSValue valueWithSCNVector3:self.up] forKey:SCNSceneUpAxisAttributeKey];
    for (xmlNodePtr n = visual->children; n; n = n->next) {
        SCNNode *one = Is(n, "node") ? [self node:n in:NO deep:0 open:[NSMutableArray new]] : nil;
        if (one) [scene.rootNode addChildNode:one];
    }
    if (_pending.count) {
        NSMutableDictionary<NSString *, NSString *> *sids = [NSMutableDictionary new];
        for (NSString *name in _nodes) sids[name] = Attribute([self find:name kind:"node"], "sid");
        NSDictionary *joints = Joints(scene.rootNode, sids);
        for (FSCNPending *p in _pending) [self skin:p joints:joints sids:sids];
    }
    [self animate:scene];
    _pending = nil;
    _ofElement = nil;
    return scene;
}

#pragma mark Entries

/* A scene made with these options; the entries are always made with the options that the file was opened with. */
- (SCNScene *)sceneWithOptions:(NSDictionary *)options
{
    NSDictionary *kept = _options;
    id materials = _materials, nodes = _nodes;
    [self setOptions:options];
    SCNScene *scene = [self scene];
    [self setOptions:kept];
    _materials = materials;
    _nodes = nodes;
    return scene;
}
- (id)propertyForKey:(NSString *)key
{
    xmlNodePtr asset = Child(_root, "asset"), unit = Child(asset, "unit");
    if ([key isEqualToString:SCNSceneSourceAssetContributorsKey]) {
        NSMutableArray *all = [NSMutableArray new];
        for (xmlNodePtr n = asset ? asset->children : NULL; n; n = n->next) {
            if (!Is(n, "contributor")) continue;
            NSMutableDictionary *one = [NSMutableDictionary new];
            one[SCNSceneSourceAssetAuthorKey] = Text(Child(n, "author"));
            one[SCNSceneSourceAssetAuthoringToolKey] = Text(Child(n, "authoring_tool"));
            [all addObject:one];
        }
        return all.count ? all : nil;
    }
    if ([key isEqualToString:SCNSceneSourceAssetCreatedDateKey] || [key isEqualToString:SCNSceneSourceAssetModifiedDateKey]) {
        NSString *text = Text(Child(asset, key.UTF8String));
        NSISO8601DateFormatter *f = [NSISO8601DateFormatter new];
        NSDate *date = text ? [f dateFromString:text] : nil;
        if (text && !date) {        /* many programs leave the time zone out */
            f.formatOptions &= ~(NSISO8601DateFormatOptions)NSISO8601DateFormatWithTimeZone;
            date = [f dateFromString:[text componentsSeparatedByString:@"."][0]];
        }
        return date;
    }
    if ([key isEqualToString:SCNSceneSourceAssetUpAxisKey]) {
        NSString *up = Text(Child(asset, "up_axis"));
        return !asset ? nil : [up isEqualToString:@"X_UP"] ? @"1.0 0.0 0.0" : [up isEqualToString:@"Z_UP"] ? @"0.0 0.0 1.0" : @"0.0 1.0 0.0";
    }
    if ([key isEqualToString:SCNSceneSourceAssetUnitKey] && unit) {
        NSMutableDictionary *d = [NSMutableDictionary new];
        d[SCNSceneSourceAssetUnitNameKey] = Attribute(unit, "name");
        NSString *meter = Attribute(unit, "meter");
        d[SCNSceneSourceAssetUnitMeterKey] = @(meter ? meter.doubleValue : 1);
        return d;
    }
    return nil;
}
static const struct { const char *element; } listed[] = { { "geometry" }, { "material" }, { "node" }, { "light" }, { "camera" }, { "image" }, { "animation" } };
static NSString *ListOf(Class class)
{
    NSUInteger i = [@[ SCNGeometry.class, SCNMaterial.class, SCNNode.class, SCNLight.class, SCNCamera.class, NSImage.class, CAAnimation.class ] indexOfObject:class];
    return i == NSNotFound ? nil : @(listed[i].element);
}
/* The names of the elements of a kind, in the file's order. */
- (NSArray<NSString *> *)namesOf:(NSString *)kind
{
    NSMutableArray *all = [NSMutableArray new];
    NSString *library = [NSString stringWithFormat:@"library_%@", [kind isEqualToString:@"geometry"] ? @"geometries" : [kind stringByAppendingString:@"s"]];
    BOOL nodes = [kind isEqualToString:@"node"];
    if (nodes) (void)self.library;
    for (xmlNodePtr n = _root->children; n; ) {
        BOOL here = Is(n, kind.UTF8String), enter = n->type == XML_ELEMENT_NODE && (here ? nodes : Is(n, library.UTF8String) || (nodes && (Is(n, "library_visual_scenes") || Is(n, "visual_scene"))));
        NSString *name = here ? Attribute(n, "id") : nil;
        if (name.length && [_named objectForKey:name].pointerValue == n && (!nodes || _libraryNodes[name])) [all addObject:name];
        if (enter && n->children) n = n->children;
        else {
            while (n && n != _root && !n->next) n = n->parent;
            n = !n || n == _root ? NULL : n->next;
        }
    }
    return all;
}
/* The scene that the nodes among the entries belong to. */
- (SCNScene *)library
{
    if (!_library) {
        NSDictionary *options = _options;
        NSMutableDictionary *still = [options mutableCopy] ?: [NSMutableDictionary new];
        still[SCNSceneSourceAnimationImportPolicyKey] = SCNSceneSourceAnimationImportPolicyDoNotPlay;
        _options = still;
        _library = [self scene];
        _options = options;
        _libraryNodes = _nodes ?: @{};
    }
    return _library;
}
- (NSArray<NSString *> *)identifiersOf:(Class)class
{
    NSString *kind = ListOf(class);
    return kind ? [self namesOf:kind] : @[];
}
- (id)entry:(NSString *)name of:(Class)class
{
    NSString *kind = ListOf(class);
    if (!kind || ![self find:name kind:kind.UTF8String]) return nil;
    NSString *key = [NSString stringWithFormat:@"%@ %@", kind, name];
    if (_entries[key]) return _entries[key];
    id made = nil;
    (void)self.library;
    if (class == SCNNode.class) made = _libraryNodes[name];
    else if (class == SCNGeometry.class) {
        FSCNColladaMesh *mesh = [self mesh:name];
        made = mesh ? [self geometry:mesh instance:NULL] : nil;
    } else if (class == SCNMaterial.class) {
        if (!_materials) _materials = [NSMutableDictionary new];
        made = [self material:name coordinates:@{}];
    } else if (class == SCNLight.class) made = [self light:name];
    else if (class == SCNCamera.class) made = [self camera:name];
    else if (class == CAAnimation.class) made = [self animation:[self find:name kind:"animation"] all:nil taken:nil nodes:[NSMutableArray new] deep:0];
    else {
        NSURL *url = [self imageURL:[self find:name kind:"image"]];
        made = url.isFileURL ? [[NSImage alloc] initWithContentsOfURL:url] : nil;
    }
    _entries[key] = made;
    return made;
}
- (NSArray *)entriesPassing:(BOOL (NS_NOESCAPE ^)(id, NSString *, BOOL *))test
{
    NSMutableArray *all = [NSMutableArray new];
    BOOL stop = NO;
    for (Class class in @[ CAAnimation.class, SCNGeometry.class, SCNMaterial.class, SCNNode.class, SCNLight.class, SCNCamera.class, NSImage.class ])
        for (NSString *name in [self identifiersOf:class]) {
            id entry = [self entry:name of:class];
            if (entry && test(entry, name, &stop)) [all addObject:entry];
            if (stop) return all;
        }
    return all;
}
@end
