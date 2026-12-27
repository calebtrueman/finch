/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Patterns, from events, from dictionaries and from AHAP files (the same dictionary as
 * JSON), and back into dictionaries.
 *
 * The reader trusts its input's types: a string or a number does wherever one is asked for
 * its float value, and anything that can't answer raises, which becomes the error. That,
 * and which error is given for what, follow Apple's.
 */
#import "CHInternal.h"
#import <AudioToolbox/ExtendedAudioFile.h>

@implementation CHEmbeddedAudioResourceInfo
- (instancetype)initWithURL:(NSURL *)url options:(NSDictionary *)options
{
	if ((self = [super init])) {
		_url = url;
		_options = options;
	}
	return self;
}
@end

static NSString *const statusKey = @"OSStatus";

static void fail_with(CHHapticErrorCode code, NSString *reason) __attribute__((noreturn));
static void fail_with(CHHapticErrorCode code, NSString *reason)
{
	@throw [NSException exceptionWithName:@"CoreHapticsException" reason:reason userInfo:@{ statusKey : @(code) }];
}

static NSError *error_from(NSException *exception)
{
	if ([exception.name isEqual:NSInvalidArgumentException]) return CHError(CHHapticErrorCodeInvalidPatternDictionary);
	NSNumber *status = exception.userInfo[statusKey];
	return CHError(status ? status.integerValue : CHHapticErrorCodeUnknownError);
}

/* Where an event's sound is: a relative path is looked for beside the AHAP file, in the
 * app, and in the user's document, download and application
 * support folders. nil if it's nowhere. */
static NSURL *find_resource(NSURL *url, NSURL *base)
{
	NSString *path = url.relativePath;
	if ([path characterAtIndex:0] == '/') return url;
	NSMutableArray<NSURL *> *folders = [NSMutableArray new];
	if (base) [folders addObject:base];
	[folders addObject:NSBundle.mainBundle.bundleURL];
	NSSearchPathDirectory directories[] = { NSDocumentDirectory, NSDownloadsDirectory, NSApplicationSupportDirectory };
	for (int i = 0; i < 3; i++)
		[folders addObjectsFromArray:[NSFileManager.defaultManager URLsForDirectory:directories[i] inDomains:NSUserDomainMask]];
	for (NSURL *folder in folders) {
		NSURL *there = [[NSURL alloc] initFileURLWithPath:path isDirectory:NO relativeToURL:folder];
		if ([there checkResourceIsReachableAndReturnError:NULL]) return there;
	}
	return nil;
}

/* The length in seconds of a sound file, or NO if it can't be read. */
static BOOL sound_length(NSURL *url, NSTimeInterval *length)
{
	ExtAudioFileRef file = NULL;
	if (ExtAudioFileOpenURL((__bridge CFURLRef)url, &file) != noErr) return NO;
	AudioStreamBasicDescription format = { 0 };
	SInt64 frames = 0;
	UInt32 size = sizeof format;
	OSStatus status = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &format);
	size = sizeof frames;
	if (status == noErr) status = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &size, &frames);
	ExtAudioFileDispose(file);
	*length = (UInt64)frames / format.mSampleRate;
	return status == noErr;
}

/* MARK: - Reading */

/* How far into a pattern's embedded sounds the reader is. */
struct reader { NSUInteger resources; };

static NSNumber *read_version(NSDictionary *dictionary, NSError **error)
{
	id version = [dictionary objectForKey:CHHapticPatternKeyVersion];
	if (![version isKindOfClass:NSNumber.class]) return @1.0f;
	float value = [version floatValue];
	if (value >= 1 && value <= 1.1f) return version;
	if (error) *error = CHError(CHHapticErrorCodeNotSupported);
	return nil;
}

static NSDictionary *read_configuration(NSDictionary *dictionary, NSError **error)
{
	NSDictionary<NSString *, NSString *> *options = @{ CHHapticPatternKeyLocality : CHHapticEngineOptionKeyLocality,
		CHHapticPatternKeyPriority : CHHapticEngineOptionKeyPriority,
		CHHapticPatternKeyHapticPowerUsage : CHHapticEngineOptionKeyHapticPowerUsage,
		CHHapticPatternKeyAudioPowerUsage : CHHapticEngineOptionKeyAudioPowerUsage,
		CHHapticPatternKeyUsageCategory : CHHapticEngineOptionKeyUsageCategory };
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	@try {
		[[dictionary objectForKey:CHHapticPatternKeyConfiguration] enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
			NSString *option = options[key];
			if (option && value.length) [result setObject:value forKey:option];
		}];
	} @catch (NSException *exception) {
		if (error) *error = error_from(exception);
		return nil;
	}
	return result;
}

static NSArray<CHEmbeddedAudioResourceInfo *> *find_embedded(NSDictionary *dictionary)
{
	__block NSMutableArray *found = nil;
	for (NSDictionary *entry in [dictionary objectForKey:CHHapticPatternKeyPattern]) {
		[entry enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *event, BOOL *stop) {
			if (![key isEqualToString:CHHapticPatternKeyEvent]) return;
			NSString *path = [event objectForKey:CHHapticPatternKeyEventWaveformPath];
			if (!path) return;
			if (!found) found = [NSMutableArray new];
			NSMutableDictionary *options = [NSMutableDictionary dictionary];
			options[CHHapticAudioResourceKeyUseVolumeEnvelope] = [event objectForKey:CHHapticPatternKeyEventWaveformUseVolumeEnvelope];
			options[CHHapticAudioResourceKeyLoopEnabled] = [event objectForKey:CHHapticPatternKeyEventWaveformLoopEnabled];
			[found addObject:[[CHEmbeddedAudioResourceInfo alloc] initWithURL:[NSURL fileURLWithPath:path isDirectory:NO]
			                                                          options:options.count ? options : nil]];
		}];
	}
	return found;
}

static NSArray<CHHapticEventParameter *> *read_event_parameters(NSArray *entries)
{
	NSMutableArray *parameters = [NSMutableArray new];
	for (NSDictionary *entry in entries) {
		NSString *name = [entry objectForKey:CHHapticPatternKeyParameterID];
		id value = [entry objectForKey:CHHapticPatternKeyParameterValue];
		if (!name) fail_with(CHHapticErrorCodeBadParameterEntry, @"no parameter ID");
		if (!value) fail_with(CHHapticErrorCodeBadParameterEntry, @"no parameter value");
		[parameters addObject:[[CHHapticEventParameter alloc] initWithParameterID:name value:[value floatValue]]];
	}
	return parameters;
}

static CHHapticEvent *read_event(struct reader *reader, NSDictionary *entry, NSURL *base)
{
	__block NSString *type = nil;
	__block NSURL *sound = nil;
	__block NSArray *parameters = nil;
	__block NSTimeInterval time = -1, duration = -1;
	[entry enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
		if ([key isEqualToString:CHHapticPatternKeyEventType]) type = value;
		else if ([key isEqualToString:CHHapticPatternKeyTime] || [key isEqualToString:@"EventTime"]) time = [value floatValue];
		else if ([key isEqualToString:CHHapticPatternKeyEventDuration]) duration = [value floatValue];
		else if ([key isEqualToString:CHHapticPatternKeyEventParameters]) parameters = read_event_parameters(value);
		else if ([key isEqualToString:CHHapticPatternKeyEventWaveformPath]) sound = [NSURL fileURLWithPath:value isDirectory:NO];
	}];
	if (!type) fail_with(CHHapticErrorCodeBadEventEntry, @"no event type");
	if (!(time >= 0)) fail_with(CHHapticErrorCodeInvalidEventTime, @"no event time, or a negative one");
	if (duration != -1 && !(duration >= 0)) fail_with(CHHapticErrorCodeInvalidEventDuration, @"negative event duration");
	if (![type isEqualToString:CHHapticEventTypeAudioCustom])
		return [[CHHapticEvent alloc] initWithEventType:type parameters:parameters relativeTime:time duration:duration == -1 ? 0 : duration];
	/* a sound of the pattern's own, which plays for its whole length */
	if (!sound) fail_with(CHHapticErrorCodeBadEventEntry, @"no waveform path");
	NSURL *file = find_resource(sound, base);
	if (!file) fail_with(CHHapticErrorCodeBadEventEntry, @"no such waveform file");
	if (!sound_length(file, &duration)) fail_with(CHHapticErrorCodeInvalidAudioResource, @"unreadable waveform file");
	return [[CHHapticEvent alloc] initWithAudioResourceIndex:reader->resources++ parameters:parameters time:time duration:duration];
}

static CHHapticDynamicParameter *read_parameter(NSDictionary *entry)
{
	__block NSString *name = nil;
	__block NSTimeInterval time = -1;
	__block double level = 0;
	[entry enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
		if ([key isEqualToString:CHHapticPatternKeyParameterID]) name = value;
		else if ([key isEqualToString:CHHapticPatternKeyTime] || [key isEqualToString:@"ParameterTime"]) time = [value floatValue];
		else if ([key isEqualToString:CHHapticPatternKeyParameterValue]) level = [value floatValue];
	}];
	if (!name || time == -1) fail_with(CHHapticErrorCodeBadParameterEntry, @"no parameter ID or time");
	return [[CHHapticDynamicParameter alloc] initWithParameterID:name value:(float)level relativeTime:time];
}

static CHHapticParameterCurve *read_curve(NSDictionary *entry)
{
	__block NSString *name = nil;
	__block NSTimeInterval time = -1;
	__block NSArray *points = nil;
	[entry enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
		if ([key isEqualToString:CHHapticPatternKeyParameterID]) name = value;
		else if ([key isEqualToString:CHHapticPatternKeyTime]) time = [value floatValue];
		else if ([key isEqualToString:CHHapticPatternKeyParameterCurveControlPoints]) {
			NSMutableArray *read = [NSMutableArray new];
			for (NSDictionary *point in value) {
				id at = [point objectForKey:CHHapticPatternKeyTime], level = [point objectForKey:CHHapticPatternKeyParameterValue];
				/* a point without one of them leaves the curve with no points at all */
				if (!at || !level) {
					read = nil;
					break;
				}
				[read addObject:[[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:[at doubleValue] value:[level floatValue]]];
			}
			points = read;
		}
	}];
	if (!name || time == -1) fail_with(CHHapticErrorCodeBadParameterEntry, @"no parameter ID or time");
	return [[CHHapticParameterCurve alloc] initWithParameterID:name controlPoints:points relativeTime:time];
}

/* MARK: - Writing */

static NSDictionary *write_event(CHHapticEvent *event, NSArray<CHEmbeddedAudioResourceInfo *> *sounds)
{
	NSMutableDictionary *entry = [NSMutableDictionary new];
	if ([event.type isEqualToString:CHHapticEventTypeAudioCustom])
		fail_with(CHHapticErrorCodeOperationNotPermitted, @"a registered sound can't be exported");
	if ([event.type isEqualToString:CHHapticEventTypeAudioResourceIndex]) {
		CHEmbeddedAudioResourceInfo *sound = sounds[event.audioResID];
		entry[CHHapticPatternKeyEventType] = CHHapticEventTypeAudioCustom;
		entry[CHHapticPatternKeyEventWaveformPath] = sound.url.path;
	} else {
		entry[CHHapticPatternKeyEventType] = event.type;
	}
	entry[CHHapticPatternKeyTime] = @(event.relativeTime);
	entry[CHHapticPatternKeyEventDuration] = @(event.duration);
	NSMutableArray *parameters = [NSMutableArray new];
	for (CHHapticEventParameter *parameter in event.eventParameters) {
		NSMutableDictionary *written = [NSMutableDictionary new];
		written[CHHapticPatternKeyParameterID] = parameter.parameterID;
		written[CHHapticPatternKeyParameterValue] = @(parameter.value);
		[parameters addObject:written];
	}
	entry[CHHapticPatternKeyEventParameters] = parameters;
	return @{ CHHapticPatternKeyEvent : entry };
}

static NSDictionary *write_parameter(CHHapticDynamicParameter *parameter)
{
	NSMutableDictionary *entry = [NSMutableDictionary new];
	entry[CHHapticPatternKeyParameterID] = parameter.parameterID;
	entry[CHHapticPatternKeyTime] = @(parameter.relativeTime);
	entry[CHHapticPatternKeyParameterValue] = @(parameter.value);
	return @{ CHHapticPatternKeyParameter : entry };
}

static NSDictionary *write_curve(CHHapticParameterCurve *curve)
{
	NSMutableDictionary *entry = [NSMutableDictionary new];
	entry[CHHapticPatternKeyParameterID] = curve.parameterID;
	entry[CHHapticPatternKeyTime] = @(curve.relativeTime);
	NSMutableArray *points = [NSMutableArray new];
	for (CHHapticParameterCurveControlPoint *point in curve.controlPoints)
		[points addObject:@{ CHHapticPatternKeyTime : @(point.relativeTime), CHHapticPatternKeyParameterValue : @(point.value) }];
	entry[CHHapticPatternKeyParameterCurveControlPoints] = points;
	return @{ CHHapticPatternKeyParameterCurve : entry };
}

/* MARK: - The pattern */

@implementation CHHapticPattern {
	NSURL *_ahapBaseURL;
	NSNumber *_version;
	NSString *_patternID;
	NSDictionary *_configurationDictionary;
	NSArray *_embeddedResourceInfo;
	NSArray *_events;
	NSArray *_parameters;
	NSArray *_parameterCurves;
}

- (instancetype)init { return nil; }

- (instancetype)initWithEvents:(NSArray<CHHapticEvent *> *)events parameters:(NSArray<CHHapticDynamicParameter *> *)parameters
                         error:(NSError **)error
{
	@try {
		if ((self = [super init])) {
			_events = [[NSMutableArray alloc] initWithArray:events];
			_parameters = [[NSMutableArray alloc] initWithArray:parameters];
		}
		return self;
	} @catch (NSException *exception) {
		if (error) *error = error_from(exception);
		return nil;
	}
}

- (instancetype)initWithEvents:(NSArray<CHHapticEvent *> *)events parameterCurves:(NSArray<CHHapticParameterCurve *> *)curves
                         error:(NSError **)error
{
	@try {
		if ((self = [super init])) {
			_events = [[NSMutableArray alloc] initWithArray:events];
			_parameterCurves = [[NSMutableArray alloc] initWithArray:curves];
		}
		return self;
	} @catch (NSException *exception) {
		if (error) *error = error_from(exception);
		return nil;
	}
}

- (instancetype)initWithDictionary:(NSDictionary<CHHapticPatternKey, id> *)dictionary error:(NSError **)error
{
	if ((self = [super init]) && ![self readDictionary:dictionary error:error]) return nil;
	return self;
}

- (instancetype)initWithContentsOfURL:(NSURL *)url error:(NSError **)error
{
	if (!(self = [super init])) return nil;
	_ahapBaseURL = url.URLByDeletingLastPathComponent;
	NSError *problem = nil;
	if (!url.isFileURL) {
		problem = CHError(CHHapticErrorCodeFileNotFound);
	} else if (![@[ @"json", @"ahap" ] containsObject:url.path.pathExtension ?: @""]) {
		problem = CHError(CHHapticErrorCodeNotSupported);
	} else {
		NSData *data = [NSData dataWithContentsOfFile:url.path];
		id dictionary = [NSJSONSerialization JSONObjectWithData:data options:0 error:&problem];
		if (dictionary && [self readDictionary:dictionary error:&problem]) return self;
	}
	if (error) *error = problem;
	return nil;
}

- (BOOL)readDictionary:(NSDictionary *)dictionary error:(NSError **)error
{
	_version = read_version(dictionary, error);
	if (!_version) return NO;
	/* (configurations came with version 1.1) */
	if (_version.floatValue > 1) _configurationDictionary = read_configuration(dictionary, error);
	NSError *problem = nil;
	@try {
		_embeddedResourceInfo = find_embedded(dictionary);
		id entries = [dictionary objectForKey:CHHapticPatternKeyPattern];
		__block struct reader reader = { 0 };
		__block NSMutableArray *parameters = nil, *curves = nil;
		NSMutableArray *events = [NSMutableArray new];
		NSURL *base = _ahapBaseURL;
		for (NSDictionary *entry in entries) {
			[entry enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *value, BOOL *stop) {
				if ([key isEqualToString:CHHapticPatternKeyEvent]) {
					[events addObject:read_event(&reader, value, base)];
				} else if ([key isEqualToString:CHHapticPatternKeyParameter]) {
					if (!parameters) parameters = [NSMutableArray new];
					[parameters addObject:read_parameter(value)];
				} else if ([key isEqualToString:CHHapticPatternKeyParameterCurve]) {
					if (!curves) curves = [NSMutableArray new];
					[curves addObject:read_curve(value)];
				}
			}];
		}
		if (events.count || parameters.count || curves.count) {
			_events = events;
			_parameters = parameters;
			_parameterCurves = curves;
		} else {
			problem = CHError(CHHapticErrorCodeInvalidPatternDictionary);
		}
	} @catch (NSException *exception) {
		problem = error_from(exception);
	}
	if (problem && error) *error = problem;
	return problem == nil;
}

- (NSDictionary *)dictionaryWithConfiguration:(NSDictionary *)configuration error:(NSError **)error
{
	@try {
		NSMutableDictionary *result = [NSMutableDictionary new];
		result[CHHapticPatternKeyVersion] = _version;
		if (configuration) result[CHHapticPatternKeyConfiguration] = [configuration copy];
		NSMutableArray *entries = [NSMutableArray new];
		result[CHHapticPatternKeyPattern] = entries;
		for (CHHapticEvent *event in _events) [entries addObject:write_event(event, _embeddedResourceInfo)];
		for (CHHapticDynamicParameter *parameter in _parameters) [entries addObject:write_parameter(parameter)];
		for (CHHapticParameterCurve *curve in _parameterCurves) [entries addObject:write_curve(curve)];
		return result;
	} @catch (NSException *exception) {
		if (error) *error = error_from(exception);
		return nil;
	}
}

- (NSDictionary<CHHapticPatternKey, id> *)exportDictionaryAndReturnError:(NSError **)error
{
	return [self dictionaryWithConfiguration:nil error:error];
}

- (NSDictionary *)exportDictionaryWithConfigurationAndReturnError:(NSError **)error
{
	return [self dictionaryWithConfiguration:_configurationDictionary error:error];
}

- (NSTimeInterval)duration
{
	NSTimeInterval end = 0;
	for (CHHapticEvent *event in _events) end = MAX(end, event.fullDuration + event.relativeTime);
	for (CHHapticDynamicParameter *parameter in _parameters) end = MAX(end, parameter.relativeTime);
	for (CHHapticParameterCurve *curve in _parameterCurves)
		for (CHHapticParameterCurveControlPoint *point in curve.controlPoints) end = MAX(end, curve.relativeTime + point.relativeTime);
	return end;
}

- (NSArray *)events { return [NSArray arrayWithArray:_events]; }
- (NSArray *)parameters { return [NSArray arrayWithArray:_parameters]; }
- (NSArray *)parameterCurves { return [NSArray arrayWithArray:_parameterCurves]; }
- (float)version { return _version.floatValue; }
- (NSString *)patternID { return _patternID; }
- (NSString *)locality { return _configurationDictionary[CHHapticEngineOptionKeyLocality]; }
- (NSString *)priority { return _configurationDictionary[CHHapticEngineOptionKeyPriority]; }
- (NSString *)hapticPowerUsage { return _configurationDictionary[CHHapticEngineOptionKeyHapticPowerUsage]; }
- (NSString *)audioPowerUsage { return _configurationDictionary[CHHapticEngineOptionKeyAudioPowerUsage]; }
- (NSString *)usageCategory { return _configurationDictionary[CHHapticEngineOptionKeyUsageCategory]; }
- (NSDictionary *)configurationDictionary { return _configurationDictionary; }
@end
