// SPDX-License-Identifier: MIT OR Apache-2.0
// The functions of MetalPerformanceShaders itself; its classes are in the frameworks inside it.
#import <MPSCore/MPSCore.h>

BOOL MPSSupportsMTLDevice(id<MTLDevice> device);
typedef NS_OPTIONS(NSUInteger, MPSDeviceOptions) { MPSDeviceOptionsDefault };
id<MTLDevice> MPSGetPreferredDevice(MPSDeviceOptions options);
void MPSHintTemporaryMemoryHighWaterMark(id<MTLCommandBuffer> buffer, NSUInteger bytes);
void MPSSetHeapCacheDuration(id<MTLCommandBuffer> buffer, double seconds);

/* Says yes for the whole framework, which isn't there yet: programs that ask do without. What there is works on any device that they pass. */
BOOL
MPSSupportsMTLDevice(id<MTLDevice> device)
{
    return NO;
}
id<MTLDevice>
MPSGetPreferredDevice(MPSDeviceOptions options)
{
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    return d && MPSSupportsMTLDevice(d) ? d : nil;
}

/* Hints for the memory of temporary objects, which lives with its command buffer (FinchMPSPool). */
void MPSHintTemporaryMemoryHighWaterMark(id<MTLCommandBuffer> buffer, NSUInteger bytes) {}
void MPSSetHeapCacheDuration(id<MTLCommandBuffer> buffer, double seconds) {}
