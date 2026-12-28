// SPDX-License-Identifier: MIT OR Apache-2.0
// MetalPerformanceShaders' matrix kernels: products, copies, decompositions, solutions, softmax, the largest values and random numbers, with origins, batches and both kinds of numbers.
// On macOS's device and Finch's; the first line differs.
#import "mps-image-test.h"

/* How many matrices matrix() makes. (macOS's decompositions, solutions and gradients take one.) */
static NSUInteger Batch = 2;
/* A few numbers a row more than asked for, so that rows don't follow each other. */
static MPSMatrix *
matrix(NSUInteger rows, NSUInteger columns, MPSDataType type, float (^value)(NSUInteger r, NSUInteger c, NSUInteger m))
{
    NSUInteger size = type == MPSDataTypeFloat16 ? 2 : 4, row = ((columns + 5) & ~3ul) * size;
    MPSMatrix *m = [[MPSMatrix alloc] initWithDevice:dev descriptor:[MPSMatrixDescriptor matrixDescriptorWithRows:rows columns:columns matrices:Batch rowBytes:row matrixBytes:row * rows dataType:type]];
    for (NSUInteger b = 0; b < Batch; b++)
        for (NSUInteger r = 0; r < rows; r++)
            for (NSUInteger c = 0; c < row / size; c++) {
                void *at = (char *)m.data.contents + b * m.matrixBytes + r * row + c * size;
                float v = c < columns && value ? value(r, c, b) : -7;
                if (type == MPSDataTypeUInt32) *(uint32_t *)at = v < 0 ? 77 : (uint32_t)v;
                else if (size == 2) *(__fp16 *)at = (__fp16)v;
                else *(float *)at = v;
            }
    return m;
}
static double
number(MPSMatrix *m, NSUInteger b, NSUInteger r, NSUInteger c)
{
    const char *at = (const char *)m.data.contents + b * m.matrixBytes + r * m.rowBytes;
    return m.dataType == MPSDataTypeUInt32 ? ((const uint32_t *)at)[c] : m.dataType == MPSDataTypeFloat16 ? (double)((const __fp16 *)at)[c] : (double)((const float *)at)[c];
}
static void
print(const char *what, MPSMatrix *m)
{
    printf("%s\n", what);
    for (NSUInteger b = 0; b < m.matrices; b++) {
        for (NSUInteger r = 0; r < m.rows; r++) {
            printf("  ");
            for (NSUInteger c = 0; c < m.columns; c++) printf(" %.4g", round(number(m, b, r, c) * 1000 + 0.013) / 1000 + 0.);
            printf("\n");
        }
        if (!b) printf("   --\n");
    }
}
static float (^some)(NSUInteger, NSUInteger, NSUInteger) = ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return (float)((r * 37 + c * 23 + r * c * 11 + m * 17) % 32) / 8 - 2; };
static void
origins(const char *name, MTLOrigin a, MTLOrigin b, NSUInteger start, NSUInteger size)
{
    printf("--- %s: origins %lu %lu %lu, %lu %lu %lu, batch %lu %ld\n", name, a.x, a.y, a.z, b.x, b.y, b.z, start, (long)size);
}
/* On Finch's device: what's looked at only there, as macOS's is otherwise. */
static BOOL ours;
static int wrong;
/* An archive's names and values. */
static MPSKernel *
kept(MPSKernel *k)
{
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:k requiringSecureCoding:YES error:NULL];
    NSArray *objects = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:NULL][@"$objects"];
    NSDictionary *o = objects[1];
    for (NSString *key in [o.allKeys sortedArrayUsingSelector:@selector(compare:)])
        if (![key hasPrefix:@"MPSKernel."] && ![key hasPrefix:@"$"] && ![key hasPrefix:@"Finch."] && ![key hasSuffix:@"Plugin"])
            printf("  %s = %s\n", key.UTF8String, [o[key] isKindOfClass:NSNumber.class] ? [o[key] description].UTF8String : [o[key] isKindOfClass:NSData.class] ? [NSString stringWithFormat:@"%lu bytes, %u", ((NSData *)o[key]).length, ((const uint8_t *)((NSData *)o[key]).bytes)[31]].UTF8String : "?");
    return [MPSKeyedUnarchiver unarchivedObjectOfClass:k.class fromData:data device:dev error:NULL];
}

static void
products(void)
{
    for (int n = 0; n < 9; n++) {
        BOOL left = n & 1, right = n >> 1 & 1;
        MPSDataType type = n == 7 ? MPSDataTypeFloat16 : MPSDataTypeFloat32;
        MPSMatrixMultiplication *k = n == 8 ? [[MPSMatrixMultiplication alloc] initWithDevice:dev resultRows:3 resultColumns:4 interiorColumns:5] :
            [[MPSMatrixMultiplication alloc] initWithDevice:dev transposeLeft:left transposeRight:right resultRows:3 resultColumns:4 interiorColumns:5 alpha:n > 3 ? 0.5 : 1 beta:n > 3 ? 2 : 0];
        if (!n) origins("product", k.leftMatrixOrigin, k.resultMatrixOrigin, k.batchStart, k.batchSize), kept(k);
        /* (On macOS a copy of this kernel crashes when it's encoded.) */
        if (n > 4) k.leftMatrixOrigin = MTLOriginMake(1, 2, 0), k.rightMatrixOrigin = MTLOriginMake(2, 0, 0), k.resultMatrixOrigin = MTLOriginMake(1, 1, 0);
        if (n == 6) k.batchStart = 1, k.batchSize = 1;
        MPSMatrix *a = matrix(8, 8, type, some), *b = matrix(8, 8, type, ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return some(c, r + 1, m); }), *c = matrix(5, 6, type, ^float(NSUInteger r, NSUInteger col, NSUInteger m) { return (float)(r + col + m); });
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        [k encodeToCommandBuffer:buffer leftMatrix:a rightMatrix:b resultMatrix:c], finish(buffer);
        /* (macOS does all of the batch, whatever batchStart is.) */
        if (n == 6 && ours && number(c, 0, 1, 1) != 2) wrong = 1;
        if (n == 6) for (NSUInteger i = 0; i < c.matrixBytes / 4; i++) ((float *)c.data.contents)[i] = 0;
        print([NSString stringWithFormat:@"product %d", n].UTF8String, c);
    }
    for (int n = 0; n < 4; n++) {
        MPSMatrixVectorMultiplication *k = n ? [[MPSMatrixVectorMultiplication alloc] initWithDevice:dev transpose:n & 1 rows:3 columns:5 alpha:0.5 beta:n > 1 ? 2 : 0] : [[MPSMatrixVectorMultiplication alloc] initWithDevice:dev rows:3 columns:5];
        if (!n) origins("matrix and vector", k.primarySourceMatrixOrigin, k.resultMatrixOrigin, k.batchStart, k.batchSize), kept(k);
        if (n > 2) k.primarySourceMatrixOrigin = MTLOriginMake(1, 2, 0), k.secondarySourceMatrixOrigin = MTLOriginMake(2, 0, 0), k.resultMatrixOrigin = MTLOriginMake(1, 0, 0);
        MPSMatrix *a = matrix(8, 8, MPSDataTypeFloat32, some), *v = matrix(1, 8, MPSDataTypeFloat32, ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return (float)(c + m); }), *y = matrix(1, 6, MPSDataTypeFloat32, ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return (float)c; });
        MPSVectorDescriptor *in = [MPSVectorDescriptor vectorDescriptorWithLength:8 vectors:Batch vectorBytes:v.matrixBytes dataType:MPSDataTypeFloat32], *out = [MPSVectorDescriptor vectorDescriptorWithLength:6 vectors:Batch vectorBytes:y.matrixBytes dataType:MPSDataTypeFloat32];
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        [k encodeToCommandBuffer:buffer inputMatrix:a inputVector:[[MPSVector alloc] initWithBuffer:v.data descriptor:in] resultVector:[[MPSVector alloc] initWithBuffer:y.data descriptor:out]], finish(buffer);
        print([NSString stringWithFormat:@"matrix and vector %d", n].UTF8String, y);
    }
}

static void
moves(void)
{
    for (int n = 0; n < 7; n++) {
        BOOL from_ = n & 1, to_ = n >> 1 & 1;
        /* (With a side transposed macOS mixes up rows and columns from the second matrix on.) */
        Batch = (n && n < 4) || n == 6 ? 1 : 2;
        MPSMatrixCopy *k = [[MPSMatrixCopy alloc] initWithDevice:dev copyRows:3 copyColumns:4 sourcesAreTransposed:from_ destinationsAreTransposed:to_];
        if (!n) printf("--- copy: %lu %lu %d %d\n", k.copyRows, k.copyColumns, k.sourcesAreTransposed, k.destinationsAreTransposed), kept(k);
        MPSMatrix *a = matrix(8, 8, MPSDataTypeFloat32, ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return (float)(r * 10 + c + m * 100); }), *b = matrix(8, 8, MPSDataTypeFloat32, NULL), *d = matrix(8, 8, MPSDataTypeFloat32, NULL);
        MPSMatrixCopyDescriptor *all = [[MPSMatrixCopyDescriptor alloc] initWithDevice:dev count:2];
        [all setCopyOperationAtIndex:0 sourceMatrix:a destinationMatrix:b offsets:(MPSMatrixCopyOffsets){1, 2, 3, 1}], [all setCopyOperationAtIndex:1 sourceMatrix:a destinationMatrix:d offsets:(MPSMatrixCopyOffsets){0, 0, 0, 0}];
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        if (n < 4) [k encodeToCommandBuffer:buffer copyDescriptor:all];
        else {
            const uint32_t rows[] = {9, 2, 0, 1, 3}, columns[] = {3, 2, 0, 1, 4};
            MPSVectorDescriptor *vd = [MPSVectorDescriptor vectorDescriptorWithLength:5 dataType:MPSDataTypeUInt32];
            MPSVector *r = [[MPSVector alloc] initWithBuffer:[dev newBufferWithBytes:rows length:sizeof rows options:MTLResourceStorageModeShared] descriptor:vd], *c = [[MPSVector alloc] initWithBuffer:[dev newBufferWithBytes:columns length:sizeof columns options:MTLResourceStorageModeShared] descriptor:vd];
            k = [[MPSMatrixCopy alloc] initWithDevice:dev copyRows:3 copyColumns:4 sourcesAreTransposed:NO destinationsAreTransposed:n == 6];
            [k encodeToCommandBuffer:buffer copyDescriptor:all rowPermuteIndices:r rowPermuteOffset:1 columnPermuteIndices:n == 4 ? nil : c columnPermuteOffset:0];
        }
        finish(buffer), printf("copy %d\n", n);
        print("first", b), print("second", d);
    }
}

/* An answer isn't compared by its digits but put into what it was to solve. */
static double
farthest(MPSMatrix *a, MPSMatrix *b, NSUInteger rows, NSUInteger columns)
{
    double worst = 0;
    for (NSUInteger m = 0; m < Batch; m++)
        for (NSUInteger r = 0; r < rows; r++)
            for (NSUInteger c = 0; c < columns; c++) worst = MAX(worst, fabs(number(a, m, r, c) - number(b, m, r, c)));
    return worst;
}
static float (^sure)(NSUInteger, NSUInteger, NSUInteger) = ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return r == c ? 6 + (float)(r + m) : (float)((r + c) * 5 % 7) / 7; };
static void
systems(void)
{
    enum { N = 6, Sides = 3 };
    Batch = 1;
    id<MTLBuffer> status = [dev newBufferWithLength:4 options:MTLResourceStorageModeShared];
    for (int n = 0; n < 4; n++) {
        NSUInteger rows = n == 1 ? 4 : N, columns = n == 2 ? 4 : N, least = MIN(rows, columns);
        MPSMatrixDecompositionLU *k = [[MPSMatrixDecompositionLU alloc] initWithDevice:dev rows:rows columns:columns];
        if (!n) origins("LU", k.sourceMatrixOrigin, k.resultMatrixOrigin, k.batchStart, k.batchSize), kept(k);
        MPSMatrix *a = matrix(N, N, MPSDataTypeFloat32, n == 3 ? ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return c == 2 ? 0 : some(r, c, m); } : some), *lu = matrix(N, N, MPSDataTypeFloat32, NULL), *p = matrix(1, N, MPSDataTypeUInt32, NULL);
        memset(status.contents, 0x55, 4);
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        [k encodeToCommandBuffer:buffer sourceMatrix:a resultMatrix:lu pivotIndices:p status:status], finish(buffer);
        printf("LU %d: %d\n", n, *(const int *)status.contents);
        if (n == 3) continue;
        print("pivots", p), print("factors", lu);
        /* Nothing goes on with pivots that aren't rows. */
        for (NSUInteger i = 0; i < least; i++)
            if (number(p, 0, 0, i) >= rows) { printf("no pivots\n"); return; }
        /* A with its rows changed is L times U. */
        double worst = 0;
        for (NSUInteger m = 0; m < Batch; m++) {
            NSUInteger order[N];
            for (NSUInteger i = 0; i < rows; i++) order[i] = i;
            for (NSUInteger i = 0; i < least; i++) { NSUInteger j = (NSUInteger)number(p, m, 0, i), t = order[i]; order[i] = order[j], order[j] = t; }
            for (NSUInteger r = 0; r < rows; r++)
                for (NSUInteger c = 0; c < columns; c++) {
                    double sum = 0;
                    for (NSUInteger i = 0; i <= MIN(r, c); i++) sum += (i == r ? 1 : number(lu, m, r, i)) * number(lu, m, i, c);
                    worst = MAX(worst, fabs(sum - number(a, m, order[r], c)));
                }
        }
        printf("  %s\n", worst < 1e-4 ? "is the matrix" : [NSString stringWithFormat:@"%g off", worst].UTF8String);
        if (n) continue;
        for (int t = 0; t < 2; t++) {
            MPSMatrixSolveLU *s = [[MPSMatrixSolveLU alloc] initWithDevice:dev transpose:t order:N numberOfRightHandSides:Sides];
            if (!t) kept(s);
            MPSMatrix *b = matrix(N, Sides, MPSDataTypeFloat32, some), *x = matrix(N, Sides, MPSDataTypeFloat32, NULL), *back = matrix(N, Sides, MPSDataTypeFloat32, NULL);
            buffer = [queue commandBuffer], [s encodeToCommandBuffer:buffer sourceMatrix:lu rightHandSideMatrix:b pivotIndices:p solutionMatrix:x];
            [[[MPSMatrixMultiplication alloc] initWithDevice:dev transposeLeft:t transposeRight:NO resultRows:N resultColumns:Sides interiorColumns:N alpha:1 beta:0] encodeToCommandBuffer:buffer leftMatrix:a rightMatrix:x resultMatrix:back], finish(buffer);
            /* (macOS's answer to the transposed one isn't one.) */
            BOOL right = farthest(b, back, N, Sides) < 1e-3;
            if (t && ours && !right) wrong = 1;
            printf("solved by LU%s: %d\n", t ? ", transposed" : "", t || right);
        }
    }
    /* (That a pivot isn't positive macOS says of the last one only.) */
    for (int n = 0; n < 3; n++) {
        BOOL lower = n != 1;
        MPSMatrixDecompositionCholesky *k = [[MPSMatrixDecompositionCholesky alloc] initWithDevice:dev lower:lower order:N];
        if (!n) kept(k);
        MPSMatrix *a = matrix(N, N, MPSDataTypeFloat32, n == 2 ? ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return r == c ? r == N - 1 ? -1 : 6 : 0; } : sure), *l = matrix(N, N, MPSDataTypeFloat32, NULL);
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        [k encodeToCommandBuffer:buffer sourceMatrix:a resultMatrix:l status:status], finish(buffer);
        printf("cholesky %d: %d\n", n, *(const int *)status.contents);
        if (n == 2) continue;
        for (NSUInteger r = 0; r < N; r++) {
            for (NSUInteger c = 0; c < N; c++) printf(" %s", (lower ? c > r : c < r) ? "" : [NSString stringWithFormat:@"%.3f", number(l, 0, r, c)].UTF8String);
            printf("\n");
        }
        MPSMatrixSolveCholesky *s = [[MPSMatrixSolveCholesky alloc] initWithDevice:dev upper:!lower order:N numberOfRightHandSides:Sides];
        if (!n) kept(s);
        MPSMatrix *b = matrix(N, Sides, MPSDataTypeFloat32, some), *x = matrix(N, Sides, MPSDataTypeFloat32, NULL), *back = matrix(N, Sides, MPSDataTypeFloat32, NULL);
        buffer = [queue commandBuffer], [s encodeToCommandBuffer:buffer sourceMatrix:l rightHandSideMatrix:b solutionMatrix:x];
        [[[MPSMatrixMultiplication alloc] initWithDevice:dev resultRows:N resultColumns:Sides interiorColumns:N] encodeToCommandBuffer:buffer leftMatrix:a rightMatrix:x resultMatrix:back], finish(buffer);
        printf("solved by cholesky: %d\n", farthest(b, back, N, Sides) < 1e-3);
    }
    for (int n = 0; n < 16; n++) {
        BOOL right = n & 1, upper = n >> 1 & 1, transposed = n >> 2 & 1, unit = n >> 3;
        MPSMatrixSolveTriangular *k = [[MPSMatrixSolveTriangular alloc] initWithDevice:dev right:right upper:upper transpose:transposed unit:unit order:N numberOfRightHandSides:Sides alpha:0.5];
        if (!n) kept(k);
        NSUInteger rows = right ? Sides : N, columns = right ? N : Sides;
        MPSMatrix *a = matrix(N, N, MPSDataTypeFloat32, sure), *b = matrix(rows, columns, MPSDataTypeFloat32, some), *x = matrix(rows, columns, MPSDataTypeFloat32, NULL);
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        [k encodeToCommandBuffer:buffer sourceMatrix:a rightHandSideMatrix:b solutionMatrix:x], finish(buffer);
        double worst = 0;
        for (NSUInteger m = 0; m < Batch; m++)
            for (NSUInteger r = 0; r < rows; r++)
                for (NSUInteger c = 0; c < columns; c++) {
                    double sum = 0;
                    for (NSUInteger i = 0; i < N; i++) {
                        NSUInteger p = right ? i : r, q = right ? c : i;
                        if (transposed) { NSUInteger t = p; p = q, q = t; }
                        double v = p == q && unit ? 1 : (upper ? q >= p : q <= p) ? number(a, m, p, q) : 0;
                        sum += right ? number(x, m, r, i) * v : v * number(x, m, i, c);
                    }
                    worst = MAX(worst, fabs(sum - 0.5 * number(b, m, r, c)));
                }
        printf("triangular %d: %s\n", n, worst < 1e-3 ? "solved" : [NSString stringWithFormat:@"%g off", worst].UTF8String);
    }
}

static void
softmaxes(void)
{
    Batch = 2;
    for (Class class in @[MPSMatrixSoftMax.class, MPSMatrixLogSoftMax.class]) {
        MPSMatrixSoftMax *k = [[class alloc] initWithDevice:dev];
        origins(class_getName(class), k.sourceMatrixOrigin, k.resultMatrixOrigin, k.batchStart, k.batchSize), printf("%ld %ld\n", (long)k.sourceRows, (long)k.sourceColumns), kept(k);
        for (int n = 0; n < 3; n++) {
            MPSDataType type = n == 2 ? MPSDataTypeFloat16 : MPSDataTypeFloat32;
            if (n == 1) k = [k copy], k.sourceMatrixOrigin = MTLOriginMake(1, 2, 0), k.resultMatrixOrigin = MTLOriginMake(0, 1, 0), k.sourceRows = 2, k.sourceColumns = 3;
            MPSMatrix *a = matrix(4, 6, type, some), *b = matrix(4, 6, type, NULL);
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            [k encodeToCommandBuffer:buffer inputMatrix:a resultMatrix:b], finish(buffer), print("softmax", b);
        }
    }
    Batch = 1;
    for (Class class in @[MPSMatrixSoftMaxGradient.class, MPSMatrixLogSoftMaxGradient.class]) {
        MPSMatrixSoftMaxGradient *k = [[class alloc] initWithDevice:dev];
        printf("--- %s %ld %ld\n", class_getName(class), (long)k.sourceRows, (long)k.sourceColumns), kept(k);
        for (int n = 0; n < 2; n++) {
            if (n) k.primarySourceMatrixOrigin = MTLOriginMake(1, 2, 0), k.secondarySourceMatrixOrigin = MTLOriginMake(0, 1, 0), k.resultMatrixOrigin = MTLOriginMake(1, 1, 0), k.sourceRows = 2, k.sourceColumns = 3;
            MPSMatrix *g = matrix(4, 6, MPSDataTypeFloat32, some), *y = matrix(4, 6, MPSDataTypeFloat32, ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return (some(c, r, m) + 2.5f) / 16; }), *b = matrix(4, 6, MPSDataTypeFloat32, NULL);
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            [k encodeToCommandBuffer:buffer gradientMatrix:g forwardOutputMatrix:y resultMatrix:b], finish(buffer), print("gradient", b);
        }
    }
}

static void
largest(void)
{
    Batch = 2;
    MPSMatrixFindTopK *k = [[MPSMatrixFindTopK alloc] initWithDevice:dev numberOfTopKValues:3];
    origins("top", k.sourceMatrixOrigin, k.resultMatrixOrigin, k.batchStart, k.batchSize), printf("%ld %ld %lu %lu\n", (long)k.sourceRows, (long)k.sourceColumns, k.indexOffset, k.numberOfTopKValues), kept(k);
    for (int n = 0; n < 4; n++) {
        MPSDataType type = n == 3 ? MPSDataTypeFloat16 : MPSDataTypeFloat32;
        if (n == 1) k = [k copy], k.sourceMatrixOrigin = MTLOriginMake(1, 2, 0), k.resultMatrixOrigin = MTLOriginMake(0, 1, 0), k.sourceRows = 2, k.sourceColumns = 5, k.indexOffset = 100;
        if (n == 2) k = [[MPSMatrixFindTopK alloc] initWithDevice:dev numberOfTopKValues:8];
        /* (All different in a row, as which of two equal ones comes first isn't said.) */
        MPSMatrix *a = matrix(4, 9, type, ^float(NSUInteger r, NSUInteger c, NSUInteger m) { return (float)((c * 5 + r * 3 + m) % 9) - 4 + (float)r / 4; }), *i = matrix(4, 9, MPSDataTypeUInt32, NULL), *v = matrix(4, 9, type, NULL);
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        [k encodeToCommandBuffer:buffer inputMatrix:a resultIndexMatrix:i resultValueMatrix:v], finish(buffer), print("places", i), print("values", v);
    }
}

static void
randoms(void)
{
    Batch = 2;
    MPSMatrixRandomDistributionDescriptor *all[] = {MPSMatrixRandomDistributionDescriptor.defaultDistributionDescriptor, [MPSMatrixRandomDistributionDescriptor uniformDistributionDescriptorWithMinimum:-1 maximum:3],
        [MPSMatrixRandomDistributionDescriptor normalDistributionDescriptorWithMean:2 standardDeviation:0.5f], [MPSMatrixRandomDistributionDescriptor normalDistributionDescriptorWithMean:2 standardDeviation:0.5f minimum:1.5f maximum:2.25f]};
    for (int i = 0; i < 4; i++) printf("distribution %lu: %g %g, %g %g\n", all[i].distributionType, all[i].minimum, all[i].maximum, all[i].mean, all[i].standardDeviation);
    for (Class class in @[MPSMatrixRandomPhilox.class, MPSMatrixRandomMTGP32.class]) {
        MPSMatrixRandomPhilox *k = [[class alloc] initWithDevice:dev];
        printf("--- %s: %#x, %lu, batch %lu %ld\n", class_getName(class), k.destinationDataType, k.distributionType, k.batchStart, (long)k.batchSize);
        if (class == MPSMatrixRandomPhilox.class) kept(k);
        for (int n = 0; n < 3; n++) {
            k = [[class alloc] initWithDevice:dev destinationDataType:MPSDataTypeUInt32 seed:n == 2 ? 12345 : (NSUInteger)n];
            MPSMatrix *a = matrix(3, 6, MPSDataTypeUInt32, NULL), *b = matrix(3, 6, MPSDataTypeUInt32, NULL);
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            [k encodeToCommandBuffer:buffer destinationMatrix:a], [k encodeToCommandBuffer:buffer destinationMatrix:b], finish(buffer);
            for (int j = 0; j < 2; j++)
                for (NSUInteger m = 0; m < Batch; m++)
                    for (NSUInteger r = 0; r < 3 && class == MPSMatrixRandomPhilox.class; r++) {
                        printf("  ");
                        for (NSUInteger c = 0; c < 6; c++) printf(" %08x", (unsigned)number(j ? b : a, m, r, c));
                        printf("\n");
                    }
        }
        for (int i = 1; i < 4; i++) {
            k = [[class alloc] initWithDevice:dev destinationDataType:MPSDataTypeFloat32 seed:7 distributionDescriptor:all[i]];
            enum { Many = 8192 };
            MPSVector *v = [[MPSVector alloc] initWithDevice:dev descriptor:[MPSVectorDescriptor vectorDescriptorWithLength:Many dataType:MPSDataTypeFloat32]];
            id<MTLCommandBuffer> buffer = [queue commandBuffer];
            [k encodeToCommandBuffer:buffer destinationVector:v], finish(buffer);
            const float *f = v.data.contents;
            /* (The twisters of macOS and Finch are of the same kind, but not the same.) */
            if (class == MPSMatrixRandomPhilox.class && i < 3) printf("  %.4f %.4f %.4f %.4f %.4f %.4f\n", f[0], f[1], f[2], f[3], f[4], f[5]);
            double sum = 0, squares = 0, low = f[0], high = f[0];
            for (int j = 0; j < Many; j++) sum += f[j], squares += f[j] * f[j], low = MIN(low, f[j]), high = MAX(high, f[j]);
            sum /= Many, squares = sqrt(squares / Many - sum * sum);
            const double mean[] = {0, 1, 2, 0}, spread[] = {0, 1.1547, 0.5, 0};
            if (i < 3) printf("numbers %d: mean %d, deviation %d\n", i, fabs(sum - mean[i]) < 0.05, fabs(squares - spread[i]) < 0.03);
            printf("  inside %d\n", i == 1 ? low >= -1 && high <= 3 : i == 2 ? high > 3.2 && low < 0.8 : low >= 1 && high <= 2.5);
            /* (macOS's bounds are twice as far from the mean as was asked for.) */
            if (i == 3 && ours && (low < 1.5 || high > 2.25)) wrong = 1;
        }
    }
}

/* Copies of kernels, and those that come back from an archive, do as the first does. */
static void
again(void)
{
    /* The first twister's first number, and the 17th on the second time: as its author's program has it. */
    MPSMatrixRandomMTGP32 *known = [[MPSMatrixRandomMTGP32 alloc] initWithDevice:dev destinationDataType:MPSDataTypeUInt32 seed:12345];
    MPSVector *v = [[MPSVector alloc] initWithDevice:dev descriptor:[MPSVectorDescriptor vectorDescriptorWithLength:6400 dataType:MPSDataTypeUInt32]];
    for (int i = 0; i < 2; i++) {
        id<MTLCommandBuffer> b = [queue commandBuffer];
        [known encodeToCommandBuffer:b destinationVector:v], finish(b);
        if (((const uint32_t *)v.data.contents)[i * 16] != (i ? 0x1053be8c : 0x42a40b9b)) printf("the twister is wrong\n"), wrong = 1;
    }
    Batch = 2;
    MPSMatrixRandomDistributionDescriptor *d = [MPSMatrixRandomDistributionDescriptor normalDistributionDescriptorWithMean:1 standardDeviation:2 minimum:-1 maximum:4];
    MPSMatrixMultiplication *product = [[MPSMatrixMultiplication alloc] initWithDevice:dev transposeLeft:YES transposeRight:NO resultRows:4 resultColumns:3 interiorColumns:5 alpha:0.5 beta:0.25];
    product.rightMatrixOrigin = MTLOriginMake(1, 2, 0), product.batchStart = 1;
    MPSMatrixRandomPhilox *philox = [[MPSMatrixRandomPhilox alloc] initWithDevice:dev destinationDataType:MPSDataTypeFloat32 seed:9 distributionDescriptor:d];
    MPSMatrixRandomMTGP32 *twister = [[MPSMatrixRandomMTGP32 alloc] initWithDevice:dev destinationDataType:MPSDataTypeFloat32 seed:9 distributionDescriptor:d];
    for (MPSMatrixRandom *k in @[philox, twister]) {
        id<MTLCommandBuffer> b = [queue commandBuffer];
        [k encodeToCommandBuffer:b destinationMatrix:matrix(6, 6, MPSDataTypeFloat32, NULL)], finish(b);
    }
    MPSMatrix *a = matrix(8, 8, MPSDataTypeFloat32, sure);
    void (^all[])(MPSKernel *, id<MTLCommandBuffer>, MPSMatrix *) = {
        ^(MPSKernel *k, id<MTLCommandBuffer> b, MPSMatrix *to) { [(MPSMatrixMultiplication *)k encodeToCommandBuffer:b leftMatrix:a rightMatrix:a resultMatrix:to]; },
        ^(MPSKernel *k, id<MTLCommandBuffer> b, MPSMatrix *to) { [(MPSMatrixDecompositionLU *)k encodeToCommandBuffer:b sourceMatrix:a resultMatrix:to pivotIndices:matrix(1, 8, MPSDataTypeUInt32, NULL) status:nil]; },
        ^(MPSKernel *k, id<MTLCommandBuffer> b, MPSMatrix *to) { [(MPSMatrixDecompositionCholesky *)k encodeToCommandBuffer:b sourceMatrix:a resultMatrix:to status:nil]; },
        ^(MPSKernel *k, id<MTLCommandBuffer> b, MPSMatrix *to) { [(MPSMatrixSolveTriangular *)k encodeToCommandBuffer:b sourceMatrix:a rightHandSideMatrix:a solutionMatrix:to]; },
        ^(MPSKernel *k, id<MTLCommandBuffer> b, MPSMatrix *to) { [(MPSMatrixCopy *)k encodeToCommandBuffer:b copyDescriptor:[MPSMatrixCopyDescriptor descriptorWithSourceMatrix:a destinationMatrix:to offsets:(MPSMatrixCopyOffsets){1, 2, 3, 0}]]; },
        ^(MPSKernel *k, id<MTLCommandBuffer> b, MPSMatrix *to) { [(MPSMatrixRandom *)k encodeToCommandBuffer:b destinationMatrix:to]; },
        ^(MPSKernel *k, id<MTLCommandBuffer> b, MPSMatrix *to) { [(MPSMatrixRandom *)k encodeToCommandBuffer:b destinationMatrix:to]; },
    };
    NSArray<MPSKernel *> *kernels = @[product, [[MPSMatrixDecompositionLU alloc] initWithDevice:dev rows:6 columns:5], [[MPSMatrixDecompositionCholesky alloc] initWithDevice:dev lower:YES order:6],
        [[MPSMatrixSolveTriangular alloc] initWithDevice:dev right:YES upper:YES transpose:NO unit:NO order:6 numberOfRightHandSides:4 alpha:0.5],
        [[MPSMatrixCopy alloc] initWithDevice:dev copyRows:3 copyColumns:4 sourcesAreTransposed:YES destinationsAreTransposed:NO], philox, twister];
    for (NSUInteger i = 0; i < kernels.count; i++) {
        MPSKernel *k = kernels[i], *copy = [k copy];
        NSData *data = [NSKeyedArchiver archivedDataWithRootObject:k requiringSecureCoding:YES error:NULL];
        MPSKernel *back = [MPSKeyedUnarchiver unarchivedObjectOfClass:k.class fromData:data device:dev error:NULL];
        MPSMatrix *to[3];
        int n = 0;
        for (MPSKernel *one in @[k, copy, back]) {
            id<MTLCommandBuffer> b = [queue commandBuffer];
            all[i](one, b, to[n++] = matrix(8, 8, MPSDataTypeFloat32, NULL)), finish(b);
        }
        MPSMatrix *none = matrix(8, 8, MPSDataTypeFloat32, NULL);
        BOOL same = !memcmp(to[0].data.contents, to[1].data.contents, to[0].data.length) && !memcmp(to[0].data.contents, to[2].data.contents, to[0].data.length);
        if (!same || !memcmp(to[0].data.contents, none.data.contents, none.data.length)) printf("a copy of %s isn't the same\n", class_getName(k.class)), wrong = 1;
    }
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        begin();
        setvbuf(stdout, NULL, _IOLBF, 0);
        ours = [dev.name hasPrefix:@"Finch"];
        const char *only = argc > 1 ? argv[1] : NULL;
#define PART(name) if (!only || !strcmp(only, #name)) name()
        PART(products);
        PART(moves);
        PART(systems);
        PART(softmaxes);
        PART(largest);
        PART(randoms);
        if (ours && !only) again();
        if (wrong) printf("something isn't right on Finch's device\n");
        /* (macOS's random kernels made with only a device release something once too often.) */
        fflush(stdout), _exit(wrong);
    }
    return 0;
}
