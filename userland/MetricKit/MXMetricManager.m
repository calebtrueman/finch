/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The manager. Finch gathers no metrics and writes no crash reports for apps to read, so there is
 * nothing to deliver: a subscriber is remembered and hears nothing, which is also what an app on
 * macOS finds until a day's report exists.
 */
#import <MetricKit/MetricKit.h>

NSErrorDomain const MXErrorDomain = @"MXErrorDomain";
const double MetricKitVersionNumber = 1;
const unsigned char MetricKitVersionString[] = "@(#)PROGRAM:MetricKit  PROJECT:Finch\n";

/* What a signpost is given to say what the process has used so far; nobody reads it on Finch. */
__attribute__((visibility("hidden")))
@interface FinchSignpostSnapshot : NSObject
@end
@implementation FinchSignpostSnapshot
- (NSString *)description { return @""; }
@end
void *_MXSignpostMetricsSnapshot(void)
{
	static FinchSignpostSnapshot *snapshot;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ snapshot = [FinchSignpostSnapshot new]; });
	return (__bridge void *)snapshot;
}

@implementation MXMetricManager {
	NSHashTable<id<MXMetricManagerSubscriber>> *_subscribers;
}

+ (MXMetricManager *)sharedManager
{
	static MXMetricManager *manager;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ manager = [MXMetricManager new]; });
	return manager;
}
- (instancetype)init
{
	if ((self = [super init])) _subscribers = [NSHashTable weakObjectsHashTable];
	return self;
}
- (NSArray<MXMetricPayload *> *)pastPayloads { return @[]; }
- (NSArray<MXDiagnosticPayload *> *)pastDiagnosticPayloads { return @[]; }
- (void)addSubscriber:(id<MXMetricManagerSubscriber>)subscriber { @synchronized (self) { if (subscriber) [_subscribers addObject:subscriber]; } }
- (void)removeSubscriber:(id<MXMetricManagerSubscriber>)subscriber { @synchronized (self) { [_subscribers removeObject:subscriber]; } }
+ (os_log_t)makeLogHandleWithCategory:(NSString *)category { return os_log_create("com.apple.metrickit.log", category.UTF8String); }

/* Tasks that a launch is to wait for. */
enum { longestID = 256, mostTasks = 16 };
/* (the header keeps its names for these, and the domain, from macOS) */
enum { InvalidID, MaxCount, PastDeadline, Duplicated, Unknown, InternalFailure };
static NSMutableSet<NSString *> *tasks;

static BOOL answer(NSInteger code, NSError **error)
{
	static NSString *const texts[] = {
		[InvalidID] = @"The passed-in task ID is a null value or exceeds the max 128 character length.",
		[MaxCount] = @"The number of task exceeded the max.",
		[PastDeadline] = @"The start call was made too late.",
		[Duplicated] = @"A task with the same ID has already been started.",
		[Unknown] = @"The task hasn't been started or has already been finished.",
		[InternalFailure] = @"Internal failures happened inside of MetricKit.",
	};
	if (code < 0) return YES;
	if (error) *error = [NSError errorWithDomain:@"MXErrorDomain" code:code userInfo:@{ NSLocalizedDescriptionKey: texts[code] }];
	return NO;
}

+ (BOOL)extendLaunchMeasurementForTaskID:(MXLaunchTaskID)task error:(NSError **)error
{
	NSString *identifier = (NSString *)task;
	@synchronized (self) {
		if (!identifier || identifier.length > longestID) return answer(InvalidID, error);
		if (tasks.count >= mostTasks) return answer(MaxCount, error);
		if ([tasks containsObject:identifier]) return answer(Duplicated, error);
		if (!tasks) tasks = [NSMutableSet set];
		[tasks addObject:[identifier copy]];
		return YES;
	}
}
/* (the launch itself isn't measured, which macOS says of a program that isn't an app as well) */
+ (BOOL)finishExtendedLaunchMeasurementForTaskID:(MXLaunchTaskID)task error:(NSError **)error
{
	NSString *identifier = (NSString *)task;
	return answer(!identifier || identifier.length > longestID ? InvalidID : InternalFailure, error);
}
@end
