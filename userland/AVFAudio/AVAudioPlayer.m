/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVAudioPlayer, Finch's: a sound from a file or from memory, read through ExtAudioFile and
 * played by an audio queue. The delegate hears that the sound finished on the main thread, as
 * with Apple's. Where there is no audio device a clock runs at the sound's own pace instead:
 * the current time advances, the meters read the audio under it and loops repeat.
 */
#import <AVFAudio/AVFAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#include <dispatch/dispatch.h>
#include <math.h>
#include <mach/mach_time.h>

@interface AVAudioPlayer ()
- (void)_finish;
- (void)_closeQueue;
- (double)_position;
- (void)_stopClock;
@end

@interface FinchAudioPlayerState : NSObject {
@public
    NSURL *url;
    NSData *data;
    AudioFileID file;
    ExtAudioFileRef ext;
    AVAudioFormat *format;
    NSDictionary *settings;
    SInt64 frames;
    double rate;
    BOOL playing, meteringEnabled, enableRate;
    float volume, pan, playbackRate;
    NSInteger loops, loopsDone;
    double position;      /* (seconds into the sound when the clock was last read) */
    uint64_t startedHost; /* (host time position was measured at, while playing) */
    dispatch_source_t timer;
    float peak[16], average[16];
    /* what plays it, if there is a device; the queue's blocks keep this object */
    AudioQueueRef queue;
    dispatch_queue_t feeding;
    __unsafe_unretained AVAudioPlayer *player;
    BOOL queuePaused, ended;
    double heardBefore; /* (the queue's time that position goes with) */
    __unsafe_unretained id<AVAudioPlayerDelegate> delegate;
    NSString *device;
    NSArray *assignments;
    CASpatialAudioExperience *experience;
}
@end

@implementation FinchAudioPlayerState
- (void)dealloc
{
    if (timer) {
        dispatch_source_cancel(timer);
        dispatch_release(timer);
    }
    if (feeding)
        dispatch_release(feeding);
    if (ext)
        ExtAudioFileDispose(ext);
    if (file)
        AudioFileClose(file);
    [url release];
    [data release];
    [format release];
    [settings release];
    [device release];
    [assignments release];
    [experience release];
    [super dealloc];
}
@end

static double
host_seconds(uint64_t t)
{
    static mach_timebase_info_data_t i;
    if (!i.denom)
        mach_timebase_info(&i);
    return (double)t * i.numer / i.denom / 1e9;
}

/* (reading a sound held in memory) */
static OSStatus
data_read(void *client, SInt64 at, UInt32 size, void *out, UInt32 *got)
{
    NSData *d = client;
    if (at < 0 || at >= (SInt64)d.length) {
        *got = 0;
        return at == (SInt64)d.length ? noErr : kAudioFileInvalidPacketOffsetError;
    }
    UInt32 n = (UInt32)MIN((SInt64)size, (SInt64)d.length - at);
    memcpy(out, (const char *)d.bytes + at, n);
    *got = n;
    return noErr;
}

static SInt64
data_size(void *client)
{
    return (SInt64)((NSData *)client).length;
}

#define STATE ((FinchAudioPlayerState *)_impl)

@implementation AVAudioPlayer

- (instancetype)_initWithURL:(NSURL *)url data:(NSData *)data error:(NSError **)outError
{
    if (!(self = [super init]))
        return nil;
    FinchAudioPlayerState *s = [FinchAudioPlayerState new];
    _impl = s;
    s->volume = 1;
    s->playbackRate = 1;
    OSStatus e;
    if (url) {
        s->url = [url retain];
        e = AudioFileOpenURL((CFURLRef)url, kAudioFileReadPermission, 0, &s->file);
    } else {
        s->data = [data retain];
        e = AudioFileOpenWithCallbacks(s->data, data_read, NULL, data_size, NULL, 0, &s->file);
    }
    if (!e)
        e = ExtAudioFileWrapAudioFileID(s->file, false, &s->ext);
    AudioStreamBasicDescription asbd = {0};
    UInt32 size = sizeof asbd;
    if (!e)
        e = ExtAudioFileGetProperty(s->ext, kExtAudioFileProperty_FileDataFormat, &size, &asbd);
    size = sizeof s->frames;
    if (!e)
        e = ExtAudioFileGetProperty(s->ext, kExtAudioFileProperty_FileLengthFrames, &size, &s->frames);
    if (e) {
        if (outError)
            *outError = [NSError errorWithDomain:NSOSStatusErrorDomain code:e userInfo:nil];
        [self release];
        return nil;
    }
    s->rate = asbd.mSampleRate;
    s->format = [[AVAudioFormat alloc] initWithStreamDescription:&asbd];
    /* (the format's settings, with the file's type and its bit rate, as Apple's lists them) */
    NSMutableDictionary *settings = [[s->format.settings mutableCopy] autorelease];
    AudioFileTypeID type = 0;
    size = sizeof type;
    AudioFileGetProperty(s->file, kAudioFilePropertyFileFormat, &size, &type);
    settings[AVAudioFileTypeKey] = @(type);
    settings[AVEncoderBitRateKey] = @0;
    s->settings = [settings copy];
    /* (the meters read float audio) */
    AVAudioFormat *client = [[[AVAudioFormat alloc] initStandardFormatWithSampleRate:asbd.mSampleRate channels:asbd.mChannelsPerFrame] autorelease];
    ExtAudioFileSetProperty(s->ext, kExtAudioFileProperty_ClientDataFormat, sizeof(AudioStreamBasicDescription), client.streamDescription);
    for (int i = 0; i < 16; i++)
        s->peak[i] = s->average[i] = -160;
    return self;
}

- (instancetype)initWithContentsOfURL:(NSURL *)url error:(NSError **)outError
{
    return [self _initWithURL:url data:nil error:outError];
}

- (instancetype)initWithContentsOfURL:(NSURL *)url fileTypeHint:(NSString *)utiString error:(NSError **)outError
{
    return [self _initWithURL:url data:nil error:outError];
}

- (instancetype)initWithData:(NSData *)data error:(NSError **)outError
{
    return [self _initWithURL:nil data:data error:outError];
}

- (instancetype)initWithData:(NSData *)data fileTypeHint:(NSString *)utiString error:(NSError **)outError
{
    return [self _initWithURL:nil data:data error:outError];
}

- (void)dealloc
{
    [self _closeQueue];
    [self _stopClock];
    [STATE release];
    [super dealloc];
}

/* --- the audio queue --- */

/* Fills a buffer from where the sound was read to, beginning again while there are loops:
   NO at its end. (On the feeding queue.) */
static BOOL
feed(FinchAudioPlayerState *s, AudioQueueBufferRef b, UInt32 frameBytes, UInt32 channels)
{
    UInt32 room = b->mAudioDataBytesCapacity / frameBytes, done = 0;
    int empty = 0;
    while (done < room && empty < 2) {
        UInt32 n = room - done;
        AudioBufferList list = {1, {{channels, n * frameBytes, (char *)b->mAudioData + done * frameBytes}}};
        if (ExtAudioFileRead(s->ext, &n, &list))
            break;
        done += n;
        if (n) {
            empty = 0;
            continue;
        }
        empty++;
        if (s->loops >= 0 && s->loopsDone >= s->loops)
            break;
        s->loopsDone++;
        ExtAudioFileSeek(s->ext, 0);
    }
    b->mAudioDataByteSize = done * frameBytes;
    return done > 0;
}

static void
queue_running(void *data, AudioQueueRef queue, AudioQueuePropertyID property)
{
    FinchAudioPlayerState *s = data;
    UInt32 running = 1, size = sizeof running;
    if (AudioQueueGetProperty(queue, property, &running, &size) || running)
        return;
    [s retain];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (s->queue == queue && s->ended && s->player)
            [s->player _finish];
        [s release];
    });
}

static Float32
played_rate(FinchAudioPlayerState *s)
{
    return !s->enableRate ? 1 : s->playbackRate < 0.5f ? 0.5f : s->playbackRate > 2 ? 2 : s->playbackRate;
}

- (void)_closeQueue
{
    FinchAudioPlayerState *s = STATE;
    AudioQueueRef q = s->queue;
    s->queue = NULL;
    s->queuePaused = NO;
    if (!q)
        return;
    AudioQueueDispose(q, true);
    dispatch_sync(s->feeding, ^{}); /* (a buffer it was reading for) */
}

/* A queue with the sound from position on in it; nothing where there is no device. */
- (BOOL)_openQueue
{
    FinchAudioPlayerState *s = STATE;
    [self _closeQueue];
    UInt32 channels = s->format.channelCount, frameBytes = channels * 4, on = 1;
    AudioStreamBasicDescription f = {s->rate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked,
        frameBytes, 1, frameBytes, channels, 32, 0};
    if (!s->feeding)
        s->feeding = dispatch_queue_create("org.finch.audioplayer", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    AudioQueueRef q = NULL;
    if (AudioQueueNewOutputWithDispatchQueue(&q, &f, 0, s->feeding, ^(AudioQueueRef queue, AudioQueueBufferRef b) {
            if (s->ended)
                return;
            if (feed(s, b, frameBytes, channels))
                AudioQueueEnqueueBuffer(queue, b, 0, NULL);
            else {
                s->ended = YES;
                if (!s->queuePaused) /* (one that doesn't run would drop what is left: see _runQueue) */
                    AudioQueueStop(queue, false);
            }
        }))
        return NO;
    if (s->device)
        AudioQueueSetProperty(q, kAudioQueueProperty_CurrentDevice, &s->device, sizeof s->device);
    UInt32 size = 0;
    if (AudioQueueGetPropertySize(q, kAudioQueueProperty_CurrentDevice, &size)) { /* (no device) */
        AudioQueueDispose(q, true);
        return NO;
    }
    if (s->enableRate)
        AudioQueueSetProperty(q, kAudioQueueProperty_EnableTimePitch, &on, sizeof on);
    AudioQueueSetParameter(q, kAudioQueueParam_PlayRate, played_rate(s));
    AudioQueueSetParameter(q, kAudioQueueParam_Volume, s->volume);
    AudioQueueSetParameter(q, kAudioQueueParam_Pan, s->pan);
    AudioQueueSetProperty(q, kAudioQueueProperty_EnableLevelMetering, &on, sizeof on);
    AudioQueueAddPropertyListener(q, kAudioQueueProperty_IsRunning, queue_running, s);
    ExtAudioFileSetProperty(s->ext, kExtAudioFileProperty_ClientDataFormat, sizeof f, &f);
    ExtAudioFileSeek(s->ext, (SInt64)(s->position * s->rate));
    s->ended = NO;
    s->queuePaused = YES;
    s->player = self;
    s->heardBefore = 0;
    int queued = 0;
    for (int i = 0; i < 4; i++) {
        AudioQueueBufferRef b;
        if (AudioQueueAllocateBuffer(q, (UInt32)(s->rate / 20) * frameBytes, &b))
            break;
        if (!feed(s, b, frameBytes, channels))
            break;
        queued += !AudioQueueEnqueueBuffer(q, b, 0, NULL);
    }
    if (!queued) {
        AudioQueueDispose(q, true);
        return NO;
    }
    s->queue = q;
    return YES;
}

/* Starts the queue. If all of the sound was read before it ran, it is told only now to stop at the end. */
- (BOOL)_runQueue:(const AudioTimeStamp *)start
{
    FinchAudioPlayerState *s = STATE;
    if (AudioQueueStart(s->queue, start))
        return NO;
    dispatch_sync(s->feeding, ^{
        s->queuePaused = NO;
        if (s->ended)
            AudioQueueStop(s->queue, false);
    });
    return YES;
}

static double
queue_seconds(FinchAudioPlayerState *s)
{
    AudioTimeStamp t = {0};
    return s->queue && !AudioQueueGetCurrentTime(s->queue, NULL, &t, NULL) ? t.mSampleTime / s->rate : s->heardBefore;
}

/* Takes the time heard into the position, before what it's counted with changes. */
- (void)_mark
{
    FinchAudioPlayerState *s = STATE;
    double now = queue_seconds(s), at = [self _position];
    s->position = at;
    s->heardBefore = now;
    s->startedHost = mach_absolute_time();
}

- (double)duration
{
    return STATE->rate > 0 ? (double)STATE->frames / STATE->rate : 0;
}

/* Where the clock is now. */
- (double)_position
{
    FinchAudioPlayerState *s = STATE;
    if (!s->playing)
        return s->position;
    if (s->queue) { /* (each time round begins again) */
        double at = s->position + (queue_seconds(s) - s->heardBefore) * played_rate(s), duration = self.duration;
        return at < duration || !s->loops || duration <= 0 ? at : fmod(at, duration);
    }
    double r = s->playbackRate < 0.5 ? 0.5 : s->playbackRate > 2 ? 2 : s->playbackRate;
    double elapsed = host_seconds(mach_absolute_time() - s->startedHost) * (s->enableRate ? r : 1);
    return s->position + elapsed;
}

- (void)_finish
{
    FinchAudioPlayerState *s = STATE;
    if (!s->playing)
        return;
    double duration = self.duration;
    if (!s->queue && (s->loops < 0 || s->loopsDone < s->loops)) {
        s->loopsDone++;
        s->position = fmod([self _position], duration > 0 ? duration : 1);
        s->startedHost = mach_absolute_time();
        return;
    }
    [self _stopClock];
    [self _closeQueue];
    s->playing = NO;
    s->position = 0;
    s->loopsDone = 0;
    id<AVAudioPlayerDelegate> d = s->delegate;
    if ([d respondsToSelector:@selector(audioPlayerDidFinishPlaying:successfully:)])
        [d audioPlayerDidFinishPlaying:self successfully:YES];
}

- (void)_stopClock
{
    if (STATE->timer) {
        dispatch_source_cancel(STATE->timer);
        dispatch_release(STATE->timer);
        STATE->timer = NULL;
    }
}

- (void)_startClock
{
    [self _stopClock];
    FinchAudioPlayerState *s = STATE;
    s->timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    uint64_t tick = 10 * NSEC_PER_MSEC;
    dispatch_source_set_timer(s->timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)tick), tick, tick / 4);
    __block AVAudioPlayer *player = self;
    dispatch_source_set_event_handler(s->timer, ^{
      if ([player _position] >= player.duration)
          [player _finish];
    });
    dispatch_resume(s->timer);
}

- (BOOL)prepareToPlay
{
    if (!STATE->playing && !STATE->queue)
        [self _openQueue];
    return YES;
}

- (BOOL)_playFrom:(const AudioTimeStamp *)start
{
    FinchAudioPlayerState *s = STATE;
    if (s->playing)
        return YES;
    if ((s->queue || [self _openQueue]) && ![self _runQueue:start])
        [self _closeQueue];
    s->playing = YES;
    s->startedHost = mach_absolute_time();
    if (!s->queue)
        [self _startClock];
    return YES;
}

- (BOOL)play
{
    return [self _playFrom:NULL];
}

- (BOOL)playAtTime:(NSTimeInterval)time
{
    double delay = time - self.deviceCurrentTime;
    if (delay <= 0)
        return [self play];
    if (!STATE->playing && (STATE->queue || [self _openQueue])) {
        AudioTimeStamp t = {.mHostTime = mach_absolute_time() + (uint64_t)(delay / host_seconds(1000000) * 1000000),
            .mFlags = kAudioTimeStampHostTimeValid};
        return [self _playFrom:&t];
    }
    [self retain];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
      [self play];
      [self release];
    });
    return YES;
}

- (void)pause
{
    FinchAudioPlayerState *s = STATE;
    if (!s->playing)
        return;
    if (s->queue) {
        dispatch_sync(s->feeding, ^{ s->queuePaused = YES; });
        AudioQueuePause(s->queue);
        [self _mark];
    }
    s->position = MIN([self _position], self.duration);
    s->playing = NO;
    [self _stopClock];
}

- (void)stop
{
    [self pause];
    [self _closeQueue];
}

- (BOOL)isPlaying
{
    return STATE->playing;
}

- (NSUInteger)numberOfChannels
{
    return STATE->format.channelCount;
}

- (NSString *)currentDevice
{
    return STATE->device;
}

- (void)setCurrentDevice:(NSString *)d
{
    [STATE->device autorelease];
    STATE->device = [d copy];
    [self _again];
}

/* Plays on with another queue, for what a queue can't change as it plays. */
- (void)_again
{
    if (STATE->queue)
        self.currentTime = self.currentTime;
}

- (id<AVAudioPlayerDelegate>)delegate
{
    return STATE->delegate;
}

- (void)setDelegate:(id<AVAudioPlayerDelegate>)d
{
    STATE->delegate = d;
}

- (NSURL *)url
{
    return STATE->url;
}

- (NSData *)data
{
    return STATE->data;
}

- (float)pan
{
    return STATE->pan;
}

- (void)setPan:(float)v
{
    STATE->pan = v; /* (kept as given, as Apple's) */
    if (STATE->queue)
        AudioQueueSetParameter(STATE->queue, kAudioQueueParam_Pan, v);
}

- (float)volume
{
    return STATE->volume;
}

- (void)setVolume:(float)v
{
    [self setVolume:v fadeDuration:0];
}

- (void)setVolume:(float)volume fadeDuration:(NSTimeInterval)duration
{
    STATE->volume = volume < 0 ? 0 : volume;
    if (STATE->queue) {
        AudioQueueSetParameter(STATE->queue, kAudioQueueParam_VolumeRampTime, (Float32)duration);
        AudioQueueSetParameter(STATE->queue, kAudioQueueParam_Volume, STATE->volume);
    }
}

- (BOOL)enableRate
{
    return STATE->enableRate;
}

- (void)setEnableRate:(BOOL)v
{
    if (STATE->enableRate == v)
        return;
    if (STATE->playing)
        [self _mark];
    STATE->enableRate = v;
    [self _again];
}

- (float)rate
{
    return STATE->playbackRate;
}

- (void)setRate:(float)v
{
    FinchAudioPlayerState *s = STATE;
    if (s->playing)
        [self _mark];
    s->playbackRate = v; /* (kept as given; played at 0.5 to 2) */
    if (s->queue)
        AudioQueueSetParameter(s->queue, kAudioQueueParam_PlayRate, played_rate(s));
}

- (NSTimeInterval)currentTime
{
    double t = [self _position];
    return t < self.duration ? t : self.duration;
}

- (void)setCurrentTime:(NSTimeInterval)t
{
    FinchAudioPlayerState *s = STATE;
    BOOL playing = s->playing;
    s->playing = NO;
    [self _closeQueue];
    s->position = t < 0 ? 0 : t > self.duration ? self.duration : t;
    if (playing) {
        [self _stopClock];
        [self play];
    }
}

- (NSTimeInterval)deviceCurrentTime
{
    return host_seconds(mach_absolute_time());
}

- (NSInteger)numberOfLoops
{
    return STATE->loops;
}

- (void)setNumberOfLoops:(NSInteger)n
{
    STATE->loops = n;
}

- (NSDictionary *)settings
{
    return STATE->settings;
}

- (AVAudioFormat *)format
{
    return STATE->format;
}

- (BOOL)isMeteringEnabled
{
    return STATE->meteringEnabled;
}

- (void)setMeteringEnabled:(BOOL)v
{
    STATE->meteringEnabled = v;
}

/* The levels of the audio under the clock (the last 50 ms), in decibels; -160 for silence. */
- (void)updateMeters
{
    FinchAudioPlayerState *s = STATE;
    AVAudioChannelCount channels = s->format.channelCount;
    for (int i = 0; i < 16; i++)
        s->peak[i] = s->average[i] = -160;
    if (!s->meteringEnabled || !s->playing || channels > 16)
        return;
    if (s->queue) {
        AudioQueueLevelMeterState levels[16];
        UInt32 size = (UInt32)sizeof *levels * channels;
        if (!AudioQueueGetProperty(s->queue, kAudioQueueProperty_CurrentLevelMeterDB, levels, &size))
            for (AVAudioChannelCount c = 0; c < channels; c++) {
                s->peak[c] = levels[c].mPeakPower <= -120 ? -160 : levels[c].mPeakPower;
                s->average[c] = levels[c].mAveragePower <= -120 ? -160 : levels[c].mAveragePower;
            }
        return;
    }
    UInt32 window = (UInt32)(s->rate * 0.05);
    SInt64 end = (SInt64)([self currentTime] * s->rate), start = end - window < 0 ? 0 : end - window;
    UInt32 n = (UInt32)(end - start);
    if (!n)
        return;
    AVAudioFormat *client = [[[AVAudioFormat alloc] initStandardFormatWithSampleRate:s->rate channels:channels] autorelease];
    AVAudioPCMBuffer *b = [[[AVAudioPCMBuffer alloc] initWithPCMFormat:client frameCapacity:n] autorelease];
    if (ExtAudioFileSeek(s->ext, start) || ExtAudioFileRead(s->ext, &n, b.mutableAudioBufferList))
        return;
    for (AVAudioChannelCount c = 0; c < channels; c++) {
        double peak = 0, sum = 0;
        for (UInt32 i = 0; i < n; i++) {
            double v = fabs(b.floatChannelData[c][i]) * s->volume;
            peak = v > peak ? v : peak;
            sum += v * v;
        }
        s->peak[c] = peak > 0 ? (float)fmax(20 * log10(peak), -160) : -160;
        double rms = n ? sqrt(sum / n) : 0;
        s->average[c] = rms > 0 ? (float)fmax(20 * log10(rms), -160) : -160;
    }
}

- (float)peakPowerForChannel:(NSUInteger)channelNumber
{
    return channelNumber < 16 ? STATE->peak[channelNumber] : -160;
}

- (float)averagePowerForChannel:(NSUInteger)channelNumber
{
    return channelNumber < 16 ? STATE->average[channelNumber] : -160;
}

- (NSArray<AVAudioSessionChannelDescription *> *)channelAssignments
{
    return STATE->assignments;
}

- (void)setChannelAssignments:(NSArray<AVAudioSessionChannelDescription *> *)a
{
    [STATE->assignments autorelease];
    STATE->assignments = [a copy];
}

- (CASpatialAudioExperience *)intendedSpatialExperience
{
    return STATE->experience;
}

- (void)setIntendedSpatialExperience:(CASpatialAudioExperience *)e
{
    [STATE->experience autorelease];
    STATE->experience = [e copy];
}

@end
