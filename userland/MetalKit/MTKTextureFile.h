/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Files that hold textures as the GPU reads them: KTX and PVR. */
#import <MetalKit/MetalKit.h>
/* Whether data is such a file. */
BOOL FinchMTKIsTextureFile(NSData *data);
/* Its texture; nil and why in what fails. */
id<MTLTexture> FinchMTKTextureFromFile(NSData *data, id<MTLDevice> device, NSDictionary *options, NSString **why);
