/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Events, their parameters, and parameters and curves that change over a pattern: plain
 * values. Nothing is checked or limited here, as in Apple's. */
#import "CHInternal.h"
#include <math.h>

NSString *const CHHapticEventTypeAudioResourceIndex __attribute__((visibility("hidden"))) = @"AudioResourceIndex";

@implementation CHHapticEventParameter {
	float _value;
	NSString *_param;
}
@synthesize parameterID = _param, value = _value;

- (instancetype)init { return nil; }

- (instancetype)initWithParameterID:(CHHapticEventParameterID)parameterID value:(float)value
{
	if ((self = [super init])) {
		_param = parameterID;
		_value = value;
	}
	return self;
}
@end

@implementation CHHapticDynamicParameter {
	NSString *_param;
	float _value;
	NSTimeInterval _time;
}
@synthesize parameterID = _param, value = _value, relativeTime = _time;

- (instancetype)init { return nil; }

- (instancetype)initWithParameterID:(CHHapticDynamicParameterID)parameterID value:(float)value relativeTime:(NSTimeInterval)time
{
	if ((self = [super init])) {
		_param = parameterID;
		_value = value;
		_time = time;
	}
	return self;
}
@end

@implementation CHHapticParameterCurveControlPoint {
	float _value;
	NSTimeInterval _time;
}
@synthesize value = _value, relativeTime = _time;

- (instancetype)init { return nil; }

- (instancetype)initWithRelativeTime:(NSTimeInterval)time value:(float)value
{
	if ((self = [super init])) {
		_time = time;
		_value = value;
	}
	return self;
}
@end

@implementation CHHapticParameterCurve {
	NSString *_param;
	NSTimeInterval _time;
	NSArray *_controlPoints;
}
@synthesize parameterID = _param, relativeTime = _time;

- (instancetype)init { return nil; }

- (instancetype)initWithParameterID:(CHHapticDynamicParameterID)parameterID
                      controlPoints:(NSArray<CHHapticParameterCurveControlPoint *> *)controlPoints
                       relativeTime:(NSTimeInterval)relativeTime
{
	if ((self = [super init])) {
		_param = parameterID;
		_controlPoints = [controlPoints copy];
		_time = relativeTime;
	}
	return self;
}

- (NSArray<CHHapticParameterCurveControlPoint *> *)controlPoints { return _controlPoints; }
@end

@implementation CHHapticEvent {
	NSString *_type;
	NSUInteger _audioResID;
	NSArray *_eventParams;
	NSTimeInterval _time;
	NSTimeInterval _duration;
}
@synthesize type = _type, eventParameters = _eventParams, relativeTime = _time, duration = _duration;

- (instancetype)init { return nil; }

- (instancetype)initWithType:(NSString *)type resource:(NSUInteger)resource parameters:(NSArray *)parameters
                        time:(NSTimeInterval)time duration:(NSTimeInterval)duration __attribute__((objc_method_family(init)))
{
	if ((self = [super init])) {
		_type = type;
		_audioResID = resource;
		_eventParams = [parameters copy];
		_time = time;
		_duration = duration;
	}
	return self;
}

- (instancetype)initWithEventType:(CHHapticEventType)type parameters:(NSArray<CHHapticEventParameter *> *)parameters
                     relativeTime:(NSTimeInterval)time
{
	return [self initWithEventType:type parameters:parameters relativeTime:time duration:0];
}

- (instancetype)initWithEventType:(CHHapticEventType)type parameters:(NSArray<CHHapticEventParameter *> *)parameters
                     relativeTime:(NSTimeInterval)time duration:(NSTimeInterval)duration
{
	return [self initWithType:type resource:NSUIntegerMax parameters:parameters time:time duration:duration];
}

- (instancetype)initWithAudioResourceID:(CHHapticAudioResourceID)resource parameters:(NSArray<CHHapticEventParameter *> *)parameters
                           relativeTime:(NSTimeInterval)time
{
	return [self initWithType:CHHapticEventTypeAudioCustom resource:resource parameters:parameters time:time duration:0];
}

- (instancetype)initWithAudioResourceID:(CHHapticAudioResourceID)resource parameters:(NSArray<CHHapticEventParameter *> *)parameters
                           relativeTime:(NSTimeInterval)time duration:(NSTimeInterval)duration
{
	return [self initWithType:CHHapticEventTypeAudioCustom resource:resource parameters:parameters time:time duration:duration];
}

- (instancetype)initWithAudioResourceIndex:(NSUInteger)index parameters:(NSArray<CHHapticEventParameter *> *)parameters
                                      time:(NSTimeInterval)time duration:(NSTimeInterval)duration
{
	return [self initWithType:CHHapticEventTypeAudioResourceIndex resource:index parameters:parameters time:time duration:duration];
}

- (NSUInteger)audioResID { return _audioResID; }

- (NSTimeInterval)fullDuration
{
	/* (compared as pointers: a transient event's type that isn't the constant itself fades) */
	if (_type == CHHapticEventTypeHapticTransient) return _duration;
	NSArray *fading = @[ CHHapticEventTypeHapticContinuous, CHHapticEventTypeAudioContinuous, CHHapticEventTypeAudioResourceIndex, CHHapticEventTypeAudioCustom ];
	float release = 0;
	BOOL sustained = YES;
	for (CHHapticEventParameter *parameter in _eventParams) {
		if ([parameter.parameterID isEqualToString:CHHapticEventParameterIDReleaseTime]) {
			/* 0...1 stands for eight doublings of 20 ms, less 40 ms; Apple's takes the
			 * 40 ms from an event of any other type too */
			if ([fading containsObject:_type]) release = (float)(exp2(parameter.value * 8.0) * 0.02);
			release = (float)(release - 0.04);
		} else if ([parameter.parameterID isEqualToString:CHHapticEventParameterIDSustained]) {
			sustained = parameter.value != 0;
		}
	}
	return _duration + (sustained ? release : 0);
}
@end
