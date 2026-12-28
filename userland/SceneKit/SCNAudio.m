/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SceneKit: sounds. All renderers play through one engine; each has an environment of its own, whose listener is the
 * node that sees the scene. A player starts with the first frame that has its node, and is where its node is.
 */
#import "SCN_Finch.h"
#import <AVFAudio/AVFAudio.h>

/* A source without a file is one without a sound. */
#pragma clang diagnostic ignored "-Wnonnull"

@implementation SCNAudioSource { NSURL *_url; NSString *_name; BOOL _loaded; AVAudioFile *_file; AVAudioPCMBuffer *_buffer; }
@synthesize positional = _positional, volume = _volume, rate = _rate, reverbBlend = _reverbBlend, loops = _loops, shouldStream = _shouldStream;

- (instancetype)initWithURL:(NSURL *)url
{
    if (!(self = [super init])) return nil;
    _url = url;
    _positional = YES;
    _volume = _rate = 1;
    return self;
}
- (instancetype)init { return [self initWithURL:nil]; }
- (instancetype)initWithFileNamed:(NSString *)name
{
    if (!(self = [self initWithURL:nil])) return nil;
    _name = [name copy];
    [self _find];
    return self;
}
- (void)_find
{
    if (_url || !_name.length) return;
    NSBundle *app = NSBundle.mainBundle;
    if (_name.pathExtension.length) _url = [app URLForResource:_name.stringByDeletingPathExtension withExtension:_name.pathExtension];
    else for (NSString *kind in @[ @"caf", @"aif", @"mp3", @"wav", @"m4a" ]) if (!_url) _url = [app URLForResource:_name withExtension:kind];
    if (!_url) NSLog(@"SCNAudioSource: the app has no sound named %@", _name);
}
/* One for each name, as on macOS. */
+ (instancetype)audioSourceNamed:(NSString *)name
{
    static NSMutableDictionary<NSString *, SCNAudioSource *> *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ all = [NSMutableDictionary new]; });
    if (!name) return [[self alloc] initWithFileNamed:nil];
    @synchronized(all) {
        return all[name] ?: (all[name] = [[self alloc] initWithFileNamed:name]);
    }
}
- (void)load
{
    @synchronized(self) {
        if (_loaded) return;
        _loaded = YES;
        if (!_url) return;
        NSError *error = nil;
        _file = [[AVAudioFile alloc] initForReading:_url error:&error];
        if (!_file) NSLog(@"SCNAudioSource: %@", error.localizedDescription);
        if (!_file || _shouldStream || _file.length <= 0 || _file.length > UINT32_MAX) return;
        AVAudioPCMBuffer *all = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_file.processingFormat frameCapacity:(AVAudioFrameCount)_file.length];
        if (all && [_file readIntoBuffer:all error:NULL]) _buffer = all;
    }
}
- (AVAudioPCMBuffer *)_finchBuffer { [self load]; return _buffer; }
- (NSURL *)_finchURL { return _url; }
- (AVAudioFormat *)_finchFormat { [self load]; return _file.processingFormat; }
- (double)_finchDuration
{
    if (_loops) return DBL_MAX;
    [self load];
    double rate = _file.processingFormat.sampleRate;
    return rate > 0 ? _file.length / rate : 0;
}
/* (macOS's copy has no reverb blend either) */
- (id)copyWithZone:(NSZone *)zone
{
    SCNAudioSource *s = [[self.class allocWithZone:zone] initWithURL:_url];
    s->_name = _name;
    s->_positional = _positional;
    s->_volume = _volume;
    s->_rate = _rate;
    s->_loops = _loops;
    s->_shouldStream = _shouldStream;
    return s;
}

/* A source without a name comes back without its file, as on macOS. */
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)c
{
    if (_name) [c encodeObject:_name forKey:@"name"];
    else [c encodeObject:nil forKey:@"url"];
    [c encodeFloat:_volume forKey:@"volume"];
    [c encodeFloat:_rate forKey:@"rate"];
    [c encodeFloat:_reverbBlend forKey:@"reverbBlend"];
    [c encodeBool:_positional forKey:@"positional"];
    [c encodeBool:_loops forKey:@"loops"];
    [c encodeBool:_shouldStream forKey:@"shouldStream"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    NSString *name = [c decodeObjectOfClass:NSString.class forKey:@"name"];
    self = [name isKindOfClass:NSString.class] ? [self initWithFileNamed:name] : [self initWithURL:nil];
    if (!self) return nil;
    _volume = [c decodeFloatForKey:@"volume"];
    _rate = [c decodeFloatForKey:@"rate"];
    _reverbBlend = [c decodeFloatForKey:@"reverbBlend"];
    _positional = [c decodeBoolForKey:@"positional"];
    _loops = [c decodeBoolForKey:@"loops"];
    _shouldStream = [c decodeBoolForKey:@"shouldStream"];
    return self;
}
@end

/* The one engine, or nil. It runs as soon as someone asks for it, as on macOS. */
static AVAudioEngine *Engine(void)
{
    static AVAudioEngine *engine;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        engine = [AVAudioEngine new];
        (void)engine.mainMixerNode;
        [engine startAndReturnError:NULL];      /* (without a device there is nothing to hear) */
    });
    return engine;
}

@implementation SCNAudioPlayer { AVAudioNode *_node; SCNAudioSource *_source; BOOL _attached; }
@synthesize willStartPlayback = _willStartPlayback, didFinishPlayback = _didFinishPlayback;

- (instancetype)initWithSource:(SCNAudioSource *)source
{
    if (!(self = [super init])) return nil;
    _source = source;
    AVAudioPlayerNode *p = [AVAudioPlayerNode new];
    p.renderingAlgorithm = source.positional ? AVAudio3DMixingRenderingAlgorithmEqualPowerPanning : AVAudio3DMixingRenderingAlgorithmStereoPassThrough;
    p.rate = source.rate;
    p.volume = source.volume;
    p.reverbBlend = source.reverbBlend;
    _node = p;
    return self;
}
/* A node of the app's, which connects it itself; it goes where the player's node goes. */
- (instancetype)initWithAVAudioNode:(AVAudioNode *)node
{
    if ((self = [super init])) _node = node;
    return self;
}
+ (instancetype)audioPlayerWithSource:(SCNAudioSource *)source { return [[self alloc] initWithSource:source]; }
+ (instancetype)audioPlayerWithAVAudioNode:(AVAudioNode *)node { return [[self alloc] initWithAVAudioNode:node]; }
- (AVAudioNode *)audioNode { return _node; }
- (SCNAudioSource *)audioSource { return _source; }

- (void)_finchMoveTo:(simd_float3)p
{
    if ([_node conformsToProtocol:@protocol(AVAudio3DMixing)]) ((id<AVAudio3DMixing>)_node).position = AVAudioMake3DPoint(p.x, p.y, p.z);
}
- (void)_finchStart:(SCNNode *)node renderer:(SCNRenderer *)renderer
{
    if (_attached || !_source) return;
    _attached = YES;
    AVAudioEngine *engine = Engine();
    AVAudioPlayerNode *player = (AVAudioPlayerNode *)_node;
    AVAudioFormat *format = _source._finchFormat;
    if (!engine || !format || player.engine) return;
    [engine attachNode:player];
    [engine connect:player to:_source.positional ? renderer.audioEnvironmentNode : engine.mainMixerNode format:format];
    void (^will)(void) = _willStartPlayback;
    if (will) dispatch_async(dispatch_get_main_queue(), will);
    if (!engine.running && ![engine startAndReturnError:NULL]) return;
    [self _schedule:node];
    [player play];
}
- (void)_schedule:(SCNNode *)node
{
    AVAudioPlayerNode *player = (AVAudioPlayerNode *)_node;
    AVAudioPCMBuffer *all = _source._finchBuffer;
    BOOL loops = _source.loops;
    __weak SCNNode *on = node;
    AVAudioNodeCompletionHandler done = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ [self _ended:on]; });
    };
    if (all) [player scheduleBuffer:all atTime:nil options:loops ? AVAudioPlayerNodeBufferLoops : 0 completionHandler:done];
    else {
        /* each its own file, for it has a place in it */
        AVAudioFile *file = [[AVAudioFile alloc] initForReading:_source._finchURL error:NULL];
        if (file) [player scheduleFile:file atTime:nil completionHandler:done];
    }
}
- (void)_ended:(SCNNode *)node
{
    if (!_attached) return;             /* it was stopped */
    if (_source.loops && !_source._finchBuffer) {
        [self _schedule:node];
        return;
    }
    if (_didFinishPlayback) _didFinishPlayback();
    [node removeAudioPlayer:self];
}
- (void)_finchStop
{
    if (!_attached) return;
    _attached = NO;
    AVAudioPlayerNode *player = (AVAudioPlayerNode *)_node;
    [player stop];
    [player.engine detachNode:player];
}
@end

@implementation SCNActionPlaySound
+ (SCNAction *)_play:(SCNAudioSource *)source wait:(BOOL)wait
{
    SCNActionPlaySound *a = [self new];
    a->_source = [source copy];
    a->_wait = wait;
    a.duration = wait ? a->_source._finchDuration : 0;
    return a;
}
- (id)copyWithZone:(NSZone *)z
{
    SCNActionPlaySound *a = [super copyWithZone:z];
    a->_source = _source;
    a->_wait = _wait;
    return a;
}
- (void)encodeWithCoder:(NSCoder *)c
{
    [super encodeWithCoder:c];
    [c encodeObject:_source forKey:@"_audioSource"];
    [c encodeBool:_wait forKey:@"_wait"];
}
- (instancetype)initWithCoder:(NSCoder *)c
{
    if (!(self = [super initWithCoder:c])) return nil;
    _source = [c decodeObjectOfClass:SCNAudioSource.class forKey:@"_audioSource"];
    _wait = [c decodeBoolForKey:@"_wait"];
    return self;
}
- (void)_begin:(SCNNode *)node
{
    if (_source) [node addAudioPlayer:_player = [SCNAudioPlayer audioPlayerWithSource:_source]];
}
- (BOOL)_isInstant { return YES; }
- (void)_apply:(float)ratio node:(SCNNode *)node
{
    if (_wait && ratio >= 1 && _player) [node removeAudioPlayer:_player];
}
@end

@implementation SCNRenderer (Sounds)
- (AVAudioEngine *)audioEngine { return Engine(); }
- (AVAudioEnvironmentNode *)audioEnvironmentNode
{
    if (!self._finchEnvironment) {
        AVAudioEngine *engine = Engine();
        AVAudioEnvironmentNode *e = [AVAudioEnvironmentNode new];
        [engine attachNode:e];
        [engine connect:e to:engine.mainMixerNode format:nil];
        self._finchEnvironment = e;
    }
    return self._finchEnvironment;
}
/* Every player starts and goes where its node is; one whose node is no longer there stops. */
- (void)_finchSound:(NSArray<SCNNode *> *)nodes eye:(SCNNode *)eye
{
    NSMutableSet<SCNAudioPlayer *> *now = [NSMutableSet new];
    for (SCNNode *n in nodes) {
        simd_float3 place = [n.presentationNode _finchWorld].columns[3].xyz;
        for (SCNAudioPlayer *p in n.audioPlayers) {
            [now addObject:p];
            [p _finchMoveTo:place];
            [p _finchStart:n renderer:self];
        }
    }
    for (SCNAudioPlayer *p in self._finchPlaying) if (![now containsObject:p]) [p _finchStop];
    self._finchPlaying = now.count ? now : nil;
    AVAudioEnvironmentNode *room = self._finchEnvironment;
    if (!room || !eye) return;
    simd_float4x4 m = [eye.presentationNode _finchWorld];
    simd_float3 p = m.columns[3].xyz, front = -m.columns[2].xyz, up = m.columns[1].xyz;
    room.listenerPosition = AVAudioMake3DPoint(p.x, p.y, p.z);
    room.listenerVectorOrientation = AVAudioMake3DVectorOrientation(AVAudioMake3DVector(front.x, front.y, front.z), AVAudioMake3DVector(up.x, up.y, up.z));
}
- (void)_finchSilence
{
    for (SCNAudioPlayer *p in self._finchPlaying) [p _finchStop];
    AVAudioEnvironmentNode *room = self._finchEnvironment;
    if (room) [room.engine detachNode:room];
}
@end
