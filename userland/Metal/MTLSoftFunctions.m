/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The software Metal device's pointers to functions. The [[visible]] functions linked with a pipeline are put into its program where something
 * is called through a pointer, which is a function's number in the pipeline's list, from 1 on. Pipelines made from another by adding functions
 * have them at the list's end, so tables of the first are good for them too. A table is how many functions it has room for, then their numbers.
 */
#import "MTLSoft.h"

@interface FinchMTLFunctionHandle : NSObject <MTLFunctionHandle> {
@public
    uint64_t _pointer;
    NSString *_name;
}
@end
@implementation FinchMTLFunctionHandle
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (MTLFunctionType)functionType { return MTLFunctionTypeVisible; }
- (NSString *)name { return _name; }
/* (that's for functions of intersection function buffers) */
- (MTLResourceID)gpuResourceID { return (MTLResourceID){0}; }
- (NSString *)description { return [NSString stringWithFormat:@"<%@: %p> name = %@", self.class, self, _name]; }
@end

@interface FinchMTLVisibleFunctionTable : FinchMTLResource <MTLVisibleFunctionTable>
@end
@implementation FinchMTLVisibleFunctionTable
- (MTLResourceID)gpuResourceID { return (MTLResourceID){(uint64_t)_base}; }
- (void)setFunction:(id<MTLFunctionHandle>)function atIndex:(NSUInteger)index
{
    uint64_t *all = (uint64_t *)_base;
    if (index < all[0])
        all[1 + index] = function ? ((FinchMTLFunctionHandle *)function)->_pointer : 0;
}
- (void)setFunctions:(const id<MTLFunctionHandle>[])functions withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++)
        [self setFunction:functions[i] atIndex:range.location + i];
}
@end

static BOOL
fail(NSError **error, NSString *what)
{
    if (error)
        *error = FinchMTLError(MTLLibraryErrorDomain, MTLLibraryErrorCompileFailure, what);
    return NO;
}

@implementation FinchMTLLinks {
    NSMutableArray<FinchMTLFunction *> *_functions;
    NSMutableArray<FinchMTLFunctionHandle *> *_handles;     /* (none for private ones: NSNull) */
}
- (BOOL)add:(NSArray<id<MTLFunction>> *)functions private:(BOOL)private error:(NSError **)error
{
    for (FinchMTLFunction *f in functions) {
        if (f->_type != MTLFunctionTypeVisible)
            return fail(error, @"error: invalid number of entry points\n  Reason: multiple entry points (2) defined\n");
        for (FinchMTLFunction *other in _functions)
            if ([other->_name isEqual:f->_name])
                return fail(error, [NSString stringWithFormat:@"error: duplicated symbol: %@\n  Defined by: linked-air-blob-%lu\n", f->_name, (unsigned long)_functions.count + 1]);
        [_functions addObject:f];
        if (private) {
            [_handles addObject:(id)NSNull.null];
            continue;
        }
        FinchMTLFunctionHandle *h = [[FinchMTLFunctionHandle alloc] init];
        h->_pointer = _functions.count, h->_name = f->_name;
        [_handles addObject:h];
    }
    return YES;
}
- (instancetype)initWithFunctions:(MTLLinkedFunctions *)linked depth:(NSUInteger)depth error:(NSError **)error
{
    if (!(self = [super init]))
        return nil;
    _functions = [NSMutableArray array], _handles = [NSMutableArray array];
    _depth = MIN(MAX(depth, 1u), 64u);
    if (![self add:linked.functions private:NO error:error] || ![self add:linked.binaryFunctions private:NO error:error] || ![self add:linked.privateFunctions private:YES error:error])
        return nil;
    return self;
}
- (FinchMTLLinks *)with:(NSArray<id<MTLFunction>> *)functions error:(NSError **)error
{
    FinchMTLLinks *l = [[FinchMTLLinks alloc] init];
    l->_functions = [_functions mutableCopy], l->_handles = [_handles mutableCopy], l->_depth = _depth;
    return [l add:functions private:NO error:error] ? l : nil;
}
- (NSArray<FinchMTLFunction *> *)functions { return _functions; }
- (id<MTLFunctionHandle>)handleNamed:(NSString *)name
{
    for (FinchMTLFunctionHandle *h in _handles)
        if ((id)h != NSNull.null && [h->_name isEqual:name])
            return h;
    return nil;
}
- (id<MTLFunctionHandle>)handleOf:(id<MTLFunction>)function { return function.functionType == MTLFunctionTypeVisible ? [self handleNamed:function.name] : nil; }
@end

id<MTLVisibleFunctionTable>
FinchMTLVisibleFunctionTableNew(MTLVisibleFunctionTableDescriptor *d)
{
    NSUInteger bytes;
    if (!d || __builtin_mul_overflow(d.functionCount, 8ul, &bytes) || bytes > 1ul << 32)
        return nil;
    FinchMTLVisibleFunctionTable *t = [[FinchMTLVisibleFunctionTable alloc] init];
    if (!(t->_memory = [[FinchMTLMemory alloc] initWithLength:bytes + 8]))
        return nil;
    t->_base = t->_memory->_bytes, t->_size = bytes + 8, t->_options = MTLResourceStorageModeShared | MTLResourceHazardTrackingModeTracked;
    *(uint64_t *)t->_base = d.functionCount;
    return t;
}

void
FinchMTLSetTable(SoftArguments *a, FinchMTLCommandBuffer *owner, id<MTLVisibleFunctionTable> table, NSUInteger index)
{
    if (index >= 31)
        return;
    a->buffers[index] = a->starts[index] = table.gpuResourceID._impl, a->strides[index] = ~0u;
    [owner keep:table];
}
