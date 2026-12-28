/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVAudioEnvironmentNode: places its mono inputs around a listener. The direction gives an equal-power balance between the
 * two sides, the distance a gain by one of three models; what stands in the way is a gain and a low-pass, and the
 * room is the reverb unit's. The numbers are those measured on macOS. Not here: the renderings that model a head
 * (spherical head, HRTF, sound field); they are not offered as applicable, and a source that asks for one gets equal power.
 */
#import "AVAudioNodeInternal.h"

@interface AVAudioEnvironmentDistanceAttenuationParameters ()
- (instancetype)_init;
@end
@implementation AVAudioEnvironmentDistanceAttenuationParameters {
    AVAudioEnvironmentDistanceAttenuationModel _model;
    float _reference, _maximum, _rolloff;
}
- (instancetype)_init
{
    if ((self = [super init])) {
        _model = AVAudioEnvironmentDistanceAttenuationModelInverse;
        _reference = _rolloff = 1;
        _maximum = 100000;
    }
    return self;
}
- (AVAudioEnvironmentDistanceAttenuationModel)distanceAttenuationModel { return _model; }
- (void)setDistanceAttenuationModel:(AVAudioEnvironmentDistanceAttenuationModel)v { _model = v; }
- (float)referenceDistance { return _reference; }
- (void)setReferenceDistance:(float)v { _reference = v; }
- (float)maximumDistance { return _maximum; }
- (void)setMaximumDistance:(float)v { _maximum = v; }
- (float)rolloffFactor { return _rolloff; }
- (void)setRolloffFactor:(float)v { _rolloff = v; }

- (float)_gainAt:(float)d
{
    d = fmaxf(fminf(d, _maximum), _reference);
    float g = 1;
    if (_model == AVAudioEnvironmentDistanceAttenuationModelExponential)
        g = _reference > 0 ? powf(d / _reference, -_rolloff) : 1;
    else if (_model == AVAudioEnvironmentDistanceAttenuationModelLinear)
        g = _maximum > _reference ? 1 - _rolloff * (d - _reference) / (_maximum - _reference) : 1;
    else {
        float below = _reference + _rolloff * (d - _reference);
        g = below > 0 ? _reference / below : 1;
    }
    return isfinite(g) ? fmaxf(g, 0) : 0;
}
@end

/* What goes to the reverb: the environment's sum, as a source of its own. */
@interface FinchReverbSend : AVAudioNode {
@public
    AVAudioPCMBuffer *sum;
}
@end
@implementation FinchReverbSend
- (void)dealloc
{
    [sum release];
    [super dealloc];
}
- (OSStatus)_render:(AVAudioPCMBuffer *)out bus:(AVAudioNodeBus)bus at:(AVAudioFramePosition)time
{
    for (AVAudioChannelCount c = 0; c < out.format.channelCount; c++)
        memcpy(out.floatChannelData[c], sum.floatChannelData[0], out.frameLength * sizeof(float));
    return noErr;
}
@end

@interface AVAudioEnvironmentReverbParameters () {
@public
    BOOL _enable;
    float _level;
    FinchReverbSend *_send;
    AVAudioUnitReverb *_reverb;
    AVAudioUnitEQ *_filter;
}
- (instancetype)_init;
@end
@implementation AVAudioEnvironmentReverbParameters
- (instancetype)_init
{
    if ((self = [super init])) {
        _send = [FinchReverbSend new];
        _reverb = [AVAudioUnitReverb new];
        _reverb.wetDryMix = 100;
        _filter = [[AVAudioUnitEQ alloc] initWithNumberOfBands:1];
        AVAudioUnitEQFilterParameters *f = _filter.bands[0];
        f.frequency = 800;
        f.bandwidth = 3;
        f.bypass = NO;
    }
    return self;
}
- (void)dealloc
{
    /* (these links aren't an engine's) */
    [_reverb->_in[0].format release];
    [_filter->_in[0].format release];
    _reverb->_in[0] = _filter->_in[0] = (Link){0};
    [_send release];
    [_reverb release];
    [_filter release];
    [super dealloc];
}
- (BOOL)enable { return _enable; }
- (void)setEnable:(BOOL)v { _enable = v; }
- (float)level { return _level; }
- (void)setLevel:(float)v { _level = fmaxf(fminf(v, 40), -40); }
- (AVAudioUnitEQFilterParameters *)filterParameters { return _filter.bands[0]; }
- (void)loadFactoryReverbPreset:(AVAudioUnitReverbPreset)preset { [_reverb loadFactoryPreset:preset]; }

- (void)_ready:(double)rate frames:(AVAudioFrameCount)frames
{
    AVAudioFormat *f = standard(rate, 2);
    if (![_filter->_in[0].format isEqual:f])
        for (AVAudioNode *n in @[ _reverb, _filter ]) {
            [n->_in[0].format release];
            n->_in[0] = (Link){n == _reverb ? _send : _reverb, 0, [f retain]};
        }
    for (AVAudioNode *n in @[ _send, _reverb, _filter ]) n->_outFormats[@0] = f;
    if (!_send->sum || _send->sum.frameCapacity < frames || _send->sum.format.sampleRate != rate) {
        [_send->sum release];
        _send->sum = [[AVAudioPCMBuffer alloc] initWithPCMFormat:standard(rate, 1) frameCapacity:frames > 4096 ? frames : 4096];
    }
    zero(_send->sum, frames);
}
@end

typedef struct { float x, y, z; } Vector;
static float dot(Vector a, Vector b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static Vector cross(Vector a, Vector b) { return (Vector){a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; }
static Vector unit(Vector v, Vector otherwise)
{
    float l = sqrtf(dot(v, v));
    return l > 0 && isfinite(l) ? (Vector){v.x / l, v.y / l, v.z / l} : otherwise;
}

/* An input as it was in the last cycle: a change takes one cycle, and the low-pass goes on. */
typedef struct {
    AVAudioNode *source;
    float gains[2], poles[4];
} Heard;

@implementation AVAudioEnvironmentNode {
    float _outputVolume;
    AVAudio3DPoint _listener;
    Vector _forward, _up;
    AVAudioEnvironmentDistanceAttenuationParameters *_distance;
    AVAudioEnvironmentReverbParameters *_reverb;
    AVAudioEnvironmentOutputType _outputType;
    BOOL _tracking;
    NSMutableDictionary *_stages;
    AVAudioPCMBuffer *_scratch;
    Heard _heard[64];
}

MIXING_ACCESSORS

- (instancetype)init
{
    if ((self = [super init])) {
        _inputs = 64;
        _outputs = 1;
        _outputVolume = 1;
        _forward = (Vector){0, 0, -1};
        _up = (Vector){0, 1, 0};
        _distance = [[AVAudioEnvironmentDistanceAttenuationParameters alloc] _init];
        _reverb = [[AVAudioEnvironmentReverbParameters alloc] _init];
        _stages = [NSMutableDictionary new];
    }
    return self;
}
- (void)dealloc
{
    [_distance release];
    [_reverb release];
    [_stages release];
    [_scratch release];
    [super dealloc];
}

- (AVAudioEnvironmentOutputType)outputType { return _outputType; }
- (void)setOutputType:(AVAudioEnvironmentOutputType)v { _outputType = v; }
- (float)outputVolume { return _outputVolume; }
- (void)setOutputVolume:(float)v { _outputVolume = fmaxf(v, 0); }
- (BOOL)isListenerHeadTrackingEnabled { return _tracking; }
- (void)setListenerHeadTrackingEnabled:(BOOL)v { _tracking = v; }
- (AVAudioEnvironmentDistanceAttenuationParameters *)distanceAttenuationParameters { return _distance; }
- (AVAudioEnvironmentReverbParameters *)reverbParameters { return _reverb; }
- (NSArray<NSNumber *> *)applicableRenderingAlgorithms { return @[ @(AVAudio3DMixingRenderingAlgorithmEqualPowerPanning) ]; }
- (NSUInteger)numberOfInputs
{
    NSUInteger n = 32;
    for (AVAudioNodeBus b = n; b < 64; b++)
        if (_in[b].source)
            n = b + 1;
    return n;
}
- (AVAudioNodeBus)nextAvailableInputBus
{
    for (AVAudioNodeBus b = 0; b < 64; b++)
        if (!_in[b].source)
            return b;
    return 64;
}

- (AVAudio3DPoint)listenerPosition { return _listener; }
- (void)setListenerPosition:(AVAudio3DPoint)v { _listener = v; }
- (AVAudio3DVectorOrientation)listenerVectorOrientation
{
    return AVAudioMake3DVectorOrientation(AVAudioMake3DVector(_forward.x, _forward.y, _forward.z), AVAudioMake3DVector(_up.x, _up.y, _up.z));
}
- (void)setListenerVectorOrientation:(AVAudio3DVectorOrientation)v
{
    _forward = unit((Vector){v.forward.x, v.forward.y, v.forward.z}, _forward);
    _up = unit((Vector){v.up.x, v.up.y, v.up.z}, _up);
}
/* (yaw to the right, pitch up, and roll to the right, in degrees and in this order) */
- (AVAudio3DAngularOrientation)listenerAngularOrientation
{
    float yaw = atan2f(_forward.x, -_forward.z), pitch = asinf(fmaxf(fminf(_forward.y, 1), -1));
    Vector right = {cosf(yaw), 0, sinf(yaw)}, up = {-sinf(pitch) * sinf(yaw), cosf(pitch), sinf(pitch) * cosf(yaw)};
    float degrees = (float)(180 / M_PI);
    return AVAudioMake3DAngularOrientation(yaw * degrees, pitch * degrees, atan2f(dot(_up, right), dot(_up, up)) * degrees);
}
- (void)setListenerAngularOrientation:(AVAudio3DAngularOrientation)v
{
    float radians = (float)(M_PI / 180), yaw = v.yaw * radians, pitch = v.pitch * radians, roll = v.roll * radians;
    Vector right = {cosf(yaw), 0, sinf(yaw)}, up = {-sinf(pitch) * sinf(yaw), cosf(pitch), sinf(pitch) * cosf(yaw)};
    _forward = (Vector){sinf(yaw) * cosf(pitch), sinf(pitch), -cosf(yaw) * cosf(pitch)};
    _up = (Vector){up.x * cosf(roll) + right.x * sinf(roll), up.y * cosf(roll) + right.y * sinf(roll), up.z * cosf(roll) + right.z * sinf(roll)};
}

- (void)reset
{
    [_stages removeAllObjects];
    memset(_heard, 0, sizeof _heard);
    [_reverb->_reverb reset];
}

/* How much of a source goes to each side. */
- (void)_place:(const Mixing *)m left:(float *)left right:(float *)right
{
    Vector way = {m->position.x - _listener.x, m->position.y - _listener.y, m->position.z - _listener.z};
    float side = dot(way, cross(_forward, _up)), ahead = dot(way, _forward);
    /* in whole degrees; behind is as in front, and beyond 45 it's all on one side */
    float angle = side == 0 && ahead == 0 ? 0 : roundf(atan2f(side, fabsf(ahead)) * (float)(180 / M_PI)) * (float)(M_PI / 180);
    angle = fmaxf(fminf(angle, (float)M_PI_4), -(float)M_PI_4) + (float)M_PI_4;
    *left = cosf(angle);
    *right = sinf(angle);
}

- (OSStatus)_render:(AVAudioPCMBuffer *)out bus:(AVAudioNodeBus)bus at:(AVAudioFramePosition)time
{
    AVAudioFrameCount frames = out.frameLength;
    AVAudioChannelCount outChannels = out.format.channelCount;
    zero(out, frames);
    if (!frames || !outChannels)
        return noErr;
    double rate = out.format.sampleRate;
    BOOL room = _reverb->_enable;
    if (room)
        [_reverb _ready:rate frames:frames];
    for (AVAudioNodeBus b = 0; b < 64; b++) {
        Heard *h = &_heard[b];
        if (!_in[b].source) {
            h->source = nil;
            continue;
        }
        const Mixing m = _in[b].source->_mixing;
        AVAudioPCMBuffer *in = nil;
        OSStatus e = finch_rated_input(self, _stages, &_scratch, b, m.rate > 0 && isfinite(m.rate) ? m.rate : 1, frames, time, &in);
        if (e)
            return e;
        if (!in || !in.floatChannelData)
            continue;
        AVAudioChannelCount inChannels = in.format.channelCount;
        BOOL through = m.algorithm == AVAudio3DMixingRenderingAlgorithmStereoPassThrough || m.sourceMode == AVAudio3DMixingSourceModeBypass ||
            (inChannels > 1 && m.sourceMode == AVAudio3DMixingSourceModeSpatializeIfMono);
        float volume = m.volume * _outputVolume, gains[2] = {volume, volume};
        if (!through) {
            Vector way = {m.position.x - _listener.x, m.position.y - _listener.y, m.position.z - _listener.z};
            float near = m.sourceMode == AVAudio3DMixingSourceModeAmbienceBed ? 1 : [_distance _gainAt:sqrtf(dot(way, way))];
            [self _place:&m left:&gains[0] right:&gains[1]];
            gains[0] *= volume * near;
            gains[1] *= volume * near;
        }
        /* (an eighth of it for all frequencies, and half of it at 5 kHz) */
        const float blocked[2] = {through ? 0 : fminf(m.obstruction, 0), through ? 0 : fminf(m.occlusion, 0)};
        float pole[2] = {0, 0};
        for (int k = 0; k < 2; k++) {
            if (!(blocked[k] < 0))
                continue;
            float bass = powf(10, blocked[k] / 8 / 20), a = (powf(10, -blocked[k] * 3 / 8 / 20) - 1) / (1 - (float)cos(2 * M_PI * fmin(5000 / rate, 0.5)));
            gains[0] *= bass;
            gains[1] *= bass;
            pole[k] = a > 0 && isfinite(a) ? (a + 1 - sqrtf(2 * a + 1)) / a : 0;
        }
        if (h->source != _in[b].source) {
            memset(h, 0, sizeof *h);
            h->source = _in[b].source;
            memcpy(h->gains, gains, sizeof gains);
        }
        float wet = room ? fmaxf(fminf(m.reverbBlend, 1), 0) : 0, *send = room ? _reverb->_send->sum.floatChannelData[0] : NULL;
        for (AVAudioFrameCount i = 0; i < frames; i++) {
            float t = (float)(i + 1) / frames, side[2], sum = 0;
            for (AVAudioChannelCount c = 0; c < inChannels; c++)
                sum += in.floatChannelData[c][i];
            for (int k = 0; k < 4; k++)
                if (pole[k / 2] > 0)
                    sum = h->poles[k] = (1 - pole[k / 2]) * sum + pole[k / 2] * h->poles[k];
            for (int c = 0; c < 2; c++) {
                float v = through && inChannels > 1 ? in.floatChannelData[c][i] : sum;
                side[c] = v * (h->gains[c] + (gains[c] - h->gains[c]) * t);
            }
            if (wet > 0) {
                send[i] += sum * volume * wet;
                side[0] *= 1 - wet;
                side[1] *= 1 - wet;
            }
            if (outChannels == 1)
                out.floatChannelData[0][i] += (side[0] + side[1]) * (float)M_SQRT1_2;
            else
                for (int c = 0; c < 2; c++) out.floatChannelData[c][i] += side[c];
        }
        memcpy(h->gains, gains, sizeof gains);
    }
    if (!room)
        return noErr;
    AVAudioPCMBuffer *echo = nil;
    if ([_reverb->_filter _pull:0 frames:frames at:time into:&echo] || !echo)
        return noErr;
    float level = powf(10, _reverb->_level / 20);
    for (AVAudioChannelCount c = 0; c < outChannels && c < 2; c++)
        for (AVAudioFrameCount i = 0; i < frames; i++)
            out.floatChannelData[c][i] += echo.floatChannelData[c][i] * level;
    return noErr;
}
@end
