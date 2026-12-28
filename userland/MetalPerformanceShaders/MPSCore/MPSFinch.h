// SPDX-License-Identifier: MIT OR Apache-2.0
// What Finch's MetalPerformanceShaders frameworks share.
#import <MPSCore/MPSCore.h>

#pragma clang diagnostic ignored "-Wobjc-designated-initializers"
#pragma clang diagnostic ignored "-Wobjc-protocol-property-synthesis"
#pragma clang diagnostic ignored "-Wdeprecated-implementations"

/* Misuse ends the program, as on macOS. */
#define MPSRequire(condition, ...)                                                                                                                             \
    do {                                                                                                                                                       \
        if (__builtin_expect(!(condition), 0)) FinchMPSFail(__PRETTY_FUNCTION__, __VA_ARGS__);                                                                   \
    } while (0)
__attribute__((visibility("default"), noreturn, format(printf, 2, 3))) void FinchMPSFail(const char *where, const char *format, ...);

/* The memory of temporary objects: what one of them gave back serves the next of its kind on the same command buffer.
   All of it lives until the command buffer has run, whether that keeps its resources or not. */
__attribute__((visibility("default"))) @interface FinchMPSPool : NSObject
+ (FinchMPSPool *)poolOf:(id<MTLCommandBuffer>)buffer;
- (id<MTLBuffer>)bufferOfLength:(NSUInteger)length;
- (id<MTLTexture>)textureOf:(MTLTextureDescriptor *)descriptor;
- (void)giveBack:(id<MTLResource>)resource;
/* To be asked before each command buffer that uses the pool is committed. */
- (void)keepUntilDone:(id<MTLCommandBuffer>)buffer;
@end

/* After a kernel was encoded that reads it. */
__attribute__((visibility("default"))) void FinchMPSWasRead(id imageOrMatrix);
__attribute__((visibility("default"))) id<MTLDevice> FinchMPSDeviceOf(NSCoder *coder);

/* A buffer from some byte on. */
__attribute__((visibility("default"))) @interface FinchMPSPart : NSObject
+ (FinchMPSPart *)of:(id<MTLBuffer>)buffer at:(NSUInteger)offset;
@property (readonly) id<MTLBuffer> buffer;
@property (readonly) NSUInteger offset;
@end

/* A framework's own kernels, from the library that was compiled into it. */
__attribute__((visibility("default"))) @interface FinchMPSKernels : NSObject
- (instancetype)initWithBytes:(const void *)bytes length:(size_t)length;
/* Runs one, `threads` times: with the textures, then the work and the buffers as bytes or objects (id<MTLBuffer>, FinchMPSPart, NSData). */
- (void)run:(NSString *)name on:(id<MTLCommandBuffer>)buffer label:(NSString *)label textures:(NSArray<id<MTLTexture>> *)textures work:(const void *)work length:(size_t)length buffers:(NSArray *)buffers
    sampler:(id<MTLSamplerState>)sampler threads:(MTLSize)threads;
@end
