/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Libraries of compiled shaders (.metallib files, which hold a module of AIR for each
 * function) on the software Metal device, their functions, and what's said about functions'
 * parameters: reflection and argument encoders.
 */
#import "MTLSoft.h"
#import <CommonCrypto/CommonDigest.h>
#include "MTLTables.inc"

/* A name or a number for each value given. (MTLMethods.m) */
NSDictionary *FinchMTLConstantValues(MTLFunctionConstantValues *values);

NSError *
FinchMTLError(NSErrorDomain domain, NSInteger code, NSString *what)
{
    return [NSError errorWithDomain:domain code:code userInfo:@{NSLocalizedDescriptionKey : what}];
}
#define FAIL(domain, code, ...)                                            \
    do {                                                                   \
        if (error)                                                         \
            *error = FinchMTLError(domain, code, [NSString stringWithFormat:__VA_ARGS__]); \
        return nil;                                                        \
    } while (0)

/* --- types --- */

/* "float4", "packed_float3", "texture2d<float, sample>", "array<sampler, 2>"... */
static MTLDataType
data_type(NSString *name)
{
    if ([name hasPrefix:@"array<"])
        name = [name substringFromIndex:6];
    static const struct { const char *name; MTLDataType type; } objects[] = {{"command_buffer", MTLDataTypeIndirectCommandBuffer}, {"render_pipeline_state", MTLDataTypeRenderPipeline},
        {"compute_pipeline_state", MTLDataTypeComputePipeline}, {"depth_stencil_state", MTLDataTypeDepthStencilState}, {"visible_function_table", MTLDataTypeVisibleFunctionTable}};
    for (size_t i = 0; i < sizeof objects / sizeof *objects; i++)
        if ([name hasPrefix:@(objects[i].name)])
            return objects[i].type;
    if ([name hasPrefix:@"texture"] || [name hasPrefix:@"depth"])
        return MTLDataTypeTexture;
    if ([name hasPrefix:@"sampler"])
        return MTLDataTypeSampler;
    if ([name hasPrefix:@"packed_"])
        name = [name substringFromIndex:7];
    for (size_t i = 0; i < sizeof data_types / sizeof *data_types; i++)
        if (!strcasecmp(data_types[i].name + strlen("MTLDataType"), name.UTF8String))
            return (MTLDataType)data_types[i].type;
    return MTLDataTypeStruct;
}

static unsigned
type_size(MTLDataType type, BOOL align)
{
    for (size_t i = 0; i < sizeof data_types / sizeof *data_types; i++)
        if (data_types[i].type == (int)type)
            return align ? data_types[i].align : data_types[i].size;
    return 0;
}

/* One letter for what an argument buffer holds. */
static char
type_kind(MTLDataType type)
{
    switch (type) {
    case MTLDataTypePointer: return 'b';
    case MTLDataTypeTexture: return 't';
    case MTLDataTypeSampler: return 's';
    case MTLDataTypeIndirectCommandBuffer: return 'i';
    case MTLDataTypeRenderPipeline: return 'r';
    case MTLDataTypeComputePipeline: return 'k';
    case MTLDataTypeDepthStencilState: return 'd';
    case MTLDataTypeVisibleFunctionTable: return 'v';
    default: return 'c';
    }
}

static MTLTextureType
texture_type(NSString *name)
{
    static const struct { const char *name; MTLTextureType type; } types[] = {
        {"texture1d_array", MTLTextureType1DArray}, {"texture1d", MTLTextureType1D}, {"texture2d_ms_array", MTLTextureType2DMultisampleArray},
        {"texture2d_ms", MTLTextureType2DMultisample}, {"texture2d_array", MTLTextureType2DArray}, {"texture2d", MTLTextureType2D},
        {"texture3d", MTLTextureType3D}, {"texturecube_array", MTLTextureTypeCubeArray}, {"texturecube", MTLTextureTypeCube},
        {"texture_buffer", MTLTextureTypeTextureBuffer}, {"depth2d_ms_array", MTLTextureType2DMultisampleArray}, {"depth2d_ms", MTLTextureType2DMultisample},
        {"depth2d_array", MTLTextureType2DArray}, {"depth2d", MTLTextureType2D}, {"depthcube_array", MTLTextureTypeCubeArray}, {"depthcube", MTLTextureTypeCube}};
    for (size_t i = 0; i < sizeof types / sizeof *types; i++)
        if ([name containsString:@(types[i].name)])
            return types[i].type;
    return MTLTextureType2D;
}
/* What's between a texture type's brackets first: its texels' type. */
static MTLDataType
texel_type(NSString *name)
{
    NSRange open = [name rangeOfString:@"<" options:NSBackwardsSearch];
    if (open.location == NSNotFound)
        return MTLDataTypeFloat;
    NSString *inside = [name substringFromIndex:NSMaxRange(open)];
    return data_type([[inside componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@",>"]] firstObject]);
}

@interface FinchMTLArrayType : MTLArrayType
@property MTLStructType *elementStructType;
@property MTLArrayType *elementArrayType;
@property MTLTextureReferenceType *elementTextureReferenceType;
@property MTLPointerType *elementPointerType;
@property MTLTensorReferenceType *elementTensorReferenceType;
@end
@implementation FinchMTLArrayType
@end
@interface FinchMTLPointerType : MTLPointerType
@property MTLStructType *elementStructType;
@property MTLArrayType *elementArrayType;
@end
@implementation FinchMTLPointerType
@end
@interface FinchMTLStructMember : MTLStructMember
@property MTLStructType *structType;
@property MTLArrayType *arrayType;
@property MTLTextureReferenceType *textureReferenceType;
@property MTLPointerType *pointerType;
@property MTLTensorReferenceType *tensorReferenceType;
@end
@implementation FinchMTLStructMember
@end
@interface FinchMTLStructType : MTLStructType
@end
@implementation FinchMTLStructType
- (MTLStructMember *)memberByName:(NSString *)name
{
    for (MTLStructMember *m in self.members)
        if ([m.name isEqualToString:name])
            return m;
    return nil;
}
@end

/* What a parameter's (or a member's) node says after its kind. */
typedef struct {
    const char *kind;
    unsigned location, count, space, size, align;
    const SoftMeta *structure;
    const char *type, *name;
    MTLBindingAccess access;
    BOOL unused, conditional;
} Parameter;

static Parameter
said(const SoftMeta *node, unsigned i)
{
    Parameter p = {.kind = "", .count = 1, .type = "", .name = "", .access = MTLBindingAccessReadOnly};
    if (!strcmp(soft_meta_text(node, i), "air.function_constant"))
        i += 2, p.conditional = YES;
    p.kind = soft_meta_text(node, i);
    for (i += *p.kind && strcmp(p.kind, "air.location_index"); i < soft_meta_count(node); i++) {
        const char *k = soft_meta_text(node, i);
        if (!strcmp(k, "air.location_index"))
            p.location = (unsigned)soft_meta_number(node, i + 1), p.count = (unsigned)soft_meta_number(node, i + 2), i += 2;
        else if (!strcmp(k, "air.address_space"))
            p.space = (unsigned)soft_meta_number(node, ++i);
        else if (!strcmp(k, "air.struct_type_info"))
            p.structure = soft_meta_at(node, ++i);
        else if (!strcmp(k, "air.arg_type_size"))
            p.size = (unsigned)soft_meta_number(node, ++i);
        else if (!strcmp(k, "air.arg_type_align_size"))
            p.align = (unsigned)soft_meta_number(node, ++i);
        else if (!strcmp(k, "air.arg_type_name"))
            p.type = soft_meta_text(node, ++i);
        else if (!strcmp(k, "air.arg_name"))
            p.name = soft_meta_text(node, ++i);
        else if (!strcmp(k, "air.read_write"))
            p.access = MTLBindingAccessReadWrite;
        else if (!strcmp(k, "air.write"))
            p.access = MTLBindingAccessWriteOnly;
        else if (!strcmp(k, "air.arg_unused"))
            p.unused = YES;
    }
    return p;
}

static Parameter parameter(const SoftMeta *node) { return said(node, 1); }

static MTLStructType *struct_type(const SoftMeta *info, unsigned base);

/* What a member of an array or a struct, or what a pointer goes to, is. */
static id
element_type(MTLDataType type, Parameter p, NSString *name, const SoftMeta *structure, unsigned base)
{
    if (type == MTLDataTypeTexture) {
        MTLTextureReferenceType *t = [[MTLTextureReferenceType alloc] init];
        [t setValue:@(MTLDataTypeTexture) forKey:@"dataType"];
        [t setValue:@(texel_type(name)) forKey:@"textureDataType"];
        [t setValue:@(texture_type(name)) forKey:@"textureType"];
        [t setValue:@(p.access) forKey:@"access"];
        [t setValue:@([name containsString:@"depth"]) forKey:@"isDepthTexture"];
        return t;
    }
    if (type == MTLDataTypePointer) {
        FinchMTLPointerType *t = [[FinchMTLPointerType alloc] init];
        MTLDataType element = data_type(name);
        [t setValue:@(MTLDataTypePointer) forKey:@"dataType"];
        [t setValue:@(element) forKey:@"elementType"];
        [t setValue:@(p.access) forKey:@"access"];
        [t setValue:@(p.align) forKey:@"alignment"];
        [t setValue:@(p.size) forKey:@"dataSize"];
        [t setValue:@(!strcmp(p.kind, "air.indirect_buffer")) forKey:@"elementIsArgumentBuffer"];
        t.elementStructType = p.structure ? struct_type(p.structure, 0) : nil;
        return t;
    }
    return structure ? struct_type(structure, base) : nil;
}

static MTLStructType *
struct_type(const SoftMeta *info, unsigned base)
{
    /* A structure may hold a pointer to its own kind: that's the same object again. */
    static _Thread_local struct Begun { const SoftMeta *info; unsigned base; void *type; struct Begun *next; } *begun;
    for (struct Begun *b = begun; b; b = b->next)
        if (b->info == info && b->base == base)
            return (__bridge MTLStructType *)b->type;
    FinchMTLStructType *t = [[FinchMTLStructType alloc] init];
    struct Begun this = {info, base, (__bridge void *)t, begun};
    begun = &this;
    NSMutableArray *members = [NSMutableArray array];
    unsigned n = soft_meta_count(info);
    for (unsigned i = 0; i < n;) {
        const SoftMeta *structure = NULL;
        if (!strcmp(soft_meta_text(info, i), "air.struct_type_info"))
            structure = soft_meta_at(info, i + 1), i += 2;
        unsigned offset = (unsigned)soft_meta_number(info, i), size = (unsigned)soft_meta_number(info, i + 1), length = (unsigned)soft_meta_number(info, i + 2);
        NSString *type = @(soft_meta_text(info, i + 3)), *name = @(soft_meta_text(info, i + 4));
        i += 5;
        Parameter p = {.kind = "", .count = 1};
        unsigned index = 0;
        if (i < n && !strcmp(soft_meta_text(info, i), "air.indirect_argument")) {
            const SoftMeta *node = soft_meta_at(info, i + 1);
            if (soft_meta_count(node))
                p = parameter(node), index = base + p.location;
            else
                index = base + (unsigned)soft_meta_number(info, i + 1);
            i += 2;
        }
        BOOL pointer = !strcmp(p.kind, "air.buffer") || !strcmp(p.kind, "air.indirect_buffer");
        MTLDataType element = pointer ? MTLDataTypePointer : structure ? MTLDataTypeStruct : data_type(type);
        if (!structure && !pointer && [type hasPrefix:@"array<"])
            length = p.count, size /= MAX(length, 1u);
        id inner = element_type(element, p, type, structure, index);
        FinchMTLStructMember *m = [[FinchMTLStructMember alloc] init];
        [m setValue:name forKey:@"name"];
        [m setValue:@(offset) forKey:@"offset"];
        [m setValue:@(index) forKey:@"argumentIndex"];
        [m setValue:@(length ? MTLDataTypeArray : element) forKey:@"dataType"];
        if (length) {
            FinchMTLArrayType *a = [[FinchMTLArrayType alloc] init];
            [a setValue:@(MTLDataTypeArray) forKey:@"dataType"];
            [a setValue:@(element) forKey:@"elementType"];
            [a setValue:@(length) forKey:@"arrayLength"];
            [a setValue:@(strchr("tsirkdv", type_kind(element)) ? 0 : size) forKey:@"stride"];
            [a setValue:@(*p.kind ? 1 : 0) forKey:@"argumentIndexStride"];
            if (element == MTLDataTypeStruct) a.elementStructType = inner;
            if (element == MTLDataTypeTexture) a.elementTextureReferenceType = inner;
            if (element == MTLDataTypePointer) a.elementPointerType = inner;
            m.arrayType = a;
        } else {
            if (element == MTLDataTypeStruct) m.structType = inner;
            if (element == MTLDataTypeTexture) m.textureReferenceType = inner;
            if (element == MTLDataTypePointer) m.pointerType = inner;
        }
        [members addObject:m];
    }
    begun = this.next;
    [t setValue:@(MTLDataTypeStruct) forKey:@"dataType"];
    [t setValue:members forKey:@"members"];
    return t;
}

/* --- bindings: also the arguments of old --- */

@interface FinchMTLBinding : MTLArgument
@property (readonly, getter=isUsed) BOOL used;
@property (readonly, getter=isArgument) BOOL argument;
@end
@implementation FinchMTLBinding
- (BOOL)isUsed { return self.isActive; }
- (BOOL)isArgument { return YES; }
- (BOOL)isDepthTexture { return [[self valueForKey:@"isDepthTexture"] boolValue]; }
@end
@interface FinchMTLBufferBinding : FinchMTLBinding <MTLBufferBinding> {
@public
    FinchMTLFunction *_function;     /* whose parameter it is */
}
@end
@implementation FinchMTLBufferBinding
@dynamic type;
@end
@interface FinchMTLFetchedBinding : FinchMTLBufferBinding
@end
@implementation FinchMTLFetchedBinding
- (BOOL)isArgument { return NO; }
@end
@interface FinchMTLThreadgroupBinding : FinchMTLBinding <MTLThreadgroupBinding>
@end
@implementation FinchMTLThreadgroupBinding
@dynamic type;
@end
@interface FinchMTLTextureBinding : FinchMTLBinding <MTLTextureBinding> {
@public
    BOOL _depth;
}
@end
@implementation FinchMTLTextureBinding
@dynamic type;
- (BOOL)isDepthTexture { return _depth; }
@end
@interface FinchMTLSamplerBinding : FinchMTLBinding
@end
@implementation FinchMTLSamplerBinding
@end

NSArray *
FinchMTLBindings(FinchMTLFunction *function, SoftProgram *program)
{
    NSMutableArray *all = [NSMutableArray array];
    const SoftMeta *in = soft_meta_at(function->_node, 2);
    for (unsigned i = 0; i < soft_meta_count(in); i++) {
        if (program && !soft_program_has_argument(program, i))
            continue;
        Parameter p = parameter(soft_meta_at(in, i));
        NSString *type = @(p.type);
        FinchMTLBinding *b = nil;
        if (!strcmp(p.kind, "air.buffer") || !strcmp(p.kind, "air.indirect_buffer")) {
            if (p.space == 3) {
                b = [[FinchMTLThreadgroupBinding alloc] init];
                [b setValue:@(MTLArgumentTypeThreadgroupMemory) forKey:@"type"];
                [b setValue:@(p.align) forKey:@"threadgroupMemoryAlignment"];
                [b setValue:@(p.size) forKey:@"threadgroupMemoryDataSize"];
            } else {
                b = [[FinchMTLBufferBinding alloc] init];
                MTLDataType element = p.structure ? MTLDataTypeStruct : data_type(type);
                [b setValue:@(MTLArgumentTypeBuffer) forKey:@"type"];
                [b setValue:@(p.align) forKey:@"bufferAlignment"];
                [b setValue:@(p.size) forKey:@"bufferDataSize"];
                [b setValue:@(element) forKey:@"bufferDataType"];
                FinchMTLPointerType *pointer = element_type(MTLDataTypePointer, p, type, NULL, 0);
                [b setValue:pointer.elementStructType forKey:@"bufferStructType"];
                [b setValue:pointer forKey:@"bufferPointerType"];
                ((FinchMTLBufferBinding *)b)->_function = function;
            }
        } else if (!strcmp(p.kind, "air.texture")) {
            FinchMTLTextureBinding *t = [[FinchMTLTextureBinding alloc] init];
            t->_depth = [type containsString:@"depth"];
            b = t;
            [b setValue:@(MTLArgumentTypeTexture) forKey:@"type"];
            [b setValue:@(texture_type(type)) forKey:@"textureType"];
            [b setValue:@(texel_type(type)) forKey:@"textureDataType"];
        } else if (!strcmp(p.kind, "air.sampler")) {
            b = [[FinchMTLSamplerBinding alloc] init];
            [b setValue:@(MTLArgumentTypeSampler) forKey:@"type"];
        } else if (!strcmp(p.kind, "air.visible_function_table")) {
            b = [[FinchMTLBinding alloc] init];
            [b setValue:@(MTLArgumentTypeVisibleFunctionTable) forKey:@"type"];
        } else
            continue;
        [b setValue:@(p.name) forKey:@"name"];
        [b setValue:@(p.location) forKey:@"index"];
        [b setValue:@(p.access) forKey:@"access"];
        [b setValue:@(!p.unused) forKey:@"active"];
        [b setValue:@(MAX(p.count, 1u)) forKey:@"arrayLength"];
        [all addObject:b];
    }
    return all;
}

/* The buffers a descriptor has attributes come from: they're bindings too, before the function's own. (None of a patch function's says
   that it's used.) */
NSArray *
FinchMTLFetchedBindings(id<MTLFunction> function, NSString *name, const uint8_t from[31], const NSUInteger strides[31])
{
    NSMutableArray *all = [NSMutableArray array];
    uint32_t set = 0, used = 0;
    for (unsigned i = 0; i < 31; i++)
        if (from[i] < 31)
            set |= 1u << from[i];
    if (function.patchType == MTLPatchTypeNone)
        for (MTLAttribute *a in function.stageInputAttributes)
            if (a.active && a.attributeIndex < 31 && from[a.attributeIndex] < 31)
                used |= 1u << from[a.attributeIndex];
    for (unsigned i = 0; i < 31; i++) {
        if (!(set >> i & 1))
            continue;
        Parameter p = {.kind = "", .count = 1, .align = 4, .access = MTLBindingAccessReadOnly};
        FinchMTLPointerType *pointer = element_type(MTLDataTypePointer, p, @"", NULL, 0);
        [pointer setValue:@(MTLDataTypeStruct) forKey:@"elementType"];
        [pointer setValue:@(strides[i]) forKey:@"dataSize"];
        FinchMTLBinding *b = [[FinchMTLFetchedBinding alloc] init];
        [b setValue:[NSString stringWithFormat:@"%@.%lu", name, (unsigned long)all.count] forKey:@"name"];
        [b setValue:@(MTLArgumentTypeBuffer) forKey:@"type"];
        [b setValue:@(i) forKey:@"index"];
        [b setValue:@(MTLBindingAccessReadOnly) forKey:@"access"];
        [b setValue:@((BOOL)(used >> i & 1)) forKey:@"active"];
        [b setValue:@1 forKey:@"arrayLength"];
        [b setValue:@4 forKey:@"bufferAlignment"];
        [b setValue:@(strides[i]) forKey:@"bufferDataSize"];
        [b setValue:@(MTLDataTypeStruct) forKey:@"bufferDataType"];
        [b setValue:pointer forKey:@"bufferPointerType"];
        [all addObject:b];
    }
    return all;
}

/* --- argument encoders --- */

typedef struct { unsigned index, count, offset, stride; char kind; const SoftMeta *inner; } Slot;    /* b, t, s, i (commands), r, k, d (pipelines, depth and stencil), v (function tables) or c (a constant) */

static char
slot_kind(const char *kind)
{
    static const struct { const char *name; char kind; } kinds[] = {{"air.buffer", 'b'}, {"air.indirect_buffer", 'b'}, {"air.texture", 't'}, {"air.sampler", 's'},
        {"air.command_buffer", 'i'}, {"air.render_pipeline_state", 'r'}, {"air.compute_pipeline_state", 'k'}, {"air.depth_stencil_state", 'd'}, {"air.visible_function_table", 'v'}};
    for (size_t i = 0; i < sizeof kinds / sizeof *kinds; i++)
        if (!strcmp(kinds[i].name, kind))
            return kinds[i].kind;
    return 'c';
}
@interface FinchMTLArgumentEncoder : NSObject <MTLArgumentEncoder>
@end
@implementation FinchMTLArgumentEncoder {
    NSMutableData *_slots;
    NSUInteger _length, _alignment;
    FinchMTLBuffer *_buffer;
    NSUInteger _offset;
}
@synthesize label = _label;
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (NSUInteger)encodedLength { return _length; }
- (NSUInteger)alignment { return _alignment; }

- (void)addStruct:(const SoftMeta *)info base:(unsigned)base offset:(unsigned)from
{
    unsigned n = soft_meta_count(info);
    for (unsigned i = 0; i < n;) {
        const SoftMeta *structure = NULL;
        if (!strcmp(soft_meta_text(info, i), "air.struct_type_info"))
            structure = soft_meta_at(info, i + 1), i += 2;
        unsigned offset = (unsigned)soft_meta_number(info, i), size = (unsigned)soft_meta_number(info, i + 1), length = (unsigned)soft_meta_number(info, i + 2);
        i += 5;
        if (i >= n || strcmp(soft_meta_text(info, i), "air.indirect_argument"))
            continue;
        const SoftMeta *node = soft_meta_at(info, i + 1);
        unsigned index = base + (unsigned)soft_meta_number(info, i + 1);
        i += 2;
        if (!soft_meta_count(node)) {
            if (structure)
                [self addStruct:structure base:index offset:from + offset];
            continue;
        }
        Parameter p = parameter(node);
        char kind = slot_kind(p.kind);
        unsigned count = length ? length : MAX(p.count, 1u);
        Slot s = {base + p.location, count, from + offset, length ? size : size / count,
                  kind, kind == 'b' ? p.structure : NULL};
        [_slots appendBytes:&s length:sizeof s];
    }
}
- (instancetype)initWithParameter:(Parameter)p
{
    if (!(self = [super init]) || !p.structure)
        return nil;
    _slots = [NSMutableData data];
    [self addStruct:p.structure base:0 offset:0];
    _length = p.size, _alignment = p.align;
    return _slots.length ? self : nil;
}
- (instancetype)initWithArguments:(NSArray<MTLArgumentDescriptor *> *)arguments
{
    if (!(self = [super init]) || !arguments.count)
        return nil;
    _slots = [NSMutableData data];
    _alignment = 8;
    arguments = [arguments sortedArrayUsingComparator:^(MTLArgumentDescriptor *a, MTLArgumentDescriptor *b) {
        return a.index < b.index ? NSOrderedAscending : a.index > b.index ? NSOrderedDescending : NSOrderedSame;
    }];
    for (MTLArgumentDescriptor *a in arguments) {
        char kind = type_kind(a.dataType);
        unsigned size = 8, align = 8;
        if (kind == 'c') {
            size = type_size(a.dataType, NO), align = type_size(a.dataType, YES);
            if (!size)
                return nil;
            align = MAX(align, (unsigned)a.constantBlockAlignment);
        }
        unsigned count = (unsigned)MAX(a.arrayLength, 1u);
        _length = (_length + align - 1) / align * align;
        Slot s = {(unsigned)a.index, count, (unsigned)_length, size, kind, NULL};
        [_slots appendBytes:&s length:sizeof s];
        _length += (NSUInteger)size * count;
        _alignment = MAX(_alignment, align);
    }
    _length = (_length + _alignment - 1) / _alignment * _alignment;
    return self;
}
- (void)setArgumentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset { _buffer = (FinchMTLBuffer *)buffer, _offset = offset; }
- (void)setArgumentBuffer:(id<MTLBuffer>)buffer startOffset:(NSUInteger)offset arrayElement:(NSUInteger)element
{
    [self setArgumentBuffer:buffer offset:offset + element * ((_length + _alignment - 1) / _alignment * _alignment)];
}
/* Where an index's value goes. */
- (uint8_t *)at:(NSUInteger)index kind:(char)kind slot:(Slot *)slot
{
    const Slot *s = _slots.bytes;
    for (NSUInteger i = 0; i < _slots.length / sizeof *s; i++)
        if (s[i].kind == kind && index >= s[i].index && index < s[i].index + s[i].count) {
            NSUInteger at = _offset + s[i].offset + (index - s[i].index) * s[i].stride;
            if (slot)
                *slot = s[i];
            return _buffer && at + s[i].stride <= _buffer->_size ? _buffer->_base + at : NULL;
        }
    return NULL;
}
- (void)set:(uint64_t)value at:(NSUInteger)index kind:(char)kind
{
    uint8_t *p = [self at:index kind:kind slot:NULL];
    if (p)
        memcpy(p, &value, sizeof value);
}
- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index { [self set:buffer ? buffer.gpuAddress + offset : 0 at:index kind:'b']; }
- (void)setBuffers:(const id<MTLBuffer>[])buffers offsets:(const NSUInteger[])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
}
- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index { [self set:texture ? ((FinchMTLTexture *)texture)->_handle : 0 at:index kind:'t']; }
- (void)setTextures:(const id<MTLTexture>[])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setTexture:textures[i] atIndex:range.location + i];
}
- (void)setSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index { [self set:sampler ? ((FinchMTLSamplerState *)sampler)->_handle : 0 at:index kind:'s']; }
- (void)setSamplerStates:(const id<MTLSamplerState>[])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setSamplerState:samplers[i] atIndex:range.location + i];
}
- (void)setIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)buffer atIndex:(NSUInteger)index { [self set:buffer.gpuResourceID._impl at:index kind:'i']; }
- (void)setIndirectCommandBuffers:(const id<MTLIndirectCommandBuffer>[])buffers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setIndirectCommandBuffer:buffers[i] atIndex:range.location + i];
}
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)pipeline atIndex:(NSUInteger)index { [self set:pipeline.gpuResourceID._impl at:index kind:'r']; }
- (void)setRenderPipelineStates:(const id<MTLRenderPipelineState>[])pipelines withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setRenderPipelineState:pipelines[i] atIndex:range.location + i];
}
- (void)setComputePipelineState:(id<MTLComputePipelineState>)pipeline atIndex:(NSUInteger)index { [self set:pipeline.gpuResourceID._impl at:index kind:'k']; }
- (void)setComputePipelineStates:(const id<MTLComputePipelineState>[])pipelines withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setComputePipelineState:pipelines[i] atIndex:range.location + i];
}
- (void)setVisibleFunctionTable:(id<MTLVisibleFunctionTable>)table atIndex:(NSUInteger)index { [self set:table.gpuResourceID._impl at:index kind:'v']; }
- (void)setVisibleFunctionTables:(const id<MTLVisibleFunctionTable>[])tables withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setVisibleFunctionTable:tables[i] atIndex:range.location + i];
}
- (void *)constantDataAtIndex:(NSUInteger)index { return [self at:index kind:'c' slot:NULL]; }
- (id<MTLArgumentEncoder>)newArgumentEncoderForBufferAtIndex:(NSUInteger)index
{
    Slot s = {};
    [self at:index kind:'b' slot:&s];
    if (!s.inner)
        return nil;
    Parameter p = {.structure = s.inner, .align = 8};
    /* (its size: where its last member ends) */
    FinchMTLArgumentEncoder *e = [[FinchMTLArgumentEncoder alloc] initWithParameter:p];
    if (e) {
        const Slot *all = e->_slots.bytes;
        for (NSUInteger i = 0; i < e->_slots.length / sizeof *all; i++) {
            e->_length = MAX(e->_length, all[i].offset + (NSUInteger)all[i].stride * all[i].count);
            e->_alignment = MAX(e->_alignment, MIN(all[i].stride, 16u));
        }
        e->_length = (e->_length + e->_alignment - 1) / e->_alignment * e->_alignment;
    }
    return e;
}
@end

@implementation FinchMTLDevice (Arguments)
- (id<MTLArgumentEncoder>)newArgumentEncoderWithArguments:(NSArray<MTLArgumentDescriptor *> *)arguments
{
    return [[FinchMTLArgumentEncoder alloc] initWithArguments:arguments];
}
- (id<MTLArgumentEncoder>)newArgumentEncoderWithBufferBinding:(id<MTLBufferBinding>)binding
{
    if (![binding isKindOfClass:FinchMTLBufferBinding.class])
        return nil;
    return [((FinchMTLBufferBinding *)binding)->_function newArgumentEncoderWithBufferIndex:binding.index];
}
@end

/* --- modules and functions --- */

@implementation FinchMTLModule {
    NSString *_identity;
}
- (NSString *)identity
{
    @synchronized(self) {
        if (!_identity) {
            uint8_t sum[CC_SHA256_DIGEST_LENGTH];
            CC_SHA256((const uint8_t *)_file.bytes + _range.location, (CC_LONG)_range.length, sum);
            _identity = [[NSData dataWithBytes:sum length:sizeof sum] base64EncodedStringWithOptions:0];
        }
        return _identity;
    }
}
- (void)dealloc { soft_module_free(_module); }
@end

@implementation FinchMTLFunction {
    FinchMTLModule *_own;
    const SoftMeta *_ownNode;
}
@synthesize label = _label;
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (NSString *)name { return _name; }
- (MTLFunctionType)functionType { return _type; }
- (MTLFunctionOptions)options { return _options; }
/* What it says of the patches it's for, if it is. */
- (const SoftMeta *)patchNode
{
    for (unsigned i = 3; i < soft_meta_count(_node); i++)
        if (!strcmp(soft_meta_text(soft_meta_at(_node, i), 0), "air.patch"))
            return soft_meta_at(_node, i);
    return NULL;
}
- (MTLPatchType)patchType
{
    const char *kind = soft_meta_text(self.patchNode, 1);
    return !strcmp(kind, "triangle") ? MTLPatchTypeTriangle : !strcmp(kind, "quad") ? MTLPatchTypeQuad : MTLPatchTypeNone;
}
- (NSInteger)patchControlPointCount
{
    const SoftMeta *n = self.patchNode;
    return !strcmp(soft_meta_text(n, 2), "air.patch_control_point") ? soft_meta_number(n, 3) : -1;
}
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p> name = %@", self.class, self, _name]; }

/* The parameters that come from the stage before: what the vertex descriptor gives. */
- (NSArray *)attributesOf:(Class)class
{
    NSMutableArray *all = [NSMutableArray array];
    const SoftMeta *in = soft_meta_at(_node, 2);
    void (^add)(Parameter, BOOL, BOOL) = ^(Parameter p, BOOL patch, BOOL point) {
        id a = [[class alloc] init];
        [a setValue:@(p.name) forKey:@"name"];
        [a setValue:@(p.location) forKey:@"attributeIndex"];
        [a setValue:@(data_type(@(p.type))) forKey:@"attributeType"];
        [a setValue:@(point || !p.unused) forKey:@"active"];
        [a setValue:@(patch) forKey:@"patchData"], [a setValue:@(point) forKey:@"patchControlPointData"];
        [all addObject:a];
    };
    for (unsigned i = 0; i < soft_meta_count(in); i++) {
        const SoftMeta *node = soft_meta_at(in, i);
        Parameter p = parameter(node);
        BOOL patch = !strcmp(p.kind, "air.patch_input");
        if (!strcmp(p.kind, "air.patch_control_point_input")) {
            /* (a node for each member, after the function that gives them) */
            for (unsigned k = 0; k < soft_meta_count(node); k++) {
                const SoftMeta *member = soft_meta_at(node, k);
                if (soft_meta_count(member) && strcmp(soft_meta_text(member, 0), "air.patch_control_point_function"))
                    add(said(member, 0), NO, YES);     /* (which always say they're used) */
            }
        } else if (patch || !strcmp(p.kind, "air.vertex_input") || !strcmp(p.kind, "air.stage_in"))
            add(p, patch, NO);
    }
    return all.count ? all : nil;
}
- (NSArray<MTLVertexAttribute *> *)vertexAttributes { return _type == MTLFunctionTypeVertex ? [self attributesOf:MTLVertexAttribute.class] : nil; }
- (NSArray<MTLAttribute *> *)stageInputAttributes { return [self attributesOf:MTLAttribute.class]; }
- (NSDictionary<NSString *, MTLFunctionConstant *> *)functionConstantsDictionary
{
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    const SoftMeta *c;
    for (unsigned i = 0; (c = soft_module_named(_module->_module, "air.function_constants", i)); i++) {
        MTLFunctionConstant *f = [[MTLFunctionConstant alloc] init];
        NSString *name = @(soft_meta_text(c, 2));
        [f setValue:name forKey:@"name"];
        [f setValue:@(data_type(@(soft_meta_text(c, 1)))) forKey:@"type"];
        [f setValue:@(soft_meta_number(c, 3)) forKey:@"index"];
        [f setValue:@(!soft_module_asks(_module->_module, c)) forKey:@"required"];
        all[name] = f;
    }
    return all;
}
- (id<MTLArgumentEncoder>)newArgumentEncoderWithBufferIndex:(NSUInteger)index { return [self newArgumentEncoderWithBufferIndex:index reflection:NULL]; }
- (id<MTLArgumentEncoder>)newArgumentEncoderWithBufferIndex:(NSUInteger)index reflection:(MTLAutoreleasedArgument *)reflection
{
    const SoftMeta *in = soft_meta_at(_node, 2);
    for (unsigned i = 0; i < soft_meta_count(in); i++) {
        Parameter p = parameter(soft_meta_at(in, i));
        if (strcmp(p.kind, "air.indirect_buffer") || p.location != index)
            continue;
        if (reflection)
            for (MTLArgument *a in FinchMTLBindings(self, NULL))
                if (a.type == MTLArgumentTypeBuffer && a.index == index)
                    *reflection = a;
        return [[FinchMTLArgumentEncoder alloc] initWithParameter:p];
    }
    return nil;
}

static bool
constant_value(void *context, const char *name, unsigned index, uint8_t value[32])
{
    NSDictionary *values = (__bridge NSDictionary *)context;
    NSArray *v = values[@(index)] ?: values[@(name)];
    if (!v)
        return false;
    NSData *d = v[1];
    memcpy(value, d.bytes, MIN(d.length, 32u));
    return true;
}
- (FinchMTLModule *)ownModule:(const SoftMeta **)node
{
    @synchronized(self) {
        if (!_own) {
            FinchMTLModule *m = [[FinchMTLModule alloc] init];
            char why[256];
            m->_file = _module->_file, m->_range = _module->_range;
            m->_module = soft_module_new((const uint8_t *)m->_file.bytes + m->_range.location, m->_range.length, why, sizeof why);
            const SoftMeta *n;
            const char *name = soft_meta_function(_node);
            for (unsigned i = 0; m->_module && (n = soft_module_named(m->_module, "air.visible", i)); i++)
                if (!strcmp(soft_meta_function(n), name))
                    _own = m, _ownNode = n;
        }
        *node = _ownNode;
        return _own;
    }
}
- (SoftProgram *)newProgramWithLibraries:(NSArray<id<MTLDynamicLibrary>> *)preloaded links:(FinchMTLLinks *)linkedFunctions error:(NSError **)error
{
    NSArray<FinchMTLFunction *> *callables = linkedFunctions.functions;
    char why[4096] = "";
    NSError *unloaded = nil;
    NSMutableArray<FinchMTLModule *> *linked = [FinchMTLLinkedModules(_library, preloaded, &unloaded) mutableCopy];
    SoftCallable called[callables.count + 1];
    unsigned count = 0;
    for (FinchMTLFunction *f in callables) {
        SoftCallable c = {f->_module->_module, f->_node, f->_name.UTF8String, NULL, NULL};
        if (f->_values.count || (_values.count && f->_module == _module)) {
            FinchMTLModule *own = [f ownModule:&c.function];
            c.module = own ? own->_module : c.module, c.constant = constant_value, c.context = (__bridge void *)f->_values;
        }
        called[count++] = c;
        /* (what it calls may be in the libraries its own was linked with) */
        if (f->_library != _library)
            for (FinchMTLModule *m in FinchMTLLinkedModules(f->_library, nil, unloaded ? NULL : &unloaded))
                if (![linked containsObject:m])
                    [linked addObject:m];
    }
    SoftModule *modules[linked.count + 1];
    SoftLinks links = {.modules = modules, .callables = called, .callable_count = count, .depth = (unsigned)linkedFunctions.depth};
    for (FinchMTLModule *m in linked)
        modules[links.count++] = m->_module;
    SoftProgram *p = soft_program_new(_module->_module, _node, constant_value, (__bridge void *)_values, &links, why, sizeof why);
    if (error && unloaded)
        *error = unloaded;       /* (also when it isn't needed, as on macOS) */
    if (!p && error)
        *error = links.not_loaded ? FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorCompileFailure, @(why)) : links.undefined ? FinchMTLError(MTLDynamicLibraryDomain, (NSInteger)MTLDynamicLibraryErrorDependencyLoadFailure, @(why)) :
                 FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported,
                               [NSString stringWithFormat:@"The software device can't run the function %@: %s.", _name, why]);
    return p;
}
@end

/* --- libraries --- */

@implementation FinchMTLLibrary {
    NSMutableArray<NSString *> *_needed;
    NSMutableArray<NSString *> *_names;
    NSMutableDictionary<NSString *, NSArray *> *_functions;    /* a type, and where its bitcode is */
    NSMutableDictionary<NSNumber *, FinchMTLModule *> *_modules;   /* by where they are: several functions may share one */
}
@synthesize label = _label, type = _type, installName = _installName, data = _data, url = _url, needed = _needed;
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (NSArray<NSString *> *)functionNames { return _names; }

static uint64_t
number(NSData *d, uint64_t at, int size)
{
    uint64_t v = 0;
    if (at + (uint64_t)size <= d.length)
        memcpy(&v, (const uint8_t *)d.bytes + at, (size_t)size);
    return v;
}

/* The file: a header with the places of its sections, a list of functions (each a list of tags with a
   size and a value), what's said about them, and their modules. */
- (instancetype)initWithData:(NSData *)data url:(NSURL *)url error:(NSError **)error
{
    self = [super init];
    /* (a file for several kinds of device holds a library for each: any with modules of the kind for all) */
    if (data.length > 8 && number(data, 0, 4) == 0xcbfebabe) {
        for (uint64_t i = 0, n = MIN(number(data, 4, 4), 64u); i < n; i++) {
            uint64_t at = number(data, 8 + i * 24 + 8, 8), size = number(data, 8 + i * 24 + 16, 8);
            if (at < data.length && size <= data.length - at && number(data, at, 4) == 0x424c544d)
                return [self initWithData:[data subdataWithRange:NSMakeRange(at, size)] url:url error:error];
        }
    }
    if (data.length < 0x58 || number(data, 0, 4) != 0x424c544d)
        FAIL(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, @"Invalid library file");
    _data = data, _url = url, _needed = [NSMutableArray array];
    _type = number(data, 10, 1) == 2 ? MTLLibraryTypeDynamic : MTLLibraryTypeExecutable;
    _names = [NSMutableArray array];
    _functions = [NSMutableDictionary dictionary], _modules = [NSMutableDictionary dictionary];
    uint64_t list = number(data, 0x18, 8), bitcode = number(data, 0x48, 8), at = list + 4;
    for (uint64_t n = number(data, list, 4); n-- && at + 4 < data.length;) {
        uint64_t end = at + number(data, at, 4), p = at + 4, size = 0, offset = 0, type = 0;
        NSString *name = nil;
        while (p + 6 <= end) {
            char tag[5] = "";
            memcpy(tag, (const uint8_t *)data.bytes + p, 4);
            if (!strcmp(tag, "ENDT"))
                break;
            uint64_t length = number(data, p + 4, 2), v = p + 6;
            if (v + length > data.length)
                break;
            if (!strcmp(tag, "NAME"))
                name = [[NSString alloc] initWithBytes:(const char *)data.bytes + v length:length ? length - 1 : 0 encoding:NSUTF8StringEncoding];
            if (!strcmp(tag, "TYPE"))
                type = number(data, v, 1);
            if (!strcmp(tag, "MDSZ"))
                size = number(data, v, 8);
            if (!strcmp(tag, "OFFT"))
                offset = number(data, v + 16, 8);
            p = v + length;
        }
        if (end <= at)
            break;
        at = end;
        if (!name || bitcode + offset > data.length || size > data.length - bitcode - offset)
            continue;
        [_names addObject:name];
        _functions[name] = @[ @(type), @(bitcode + offset), @(size) ];
    }
    [self readNames:at];
    return self;
}

/* After the list, places of what's said of the whole library: its name, and those of the libraries it's linked with. */
- (void)readNames:(uint64_t)at
{
    uint64_t end = number(_data, 0x28, 8), from = 0, size = 0;
    for (; at + 6 <= MIN(end, _data.length); at += 6 + number(_data, at + 4, 2)) {
        if (!memcmp((const uint8_t *)_data.bytes + at, "ENDT", 4))
            break;
        if (!memcmp((const uint8_t *)_data.bytes + at, "HDYN", 4))
            from = number(_data, at + 6, 8), size = number(_data, at + 14, 8);
    }
    if (from > _data.length || size > _data.length - from)
        return;
    for (uint64_t p = from; p + 6 <= from + size;) {
        const char *tag = (const char *)_data.bytes + p;
        uint64_t length = number(_data, p + 4, 2);
        if (!memcmp(tag, "ENDT", 4) || p + 6 + length > from + size)
            break;
        NSString *s = length ? [[NSString alloc] initWithBytes:tag + 6 length:length - 1 encoding:NSUTF8StringEncoding] : nil;
        if (s && !memcmp(tag, "NAME", 4))
            _installName = s;
        if (s && !memcmp(tag, "DYNL", 4))
            [_needed addObject:s];
        p += 6 + length;
    }
}
- (FinchMTLModule *)moduleAt:(NSArray *)entry why:(char *)why size:(size_t)size
{
    @synchronized(self) {
        FinchMTLModule *module = _modules[entry[1]];
        if (module)
            return module;
        module = [[FinchMTLModule alloc] init];
        module->_file = _data, module->_range = NSMakeRange([entry[1] unsignedLongValue], [entry[2] unsignedLongValue]);
        module->_module = soft_module_new((const uint8_t *)_data.bytes + [entry[1] unsignedLongLongValue], [entry[2] unsignedLongValue], why, size);
        return module->_module ? _modules[entry[1]] = module : nil;
    }
}
- (NSArray<FinchMTLModule *> *)modules
{
    NSMutableArray *all = [NSMutableArray array];
    char why[256];
    for (NSString *name in _names) {
        FinchMTLModule *m = [self moduleAt:_functions[name] why:why size:sizeof why];
        if (m && ![all containsObject:m])
            [all addObject:m];
    }
    return all;
}

- (FinchMTLFunction *)function:(NSString *)name values:(MTLFunctionConstantValues *)values error:(NSError **)error
{
    NSArray *entry = name ? _functions[name] : nil;
    if (!entry)
        FAIL(MTLLibraryErrorDomain, MTLLibraryErrorFunctionNotFound, @"Function %@ was not found in the library", name);
    static const struct { MTLFunctionType type; const char *stage; } types[] = {
        {MTLFunctionTypeVertex, "air.vertex"}, {MTLFunctionTypeFragment, "air.fragment"}, {MTLFunctionTypeKernel, "air.kernel"},
        {(MTLFunctionType)0 /* (one of a dynamic library that others call) */, ""}, {MTLFunctionTypeVisible, "air.visible"}};
    unsigned type = [entry[0] unsignedIntValue];
    if (type >= sizeof types / sizeof *types || !types[type].type)
        FAIL(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported, @"The software device doesn't support functions of the kind of %@.", name);
    char why[256] = "";
    FinchMTLModule *module = [self moduleAt:entry why:why size:sizeof why];
    if (!module)
        FAIL(MTLLibraryErrorDomain, MTLLibraryErrorInternal, @"The function %@ can't be read: %s.", name, why);
    FinchMTLFunction *f = [[FinchMTLFunction alloc] init];
    f->_library = self;
    f->_module = module, f->_name = [name copy], f->_type = types[type].type;
    const SoftMeta *node;
    for (unsigned i = 0; !f->_node && (node = soft_module_named(module->_module, types[type].stage, i)); i++)
        if (!strcmp(soft_meta_function(node), name.UTF8String))
            f->_node = node;
    if (!f->_node && !soft_module_named(module->_module, types[type].stage, 1))
        f->_node = soft_module_named(module->_module, types[type].stage, 0);
    f->_values = values ? FinchMTLConstantValues(values) : @{};
    if (!f->_node)
        FAIL(MTLLibraryErrorDomain, MTLLibraryErrorInternal, @"The function %@ isn't in its module.", name);
    return f;
}
- (id<MTLFunction>)newFunctionWithName:(NSString *)name { return [self function:name values:nil error:NULL]; }
- (id<MTLFunction>)newFunctionWithName:(NSString *)name constantValues:(MTLFunctionConstantValues *)values error:(NSError **)error
{
    return [self function:name values:values error:error];
}
- (void)newFunctionWithName:(NSString *)name constantValues:(MTLFunctionConstantValues *)values completionHandler:(void (^)(id<MTLFunction>, NSError *))handler
{
    values = [values copy];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      NSError *error = nil;
      id<MTLFunction> f = [self function:name values:values error:&error];
      handler(f, error);
    });
}
- (id<MTLFunction>)newFunctionWithDescriptor:(MTLFunctionDescriptor *)d error:(NSError **)error
{
    FinchMTLFunction *f = [self function:d.name values:d.constantValues error:error];
    if (f && d.specializedName)
        f->_name = [d.specializedName copy];
    if (f)
        f->_options = d.options;
    return f;
}
- (void)newFunctionWithDescriptor:(MTLFunctionDescriptor *)d completionHandler:(void (^)(id<MTLFunction>, NSError *))handler
{
    d = [d copy];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      NSError *error = nil;
      id<MTLFunction> f = [self newFunctionWithDescriptor:d error:&error];
      handler(f, error);
    });
}
- (id<MTLFunction>)newIntersectionFunctionWithDescriptor:(MTLIntersectionFunctionDescriptor *)d error:(NSError **)error
{
    if (error)
        *error = FinchMTLUnsupported(@"ray tracing");
    return nil;
}
- (void)newIntersectionFunctionWithDescriptor:(MTLIntersectionFunctionDescriptor *)d completionHandler:(void (^)(id<MTLFunction>, NSError *))handler
{
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ handler(nil, FinchMTLUnsupported(@"ray tracing")); });
}
- (MTLFunctionReflection *)reflectionForFunctionWithName:(NSString *)name
{
    FinchMTLFunction *f = [self function:name values:nil error:NULL];
    if (!f)
        return nil;
    MTLFunctionReflection *r = [[MTLFunctionReflection alloc] init];
    [r setValue:FinchMTLBindings(f, NULL) forKey:@"bindings"];
    return r;
}
@end

@implementation FinchMTLDevice (Libraries)
- (id<MTLLibrary>)newDefaultLibrary { return [self newDefaultLibraryWithBundle:NSBundle.mainBundle error:NULL]; }
- (id<MTLLibrary>)newDefaultLibraryWithBundle:(NSBundle *)bundle error:(NSError **)error
{
    NSURL *url = [bundle URLForResource:@"default" withExtension:@"metallib"];
    if (!url)
        FAIL(MTLLibraryErrorDomain, MTLLibraryErrorFileNotFound, @"no default library was found");
    return [self newLibraryWithURL:url error:error];
}
- (id<MTLLibrary>)newLibraryWithFile:(NSString *)path error:(NSError **)error { return [self newLibraryWithURL:[NSURL fileURLWithPath:path] error:error]; }
- (id<MTLLibrary>)newLibraryWithURL:(NSURL *)url error:(NSError **)error
{
    NSData *data = url ? [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL] : nil;
    if (!data)
        FAIL(MTLLibraryErrorDomain, MTLLibraryErrorFileNotFound, @"library not found");
    return [[FinchMTLLibrary alloc] initWithData:data url:url error:error];
}
- (id<MTLLibrary>)newLibraryWithData:(dispatch_data_t)data error:(NSError **)error
{
    const void *bytes = NULL;
    size_t length = 0;
    __attribute__((objc_precise_lifetime)) dispatch_data_t whole = data ? dispatch_data_create_map(data, &bytes, &length) : nil;
    NSData *contents = [NSData dataWithBytes:bytes length:length];
    (void)whole;
    return [[FinchMTLLibrary alloc] initWithData:contents url:nil error:error];
}
- (id<MTLLibrary>)newLibraryWithStitchedDescriptor:(MTLStitchedLibraryDescriptor *)d error:(NSError **)error
{
    if (error)
        *error = FinchMTLUnsupported(@"stitched libraries");
    return nil;
}
- (void)newLibraryWithStitchedDescriptor:(MTLStitchedLibraryDescriptor *)d completionHandler:(MTLNewLibraryCompletionHandler)handler
{
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ handler(nil, FinchMTLUnsupported(@"stitched libraries")); });
}
@end
