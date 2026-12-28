// SPDX-License-Identifier: MIT OR Apache-2.0
// What a CGColorConversionInfo does, for code that can't call CoreGraphics on each colour: MetalPerformanceShaders'
// MPSImageConversion, whose kernel reads these steps too. Finch's own; nothing else is to use it without need
// (docs/design/COREGRAPHICS.md).
#ifndef CGFinchConversionSteps_h
#define CGFinchConversionSteps_h
#ifndef __METAL_VERSION__
#include <CoreGraphics/CGColorConversionInfo.h>
#endif

enum { CGFinchStepGray, CGFinchStepRGB, CGFinchStepXYZ, CGFinchStepLab, CGFinchStepCMYK };
enum { CGFinchLightAsIs, CGFinchLightByLuminance, CGFinchLightToWhite };    /* CGLightRule */
enum { CGFinchCurveParametric, CGFinchCurvePQ, CGFinchCurveHLG };

/* From a space into light (XYZ of D50, with SDR's white at 1), or out of it to one. */
typedef struct {
    unsigned kind, out;
    unsigned extended;    /* nothing is clamped to 0...1 */
    unsigned light;       /* how PQ's and HLG's is taken, on the way in */
    unsigned curve;       /* of all channels; parametric ones have the numbers of ICC's: y = (a x + b)^g + e from d on, c x + f below */
    float curves[3][7];   /* g, a, b, c, d, e, f */
    float matrix[9];      /* by rows: of linear colours to XYZ, or back; for Lab the adaptation of its white, or back */
    float white[3];
} CGFinchConversionStep;

#ifndef __METAL_VERSION__
/* Writes up to `most` steps and returns how many there are, or 0 if one can't be told so (profiles with tables).
   headrooms: what light is mapped from and to, or 0 and 0. */
CG_EXTERN size_t CGColorConversionInfoFinchGetSteps(CGColorConversionInfoRef info, CGFinchConversionStep *steps, size_t most, float headrooms[2]);
#endif
#endif
