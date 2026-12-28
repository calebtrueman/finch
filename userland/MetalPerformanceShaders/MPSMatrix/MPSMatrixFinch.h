// SPDX-License-Identifier: MIT OR Apache-2.0
// What the matrix kernels share.
#import <MPSMatrix/MPSMatrix.h>
#import "MPSFinch.h"
#import "MPSKernels.h"

/* What a kernel was made with. */
typedef struct {
    NSUInteger rows, columns, sides;        /* sides: how many right hand sides */
    BOOL lower, turned, right, unit;
    double alpha, beta;
} MPSMade;
@interface MPSMatrixUnaryKernel () {
@protected
    MPSMade _shape;
}
@end
@interface MPSMatrixBinaryKernel () {
@protected
    MPSMade _shape;
}
@end

/* Runs one of the kernels of MPSMatrix.metal. */
void FinchMPSMatrixRun(MPSKernel *k, id<MTLCommandBuffer> buffer, NSString *name, const MPSMatrixWork *w, NSArray *buffers, NSUInteger x, NSUInteger y, NSUInteger z);
