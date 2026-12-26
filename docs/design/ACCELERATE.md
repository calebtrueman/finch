# Accelerate

Apple's Accelerate framework is an umbrella for vector math, image work,
matrix math and neural-network routines. Finch builds its own
`Accelerate.framework` at Apple's install path, laid out as Apple's:

```
Accelerate.framework/Versions/A/Accelerate          re-exports vecLib and vImage
  Frameworks/vecLib.framework/Versions/A/vecLib     re-exports the libraries below
    libvDSP.dylib     all of vDSP
    libvMisc.dylib    vForce, vfp, vBasicOps, vBigNum, vectorOps
    libBLAS.dylib     BLAS levels 1-3: CBLAS and Fortran, in every ABI
    libLAPACK.dylib   LAPACK 3.12, in every ABI
    libQuadrature.dylib     quadrature_integrate
    libLinearAlgebra.dylib  la_object_t matrices, vectors and splats
    libSparseBLAS.dylib     Sparse/BLAS.h, all four scalar types
    libSparse.dylib         Sparse/Solve.h: direct and iterative sparse solvers
    libBNNS.dylib           neural-network layers and tensor operations
  Frameworks/vImage.framework/Versions/A/vImage     vImage (the calls apps import)
```

Each library exports the symbols Apple's `.tbd` for it lists and Finch defines
(`userland/Accelerate/tbd-exports.py`), so a symbol is always found in the
library that has it on macOS.

## vDSP

`userland/Accelerate/vDSP/` implements every public vDSP function of the SDK
baseline (469), in single and double precision:

- `vector.c`: arithmetic, scalar forms, clipping and thresholds, reductions
  (with index), dot products, sums, integration, interpolation and tables,
  ramps (including the fixed-point `vrampmul` forms), gathering, compression,
  sorting, decibels and polar/rectangular conversion;
- `convert.c`: conversions between floating point and 8-, 16-, 24- and 32-bit
  integers, and between single and double precision;
- `complex.c`: split-complex vectors, spectra, coherence, transfer functions,
  complex convolution and matrices, and interleaving;
- `fft.c`: FFT setups, complex and real FFTs (in place, out of place, multiple
  and two-dimensional, radix 2, 3 and 5), DFT and DCT setups and execution
  (planar and interleaved) and the fixed 16- and 32-point FFTs;
- `filter.c`: convolution, decimation, `deq22`, cascaded biquads (single and
  multi-channel, with coefficient ramps), image filters, Wiener-Levinson,
  windows and matrix multiply, transpose and copy.

They follow Apple's behaviour where it departs from `vDSP.h`'s pseudocode,
found by running Apple's routines:

- complex FFTs and DFTs are unscaled in both directions;
- real-to-complex transforms return twice the DFT, packed with the DC and
  Nyquist terms in element 0, and their inverses are unscaled;
- DFT and DCT setups accept only the lengths Apple's do (Apple's own DCT setup
  overruns memory on some lengths it rejects in `vDSP.h`);
- out-of-range float-to-integer conversions give the bit patterns Apple's
  vector code gives (a saturating 32- or 64-bit conversion, then the low
  bits), routine by routine;
- `vDSP_biquadm_SetActiveFilters` switches sections, not channels, and an
  inactive section passes its input through.

Transforms are computed in double precision by a radix-2 FFT combined with a
small DFT for the odd factor, so results agree with Apple's to rounding.

## vMisc

`userland/Accelerate/vMisc/` has all of libvMisc's public API:

- `vforce.c`: vForce's array functions in both precisions, also under their
  Fortran names (`vvexpf_`, `VVEXPF`, `VVEXPF_`);
- `vfp.c`: the `vFloat` functions of `vfp.h`;
- `bignum.c`: vBasicOps' lane arithmetic (8- to 128-bit lanes) and vBigNum's
  128- to 1024-bit numbers, as little-endian words; where `vBasicOps.h` speaks
  of big-endian "even" elements, those are the upper lanes, and shift counts
  come from byte 0 (and byte 8), as on Apple's;
- `vectorops.c`: vecLib's original BLAS over `vFloat` arrays.

Apple's give +0 for `sinpi` and `tanpi` at the integers (except double
`sinpi`, whose zero has the sign of x times (-1)^x) and +0 for zero
remainders, and `vsincosf` returns cosines and stores sines; Finch's do the
same. Apple's arm64 `vIsamax`, `vIsamin`, `vIsmax`, `vIsmin`, `vSnrm2`,
`vSgevv`, `vSndot` and `vSnaxpy` do not compute what `vectorOps.h` describes
(they return other indexes, a negative norm or leave their output alone);
Finch's follow the header. The 50 libvMisc symbols with no public declaration
(`vMultMatMat_4x4` and the like) are not provided.

## BLAS

`userland/Accelerate/BLAS/` is Finch's BLAS: levels 1, 2 and 3 in single,
double, complex and double complex precision (`blas-template.inc`, included
once per precision by `blas.c`), with the reference BLAS's algorithms, the
`catlas_` and `appleblas_` extensions and the mixed-precision dot products.
Every operation goes through a matrix descriptor (storage kind, triangle, unit
diagonal, transposed, conjugated), so a row-major CBLAS call is the
column-major one on the transpose with flags flipped, as the reference CBLAS
does it. A non-trivial op(A) is packed before multiplying.

Apple exports each routine under several names and ABIs: the legacy Fortran
ones (`sgemm_`, `sgemm`, `SGEMM`; 32-bit integers, and real functions return
`double` as `fortran_blas.h` says), `blas_new.h`'s (`sgemm$NEWLAPACK`, and
`$NEWLAPACK$ILP64` with 64-bit integers), and CBLAS in the same three forms.
Finch implements each once, with 64-bit integers; `BLAS/gen-abi.py` reads the
SDK's headers and Apple's `.tbd` at build time and writes a wrapper per
exported name (1,220).

Where Apple's departs from the reference BLAS, Finch's follows Apple's:
`herk` and `her2k` keep beta times the imaginary part of the diagonal rather
than zeroing it.

Bad arguments are caught in the wrappers (`check.c`), with macOS's outcome: the
handler set with `SetBLASParamErrorProc` is called and the routine returns, or,
with no handler, a message is printed and the program exits with status 255.
The 32-bit, 64-bit and legacy interfaces each have their own handler. A bad
Fortran letter goes to `xerbla`. What the handler gets differs by routine, and
is copied: most give the first bad argument's number, complex level 2 names
every bad argument and gives its value, and most of level 1 checks nothing.
`blas-args-test` compares all 294 routines, with each argument wrong in turn and
with several wrong at once. Level 3's extra line on stderr is worded a little
differently, and `appleblas_?geadd` returns after a report, as the header says,
where macOS's runs on.

## vImage

`userland/Accelerate/vImage/` is Finch's vImage, one file per header area:
`convert.c`, `convert-channels.c`, `convert-10bit.c`, `convert-dither.c` and
`convert-ycbcr.c` (`Conversion.h`),
`alpha.c`, `morphology.c`, `histogram.c`, `convolution.c`, `transform.c`
(matrix multiply, gamma, lookup tables, piecewise functions) and `geometry.c`;
`common.h` holds the buffer checks and sample conversions they share, and
`legacy.c` the CoreGraphics interop (`vImageBuffer_InitWithCGImage`,
`vImageCreateCGImageFromBuffer`). `Alpha.h`, `Convolution.h`, `Histogram.h`,
All of its headers are complete.

vImage's results are matched to Apple's, quirks included: its vector loops
(groups of four pixels) and scalar tails compute some operations differently,
and divisions use NEON's reciprocal estimate refined twice, so `common.h` has
both. Geometry follows Apple's design, where shears are the resampling core:
each line is resampled with a normalized Lanczos kernel at positions rounded to
64 phases a pixel (fewer when shrinking), scaling is two shears and rotation an
exact quarter turn then three shears. Those match Apple's in floating point;
Apple's 8- and 16-bit resamplers use fixed-point weights and can differ from
Finch's by one, and Finch's affine warp samples the inverse map directly,
within about a level of Apple's. Where Apple's departs from its header through
a bug (flood fills storing a 16-bit value's low byte twice, reads past a
buffer's edge), Finch follows the header, and the tests compare only result
codes there.

`convert-10bit.c` has the 10-bit RGB formats (RGBA1010102, XRGB2101010,
ARGB2101010), whose results Apple computes in fixed point in its vector loops
(groups of eight pixels) and with the header's or single-precision formulas in
the scalar tail; Finch does the same, so they match.

`convert-dither.c` has the dithered conversions and the 1-, 2- and 4-bit
planar and indexed formats. Ordered dithering adds Finch's own blue noise (a
64 by 64 void-and-cluster pattern made at first use), so it agrees with
Apple's in kind, not sample for sample. Apple's 2- and 4-bit conversions step
the destination by the source's `rowBytes` when not diffusing, writing past
a narrower destination; Finch's use the destination's.

`convert-ycbcr.c` has the Y'CbCr conversions (4:4:4, 4:2:2 and 4:2:0; 8, 10
and 16 bits) with Apple's arithmetic, worked out from its results: fixed point
for Y'CbCr to 8-bit RGB and for 8-bit RGB to 8-bit Y'CbCr, single precision
elsewhere (one apart from Apple's in a few 10- and 16-bit samples). The
generated conversions are Finch's own layout of the opaque structures.

`utilities.c` has `vImage_Utilities.h` and `BasicImageTypes.h`: buffer
allocation (with Apple's row padding), the `vImage_CGImageFormat` helpers, the
PNG decompression filter, and `vImageConverter` with `vImageConvert_AnyToAny`.
A converter reads any CG pixel format (byte orders, packed 16- and 32-bit
pixels, indexed colour, half and single floats, decode arrays) as double
precision, converts colour through ColorSync when the spaces differ, and
handles alpha as vImage's integer functions do (8- and 16-bit unpremultiplying,
narrowing first to an 8-bit destination). Within a colour space its results
match Apple's; Apple's dithers 5- and 6-bit destinations and rounds between 8
bits and half floats its own way. ColorSync code fragments and
`CGColorConversionInfo` converters run between the formats' own colour spaces.
vImage links ColorSync, which the system build now makes before Accelerate.

`cv-utilities.c` has `vImage_CVUtilities.h`: `vImageCVImageFormat` (the 48
CoreVideo formats Apple's vImage knows, with its channel names, ranges and
defaults), converters between CoreGraphics and CoreVideo formats, CVPixelBuffer
import and export, and colour spaces built as ICC profiles from primaries and
transfer functions. RGB, gray and indexed CoreVideo formats convert as their
`vImage_CGImageFormat`; Y'CbCr ones through the Y'CbCr functions and an
intermediate ARGB in the format's colour space, which is how Apple's results
come out too. CoreVideo is loaded when first needed, as it is built after
Accelerate.

So all of vImage's public API is Finch's (596 exports). Apple's departs from
its documentation in places Finch does not follow: its converter drops alpha
without flattening from 8-bit ARGB to 16-bit RGB, its resampling filter setup
writes past its allocation at most scales, and creating a converter to 30-bit
RGB CoreVideo crashes.

## Quadrature

`userland/Accelerate/Quadrature/` is libQuadrature: `quadrature_integrate`
with QUADPACK's integrators (Piessens et al.), written for Finch. QNG applies
the Gauss-Kronrod-Patterson rules of 21, 43 and 87 points, QAG bisects with a
Gauss-Kronrod rule of 15 to 61 points, and QAGS adds Wynn's epsilon
extrapolation and, for infinite bounds, QAGI's substitution. The rules'
nodes and weights are mathematical constants, computed at high precision by
`gen-rules.py` into `rules.h`. QNG and QAG match Apple's (theirs are ports of
QUADPACK) in evaluations and statuses; Apple's QAGS is its own adaptive
scheme, which Finch's agrees with in result and status.

## LinearAlgebra

`userland/Accelerate/LinearAlgebra/` is libLinearAlgebra, all 42 `la_*`
functions. Objects are `OS_la_object`, an `OS_object` subclass as on macOS,
so they work under ARC and with `la_retain`/`la_release`. As on macOS they
are lazy: argument errors are found when an object is made, its elements
only when something reads them, so a singular `la_solve` reports
`LA_SINGULAR_ERROR` after its first read (objects already built on it read
zeros and are not told). The checks, their order and the statuses follow
macOS rather than the headers where the two differ: error objects carry no
scalar type, so one passed as a right operand reports a precision mismatch;
`la_vector_length` of any matrix is its row count (or column count for one
row); an inner product's left operand may be any matrix, read in row-major
order; non-square systems are refused with a dimension mismatch; hints are
ignored. `la_solve` factors as macOS does (Cholesky for a symmetric matrix
with a positive diagonal, else LU of the transpose, as its row-major buffer
reaches `dgetrf`), with its own loops, so results can differ from Apple's in
the last bits. Matrix L2 norms are dlange's scaled sum, vector ones a plain
sum of squares, as macOS. Apple's own faults are not copied: a negative splat
index reads outside the vector, storing with stride 0 aborts in
`cblas_dcopy`, and a right-hand side made from a splat is solved in place on
its single element.

## Sparse BLAS

`userland/Accelerate/SparseBLAS/` is libSparseBLAS, all of Sparse/BLAS.h
(126 functions over float, double and their complex types). A matrix keeps
its entries sorted by row then column; insertions queue until a computation
or `sparse_commit` needs them. Values are held as double complex and rounded
to the matrix's type after every operation, and products accumulate with
fused multiply-adds, as macOS's kernels do. As on macOS, inserted zeros are
not stored, the first of several queued insertions at one place wins,
matrix properties only gate the triangular solves (which use the named
triangle and ignore the rest), a triangular solve divides by alpha
(`x = (alpha T)^-1 x`, before a transposed solve and after an untransposed
one), the permutations swap rows in turn as the header describes, complex
norms count `|re| + |im|`, and `SPARSE_NORM_R1` of a vector is its 2-norm.
Finch follows the header where macOS crashes or corrupts: column
permutations, variable-block products, negative strides in triangular
solves, a column-major solve whose leading dimension exceeds the rows, a
trace past the matrix, and invalid orders, transposes or leading dimensions
(which abort in CBLAS on macOS). The operator 2-norm is the largest
singular value to full precision (macOS's iteration stops short), and
triangular solves can differ from macOS's dtrsm in the last bits.

## Sparse solvers

`userland/Accelerate/Sparse/` is libSparse, the `_Sparse*` entry points that
Sparse/Solve.h's inline layer calls, for all four scalar types. The header's
overloadable inline interface is also compiled once with external linkage
(`overloads.c`), so the C++-mangled exports Swift uses exist as on macOS.
Conversion from coordinates sums duplicates into their first appearance and
keeps rows in first-appearance order, folding symmetric entries into the
stored triangle, as macOS does. Factorizations are Finch's own right-looking
elimination over sparse columns in a minimum degree order: LDL^T/LDL^H
(Cholesky, unpivoted, Bunch-Kaufman with static pivoting, threshold partial
pivoting with 1x1/2x2 pivots and delays, with inertia), Householder QR and
Cholesky of A'A, and LU with threshold row pivoting; structural singularity is
found by maximum matching. Iterative methods are CG, restarted (flexible)
GMRES for all three variants and LSMR, with the diagonal and column-scaling
preconditioners and the single-step iteration API. Solutions, statuses and
error reports match macOS; subfactors (P, L, D, Q, R, Sr, Sc) are in Finch's
own pivot order, so they agree with macOS through the identities the header
documents (P L D L' P' = SAS, half-solves composing to a solve, A = QRP)
rather than entry by entry. Private, undocumented exports (matrix file I/O,
the AMD/COLAMD entry points, rank-two updates) are not provided.

## LAPACK

libLAPACK is LAPACK 3.12.0, the version macOS reports, built from the C
translation that OpenBLAS v0.3.34 ships in `lapack-netlib` (BSD-3-Clause; only
that folder is used, the BLAS is Finch's). macOS exports each routine up to six
times: `dgetrf$NEWLAPACK` (`lapack.h`, 32-bit integers),
`dgetrf$NEWLAPACK$ILP64` (64-bit), and `dgetrf_`, `dgetrf`, `DGETRF` and
`DGETRF_` (`clapack.h`). All of the names in Apple's `.tbd` are there except
`?lasd9`, which no header declares.

- `LAPACK/names.py` writes the `#define`s that give each source file Apple's
  symbol names. Pivot and work arrays hold integers, so nothing can convert at
  the boundary: the sources are compiled once per integer size.
- `LAPACK/legacy.py` writes the CLAPACK interface from the SDK's headers. There
  subroutines return an `int` 0 and real functions a `double`.
- `LAPACK/laqz.py` translates `?laqz0`-`?laqz4` (multishift QZ) from LAPACK's
  Fortran at build time, as OpenBLAS's C files for them are empty. `?ggev3` and
  `?gges3` call them, as in 3.12.
- `LAPACK/extra.c` has what the C sources lack or get wrong: the machine
  constants, `LSAMEN` (theirs always answers no), `?LARFP` (dropped by LAPACK,
  kept by Apple), and the CLAPACK routines whose interface has changed.
- `LAPACK/patches/` brings a few argument checks level with the Fortran and
  removes debugging output.

`lapack-test` compares the drivers in all four types, `ilaenv`'s tuning table,
the machine constants and the CLAPACK interface, and calls each of the 1,500 or
so routines that report `INFO` with invalid and empty arguments in both integer
sizes: `INFO` and messages match macOS's. Known differences:

- macOS's `?gges3` and `?ggev3` crash from order 75 on: its `ilaenv` answers -1
  to `ISPEC` 17, which `?laqz0` divides by. Finch's `ilaenv` answers the same,
  but its `?laqz0` then uses the reference value, and works
  (`lapack-qz-test`).
- `?geqrf` and `?gelqf` ask for slightly less work space than Apple's own.
- `?potrf`'s error message has the routine's full name.
- Speed is that of Finch's BLAS, on one thread.

## BNNS

`userland/Accelerate/BNNS/` is libBNNS: every function the BNNS headers
declare. The code is plain loops over strided views, written to be right
rather than fast; it isn't tuned for the hardware as macOS's is.

| File | What it has |
| --- | --- |
| `core.c`, `filter.c` | Descriptors, layouts, types, and the filter object |
| `activation.c`, `arithmetic.c`, `reduction.c`, `contraction.c`, `tensor.c` | Element operations, reductions, matrix products, copies, gather/scatter, top-k |
| `compute.c`, `pooling.c`, `normalization.c`, `shape.c`, `resize.c` | Dense, convolution, transposed convolution, pooling, normalization, padding, permute, embedding, dropout, resize and crop |
| `lstm.c`, `attention.c`, `quantize.c`, `sparse.c`, `fused.c` | LSTM, multihead attention, quantization, sparse dense layers, fused layers |
| `loss.c`, `optimizer.c`, `random.c`, `neighbors.c` | Losses, optimizers and clipping, random numbers, nearest neighbours |
| `graph.c` | BNNSGraph's options and its failures |

Results, return codes, accepted types and layouts, and gradients follow
macOS's, found by running it. The random generator is AES-128 in counter
mode and gives macOS's exact sequences.

**BNNSGraph can't run anything.** It executes compiled Core ML models, which
Finch can't compile. `BNNSGraphCompileFromFile` always reports an error to the
message callback and returns an empty graph, as macOS does for a bad model, and
every call on an empty graph or context fails with macOS's codes. Compile options
are stored and read back.

Where macOS crashes, writes outside its buffers or contradicts its own forward
pass, Finch doesn't follow it:

- **Bad arguments.** NULL pointers, wrong sizes, out-of-range indices, unknown loss
  reductions and NaN dropout rates return an error. A dense layer with sparse
  weights needs matching sizes. Nearest neighbours refuse more samples than
  the maximum. Integer convolution outputs, odd weight layouts for transposed
  convolution, and non-image layouts for normalization are refused.
- **Gradients.** These agree with the forward pass for softmax over any axes
  and after convolution or pooling, for pooling windows that overhang the image,
  for LSTM output peepholes in stacked layers and for LSTMs without initial
  states. A zero norm's clipping gradient is 0, not NaN. Broadcast gradients
  and unpooling don't clear the gaps between strides.
- **Values.** `erf` is right below 0. Resizing to one sample with aligned
  corners takes the first, and downsampling works over three or more axes.
  Crop-and-resize honours the box with unaligned corners. Reductions, gathers and
  bf16 losses convert between types macOS mishandles. Rank-3 shuffles, band
  parts of matrix layouts and direct dense layers with dense weights work.
- **Attention that may attend to nothing** gives NaN in slightly different places.
- **After an error the random generator still works**; macOS's stays locked.

These differ without either being wrong:

- Dropout drops at the same rate but not the same elements.
- Packed sparse weights have Finch's own format, so their size differs, and so
  does whether a very small matrix is worth packing. macOS's and Finch's packed data
  can't be exchanged. Sparse weights can't be trained in either.
- LSTM and attention cache and workspace sizes differ; the size a query gives is enough.
- Messages have Finch's own text, and nothing is logged without a callback.

The `.tbd` also lists symbols with no public declaration. Finch has those whose
use is evident from a declared sibling: `BNNSNDArrayFullyConnectedSparsify`,
`BNNSDirectApplyFullyConnectedBatch` and twelve pairs of graph compile options.
These 104 are not provided:

- Layers and helpers (after `BNNS`): `AffineGridSample`, `BitTranspose`,
  `ClearNetwork`, `ComputeSimilarities`, `ComputeTwoVariablePolynomial_D1_d16`,
  `ComputeTwoVariablePolynomial_D2_d15`, `ComputeTwoVariablePolynomial_D3_d14`,
  `ComputeTwoVariablePolynomial_S1_d16`, `ComputeTwoVariablePolynomial_S2_d15`,
  `ComputeTwoVariablePolynomial_S3_d14`, `Dequantize`,
  `FilterCreateBatchLayerFullyConnected`,
  `FilterCreateLayerDepthwiseConvolution`, `FilterCreateLayerSparseEmbedding`,
  `FilterCreateLayerSparseFullyConnected`, `FilterGetState`,
  `FilterGetStateSize`, `FilterSetState`, `FunctionGRUFusedGates`, `GumbelMax`,
  `InitGumbel`, `NDArrayConvolutionSparsify`,
  `NDArrayConvolutionSparsifySparseCOO`, `RepackWeightsFromFile`,
  `ReplaceByDelegateOpsMLIR`, `SGemvDWS`, `SGemvDiscontiguousDWS`,
  `SegmentCoreMLIR`, `SetNetwork`, `Setup`, `SparseEmbeddingApplyBackward`,
  `SparseEmbeddingGetDense`, `SparseEmbeddingOptimizerStep`,
  `SparseGetRepresentation`, `SparseSetRepresentation`.
- The first versions of functions the headers now bind to `_v2` symbols (after
  `BNNSGraph`): `CompileFromFile`, `ContextDestroy`, `ContextExecute`,
  `ContextGetWorkspaceSize`, `ContextSetDynamicShapes`, `GetInputNames`,
  `GetOutputNames`.
- Other graph functions (after `BNNSGraph`): `AnalyzeIRSize`, `CompileMLIR`,
  `CompileOptionShareIOPointer`, `CompileOptionsGetUserData`,
  `CompileOptionsGetWeightsPath`, `CompileOptionsSetInputFormat`,
  `CompileOptionsSetOutputPathWithPermissions`,
  `CompileOptionsSetOutputPathWithPermissionsAndProtectionClass`,
  `CompileOptionsSetTargetByChipsetID`, `CompileOptionsSetUserData`,
  `CompileOptionsSetWeightsPathWithPermissions`, `ContextCreate`,
  `ContextEnablePerformanceData`, `ContextEnableSignposts`,
  `ContextGetArgPosition`, `ContextGetArgumentPosition`,
  `ContextGetContextSize`, `ContextGetTensorDescriptor`,
  `ContextGetTensorDescriptor_v2`, `ContextInitialize`,
  `ContextMakeExperimentalStateSupport`, `ContextMakeFromFile`,
  `ContextMakeWithLogging`, `ContextPerformanceDataGetExecutionCount`,
  `ContextPerformanceDataGetTotalExecutionTime`, `ContextReplaceAllFunctions`,
  `ContextReplaceFunctions`, `ContextSetAdvancedWorkspaceReuse`,
  `ContextSetArgType`, `ContextSetDebugIntermediates_v3`,
  `ContextSetDynamicSizes`, `ContextSetInternalValidation`,
  `ContextSetWeights`, `DumpIR_v2`, `E5Validate`,
  `E5ValidateGetSupportedVersion`, `Execute`, `Execute_v2`, `GetArgPosition`,
  `GetDebugString`, `GetNumInputs`, `GetNumOutputs`, `GetOperationCount`,
  `GetOperationTypeName`, `GetPackageVersion`, `GetPerformanceDataSize`,
  `GetSize`, `GetTensor`, `GetTensorDescriptor`, `GetTensorDescriptor_v2`,
  `GetUserData`, `GetWorkspaceSize`, `GetWorkspaceSize_v2`, `IRtoDot_v2`,
  `IRtoModelExplorerDict`, `OptionsCreateDefault`, `OptionsSetDebugInfo`,
  `OptionsSetDownconvertMode`, `OptionsSetOptimizationPreference`,
  `OptionsSetOutputPath`, `OptionsSetPredefinedOptimizations`,
  `OptionsSetSingleThread`.

## Build and check

`tools/build-system.sh Accelerate` builds the framework after CoreGraphics and
ImageIO. Finch's vImage image conversions use Finch's CoreGraphics; the rest
use libSystem and the math library. Test runners put the nested frameworks
(`Accelerate.framework/Versions/A/Frameworks`) on `DYLD_FRAMEWORK_PATH` and
vecLib's folder on `DYLD_LIBRARY_PATH`, as dyld finds those by leaf name.

`userland/tests/accelerate-test.c`, `vdsp-test.c`, `vmisc-test.c`, `blas-test.c` and
`vimage-test.c`, `quadrature-test.c`, `lapack-test.c`, `bnns-test.c` and the others run the
same calls against Apple's framework and Finch's, and `tools/host-tests.sh`
compares their printed results. All routines here were written for
Finch, except LAPACK (above), whose licences ship in
`/usr/share/finch/licenses/lapack/`. No Apple binary or closed Apple code was
copied.
