/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * MetricKit's payloads and manager: the same output on macOS and on Finch. An app can't make a
 * payload itself, so each is read from an archive written here, by stand-ins that write the keys
 * macOS uses. The process first gives up nearly every service: macOS's manager would otherwise
 * announce it to the metrics daemon.
 */
#import <Foundation/Foundation.h>
#import <MetricKit/MetricKit.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <sandbox.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#pragma clang diagnostic ignored "-Wunguarded-availability"

/* Keys that start with b!, q! or f! are written as a flag, a whole number or a fraction. */
@interface Record : NSObject <NSSecureCoding>
@property NSDictionary<NSString *, id> *values;
@end
@implementation Record
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder { return nil; }
- (void)encodeWithCoder:(NSCoder *)coder
{
	for (NSString *key in [self.values.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
		id value = self.values[key];
		if (key.length < 2 || [key characterAtIndex:1] != '!') { [coder encodeObject:value forKey:key]; continue; }
		NSString *name = [key substringFromIndex:2];
		switch ([key characterAtIndex:0]) {
		case 'b': [coder encodeBool:[value boolValue] forKey:name]; break;
		case 'q': [coder encodeInteger:[value integerValue] forKey:name]; break;
		default: [coder encodeDouble:[value doubleValue] forKey:name];
		}
	}
}
@end

static NSMutableSet<NSString *> *made;
static id record(NSString *class, NSDictionary *values)
{
	NSString *name = [@"StandIn" stringByAppendingString:class];
	if (!objc_getClass(name.UTF8String)) objc_registerClassPair(objc_allocateClassPair(Record.class, name.UTF8String, 0));
	[made addObject:class];
	Record *record = [objc_getClass(name.UTF8String) new];
	record.values = values;
	return record;
}
static NSData *archived(id object)
{
	NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
	for (NSString *class in made) [archiver setClassName:class forClass:objc_getClass([@"StandIn" stringByAppendingString:class].UTF8String)];
	[archiver encodeObject:object forKey:NSKeyedArchiveRootObjectKey];
	[archiver finishEncoding];
	return archiver.encodedData;
}
static id real(NSString *class, NSDictionary *values)
{
	NSError *error = nil;
	id object = [NSKeyedUnarchiver unarchivedObjectOfClass:objc_getClass(class.UTF8String) fromData:archived(record(class, values)) error:&error];
	if (!object) printf("%s: %s %ld %s\n", class.UTF8String, error.domain.UTF8String, (long)error.code, error.localizedDescription.UTF8String);
	return object;
}

static NSMeasurement *measure(double value, id unit) { return [[NSMeasurement alloc] initWithDoubleValue:value unit:[unit isKindOfClass:NSString.class] ? [[NSUnit alloc] initWithSymbol:unit] : unit]; }
#define SEC(x) measure(x, NSUnitDuration.seconds)
#define MS(x) measure(x, NSUnitDuration.milliseconds)
#define KB(x) measure(x, NSUnitInformationStorage.kilobytes)

/* Sorted, so that the order of a dictionary doesn't show. */
static void show(const char *what, id value)
{
	NSData *data = value ? [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:NULL] : nil;
	printf("%s: %.*s\n", what, (int)data.length, (const char *)data.bytes);
}
static void told(NSString *class, NSDictionary *values)
{
	id object = real(class, values);
	if (!object) return;
	if ([object respondsToSelector:@selector(dictionaryRepresentation)]) show(class.UTF8String, [object dictionaryRepresentation]);
	if ([object respondsToSelector:@selector(JSONRepresentation)]) {
		NSData *data = [object JSONRepresentation];
		id back = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
		if ([object respondsToSelector:@selector(dictionaryRepresentation)]) printf("  JSON says the same %d, on several lines %d\n", [back isEqual:[object dictionaryRepresentation]], memchr(data.bytes, '\n', data.length) != NULL);
		else show(class.UTF8String, back);
	}
	/* Its own archive: what is in it, and that it comes back. */
	NSError *error = nil;
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:object requiringSecureCoding:YES error:&error];
	NSArray *objects = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL][@"$objects"];
	NSMutableSet *lines = [NSMutableSet set];
	for (NSDictionary *each in objects) {
		if (![each isKindOfClass:NSDictionary.class] || each[@"$classname"] || each[@"NS.objects"] || each[@"NS.time"]) continue;
		[lines addObject:[[each.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]];
	}
	for (NSString *line in [lines.allObjects sortedArrayUsingSelector:@selector(compare:)]) printf("  %s\n", line.UTF8String);
	id copy = [NSKeyedUnarchiver unarchivedObjectOfClass:[object class] fromData:data error:&error];
	if ([object respondsToSelector:@selector(dictionaryRepresentation)]) printf("  comes back the same %d\n", [[copy dictionaryRepresentation] isEqual:[object dictionaryRepresentation]]);
}

static id bucket(double start, double end, id unit, int count) { return record(@"MXHistogramBucket", @{ @"bucketStart": measure(start, unit), @"bucketEnd": measure(end, unit), @"bucketCount": @(count) }); }
static id histogram(id unit) { return record(@"MXHistogram", @{ @"histogramNumBuckets": @3, @"histogramValue": @[ bucket(0, 10, unit, 7), bucket(10, 20.5, unit, 1), bucket(21.5, 1000000, unit, 2) ] }); }
static id average(NSMeasurement *value) { return record(@"MXAverage", @{ @"averageValue": value, @"q!sampleCount": @500, @"f!standardDeviation": @1.25 }); }

static NSDictionary *metaDataValues(void)
{
	return @{ @"regionFormat": @"US", @"osVersion": @"macOS 26.4 (25E1/x)", @"deviceType": @"Mac16,1", @"appBuildVersion": @"12", @"platformArchitecture": @"arm64e", @"bundleIdentifier": @"org.example.app",
		@"b!lowPowerModeEnabled": @YES, @"b!isTestFlightApp": @NO, @"pid": @4711 };
}
static NSDictionary *signpostValues(void)
{
	return @{ @"subsystem": @"s", @"category": @"c", @"name": @"n", @"beginTimeStamp": [NSDate dateWithTimeIntervalSince1970:1.7e9], @"endTimeStamp": [NSDate dateWithTimeIntervalSince1970:1.7e9 + 90.9],
		@"duration": SEC(90.875), @"b!isInterval": @YES };
}
static id tree(void)
{
	NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:@"70B89F27-1634-3580-A695-57CDB41D7743"];
	id leaf = record(@"MXCallStackFrame", @{ @"binaryName": @"libleaf.dylib", @"binaryUUID": uuid, @"address": @4096, @"offsetIntoBinaryTextSegment": @16, @"sampleCount": @2 });
	id root = record(@"MXCallStackFrame", @{ @"binaryName": @"app", @"binaryUUID": uuid, @"address": @1234567890123, @"offsetIntoBinaryTextSegment": @32, @"sampleCount": @5, @"subFrames": @[ leaf, leaf ] });
	id first = record(@"MXCallStackThread", @{ @"b!threadAttributed": @YES, @"callStackRootFrames": @[ root ] }), second = record(@"MXCallStackThread", @{ @"b!threadAttributed": @NO, @"callStackRootFrames": @[] });
	return record(@"MXCallStackTree", @{ @"b!callStackPerThread": @YES, @"callStacks": @[ first, second ] });
}
static id diagnostic(NSString *class, NSDictionary *more)
{
	NSMutableDictionary *values = [@{ @"diagnosticMetaData": record(@"MXMetaData", metaDataValues()), @"appVersion": @"3.1", @"pid": @99, @"callStackTree": tree(),
		@"signpostData": @[ record(@"MXSignpostRecord", signpostValues()) ] } mutableCopy];
	[values addEntriesFromDictionary:more];
	return record(class, values);
}

static NSDictionary *metricPayload(void)
{
	NSMutableDictionary *exits = [NSMutableDictionary dictionary], *more = [NSMutableDictionary dictionary];
	int count = 0;
	for (NSString *what in @[ @"Normal", @"MemoryResourceLimit", @"CPUResourceLimit", @"BadAccess", @"Abnormal", @"IllegalInstruction", @"AppWatchdog" ])
		exits[[NSString stringWithFormat:@"q!cumulative%@ExitCount", [what isEqual:@"Normal"] ? @"NormalApp" : what]] = @(++count);
	[more addEntriesFromDictionary:exits];
	for (NSString *what in @[ @"MemoryPressure", @"SuspendedWithLockedFile", @"BackgroundTaskAssertionTimeout", @"BackgroundURLSessionCompletionTimeout", @"BackgroundFetchCompletionTimeout" ])
		more[[NSString stringWithFormat:@"q!cumulative%@ExitCount", what]] = @(++count);
	id milliseconds = NSUnitDuration.milliseconds;
	id interval = record(@"MXSignpostIntervalData", @{ @"histogrammedSignpostDurations": histogram(milliseconds), @"signpostCumulativeCPUTime": MS(30000.4), @"signpostAverageMemory": average(KB(100000)),
		@"signpostCumulativeLogicalWrites": KB(600), @"signpostCumulativeHitchTimeRatio": measure(50, @"ms per s") });
	return @{
		@"appVersion": @"1.0", @"multipleAppVersions": @YES, @"timeStampBegin": [NSDate dateWithTimeIntervalSince1970:1.7e9], @"timeStampEnd": [NSDate dateWithTimeIntervalSince1970:1.7e9 + 86400],
		@"metaData": record(@"MXMetaData", metaDataValues()),
		@"cpuMetrics": record(@"MXCPUMetric", @{ @"cumulativeCPUTime": SEC(100.5), @"cumulativeCPUInstructions": measure(101.5, @"kiloinstructions") }),
		@"gpuMetrics": record(@"MXGPUMetric", @{ @"cumulativeGPUTime": SEC(1234567) }),
		@"cellularConditionMetrics": record(@"MXCellularConditionMetric", @{ @"cellConditionTime": histogram(MXUnitSignalBars.bars) }),
		@"applicationTimeMetrics": record(@"MXAppRunTimeMetric", @{ @"cumulativeForegroundTime": SEC(700), @"cumulativeBackgroundTime": SEC(40), @"cumulativeBackgroundAudioTime": SEC(30), @"cumulativeBackgroundLocationTime": SEC(0) }),
		@"locationActivityMetrics": record(@"MXLocationActivityMetric", @{ @"cumulativeBestAccuracyTime": SEC(20), @"cumulativeBestAccuracyForNavigationTime": SEC(21), @"cumulativeNearestTenMetersAccuracyTime": SEC(22),
			@"cumulativeHundredMetersAccuracyTime": SEC(23), @"cumulativeKilometerAccuracyTime": SEC(24), @"cumulativeThreeKilometersAccuracyTime": SEC(25) }),
		@"networkTransferMetrics": record(@"MXNetworkTransferMetric", @{ @"cumulativeWifiUpload": KB(50000), @"cumulativeWifiDownload": KB(60000), @"cumulativeCellularUpload": KB(1), @"cumulativeCellularDownload": KB(-2) }),
		@"applicationLaunchMetrics": record(@"MXAppLaunchMetric", @{ @"histogrammedTimeToFirstDrawKey": histogram(milliseconds), @"histogrammedResumeTime": histogram(milliseconds), @"histogrammedOptimizedTimeToFirstDrawKey": histogram(milliseconds), @"histogrammedExtendedLaunch": histogram(milliseconds) }),
		@"applicationResponsivenessMetrics": record(@"MXAppResponsivenessMetric", @{ @"histogrammedAppHangTime": histogram(milliseconds) }),
		@"diskIOMetrics": record(@"MXDiskIOMetric", @{ @"cumulativeLogicalWrites": KB(1300) }),
		@"memoryMetrics": record(@"MXMemoryMetric", @{ @"peakMemoryUsage": KB(200000), @"averageSuspendedMemory": average(KB(100000)) }),
		@"displayMetrics": record(@"MXDisplayMetric", @{ @"averagePixelLuminance": average(measure(50, MXUnitAveragePixelLuminance.apl)) }),
		@"animationMetrics": record(@"MXAnimationMetric", @{ @"scrollHitchTimeRatio": measure(1000, @"ms per s"), @"hitchTimeRatio": measure(2, @"ms per s") }),
		@"applicationExitMetrics": record(@"MXAppExitMetric", @{ @"foregroundExitData": record(@"MXForegroundExitData", exits), @"backgroundExitData": record(@"MXBackgroundExitData", more) }),
		@"diskSpaceUsageMetrics": record(@"MXDiskSpaceUsageMetric", @{ @"totalBinaryFileSize": KB(1), @"q!totalBinaryFileCount": @2, @"totalDataFileSize": KB(3), @"q!totalDataFileCount": @4, @"totalCacheFolderSize": KB(5),
			@"totalCloneSize": KB(6), @"totalDiskSpaceUsedSize": KB(7), @"totalDiskSpaceCapacity": KB(8) }),
		@"signpostMetrics": @[ record(@"MXSignpostMetric", @{ @"signpostName": @"n", @"signpostCategory": @"c", @"q!totalSignpostCount": @30, @"signpostIntervalData": interval }), record(@"MXSignpostMetric", @{ @"signpostName": @"event", @"signpostCategory": @"c", @"q!totalSignpostCount": @1 }) ],
	};
}

static NSDictionary *diagnosticPayload(void)
{
	id reason = record(@"MXCrashDiagnosticObjectiveCExceptionReason", @{ @"composedMessage": @"index 3", @"formatString": @"index %@", @"arguments": @[ @"3" ], @"exceptionType": @"t", @"className": @"NSException", @"exceptionName": @"NSRangeException" });
	return @{ @"timeStampBegin": [NSDate dateWithTimeIntervalSince1970:1.7e9], @"timeStampEnd": [NSDate dateWithTimeIntervalSince1970:1.7e9 + 1],
		@"cpuExceptionDiagnostics": @[ diagnostic(@"MXCPUExceptionDiagnostic", @{ @"totalCPUTime": SEC(20), @"totalSampledTime": SEC(21) }) ],
		@"diskWriteExceptionDiagnostics": @[ diagnostic(@"MXDiskWriteExceptionDiagnostic", @{ @"writesCaused": KB(2000) }) ],
		@"hangDiagnostics": @[ diagnostic(@"MXHangDiagnostic", @{ @"hangDuration": SEC(20), @"hangType": @"Main Runloop Hang" }), diagnostic(@"MXHangDiagnostic", @{ @"hangDuration": SEC(3), @"hangType": @"Compositor Client Hang" }), diagnostic(@"MXHangDiagnostic", @{ @"hangDuration": SEC(3), @"hangType": @"else" }) ],
		@"appLaunchDiagnostics": @[ diagnostic(@"MXAppLaunchDiagnostic", @{ @"launchDuration": SEC(4.2) }) ],
		@"crashDiagnostics": @[ diagnostic(@"MXCrashDiagnostic", @{ @"terminationReason": @"why", @"virtualMemoryRegionInfo": @"0 is not in any region", @"exceptionType": @1, @"exceptionCode": @0, @"signal": @11, @"objectiveCexceptionReason": reason }) ],
	};
}

@interface Listener : NSObject <MXMetricManagerSubscriber>
@property int heard;
@end
@implementation Listener
- (void)didReceiveMetricPayloads:(NSArray<MXMetricPayload *> *)payloads { self.heard++; }
- (void)didReceiveDiagnosticPayloads:(NSArray<MXDiagnosticPayload *> *)payloads { self.heard++; }
@end

static BOOL task(BOOL start, NSString *identifier, NSError **error)
{
	/* (the header keeps these two from macOS, which has them) */
	SEL selector = NSSelectorFromString(start ? @"extendLaunchMeasurementForTaskID:error:" : @"finishExtendedLaunchMeasurementForTaskID:error:");
	BOOL (*call)(Class, SEL, NSString *, NSError **) = (void *)[MXMetricManager methodForSelector:selector];
	return call(MXMetricManager.class, selector, identifier, error);
}
static void tasks(void)
{
	NSString *exact = [@"" stringByPaddingToLength:256 withString:@"x" startingAtIndex:0];
	for (int start = 1; start >= 0; start--)
		for (NSString *identifier in @[ NSNull.null, @"", @"a", @"a", exact, [exact stringByAppendingString:@"x"] ]) {
			NSError *error = nil;
			BOOL fine = task(start, identifier == (id)NSNull.null ? nil : identifier, &error);
			printf("%s: %d %s %ld %s\n", start ? "start" : "finish", fine, error.domain.UTF8String ?: "-", (long)error.code, error.localizedDescription.UTF8String ?: "-");
		}
	int started = 0;
	NSError *error = nil;
	while (started < 100 && task(YES, [NSString stringWithFormat:@"task %d", started], &error)) started++;
	printf("%d more, then %ld %s\n", started, (long)error.code, error.localizedDescription.UTF8String);
	printf("without an error's place %d\n", task(YES, nil, NULL));
}

int main(void)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	Dl_info info;
	dladdr((__bridge void *)MXMetricPayload.class, &info);
	fprintf(stderr, "MetricKit from %s\n", info.dli_fname);
	char *why = NULL;
	BOOL finch = strncmp(info.dli_fname, "/System/", 8) != 0 || access("/System/Library/PrivateFrameworks/SignpostMetrics.framework", F_OK) != 0;
	if (!finch && sandbox_init("(version 1)(allow default)(deny network*)(deny mach-lookup)(allow mach-lookup (global-name \"com.apple.logd\") (global-name \"com.apple.system.logger\") (global-name \"com.apple.cfprefsd.agent\")"
		" (global-name \"com.apple.cfprefsd.daemon\"))(deny file-write* (subpath \"/Users\"))", 0, &why) != 0) { printf("not sealed: %s\n", why); return 1; }
	setenv("TZ", "UTC", 1);
	made = [NSMutableSet set];
	@autoreleasepool { told(@"MXMetricPayload", metricPayload()); }
	@autoreleasepool { told(@"MXDiagnosticPayload", diagnosticPayload()); }
	@autoreleasepool {
		/* Archives with nothing in them. */
		for (NSString *class in [[made.allObjects sortedArrayUsingSelector:@selector(compare:)] arrayByAddingObject:@"MXMetric"]) told(class, @{});
		told(@"MXCallStackTree", ((Record *)tree()).values);
		told(@"MXHistogram", @{ @"histogramNumBuckets": @2, @"histogramValue": @[ bucket(0, 1, NSUnitDuration.seconds, 1), bucket(1, 2, NSUnitDuration.seconds, 0) ] });
		told(@"MXAppResponsivenessMetric", @{ @"histogrammedAppHangTime": record(@"MXHistogram", @{ @"histogramNumBuckets": @1, @"histogramValue": @[ bucket(1, 2, NSUnitDuration.seconds, 0) ] }) });
		told(@"MXMetricPayload", @{ @"appVersion": @"2", @"multipleAppVersions": @NO });
		told(@"MXMetricPayload", @{ @"multipleAppVersions": @YES });
		told(@"MXAverage", @{ @"averageValue": KB(1) });
	}
	@autoreleasepool {
		MXMetricPayload *payload = real(@"MXMetricPayload", metricPayload());
		MXHistogram *launches = payload.applicationLaunchMetrics.histogrammedTimeToFirstDraw;
		printf("%lu buckets:", launches.totalBucketCount);
		for (MXHistogramBucket *each in launches.bucketEnumerator) printf(" %g-%g %lu", each.bucketStart.doubleValue, each.bucketEnd.doubleValue, each.bucketCount);
		printf("\nversion %s several %d signposts %lu, %s\n", payload.latestApplicationVersion.UTF8String, payload.includesMultipleApplicationVersions, payload.signpostMetrics.count, payload.metaData.bundleIdentifier.UTF8String);
		MXAverage *average = payload.memoryMetrics.averageSuspendedMemory;
		printf("average %g %s of %ld, deviation %g\n", average.averageMeasurement.doubleValue, average.averageMeasurement.unit.symbol.UTF8String, average.sampleCount, average.standardDeviation);
		for (Class unit in @[ MXUnitSignalBars.class, MXUnitAveragePixelLuminance.class ]) printf("%s: base %s\n", class_getName(unit), ((NSDimension *)[unit baseUnit]).symbol.UTF8String);
	}
	@autoreleasepool {
		MXMetricManager *manager = MXMetricManager.sharedManager;
		Listener *listener = [Listener new];
		printf("one manager %d, past payloads %lu %lu\n", manager == MXMetricManager.sharedManager, manager.pastPayloads.count, manager.pastDiagnosticPayloads.count);
		[manager addSubscriber:listener];
		[manager addSubscriber:listener];
		[NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
		[manager removeSubscriber:listener];
		[manager removeSubscriber:listener];
		printf("heard %d\n", listener.heard);
		os_log_t log = [MXMetricManager makeLogHandleWithCategory:@"category"];
		printf("a log %d\n", log != nil);
		MXSignpostEventEmit(log, OS_SIGNPOST_ID_EXCLUSIVE, "event");
		MXSignpostIntervalBegin(log, OS_SIGNPOST_ID_EXCLUSIVE, "interval", "%d", 3);
		MXSignpostIntervalEnd(log, OS_SIGNPOST_ID_EXCLUSIVE, "interval");
		MXSignpostAnimationIntervalBegin(log, OS_SIGNPOST_ID_EXCLUSIVE, "animation");
		MXSignpostIntervalEnd(log, OS_SIGNPOST_ID_EXCLUSIVE, "animation");
		tasks();
	}
	return 0;
}
