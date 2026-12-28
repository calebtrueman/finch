// SPDX-License-Identifier: MIT OR Apache-2.0
// Between colour spaces, kinds of alpha and formats.
#import "MPSImageFinch.h"
#import "CGFinchConversionSteps.h"

enum { MostSteps = 64 };

@implementation MPSImageConversion {
    NSData *_steps;             /* CGFinchConversionStep */
    float _headrooms[2];
    float _background[4];
}
@synthesize sourceAlpha = _sourceAlpha, destinationAlpha = _destinationAlpha;
- (instancetype)initWithDevice:(id<MTLDevice>)device { return [self initWithDevice:device srcAlpha:MPSAlphaTypeAlphaIsOne destAlpha:MPSAlphaTypeAlphaIsOne backgroundColor:NULL conversionInfo:NULL]; }
- (instancetype)initWithDevice:(id<MTLDevice>)device srcAlpha:(MPSAlphaType)from destAlpha:(MPSAlphaType)to backgroundColor:(CGFloat *)background conversionInfo:(CGColorConversionInfoRef)info
{
    if (!(self = [super initWithDevice:device])) return nil;
    _sourceAlpha = from, _destinationAlpha = to;
    NSUInteger channels = 3;
    if (info) {
        CGFinchConversionStep steps[MostSteps];
        size_t n = CGColorConversionInfoFinchGetSteps(info, steps, MostSteps, _headrooms);
        if (!n || n > MostSteps) return nil;      /* (a profile with tables) */
        _steps = [NSData dataWithBytes:steps length:n * sizeof *steps];
        if (!steps[0].out && steps[0].kind == CGFinchStepGray) channels = 1;
    }
    for (NSUInteger i = 0; background && i < channels; i++) _background[i] = (float)background[i];
    return self;
}
/* The first two keys are macOS's. What's to be converted is kept its own way there, and Finch's here: an archive of macOS's isn't read. */
- (instancetype)initWithCoder:(NSCoder *)c device:(id<MTLDevice>)device
{
    if (!(self = [super initWithCoder:c device:device])) return nil;
    _sourceAlpha = (MPSAlphaType)[c decodeIntegerForKey:@"kMPSImageConversion.sourceAlpha"], _destinationAlpha = (MPSAlphaType)[c decodeIntegerForKey:@"kMPSImageConversion.destinationAlpha"];
    _steps = [c decodeObjectOfClass:NSData.class forKey:@"FinchMPSImageConversion.steps"];
    NSData *numbers = [c decodeObjectOfClass:NSData.class forKey:@"FinchMPSImageConversion.numbers"];
    if (numbers.length != sizeof _headrooms + sizeof _background || _steps.length % sizeof(CGFinchConversionStep) || _steps.length > MostSteps * sizeof(CGFinchConversionStep)) return nil;
    [numbers getBytes:_headrooms length:sizeof _headrooms], [numbers getBytes:_background range:NSMakeRange(sizeof _headrooms, sizeof _background)];
    return self;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeInteger:(NSInteger)_sourceAlpha forKey:@"kMPSImageConversion.sourceAlpha"], [c encodeInteger:(NSInteger)_destinationAlpha forKey:@"kMPSImageConversion.destinationAlpha"];
    NSMutableData *numbers = [NSMutableData dataWithBytes:_headrooms length:sizeof _headrooms];
    [numbers appendBytes:_background length:sizeof _background];
    [c encodeObject:_steps forKey:@"FinchMPSImageConversion.steps"], [c encodeObject:[numbers copy] forKey:@"FinchMPSImageConversion.numbers"];
}
- (void)filter:(id<MTLCommandBuffer>)buffer from:(id<MTLTexture>)from to:(id<MTLTexture>)to work:(MPSWork)w
{
    const CGFinchConversionStep none = {};
    w.op = (int)_sourceAlpha, w.radius = (int)_destinationAlpha, w.radius2 = (int)(_steps.length / sizeof none), w.a = _headrooms[0], w.b = _headrooms[1];
    w.gray = (simd_float4){_background[0], _background[1], _background[2], 0};
    [self run:@"conversion" on:buffer textures:@[from, to] work:&w buffers:@[_steps ?: [NSData dataWithBytes:&none length:sizeof none]]];
}
@end
