/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A stream's sound: a private tap of the programs the filter takes in, in a private aggregate
 * with the default output device (whose clock it runs by), converted to the rate and channels
 * asked for. Which programs those are is by application, as macOS has it: a window's sound is
 * its application's. The tap follows programs that start to play and another default device.
 */
#import "SCInternal.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/CoreAudio.h>

@implementation SCFinchSound {
    dispatch_queue_t _queue;
    NSArray *_programs; /* process IDs */
    BOOL _allBut;
    double _rate;
    UInt32 _channels;
    void (^_handler)(const float *, UInt32, uint64_t);
    CATapDescription *_description;
    AudioObjectID _tap, _aggregate;
    AudioDeviceIOProcID _proc;
    AudioConverterRef _converter;
    AudioObjectPropertyListenerBlock _changed;
    const float *_given; /* what the converter is to take */
    UInt32 _givenFrames;
}

static const AudioObjectPropertyAddress kPrograms = {kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal, 0};
static const AudioObjectPropertyAddress kDefault = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0};

- (instancetype)initWithPrograms:(NSArray<NSNumber *> *)programs allBut:(BOOL)allBut rate:(double)rate channels:(UInt32)channels
                           queue:(dispatch_queue_t)queue handler:(void (^)(const float *, UInt32, uint64_t))handler
{
    if (!(self = [super init]))
        return nil;
    _queue = queue;
    dispatch_retain(queue);
    _programs = [programs copy];
    _allBut = allBut;
    _rate = rate;
    _channels = channels;
    _handler = [handler copy];
    _description = allBut ? [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:[self _processes]] :
        [[CATapDescription alloc] initStereoMixdownOfProcesses:[self _processes]];
    _description.name = @"Screen capture";
    [_description setPrivate:YES];
    if (![self _open]) {
        [self release];
        return nil;
    }
    SCFinchSound *sound = self; /* (kept by the block until invalidate lets go of it) */
    _changed = [^(UInt32 n, const AudioObjectPropertyAddress *a) {
        for (UInt32 i = 0; i < n && sound->_changed; i++)
            if (a[i].mSelector == kDefault.mSelector) {
                [sound _close];
                [sound _open];
            } else {
                [sound _follow];
            }
    } copy];
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &kPrograms, queue, _changed);
    AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &kDefault, queue, _changed);
    return self;
}

- (void)dealloc
{
    [self _close];
    if (_queue)
        dispatch_release(_queue);
    [_programs release];
    [_handler release];
    [_description release];
    [super dealloc];
}

/* (On the queue, so that none of its blocks is under way.) */
- (void)invalidate
{
    if (_changed) {
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &kPrograms, _queue, _changed);
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &kDefault, _queue, _changed);
    }
    [self _close];
    [_handler release];
    _handler = nil;
    AudioObjectPropertyListenerBlock changed = _changed;
    _changed = nil;
    [changed release];
}

/* The audio objects of the programs that have one: those that have used sound. */
- (NSArray<NSNumber *> *)_processes
{
    NSMutableArray *found = [NSMutableArray array];
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslatePIDToProcessObject, kAudioObjectPropertyScopeGlobal, 0};
    for (NSNumber *n in _programs) {
        pid_t pid = [n intValue];
        AudioObjectID object = kAudioObjectUnknown;
        UInt32 size = sizeof object;
        if (!AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof pid, &pid, &size, &object) && object)
            [found addObject:@(object)];
    }
    return found;
}

- (void)setPrograms:(NSArray<NSNumber *> *)programs allBut:(BOOL)allBut
{
    [_programs autorelease];
    _programs = [programs copy];
    _allBut = allBut;
    [self _follow];
}

- (void)_follow
{
    NSArray *now = [self _processes];
    if (!_tap || ([now isEqual:_description.processes] && [_description isExclusive] == _allBut))
        return;
    _description.processes = now;
    [_description setExclusive:_allBut];
    AudioObjectPropertyAddress a = {kAudioTapPropertyDescription, kAudioObjectPropertyScopeGlobal, 0};
    CATapDescription *d = _description;
    AudioObjectSetPropertyData(_tap, &a, 0, NULL, sizeof d, &d);
}

static OSStatus
take(AudioConverterRef converter, UInt32 *packets, AudioBufferList *data, AudioStreamPacketDescription **descriptions, void *user)
{
    SCFinchSound *s = user;
    if (!s->_givenFrames) {
        *packets = 0;
        return 'nodt'; /* (no more now, which isn't the end) */
    }
    *packets = s->_givenFrames;
    data->mBuffers[0].mData = (void *)s->_given;
    data->mBuffers[0].mDataByteSize = s->_givenFrames * 8;
    s->_givenFrames = 0;
    return noErr;
}

/* Interleaved stereo frames from the tap, heard at a host time. (On the queue.) */
- (void)_take:(NSData *)frames at:(uint64_t)host
{
    if (!_converter || !_handler)
        return;
    _given = frames.bytes;
    _givenFrames = (UInt32)(frames.length / 8);
    float out[2 * 4096];
    while (_converter && _handler) { /* (the handler may have had enough) */
        void (^handler)(const float *, UInt32, uint64_t) = [[_handler retain] autorelease];
        AudioBufferList list = {1, {{_channels, sizeof out, out}}};
        UInt32 n = 4096;
        OSStatus e = AudioConverterFillComplexBuffer(_converter, take, self, &n, &list, NULL);
        if (n)
            handler(out, n, host);
        host += (uint64_t)(n / _rate * AudioGetHostClockFrequency());
        if (e || !n)
            break;
    }
}

- (BOOL)_open
{
    AudioObjectID device = kAudioObjectUnknown;
    CFStringRef uid = NULL, tapUID = NULL;
    UInt32 size = sizeof device;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &kDefault, 0, NULL, &size, &device) || !device)
        return NO;
    AudioObjectPropertyAddress a = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, 0};
    size = sizeof uid;
    if (AudioObjectGetPropertyData(device, &a, 0, NULL, &size, &uid) || !uid)
        return NO;
    [(id)uid autorelease];
    if (AudioHardwareCreateProcessTap(_description, &_tap))
        return NO;
    a.mSelector = kAudioTapPropertyUID;
    size = sizeof tapUID;
    AudioObjectGetPropertyData(_tap, &a, 0, NULL, &size, &tapUID);
    [(id)tapUID autorelease];
    AudioStreamBasicDescription in = {0}, out = {_rate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked,
        4 * _channels, 1, 4 * _channels, _channels, 32, 0};
    a.mSelector = kAudioTapPropertyFormat;
    size = sizeof in;
    AudioObjectGetPropertyData(_tap, &a, 0, NULL, &size, &in);
    NSDictionary *composition = @{
        @kAudioAggregateDeviceUIDKey : [NSUUID UUID].UUIDString,
        @kAudioAggregateDeviceNameKey : @"Screen capture",
        @kAudioAggregateDeviceIsPrivateKey : @YES,
        @kAudioAggregateDeviceMainSubDeviceKey : (id)uid,
        @kAudioAggregateDeviceSubDeviceListKey : @[ @{@kAudioSubDeviceUIDKey : (id)uid} ],
        @kAudioAggregateDeviceTapListKey : @[ @{@kAudioSubTapUIDKey : (id)tapUID ?: @"", @kAudioSubTapDriftCompensationKey : @YES} ],
    };
    if (!tapUID || in.mChannelsPerFrame != 2 || in.mBytesPerFrame != 8 || AudioConverterNew(&in, &out, &_converter) ||
        AudioHardwareCreateAggregateDevice((CFDictionaryRef)composition, &_aggregate)) {
        [self _close];
        return NO;
    }
    dispatch_queue_t queue = _queue;
    __block SCFinchSound *sound = self;
    AudioObjectID aggregate = _aggregate;
    double rate = in.mSampleRate;
    __block double next = -1;
    if (AudioDeviceCreateIOProcIDWithBlock(&_proc, _aggregate, NULL, ^(const AudioTimeStamp *now, const AudioBufferList *input,
            const AudioTimeStamp *when, AudioBufferList *output, const AudioTimeStamp *outputTime) {
            /* (the tap's stream comes after the device's own, if that has any) */
            if (!input->mNumberBuffers)
                return;
            const AudioBuffer *b = &input->mBuffers[input->mNumberBuffers - 1];
            if (!b->mData || b->mNumberChannels != 2)
                return;
            @autoreleasepool {
                NSMutableData *frames = [NSMutableData data];
                uint64_t host = when->mHostTime;
                /* (what a system that couldn't keep up never got to hear is silence, not time left out) */
                double lost = when->mSampleTime - next;
                if (next >= 0 && lost > 0 && lost < rate * 60) {
                    frames.length = (NSUInteger)lost * 8;
                    host -= (uint64_t)(lost / rate * AudioGetHostClockFrequency());
                }
                next = when->mSampleTime + b->mDataByteSize / 8;
                [frames appendBytes:b->mData length:b->mDataByteSize];
                [sound retain];
                dispatch_async(queue, ^{
                    if (sound->_aggregate == aggregate)
                        [sound _take:frames at:host];
                    [sound release];
                });
            }
        })) {
        [self _close];
        return NO;
    }
    /* (it plays nothing: one that only listens may be late) */
    AudioHardwareIOProcStreamUsage *usage = NULL;
    a = (AudioObjectPropertyAddress){kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeOutput, 0};
    if (!AudioObjectGetPropertyDataSize(_aggregate, &a, 0, NULL, &size) && (usage = calloc(1, size))) {
        usage->mIOProc = (void *)_proc;
        if (!AudioObjectGetPropertyData(_aggregate, &a, 0, NULL, &size, usage)) {
            memset(usage->mStreamIsOn, 0, usage->mNumberStreams * sizeof(UInt32));
            AudioObjectSetPropertyData(_aggregate, &a, 0, NULL, size, usage);
        }
        free(usage);
    }
    if (AudioDeviceStart(_aggregate, _proc)) {
        [self _close];
        return NO;
    }
    return YES;
}

- (void)_close
{
    if (_proc) {
        AudioDeviceStop(_aggregate, _proc);
        AudioDeviceDestroyIOProcID(_aggregate, _proc);
    }
    if (_aggregate)
        AudioHardwareDestroyAggregateDevice(_aggregate);
    if (_tap)
        AudioHardwareDestroyProcessTap(_tap);
    if (_converter)
        AudioConverterDispose(_converter);
    _proc = NULL;
    _aggregate = _tap = 0;
    _converter = NULL;
}

@end
