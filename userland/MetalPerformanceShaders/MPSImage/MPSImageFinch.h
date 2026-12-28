// SPDX-License-Identifier: MIT OR Apache-2.0
// What the image filters share. The base classes find out what is read and written; each filter does one pair of 2D textures.
#import <MPSImage/MPSImage.h>
#import "MPSFinch.h"
#import "MPSKernels.h"

@interface MPSUnaryImageKernel (Finch)
/* For a filter to have: */
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w;
/* How far it looks around a pixel, to the left and right, above and below. */
- (MPSOffset)reach;
/* It has read all of the source before it writes. */
- (BOOL)worksInPlace;

/* For it to use: */
- (void)run:(NSString *)name on:(id<MTLCommandBuffer>)buffer textures:(NSArray *)textures work:(const MPSWork *)w buffers:(NSArray *)buffers;     /* a thread for each pixel of w->size */
- (void)run:(NSString *)name on:(id<MTLCommandBuffer>)buffer textures:(NSArray *)textures work:(const MPSWork *)w buffers:(NSArray *)buffers sampler:(id<MTLSamplerState>)s threads:(MTLSize)threads;
/* Runs one kernel along rows, then another (or the same) along columns, with 32-bit floats between. */
- (void)twice:(NSString *)name on:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w rows:(NSArray *)rows columns:(NSArray *)columns;
@end

/* Runs one of the kernels of MPSImage.metal. */
void FinchMPSRun(MPSKernel *k, id<MTLCommandBuffer> buffer, NSString *name, NSArray *textures, const MPSWork *w, NSArray *buffers, id<MTLSamplerState> sampler, MTLSize threads);
/* One picture of a texture, as a 2D texture. */
id<MTLTexture> FinchMPSSlice(id<MTLTexture> t, NSUInteger slice, NSUInteger level);
MPSLook FinchMPSLook(id<MTLTexture> t, MPSOffset offset, MPSImageEdgeMode mode);
NSUInteger FinchMPSChannels(MTLPixelFormat format);
/* A temporary texture of 32-bit floats on the command buffer; give it back when all that reads it is encoded. */
id<MTLTexture> FinchMPSBetween(id<MTLCommandBuffer> buffer, NSUInteger width, NSUInteger height);
void FinchMPSDone(id<MTLCommandBuffer> buffer, id<MTLResource> resource);
void FinchMPSRegionTo(NSCoder *coder, NSString *prefix, MTLRegion r);
MTLRegion FinchMPSRegionFrom(NSCoder *coder, NSString *prefix);
/* The part of a clip that is in what it clips. */
MTLRegion FinchMPSWithin(MTLRegion clip, MTLSize size);
