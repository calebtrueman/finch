/* SPDX-License-Identifier: MIT OR Apache-2.0
 * CoreHaptics: what the hardware can do (nothing, on a Mac), the ranges of parameters, and
 * patterns made of events, dictionaries and AHAP files: what's read, what's refused and
 * with which error, how long they last and what's exported. Nothing is played: no engine
 * can be made on a Mac. */
#import <CoreHaptics/CoreHaptics.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <unistd.h>

@interface CHHapticPattern (Private)
@property (readonly) NSArray *events, *parameters, *parameterCurves;
@property (readonly) float version;
@property (readonly) NSDictionary *configurationDictionary;
@property (readonly) NSString *locality, *priority, *hapticPowerUsage, *audioPowerUsage, *usageCategory;
- (NSDictionary *)exportDictionaryWithConfigurationAndReturnError:(NSError **)error;
@end
@interface CHHapticEvent (Private)
@property (readonly) NSTimeInterval fullDuration;
@end

static NSString *folder;

static NSString *say_error(NSError *e)
{
	return e ? [NSString stringWithFormat:@"%@ %ld %@", e.domain, (long)e.code, [e.domain isEqual:@"com.apple.CoreHaptics"] ? e.userInfo : @""] : @"no error";
}

static NSString *json(id object)
{
	if (!object) return @"nil";
	NSData *data = [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:NULL];
	return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] stringByReplacingOccurrencesOfString:folder withString:@"<folder>"];
}

static void show(const char *what, CHHapticPattern *pattern, NSError *error)
{
	printf("%s: ", what);
	if (!pattern) {
		printf("nil, %s\n", say_error(error).UTF8String);
		return;
	}
	printf("%s, version %g, %.9g s%s%s\n", object_getClassName(pattern), pattern.version, pattern.duration, error ? ", " : "", error ? say_error(error).UTF8String : "");
	for (CHHapticEvent *event in pattern.events) {
		printf("  event %s at %.9g for %.9g, in all %.9g:", event.type.UTF8String, event.relativeTime, event.duration, event.fullDuration);
		for (CHHapticEventParameter *p in event.eventParameters) printf(" %s=%.9g", p.parameterID.UTF8String, p.value);
		printf("%s\n", event.eventParameters ? "" : " no parameters");
	}
	for (CHHapticDynamicParameter *p in pattern.parameters) printf("  parameter %s at %.9g = %.9g\n", p.parameterID.UTF8String, p.relativeTime, p.value);
	for (CHHapticParameterCurve *c in pattern.parameterCurves) {
		printf("  curve %s at %.9g:", c.parameterID.UTF8String, c.relativeTime);
		for (CHHapticParameterCurveControlPoint *p in c.controlPoints) printf(" (%.9g, %.9g)", p.relativeTime, p.value);
		printf("%s\n", c.controlPoints ? "" : " no points");
	}
	if (pattern.configurationDictionary)
		printf("  configuration %s: %s, %s, %s, %s, %s\n", json(pattern.configurationDictionary).UTF8String, pattern.locality.UTF8String ?: "-",
			pattern.priority.UTF8String ?: "-", pattern.hapticPowerUsage.UTF8String ?: "-", pattern.audioPowerUsage.UTF8String ?: "-", pattern.usageCategory.UTF8String ?: "-");
	NSError *e = nil;
	NSDictionary *exported = [pattern exportDictionaryAndReturnError:&e];
	printf("  exports %s%s%s\n", json(exported).UTF8String, e ? ", " : "", e ? say_error(e).UTF8String : "");
	e = nil;
	exported = [pattern exportDictionaryWithConfigurationAndReturnError:&e];
	printf("  exports with configuration %s%s%s\n", json(exported).UTF8String, e ? ", " : "", e ? say_error(e).UTF8String : "");
}

static void read_dictionary(const char *what, id dictionary)
{
	NSError *error = nil;
	@try {
		CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithDictionary:dictionary error:&error];
		show(what, pattern, error);
	} @catch (NSException *exception) {
		printf("%s: raises %s\n", what, exception.name.UTF8String);
	}
}

/* Read `text` as a dictionary; `what` is the text. */
static void read_text(const char *text)
{
	NSString *string = [@(text) stringByReplacingOccurrencesOfString:@"'" withString:@"\""];
	id object = [NSJSONSerialization JSONObjectWithData:[string dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:NULL];
	if (!object) printf("(bad test) ");
	read_dictionary(text, object);
}

static void event(const char *entry) { read_text([NSString stringWithFormat:@"{'Pattern':[{'Event':%s}]}", entry].UTF8String); }

static void ranges(void)
{
	id<CHHapticDeviceCapability> device = [CHHapticEngine capabilitiesForHardware];
	printf("device %s: haptics %d audio %d, shared %d\n", object_getClassName(device), device.supportsHaptics, device.supportsAudio,
		device == [CHHapticEngine capabilitiesForHardware]);
	NSArray *types = @[ CHHapticEventTypeHapticTransient, CHHapticEventTypeHapticContinuous, CHHapticEventTypeAudioContinuous, CHHapticEventTypeAudioCustom, @"nonsense" ];
	NSArray *parameters = @[ CHHapticEventParameterIDHapticIntensity, CHHapticEventParameterIDHapticSharpness, CHHapticEventParameterIDAttackTime,
		CHHapticEventParameterIDDecayTime, CHHapticEventParameterIDReleaseTime, CHHapticEventParameterIDSustained, CHHapticEventParameterIDAudioVolume,
		CHHapticEventParameterIDAudioPitch, CHHapticEventParameterIDAudioPan, CHHapticEventParameterIDAudioBrightness, @"HapticFullnessSelect", @"nonsense" ];
	for (NSString *type in types) {
		for (NSString *parameter in parameters) {
			NSError *error = nil;
			id<CHHapticParameterAttributes> a = [device attributesForEventParameter:parameter eventType:type error:&error];
			printf("%s of %s: ", parameter.UTF8String, type.UTF8String);
			if (a) printf("%s %.9g...%.9g, %.9g\n", object_getClassName(a), a.minValue, a.maxValue, a.defaultValue);
			else printf("%s\n", say_error(error).UTF8String);
		}
	}
	for (NSString *parameter in @[ CHHapticDynamicParameterIDHapticIntensityControl, CHHapticDynamicParameterIDHapticSharpnessControl,
		     CHHapticDynamicParameterIDHapticAttackTimeControl, CHHapticDynamicParameterIDHapticDecayTimeControl, CHHapticDynamicParameterIDHapticReleaseTimeControl,
		     CHHapticDynamicParameterIDAudioVolumeControl, CHHapticDynamicParameterIDAudioPanControl, CHHapticDynamicParameterIDAudioBrightnessControl,
		     CHHapticDynamicParameterIDAudioPitchControl, CHHapticDynamicParameterIDAudioAttackTimeControl, CHHapticDynamicParameterIDAudioDecayTimeControl,
		     CHHapticDynamicParameterIDAudioReleaseTimeControl, CHHapticEventParameterIDAttackTime ]) {
		NSError *error = nil;
		id<CHHapticParameterAttributes> a = [device attributesForDynamicParameter:parameter error:&error];
		printf("%s: ", parameter.UTF8String);
		if (a) printf("%.9g...%.9g, %.9g\n", a.minValue, a.maxValue, a.defaultValue);
		else printf("%s\n", say_error(error).UTF8String);
	}
	[device attributesForDynamicParameter:@"nonsense" error:NULL];
}

static void engine(void)
{
	NSError *error = nil;
	CHHapticEngine *made = [[CHHapticEngine alloc] initAndReturnError:&error];
	printf("engine: %s, %s\n", made ? "made" : "nil", say_error(error).UTF8String);
	error = nil;
	made = [[CHHapticEngine alloc] initWithAudioSession:nil error:&error];
	printf("engine with a session: %s, %s\n", made ? "made" : "nil", say_error(error).UTF8String);
	printf("without asking why: %s\n", [[CHHapticEngine alloc] initAndReturnError:NULL] ? "made" : "nil");
}

static CHHapticEvent *timed(NSString *type, NSTimeInterval duration, NSArray *parameters)
{
	NSMutableArray *list = [NSMutableArray new];
	for (NSUInteger i = 0; i + 1 < parameters.count; i += 2)
		[list addObject:[[CHHapticEventParameter alloc] initWithParameterID:parameters[i] value:[parameters[i + 1] floatValue]]];
	return [[CHHapticEvent alloc] initWithEventType:type parameters:list relativeTime:0.25 duration:duration];
}

static void objects(void)
{
	for (Class c in @[ CHHapticEvent.class, CHHapticEventParameter.class, CHHapticDynamicParameter.class, CHHapticParameterCurve.class,
		     CHHapticParameterCurveControlPoint.class, CHHapticPattern.class, CHHapticEngine.class ])
		printf("plain %s: %s\n", class_getName(c), [[c alloc] init] ? "made" : "nil");

	/* nothing is checked or limited */
	CHHapticEventParameter *p = [[CHHapticEventParameter alloc] initWithParameterID:@"nonsense" value:7];
	p.value = -3.5f;
	printf("parameter %s %g\n", p.parameterID.UTF8String, p.value);
	CHHapticDynamicParameter *d = [[CHHapticDynamicParameter alloc] initWithParameterID:CHHapticDynamicParameterIDAudioPanControl value:9 relativeTime:-2];
	printf("dynamic %s %g at %g\n", d.parameterID.UTF8String, d.value, d.relativeTime);
	d.value = 2;
	d.relativeTime = 4;
	printf("dynamic %s %g at %g\n", d.parameterID.UTF8String, d.value, d.relativeTime);
	CHHapticParameterCurveControlPoint *point = [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:3 value:0.1f];
	point.relativeTime = 0.5;
	point.value = 0.75;
	CHHapticParameterCurve *curve = [[CHHapticParameterCurve alloc] initWithParameterID:CHHapticDynamicParameterIDHapticIntensityControl
	                                                                      controlPoints:@[ point, [[CHHapticParameterCurveControlPoint alloc] initWithRelativeTime:3 value:0.1f] ]
	                                                                       relativeTime:1];
	printf("curve %s at %g, %lu points, first %g %g\n", curve.parameterID.UTF8String, curve.relativeTime, (unsigned long)curve.controlPoints.count,
		curve.controlPoints[0].relativeTime, curve.controlPoints[0].value);
	CHHapticEvent *plain = [[CHHapticEvent alloc] initWithEventType:CHHapticEventTypeHapticContinuous parameters:@[ p ] relativeTime:1];
	CHHapticEvent *sound = [[CHHapticEvent alloc] initWithAudioResourceID:3 parameters:@[] relativeTime:2];
	CHHapticEvent *longer = [[CHHapticEvent alloc] initWithAudioResourceID:4 parameters:@[ p ] relativeTime:2 duration:5];
	for (CHHapticEvent *e in @[ plain, sound, longer ]) {
		printf("event %s at %g for %g, %lu parameters\n", e.type.UTF8String, e.relativeTime, e.duration, (unsigned long)e.eventParameters.count);
		e.relativeTime = -1;
		e.duration = 0.5;
		printf("  at %g for %g\n", e.relativeTime, e.duration);
		e.relativeTime = 2;
	}

	NSError *error = nil;
	show("events and parameters", [[CHHapticPattern alloc] initWithEvents:@[ plain ] parameters:@[ d ] error:&error], error);
	show("events and curves", [[CHHapticPattern alloc] initWithEvents:@[ plain ] parameterCurves:@[ curve ] error:&error], error);
	show("registered sounds", [[CHHapticPattern alloc] initWithEvents:@[ sound, longer ] parameters:@[] error:&error], error);
	show("nothing", [[CHHapticPattern alloc] initWithEvents:@[] parameters:@[] error:&error], error);

	/* how long the end of an event takes */
	NSString *const release = CHHapticEventParameterIDReleaseTime, *const sustained = CHHapticEventParameterIDSustained;
	NSArray *sets = @[ @[], @[ release, @0 ], @[ release, @0.125 ], @[ release, @0.3 ], @[ release, @1 ], @[ release, @1, sustained, @0 ], @[ sustained, @0, release, @1 ],
		@[ sustained, @1, release, @0.5 ], @[ sustained, @1 ], @[ release, @0.2, release, @0.7 ], @[ CHHapticEventParameterIDAttackTime, @1, CHHapticEventParameterIDDecayTime, @1 ] ];
	for (NSString *type in @[ CHHapticEventTypeHapticTransient, CHHapticEventTypeHapticContinuous, CHHapticEventTypeAudioContinuous, CHHapticEventTypeAudioCustom,
		     @"AudioResourceIndex", @"nonsense", [NSString stringWithFormat:@"Haptic%s", "Transient"] ]) {
		for (NSArray *set in sets) {
			CHHapticEvent *e = timed(type, 1.5, set);
			CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithEvents:@[ e ] parameters:@[] error:NULL];
			printf("%s with %s: %.12g, pattern %.12g\n", type.UTF8String, json(set).UTF8String, e.fullDuration, pattern.duration);
		}
	}
}

static void dictionaries(void)
{
	read_dictionary("nil", nil);
	read_dictionary("typed", @{ CHHapticPatternKeyVersion : @1.0, CHHapticPatternKeyPattern : @[ @{ CHHapticPatternKeyEvent : @{
		CHHapticPatternKeyEventType : CHHapticEventTypeHapticContinuous, CHHapticPatternKeyTime : @0.1, CHHapticPatternKeyEventDuration : @2,
		CHHapticPatternKeyEventParameters : @[ @{ CHHapticPatternKeyParameterID : CHHapticEventParameterIDHapticIntensity, CHHapticPatternKeyParameterValue : @0.8 } ] } } ] });
	const char *texts[] = {
		"{}", "{'Pattern':[]}", "{'Pattern':[{}]}", "{'Pattern':{}}", "{'Pattern':3}", "{'Pattern':'text'}", "{'Pattern':[3]}", "{'Pattern':['text']}", "[]", "{'Pattern':null}",
		"{'Pattern':[{'Nonsense':{}}]}", "{'Pattern':[{'Event':{}}]}", "{'Pattern':[{'Event':3}]}", "{'Pattern':[{'Event':[]}]}", "{'Pattern':[{'Event':null}]}",
		/* versions */
		"{'Version':1,'Pattern':[{'Parameter':{'ParameterID':'a','Time':1,'ParameterValue':1}}]}",
		"{'Version':1.1,'Pattern':[{'Parameter':{'ParameterID':'a','Time':1,'ParameterValue':1}}]}",
		"{'Version':1.10001,'Pattern':[{'Parameter':{'ParameterID':'a','Time':1,'ParameterValue':1}}]}",
		"{'Version':1.2,'Pattern':[{'Parameter':{'ParameterID':'a','Time':1,'ParameterValue':1}}]}",
		"{'Version':2,'Pattern':[]}", "{'Version':0.5,'Pattern':[]}", "{'Version':-1}", "{'Version':'2.0','Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}",
		"{'Version':true,'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}", "{'Version':null,'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}",
		/* configurations */
		"{'Configuration':{'Locality':'Default'},'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}", "{'Version':1.1,'Configuration':{'Locality':'Default','Priority':'HighPriority','HapticPowerUsage':'LowPower','AudioPowerUsage':'x','UsageCategory':'UIFeedback','Other':'y'},'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}",
		"{'Version':1.1,'Configuration':{'Locality':''},'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}", "{'Version':1.1,'Configuration':{'Locality':3},'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}",
		"{'Version':1.1,'Configuration':3,'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}", "{'Version':1.1,'Configuration':3,'Pattern':[]}", "{'Version':1.1,'Configuration':[],'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}",
		"{'Version':1.1,'Configuration':{'Other':3},'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}}]}",
		/* parameters */
		"{'Pattern':[{'Parameter':{'ParameterID':'a'}}]}", "{'Pattern':[{'Parameter':{'Time':1}}]}", "{'Pattern':[{'Parameter':{'ParameterID':'a','Time':-1}}]}",
		"{'Pattern':[{'Parameter':{'ParameterID':'a','Time':-2}}]}", "{'Pattern':[{'Parameter':{'ParameterID':'a','ParameterTime':2.5,'ParameterValue':'0.5'}}]}",
		"{'Pattern':[{'Parameter':{'ParameterID':3,'Time':0.1,'ParameterValue':0.1}}]}", "{'Pattern':[{'Parameter':{'ParameterID':'a','Time':[]}}]}", "{'Pattern':[{'Parameter':3}]}",
		"{'Pattern':[{'Parameter':{'ParameterID':'a','Time':1}},{'Parameter':{'ParameterID':'b','Time':0.5,'ParameterValue':-1}}]}",
		/* curves */
		"{'Pattern':[{'ParameterCurve':{'ParameterID':'a','Time':1,'ParameterCurveControlPoints':[{'Time':0.1,'ParameterValue':0.2},{'Time':1.5,'ParameterValue':1}]}}]}",
		"{'Pattern':[{'ParameterCurve':{'ParameterID':'a','Time':1}}]}", "{'Pattern':[{'ParameterCurve':{'ParameterID':'a'}}]}", "{'Pattern':[{'ParameterCurve':{'Time':1}}]}",
		"{'Pattern':[{'ParameterCurve':{'ParameterID':'a','Time':1,'ParameterCurveControlPoints':[]}}]}", "{'Pattern':[{'ParameterCurve':{'ParameterID':'a','ParameterTime':1}}]}",
		"{'Pattern':[{'ParameterCurve':{'ParameterID':'a','Time':1,'ParameterCurveControlPoints':[{'Time':0.1,'ParameterValue':1},{'Time':0.1}]}}]}",
		"{'Pattern':[{'ParameterCurve':{'ParameterID':'a','Time':1,'ParameterCurveControlPoints':[{'ParameterValue':1}]}}]}",
		"{'Pattern':[{'ParameterCurve':{'ParameterID':'a','Time':1,'ParameterCurveControlPoints':3}}]}",
		"{'Pattern':[{'Event':{'EventType':'HapticTransient','Time':0},'Parameter':{'ParameterID':'a','Time':3,'ParameterValue':1}}]}",
	};
	for (size_t i = 0; i < sizeof texts / sizeof *texts; i++) read_text(texts[i]);
	const char *events[] = {
		"{'EventType':'HapticTransient','Time':0}", "{'EventType':'HapticTransient'}", "{'Time':0}", "{'EventType':'HapticTransient','Time':-0.5}", "{'EventType':'HapticTransient','Time':'0.5'}",
		"{'EventType':'HapticTransient','EventTime':0.5}", "{'EventType':'HapticTransient','ParameterTime':0.5}", "{'EventType':'nonsense','Time':1}", "{'EventType':3,'Time':1}",
		"{'EventType':'HapticContinuous','Time':1,'EventDuration':0.1}", "{'EventType':'HapticContinuous','Time':1,'EventDuration':-1}", "{'EventType':'HapticContinuous','Time':1,'EventDuration':-2}",
		"{'EventType':'HapticContinuous','Time':1,'EventDuration':-0.5}", "{'EventType':'HapticContinuous','Time':[]}", "{'EventType':'HapticContinuous','Time':1,'EventDuration':1,'Other':3}",
		"{'EventType':'HapticContinuous','Time':1,'EventDuration':1,'EventParameters':[]}", "{'EventType':'HapticContinuous','Time':1,'EventDuration':1,'EventParameters':[{'ParameterID':'ReleaseTime','ParameterValue':0.4}]}",
		"{'EventType':'AudioContinuous','Time':1,'EventDuration':1,'EventParameters':[{'ParameterID':'ReleaseTime','ParameterValue':0.4},{'ParameterID':'nonsense','ParameterValue':12}]}",
		"{'EventType':'HapticContinuous','Time':1,'EventParameters':[{'ParameterID':'ReleaseTime'}]}", "{'EventType':'HapticContinuous','Time':1,'EventParameters':[{'ParameterValue':1}]}",
		"{'EventType':'HapticContinuous','Time':1,'EventParameters':[3]}", "{'EventType':'HapticContinuous','Time':1,'EventParameters':3}", "{'EventType':'HapticContinuous','Time':1,'EventParameters':{}}",
		"{'EventType':'HapticContinuous','Time':1,'EventParameters':[{'ParameterID':'a','ParameterValue':null}]}",
		"{'EventType':'AudioCustom','Time':1}", "{'EventType':'AudioCustom','Time':1,'EventWaveformPath':'finch-no-such-sound.wav'}", "{'EventType':'AudioCustom','Time':1,'EventWaveformPath':'/no/such/sound.wav'}",
		"{'EventType':'AudioCustom','Time':1,'EventWaveformPath':''}", "{'EventType':'AudioCustom','Time':1,'EventWaveformPath':3}", "{'EventType':'AudioCustom','EventWaveformPath':'finch-no-such-sound.wav'}",
		"{'EventType':'HapticTransient','Time':1,'EventWaveformPath':'finch-no-such-sound.wav'}",
	};
	for (size_t i = 0; i < sizeof events / sizeof *events; i++) event(events[i]);
}

static NSURL *put(NSString *name, NSData *data)
{
	NSString *path = [folder stringByAppendingPathComponent:name];
	[data writeToFile:path atomically:NO];
	return [NSURL fileURLWithPath:path];
}

static void load(NSString *name, const char *text)
{
	NSURL *url = put(name, [[@(text) stringByReplacingOccurrencesOfString:@"'" withString:@"\""] dataUsingEncoding:NSUTF8StringEncoding]);
	NSError *error = nil;
	@try {
		CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithContentsOfURL:url error:&error];
		show([NSString stringWithFormat:@"%@: %s", name, text].UTF8String, pattern, error);
	} @catch (NSException *exception) {
		printf("%s: raises %s\n", name.UTF8String, exception.name.UTF8String);
	}
}

/* half a second of silence at 8 kHz, 8 bits, less 100 frames */
static NSData *silence(void)
{
	uint32_t frames = 3900, size = 36 + frames, format = 16, rate = 8000;
	uint16_t code = 1, channels = 1, align = 1, bits = 8;
	NSMutableData *d = [NSMutableData dataWithBytes:"RIFF" length:4];
	[d appendBytes:&size length:4];
	[d appendBytes:"WAVEfmt " length:8];
	[d appendBytes:&format length:4];
	[d appendBytes:&code length:2];
	[d appendBytes:&channels length:2];
	[d appendBytes:&rate length:4];
	[d appendBytes:&rate length:4];
	[d appendBytes:&align length:2];
	[d appendBytes:&bits length:2];
	[d appendBytes:"data" length:4];
	[d appendBytes:&frames length:4];
	NSMutableData *samples = [NSMutableData dataWithLength:frames];
	memset(samples.mutableBytes, 0x80, frames);
	[d appendData:samples];
	return d;
}

static void files(void)
{
	put(@"silence.wav", silence());
	put(@"broken.wav", [@"not a sound" dataUsingEncoding:NSUTF8StringEncoding]);
	const char *plain = "{'Version':1.0,'Pattern':[{'Event':{'Time':0.5,'EventType':'HapticTransient','EventParameters':[{'ParameterID':'HapticIntensity','ParameterValue':0.8}]}}]}";
	load(@"plain.ahap", plain);
	load(@"plain.json", plain);
	load(@"plain.txt", plain);
	load(@"plain", plain);
	load(@"plain.AHAP", plain);
	load(@"empty.ahap", "");
	load(@"broken.ahap", "{'Pattern':[");
	load(@"array.ahap", "[1]");
	load(@"version.ahap", "{'Version':3,'Pattern':[]}");
	load(@"sound.ahap", "{'Pattern':[{'Event':{'Time':0.5,'EventType':'AudioCustom','EventWaveformPath':'silence.wav','EventParameters':[{'ParameterID':'AudioVolume','ParameterValue':0.5}]}}]}");
	load(@"sound2.ahap", "{'Pattern':[{'Event':{'Time':0.5,'EventType':'AudioCustom','EventWaveformPath':'silence.wav','EventDuration':9,'EventWaveformUseVolumeEnvelope':false,'EventWaveformLoopEnabled':true}},"
	                     "{'Event':{'Time':1.5,'EventType':'AudioCustom','EventWaveformPath':'./silence.wav','EventWaveformUseVolumeEnvelope':true,'EventWaveformLoopEnabled':false}}]}");
	load(@"sound3.ahap", "{'Pattern':[{'Event':{'Time':0.5,'EventType':'AudioCustom','EventWaveformPath':'broken.wav'}}]}");
	load(@"sound4.ahap", "{'Pattern':[{'Event':{'Time':0.5,'EventType':'AudioCustom','EventWaveformPath':'missing.wav'}}]}");
	load(@"sound5.ahap", "{'Pattern':[{'Event':{'Time':0.5,'EventType':'HapticTransient','EventWaveformPath':'silence.wav'}},{'Event':{'Time':0.5,'EventType':'AudioCustom','EventWaveformPath':'silence.wav'}}]}");
	for (NSString *place in @[ @"Documents", @"Downloads", @"Library/Application Support", @"Library/Caches", @"Music" ]) {
		[NSFileManager.defaultManager createDirectoryAtPath:[folder stringByAppendingPathComponent:place] withIntermediateDirectories:YES attributes:nil error:NULL];
		put([place stringByAppendingPathComponent:@"in-a-folder.wav"], silence());
		load([place stringByAppendingString:@" sound.ahap"].lastPathComponent, "{'Pattern':[{'Event':{'Time':0.5,'EventType':'AudioCustom','EventWaveformPath':'in-a-folder.wav'}}]}");
		[NSFileManager.defaultManager removeItemAtPath:[folder stringByAppendingPathComponent:[place stringByAppendingPathComponent:@"in-a-folder.wav"]] error:NULL];
	}
	NSString *absolute = [NSString stringWithFormat:@"{'Pattern':[{'Event':{'Time':0,'EventType':'AudioCustom','EventWaveformPath':'%@/silence.wav'}}]}", folder];
	NSURL *url = put(@"absolute.ahap", [[absolute stringByReplacingOccurrencesOfString:@"'" withString:@"\""] dataUsingEncoding:NSUTF8StringEncoding]);
	NSError *error = nil;
	show("absolute.ahap", [[CHHapticPattern alloc] initWithContentsOfURL:url error:&error], error);

	for (NSURL *other in @[ [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:@"none.ahap"]], [NSURL URLWithString:@"https://example.invalid/a.ahap"], [NSURL fileURLWithPath:folder] ]) {
		error = nil;
		@try {
			CHHapticPattern *pattern = [[CHHapticPattern alloc] initWithContentsOfURL:other error:&error];
			show("elsewhere", pattern, error);
		} @catch (NSException *exception) {
			printf("elsewhere: raises %s\n", exception.name.UTF8String);
		}
	}
}

int main(void)
{
	@autoreleasepool {
		Dl_info info;
		dladdr((__bridge void *)CHHapticPattern.class, &info);
		printf("%s\n", info.dli_fname);
		setvbuf(stdout, NULL, _IONBF, 0);
		char name[] = "/private/tmp/finch-haptics.XXXXXX";
		mkdtemp(name);
		/* sounds are looked for in the user's folders: have ours, not theirs */
		setenv("CFFIXED_USER_HOME", name, 1);
		setenv("HOME", name, 1);
		chdir(name);
		folder = @(name);
		ranges();
		engine();
		objects();
		dictionaries();
		files();
		[NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
	}
	return 0;
}
