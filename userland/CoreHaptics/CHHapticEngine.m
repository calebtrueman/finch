/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the hardware can play, and the engine that plays it. No Mac has haptics or haptic
 * sounds for this framework, so an engine can't be made: its initialisers fail as Apple's do
 * there. The engine's other methods and the pattern players, which need an engine, aren't
 * implemented.
 */
#import "CHInternal.h"

@interface CHHapticParameterAttributesImpl : NSObject <CHHapticParameterAttributes>
- (instancetype)initWithMinValue:(float)min maxValue:(float)max defaultValue:(float)value;
@end

@implementation CHHapticParameterAttributesImpl
@synthesize minValue = _minValue, maxValue = _maxValue, defaultValue = _defaultValue;

- (instancetype)init { return nil; }

- (instancetype)initWithMinValue:(float)min maxValue:(float)max defaultValue:(float)value
{
	if ((self = [super init])) {
		_minValue = min;
		_maxValue = max;
		_defaultValue = value;
	}
	return self;
}
@end

@interface CHDefaultHapticDeviceCapability : NSObject <CHHapticDeviceCapability>
@end

@implementation CHDefaultHapticDeviceCapability
@synthesize supportsHaptics = _supportsHaptics, supportsAudio = _supportsAudio;

- (id<CHHapticParameterAttributes>)attributesForEventParameter:(CHHapticEventParameterID)parameter eventType:(CHHapticEventType)type
                                                         error:(NSError **)error
{
	static NSDictionary<NSString *, NSArray<NSNumber *> *> *ranges; /* the least, the most, the default */
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		ranges = @{
			CHHapticEventParameterIDHapticIntensity : @[ @0, @1, @0.6 ],
			CHHapticEventParameterIDHapticSharpness : @[ @0, @1, @0.422601 ],
			CHHapticEventParameterIDAttackTime : @[ @0, @1, @0 ],
			CHHapticEventParameterIDDecayTime : @[ @0, @1, @0 ],
			CHHapticEventParameterIDReleaseTime : @[ @0, @1, @0 ],
			CHHapticEventParameterIDSustained : @[ @0, @1, @0 ],
			CHHapticEventParameterIDAudioVolume : @[ @0, @1, @1 ],
			CHHapticEventParameterIDAudioPitch : @[ @-1, @1, @0 ],
			CHHapticEventParameterIDAudioPan : @[ @-1, @1, @0 ],
			CHHapticEventParameterIDAudioBrightness : @[ @0, @1, @1 ],
		};
	});
	NSArray<NSNumber *> *range = parameter ? ranges[parameter] : nil;
	if (!range) {
		if (error) *error = CHError(CHHapticErrorCodeInvalidParameterType);
		return nil;
	}
	float value = range[2].floatValue;
	if ([type isEqualToString:CHHapticEventTypeHapticTransient]) {
		if ([parameter isEqualToString:CHHapticEventParameterIDHapticIntensity]) value = 0.75;
		if ([parameter isEqualToString:CHHapticEventParameterIDHapticSharpness]) value = 0.5;
	}
	return [[CHHapticParameterAttributesImpl alloc] initWithMinValue:range[0].floatValue maxValue:range[1].floatValue defaultValue:value];
}

- (id<CHHapticParameterAttributes>)attributesForDynamicParameter:(CHHapticDynamicParameterID)parameter error:(NSError **)error
{
	static NSArray<NSString *> *scales, *offsets;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		scales = @[ CHHapticDynamicParameterIDHapticIntensityControl, CHHapticDynamicParameterIDAudioVolumeControl ];
		offsets = @[ CHHapticDynamicParameterIDHapticSharpnessControl, CHHapticDynamicParameterIDHapticAttackTimeControl,
			CHHapticDynamicParameterIDHapticDecayTimeControl, CHHapticDynamicParameterIDHapticReleaseTimeControl,
			CHHapticDynamicParameterIDAudioPanControl, CHHapticDynamicParameterIDAudioBrightnessControl,
			CHHapticDynamicParameterIDAudioPitchControl, CHHapticDynamicParameterIDAudioAttackTimeControl,
			CHHapticDynamicParameterIDAudioDecayTimeControl, CHHapticDynamicParameterIDAudioReleaseTimeControl ];
	});
	if (parameter && [scales containsObject:parameter])
		return [[CHHapticParameterAttributesImpl alloc] initWithMinValue:0 maxValue:1 defaultValue:1];
	if (parameter && [offsets containsObject:parameter])
		return [[CHHapticParameterAttributesImpl alloc] initWithMinValue:-1 maxValue:1 defaultValue:0];
	if (error) *error = CHError(CHHapticErrorCodeInvalidParameterType);
	return nil;
}
@end

/* (the methods that need a running engine are left out, see above) */
#pragma clang diagnostic ignored "-Wincomplete-implementation"
#pragma clang diagnostic ignored "-Wobjc-designated-initializers"
#pragma clang diagnostic ignored "-Wobjc-property-implementation"
@implementation CHHapticEngine
@dynamic currentTime, stoppedHandler, resetHandler, playsHapticsOnly, playsAudioOnly, isMutedForAudio, isMutedForHaptics,
	autoShutdownEnabled, intendedSpatialExperience;

+ (id<CHHapticDeviceCapability>)capabilitiesForHardware
{
	static CHDefaultHapticDeviceCapability *shared;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ shared = [CHDefaultHapticDeviceCapability new]; });
	return shared;
}

- (instancetype)init { return nil; }

- (instancetype)initAndReturnError:(NSError **)error
{
	if (error) *error = CHError(CHHapticErrorCodeNotSupported);
	return nil;
}

- (instancetype)initWithAudioSession:(__unused AVAudioSession *)session error:(NSError **)error
{
	if (error) *error = CHError(CHHapticErrorCodeNotSupported);
	return nil;
}
@end
