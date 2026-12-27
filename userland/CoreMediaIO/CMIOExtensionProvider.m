/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A camera extension: a provider with devices with streams. Finch doesn't host extensions
 * yet, so a provider never has a client: it can be built and changed, but nobody asks its
 * sources for anything, and the samples a stream sends go nowhere, as they do on macOS
 * while nobody watches.
 */
#import "CMIOInternal.h"
#import <CoreMediaIO/CMIOSampleBuffer.h>
#import <CoreMedia/CoreMedia.h>
#include <signal.h>

static BOOL fail(NSError **error, NSString *why) {
    if (error)
        *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:-50 userInfo:@{NSLocalizedDescriptionKey : why}];
    return NO;
}

@implementation CMIOExtensionClient
@synthesize clientID = _clientID, signingID = _signingID, pid = _pid;

- (id)copyWithZone:(NSZone *)zone {
    CMIOExtensionClient *copy = [[self.class allocWithZone:zone] init];
    copy->_clientID = _clientID;
    copy->_signingID = _signingID;
    copy->_pid = _pid;
    return copy;
}
- (NSUInteger)hash { return _clientID.hash; }
- (BOOL)isEqual:(CMIOExtensionClient *)other {
    if (other == self) return YES;
    return [other isKindOfClass:CMIOExtensionClient.class] && [_clientID isEqual:other.clientID];
}
@end

#pragma mark Streams

@implementation CMIOExtensionStream {
    NSString *_description;
    os_unfair_lock _lock;
    uint64_t _sequenceNumber, _metadataSequenceNumber; /* the next ones */
}
@synthesize localizedName = _localizedName, streamID = _streamID, direction = _direction, clockType = _clockType;
@synthesize customClockConfiguration = _customClockConfiguration, source = _source, parent = _parent;

+ (instancetype)streamWithLocalizedName:(NSString *)name streamID:(NSUUID *)streamID direction:(CMIOExtensionStreamDirection)direction
                              clockType:(CMIOExtensionStreamClockType)clock source:(id<CMIOExtensionStreamSource>)source {
    return [[self alloc] initWithLocalizedName:name streamID:streamID direction:direction clockType:clock source:source];
}
+ (instancetype)streamWithLocalizedName:(NSString *)name streamID:(NSUUID *)streamID direction:(CMIOExtensionStreamDirection)direction
               customClockConfiguration:(CMIOExtensionStreamCustomClockConfiguration *)configuration
                                 source:(id<CMIOExtensionStreamSource>)source {
    return [[self alloc] initWithLocalizedName:name streamID:streamID direction:direction customClockConfiguration:configuration
                                        source:source];
}

- (instancetype)initWithLocalizedName:(NSString *)name streamID:(NSUUID *)streamID direction:(CMIOExtensionStreamDirection)direction
                            clockType:(CMIOExtensionStreamClockType)clock source:(id<CMIOExtensionStreamSource>)source {
    return [self _initWithLocalizedName:name streamID:streamID direction:direction clockType:clock
               customClockConfiguration:nil source:source];
}
- (instancetype)initWithLocalizedName:(NSString *)name streamID:(NSUUID *)streamID direction:(CMIOExtensionStreamDirection)direction
             customClockConfiguration:(CMIOExtensionStreamCustomClockConfiguration *)configuration
                               source:(id<CMIOExtensionStreamSource>)source {
    return [self _initWithLocalizedName:name streamID:streamID direction:direction
                              clockType:CMIOExtensionStreamClockTypeCustom customClockConfiguration:configuration source:source];
}

- (instancetype)_initWithLocalizedName:(NSString *)name streamID:(NSUUID *)streamID direction:(CMIOExtensionStreamDirection)direction
                             clockType:(CMIOExtensionStreamClockType)clock
              customClockConfiguration:(CMIOExtensionStreamCustomClockConfiguration *)configuration
                                source:(id<CMIOExtensionStreamSource>)source {
    if (!name || !streamID || !source || (clock == CMIOExtensionStreamClockTypeCustom && !configuration))
        [NSException raise:NSInvalidArgumentException format:@"Invalid argument"];
    if (!(self = [super init])) return nil;
    _localizedName = [name copy];
    _streamID = [streamID copy];
    _direction = direction;
    _clockType = clock;
    _customClockConfiguration = [configuration copy];
    _source = source;
    _description = [NSString stringWithFormat:@"<CMIOExtensionStream: name %@, ID %@>", name, streamID];
    return self;
}

- (NSString *)description { return _description; }
- (NSArray<CMIOExtensionClient *> *)streamingClients { return @[]; }
- (void)notifyPropertiesChanged:(NSDictionary *)states {}
- (void)notifyScheduledOutputChanged:(CMIOExtensionScheduledOutput *)output {}

static void attach(CMSampleBufferRef buffer, CFStringRef key, CFTypeRef value) {
    CMSetAttachment(buffer, key, value, kCMAttachmentMode_ShouldPropagate);
}

/* Numbers the buffer (metadata apart from the rest), and says when it was sent. */
- (void)sendSampleBuffer:(CMSampleBufferRef)buffer discontinuity:(CMIOExtensionStreamDiscontinuityFlags)discontinuity
    hostTimeInNanoseconds:(uint64_t)host {
    if (_direction == CMIOExtensionStreamDirectionSink)
        [NSException raise:NSInvalidArgumentException format:@"%@ You can't send sample from a sink stream.", self];
    if (!buffer) return;
    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(buffer);
    uint64_t *next = format && CMFormatDescriptionGetMediaType(format) == kCMMediaType_Metadata
        ? &_metadataSequenceNumber : &_sequenceNumber;
    os_unfair_lock_lock(&_lock);
    uint64_t number = (*next)++;
    os_unfair_lock_unlock(&_lock);
    attach(buffer, kCMIOSampleBufferAttachmentKey_SequenceNumber, (__bridge CFNumberRef)@((int64_t)number));
    if (host) attach(buffer, kCMIOSampleBufferAttachmentKey_HostTime, (__bridge CFNumberRef)@((int64_t)host));
    id flags = (__bridge id)CMGetAttachment(buffer, kCMIOSampleBufferAttachmentKey_DiscontinuityFlags, NULL);
    int32_t before = [flags isKindOfClass:NSNumber.class] ? [flags intValue] : 0;
    attach(buffer, kCMIOSampleBufferAttachmentKey_DiscontinuityFlags, (__bridge CFNumberRef)@(before | (int32_t)discontinuity));
    CFDictionaryRef now = CMTimeCopyAsDictionary(CMClockGetTime(CMClockGetHostTimeClock()), kCFAllocatorDefault);
    if (now) {
        attach(buffer, CFSTR("com.apple.cmio.buffer_attachment.deliver_time"), now);
        CFRelease(now);
    }
}

- (void)consumeSampleBufferFromClient:(CMIOExtensionClient *)client
                    completionHandler:(void (^)(CMSampleBufferRef, uint64_t, CMIOExtensionStreamDiscontinuityFlags, BOOL,
                                                NSError *))handler {
    if (_direction != CMIOExtensionStreamDirectionSink)
        [NSException raise:NSInvalidArgumentException format:@"%@ You can't consume sample if the steam is not sink.", self];
    dispatch_async(CMIOExtensionProvider.sharedProvider.clientQueue ?: dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        NSError *error;
        fail(&error, @"Invalid not streaming");
        handler(NULL, 0, 0, NO, error);
    });
}
@end

#pragma mark Devices

@implementation CMIOExtensionDevice {
    NSString *_description;
    os_unfair_lock _lock;
    NSMutableArray<CMIOExtensionStream *> *_streams;
}
@synthesize localizedName = _localizedName, deviceID = _deviceID, legacyDeviceID = _legacyDeviceID, source = _source;
@synthesize parent = _parent, isRegistered = _isRegistered;

+ (instancetype)deviceWithLocalizedName:(NSString *)name deviceID:(NSUUID *)deviceID legacyDeviceID:(NSString *)legacy
                                 source:(id<CMIOExtensionDeviceSource>)source {
    return [[self alloc] initWithLocalizedName:name deviceID:deviceID legacyDeviceID:legacy source:source];
}

- (instancetype)initWithLocalizedName:(NSString *)name deviceID:(NSUUID *)deviceID legacyDeviceID:(NSString *)legacy
                               source:(id<CMIOExtensionDeviceSource>)source {
    if (!(self = [super init])) return nil;
    _localizedName = [name copy];
    _deviceID = [deviceID copy];
    _legacyDeviceID = [legacy copy];
    _source = source;
    _streams = [NSMutableArray new];
    _description = [NSString stringWithFormat:@"<CMIOExtensionDevice: name %@, ID %@>", name, deviceID];
    return self;
}

- (NSString *)description { return _description; }

- (NSArray<CMIOExtensionStream *> *)streams {
    os_unfair_lock_lock(&_lock);
    NSArray *streams = [_streams copy];
    os_unfair_lock_unlock(&_lock);
    return streams;
}

- (BOOL)addStream:(CMIOExtensionStream *)stream error:(NSError **)error {
    if (![stream isKindOfClass:CMIOExtensionStream.class]) return fail(error, @"Invalid stream");
    os_unfair_lock_lock(&_lock);
    BOOL included = [_streams containsObject:stream];
    if (!included) [_streams addObject:stream];
    os_unfair_lock_unlock(&_lock);
    if (included) return fail(error, @"Stream already included");
    if (!_isRegistered) return YES;
    if (![CMIOExtensionProvider.sharedProvider registerStream:stream error:error]) {
        os_unfair_lock_lock(&_lock);
        [_streams removeObject:stream];
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    stream.parent = self;
    return YES;
}

- (BOOL)removeStream:(CMIOExtensionStream *)stream error:(NSError **)error {
    if (![stream isKindOfClass:CMIOExtensionStream.class]) return fail(error, @"Invalid stream");
    os_unfair_lock_lock(&_lock);
    BOOL included = [_streams containsObject:stream];
    [_streams removeObject:stream];
    os_unfair_lock_unlock(&_lock);
    if (!included) return fail(error, @"Stream not present");
    if (_isRegistered) [CMIOExtensionProvider.sharedProvider unregisterStream:stream error:error];
    return YES;
}

/* The provider took the device: takes its streams too, or none of them. */
- (BOOL)didRegister:(NSError **)error {
    CMIOExtensionProvider *provider = CMIOExtensionProvider.sharedProvider;
    NSMutableArray<CMIOExtensionStream *> *done = [NSMutableArray new];
    for (CMIOExtensionStream *stream in self.streams) {
        if (![provider registerStream:stream error:error]) {
            for (CMIOExtensionStream *other in done) [provider unregisterStream:other error:NULL];
            return NO;
        }
        [done addObject:stream];
    }
    for (CMIOExtensionStream *stream in done) stream.parent = self;
    _isRegistered = YES;
    return YES;
}

- (void)didUnregister {
    for (CMIOExtensionStream *stream in self.streams) [CMIOExtensionProvider.sharedProvider unregisterStream:stream error:NULL];
    _isRegistered = NO;
}

- (void)notifyPropertiesChanged:(NSDictionary *)states {}
@end

#pragma mark The provider

static os_unfair_lock shared_lock = OS_UNFAIR_LOCK_INIT;
static CMIOExtensionProvider *shared; /* the process's one, until its service is stopped */

@implementation CMIOExtensionProvider {
    os_unfair_lock _lock;
    NSMutableArray<CMIOExtensionDevice *> *_devices;
    NSMutableSet<NSUUID *> *_deviceIDs, *_streamIDs;
}
@synthesize source = _source, clientQueue = _clientQueue;

+ (instancetype)sharedProvider {
    os_unfair_lock_lock(&shared_lock);
    CMIOExtensionProvider *provider = shared;
    os_unfair_lock_unlock(&shared_lock);
    return provider;
}

+ (instancetype)providerWithSource:(id<CMIOExtensionProviderSource>)source clientQueue:(dispatch_queue_t)queue {
    return [[self alloc] initWithSource:source clientQueue:queue];
}

- (instancetype)initWithSource:(id<CMIOExtensionProviderSource>)source clientQueue:(dispatch_queue_t)queue {
    if (!(self = [super init])) return nil;
    _source = source;
    _clientQueue = queue ?: dispatch_queue_create_with_target("com.apple.cmio.CMIOExtensionProvider.user",
        dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM),
        dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0));
    _devices = [NSMutableArray new];
    _deviceIDs = [NSMutableSet new];
    _streamIDs = [NSMutableSet new];
    os_unfair_lock_lock(&shared_lock);
    BOOL first = !shared;
    if (first) shared = self;
    os_unfair_lock_unlock(&shared_lock);
    if (!first) [NSException raise:NSInvalidArgumentException format:@"There should be only one CMIOProvider per extension."];
    return self;
}

+ (void)startServiceWithProvider:(CMIOExtensionProvider *)provider {
    if (provider != self.sharedProvider) [NSException raise:NSInvalidArgumentException format:@"Invalid provider."];
    NSDictionary *info = [NSBundle.mainBundle objectForInfoDictionaryKey:CMIOExtensionInfoDictionaryKey];
    if (![info isKindOfClass:NSDictionary.class] || !info.count)
        [NSException raise:NSInvalidArgumentException format:@"CMIOExtension information dictionary missing from the Info.plist."];
    NSLog(@"CoreMediaIO: Finch doesn't host camera extensions yet, so no program will see the devices of %@", provider);
}

+ (void)stopServiceWithProvider:(CMIOExtensionProvider *)provider {
    if (provider != self.sharedProvider) [NSException raise:NSInvalidArgumentException format:@"Invalid provider."];
    os_unfair_lock_lock(&shared_lock);
    CMIOExtensionProvider *old = shared; /* let go of outside the lock */
    shared = nil;
    os_unfair_lock_unlock(&shared_lock);
    (void)old;
}

+ (void)ignoreSIGTERM { signal(SIGTERM, SIG_IGN); }

- (NSString *)description { return @"<CMIOExtensionProvider>"; }
- (NSArray<CMIOExtensionClient *> *)connectedClients { return @[]; }

- (NSArray<CMIOExtensionDevice *> *)devices {
    os_unfair_lock_lock(&_lock);
    NSArray *devices = [_devices copy];
    os_unfair_lock_unlock(&_lock);
    return devices;
}

- (BOOL)addDevice:(CMIOExtensionDevice *)device error:(NSError **)error {
    if (![device isKindOfClass:CMIOExtensionDevice.class]) return fail(error, @"Invalid device");
    NSUUID *deviceID = device.deviceID;
    os_unfair_lock_lock(&_lock);
    BOOL included = [_devices containsObject:device], known = [_deviceIDs containsObject:deviceID];
    if (!included && !known) {
        [_devices addObject:device];
        [_deviceIDs addObject:deviceID];
    }
    os_unfair_lock_unlock(&_lock);
    if (included) return fail(error, @"Device already included");
    if (known) return fail(error, @"deviceID already included");
    if (![device didRegister:error]) {
        os_unfair_lock_lock(&_lock);
        [_devices removeObject:device];
        [_deviceIDs removeObject:deviceID];
        os_unfair_lock_unlock(&_lock);
        return NO;
    }
    device.parent = self;
    return YES;
}

- (BOOL)removeDevice:(CMIOExtensionDevice *)device error:(NSError **)error {
    if (![device isKindOfClass:CMIOExtensionDevice.class]) return fail(error, @"Invalid device");
    os_unfair_lock_lock(&_lock);
    BOOL included = [_devices containsObject:device];
    if (included) {
        [_devices removeObject:device];
        [_deviceIDs removeObject:device.deviceID];
    }
    os_unfair_lock_unlock(&_lock);
    if (!included) return fail(error, @"Device not included");
    [device didUnregister];
    return YES;
}

- (BOOL)registerStream:(CMIOExtensionStream *)stream error:(NSError **)error {
    os_unfair_lock_lock(&_lock);
    BOOL known = [_streamIDs containsObject:stream.streamID];
    [_streamIDs addObject:stream.streamID];
    os_unfair_lock_unlock(&_lock);
    return known ? fail(error, @"streamID already included") : YES;
}

- (void)unregisterStream:(CMIOExtensionStream *)stream error:(NSError **)error {
    os_unfair_lock_lock(&_lock);
    BOOL known = [_streamIDs containsObject:stream.streamID];
    [_streamIDs removeObject:stream.streamID];
    os_unfair_lock_unlock(&_lock);
    if (!known) fail(error, @"streamID not register");
}

- (void)notifyPropertiesChanged:(NSDictionary *)states {}
@end
