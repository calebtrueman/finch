/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What MetricKit reports: payloads, metrics and diagnostics. Each class says once what it holds
 * and under which name; reading, archiving and the dictionary and JSON forms follow from that.
 */
#import <MetricKit/MetricKit.h>
#import <objc/runtime.h>

typedef NS_ENUM(char, Kind) {
	Text = 's', Number = 'n', UUID = 'u', Date = 'd', Measurement = 'm', Part = 'p', Parts = 'l', Texts = 't',
	Flag = 'b', FlagObject = 'B', Count = 'q', CountObject = 'Q', Milliseconds = 'M', Exactly = 'i', HangType = 'h',
};
typedef struct {
	const char *property, *key;
	Kind kind;
	const char *class; /* of a part, or of each in a list */
} Field;

static NSMeasurementFormatter *formatter(BOOL whole)
{
	NSMeasurementFormatter *formatter = [NSMeasurementFormatter new];
	formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
	formatter.unitOptions = NSMeasurementFormatterUnitOptionsProvidedUnit;
	formatter.unitStyle = NSFormattingUnitStyleMedium;
	if (whole) formatter.numberFormatter.maximumFractionDigits = 0;
	return formatter;
}

static NSString *dateText(NSDate *date)
{
	NSDateFormatter *formatter = [NSDateFormatter new];
	formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
	formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
	return [formatter stringFromDate:date];
}

static NSString *const hangTypes[] = { @"Unknown", @"Main Runloop Hang", @"Compositor Client Hang" };

@interface NSObject (FinchMetrics)
- (NSDictionary *)toDictionary;
@end

static id describe(id value, Kind kind)
{
	switch (kind) {
	case UUID: return [value UUIDString];
	case Date: return dateText(value);
	case Measurement: return [formatter(YES) stringFromMeasurement:value];
	case Milliseconds: return [formatter(YES) stringFromMeasurement:[value measurementByConvertingToUnit:NSUnitDuration.milliseconds]];
	case Exactly: return [formatter(NO) stringFromMeasurement:value];
	case Part: return [value toDictionary];
	case Parts: return [value valueForKey:@"toDictionary"];
	case HangType: { NSUInteger type = [value unsignedIntegerValue]; return hangTypes[type < 3 ? type : 0]; }
	case FlagObject: return [value boolValue] ? @"1" : nil; /* said only when it is so */
	default: return value;
	}
}

static void put(id object, const Field *fields, NSMutableDictionary *into)
{
	for (const Field *field = fields; field->property; field++) {
		id value = [object valueForKey:@(field->property)];
		if (value) into[@(field->key)] = describe(value, field->kind);
	}
}

static NSSet *classesFor(const Field *field)
{
	switch (field->kind) {
	case Text: case HangType: return [NSSet setWithObject:NSString.class];
	case Number: case CountObject: case FlagObject: return [NSSet setWithObject:NSNumber.class];
	case UUID: return [NSSet setWithObject:NSUUID.class];
	case Date: return [NSSet setWithObject:NSDate.class];
	case Texts: return [NSSet setWithObjects:NSArray.class, NSString.class, nil];
	case Parts: return [NSSet setWithObjects:NSArray.class, objc_lookUpClass(field->class), nil];
	case Part: return [NSSet setWithObject:objc_lookUpClass(field->class)];
	default: return [NSSet setWithObject:NSMeasurement.class];
	}
}

static void encode(id object, const Field *fields, NSCoder *coder)
{
	for (const Field *field = fields; field->property; field++) {
		id value = [object valueForKey:@(field->property)];
		NSString *key = @(field->key);
		if (field->kind == Flag) [coder encodeBool:[value boolValue] forKey:key];
		else if (field->kind == Count) [coder encodeInteger:[value integerValue] forKey:key];
		else if (field->kind == HangType) [coder encodeObject:describe(value, HangType) forKey:key];
		else [coder encodeObject:value forKey:key];
	}
}

static void decode(id object, const Field *fields, NSCoder *coder)
{
	for (const Field *field = fields; field->property; field++) {
		NSString *key = @(field->key);
		id value;
		if (field->kind == Flag) value = @([coder decodeBoolForKey:key]);
		else if (field->kind == Count) value = @([coder decodeIntegerForKey:key]);
		else value = [coder decodeObjectOfClasses:classesFor(field) forKey:key];
		if (field->kind == HangType) {
			NSUInteger type = 0;
			for (NSUInteger i = 1; i < 3; i++) if ([value isEqual:hangTypes[i]]) type = i;
			value = @(type);
		}
		if (value) [object setValue:value forKey:@(field->property)];
	}
}

static NSData *JSON(NSDictionary *dictionary) { return [NSJSONSerialization dataWithJSONObject:dictionary options:NSJSONWritingPrettyPrinted error:NULL]; }

/* A class's archive and its dictionary. */
#define CODING \
	+ (BOOL)supportsSecureCoding { return YES; } \
	- (instancetype)initWithCoder:(NSCoder *)coder { if ((self = [super init])) decode(self, fieldsOf(self.class), coder); return self; } \
	- (void)encodeWithCoder:(NSCoder *)coder { encode(self, fieldsOf(self.class), coder); }
#define DICTIONARY - (NSDictionary *)toDictionary { NSMutableDictionary *all = [NSMutableDictionary dictionary]; put(self, fieldsOf(self.class), all); return all; }
#define REPRESENTATIONS \
	- (NSDictionary *)dictionaryRepresentation { return [self toDictionary]; } \
	- (NSData *)JSONRepresentation { return JSON([self toDictionary]); }

/* (one table for all, so that a metric's class needs nothing but its name) */
static const Field *fieldsOf(Class class);

@implementation MXUnitSignalBars
+ (instancetype)bars { return [[self alloc] initWithSymbol:@"bars" converter:[[NSUnitConverterLinear alloc] initWithCoefficient:1]]; }
+ (instancetype)baseUnit { return self.bars; }
@end
@implementation MXUnitAveragePixelLuminance
+ (instancetype)apl { return [[self alloc] initWithSymbol:@"apl" converter:[[NSUnitConverterLinear alloc] initWithCoefficient:1]]; }
+ (instancetype)baseUnit { return self.apl; }
@end

/* A measurement that must be there. */
static BOOL present(id value, NSCoder *coder)
{
	if (value) return YES;
	[coder failWithError:[NSError errorWithDomain:NSCocoaErrorDomain code:NSCoderReadCorruptError userInfo:@{ NSLocalizedDescriptionKey: @"Measurement class object has been corrupted!" }]];
	return NO;
}

@implementation MXAverage
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
	if (!(self = [super init])) return nil;
	decode(self, fieldsOf(self.class), coder);
	_standardDeviation = [coder decodeDoubleForKey:@"standardDeviation"];
	return present(_averageMeasurement, coder) ? self : nil;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
	encode(self, fieldsOf(self.class), coder);
	[coder encodeDouble:_standardDeviation forKey:@"standardDeviation"];
}
- (NSDictionary *)toDictionary
{
	NSMutableDictionary *all = [NSMutableDictionary dictionaryWithObject:@(_standardDeviation) forKey:@"standardDeviation"];
	put(self, fieldsOf(self.class), all);
	return all;
}
@end

@implementation MXHistogramBucket
DICTIONARY
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder { encode(self, fieldsOf(self.class), coder); }
/* An empty bucket is none, and takes its histogram's others with it, as on macOS. */
- (instancetype)initWithCoder:(NSCoder *)coder
{
	if ((self = [super init])) decode(self, fieldsOf(self.class), coder);
	return _bucketStart && _bucketEnd && _bucketCount ? self : nil;
}
@end

@implementation MXHistogram {
	NSArray<MXHistogramBucket *> *_histogramData;
}
CODING
- (NSEnumerator *)bucketEnumerator { return _histogramData.objectEnumerator; }
- (NSDictionary *)toDictionary
{
	NSMutableDictionary *buckets = [NSMutableDictionary dictionary];
	[_histogramData enumerateObjectsUsingBlock:^(MXHistogramBucket *bucket, NSUInteger i, BOOL *stop) { buckets[[NSString stringWithFormat:@"%lu", i]] = [bucket toDictionary]; }];
	return @{ @"histogramNumBuckets": @(_totalBucketCount), @"histogramValue": buckets };
}
@end

@implementation MXMetaData
CODING DICTIONARY REPRESENTATIONS
- (NSDictionary *)DictionaryRepresentation { return [self toDictionary]; }
@end

@implementation MXMetric
CODING DICTIONARY REPRESENTATIONS
- (NSDictionary *)DictionaryRepresentation { return [self toDictionary]; }
@end

#define METRIC(name) @implementation name @end
METRIC(MXCPUMetric) METRIC(MXGPUMetric) METRIC(MXCellularConditionMetric) METRIC(MXAppRunTimeMetric) METRIC(MXLocationActivityMetric)
METRIC(MXNetworkTransferMetric) METRIC(MXAppLaunchMetric) METRIC(MXAppResponsivenessMetric) METRIC(MXDiskIOMetric) METRIC(MXMemoryMetric)
METRIC(MXDisplayMetric) METRIC(MXAnimationMetric) METRIC(MXAppExitMetric) METRIC(MXDiskSpaceUsageMetric)

@implementation MXSignpostMetric
/* (without a name there is nothing to tell) */
- (NSDictionary *)toDictionary { return _signpostName ? [super toDictionary] : @{}; }
@end
@implementation MXSignpostIntervalData
CODING
- (NSDictionary *)toDictionary
{
	NSMutableDictionary *all = [NSMutableDictionary dictionary];
	put(self, fieldsOf(self.class), all);
	if (_averageMemory) all[@"signpostAverageMemory"] = describe(_averageMemory.averageMeasurement, Measurement);
	return all;
}
@end
@implementation MXForegroundExitData {
	NSUInteger _cumulativeCPUResourceLimitExitCount;
}
CODING DICTIONARY
@end
@implementation MXBackgroundExitData {
	NSUInteger _cumulativeBackgroundURLSessionCompletionTimeoutExitCount, _cumulativeBackgroundFetchCompletionTimeoutExitCount;
}
CODING DICTIONARY
@end
@implementation MXSignpostRecord
CODING DICTIONARY REPRESENTATIONS
@end
@implementation MXCrashDiagnosticObjectiveCExceptionReason
CODING DICTIONARY REPRESENTATIONS
@end

/* A call tree: threads, their frames, and the frames under each. */
@interface MXCallStackFrame : NSObject <NSSecureCoding>
@property (readonly) NSString *binaryName;
@property (readonly) NSUUID *binaryUUID;
@property (readonly) NSNumber *address, *offsetInBinary, *sampleCount;
@property (readonly) NSArray<MXCallStackFrame *> *subFrames;
@end
@implementation MXCallStackFrame
CODING DICTIONARY
@end
@interface MXCallStackThread : NSObject <NSSecureCoding>
@property (readonly) BOOL attributedThread;
@property (readonly) NSArray<MXCallStackFrame *> *topFrames;
@end
@implementation MXCallStackThread
CODING DICTIONARY
@end
@implementation MXCallStackTree {
	BOOL _callStackPerThread;
	NSArray<MXCallStackThread *> *_callStackThreads;
}
CODING DICTIONARY
- (NSData *)JSONRepresentation { return JSON([self toDictionary]); }
@end

/* What every diagnostic has. */
static const Field diagnostic[] = {
	{ "metaData", "diagnosticMetaData", Part, "MXMetaData" }, { "applicationVersion", "appVersion", Text, 0 },
	{ "signpostData", "signpostData", Parts, "MXSignpostRecord" }, { "pid", "pid", CountObject, 0 }, { 0 },
};

@implementation MXDiagnostic {
	pid_t _pid;
}
REPRESENTATIONS
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder
{
	if (!(self = [super init])) return nil;
	decode(self, diagnostic, coder);
	decode(self, fieldsOf(self.class), coder);
	return self;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
	encode(self, diagnostic, coder);
	encode(self, fieldsOf(self.class), coder);
}
/* The call tree and a hang's kind stand by themselves; everything else is told with the metadata. */
- (NSDictionary *)toDictionary
{
	NSMutableDictionary *all = [NSMutableDictionary dictionaryWithObject:@"1.0.0" forKey:@"version"], *own = [NSMutableDictionary dictionary];
	put(self, fieldsOf(self.class), own);
	for (NSString *key in @[ @"callStackTree", @"hangType" ]) {
		all[key] = own[key];
		own[key] = nil;
	}
	if (_metaData) {
		[own addEntriesFromDictionary:[_metaData toDictionary]];
		own[@"appVersion"] = _applicationVersion;
		own[@"signpostData"] = [_signpostData valueForKey:@"toDictionary"];
		all[@"diagnosticMetaData"] = own;
	}
	return all;
}
@end

METRIC(MXCPUExceptionDiagnostic) METRIC(MXDiskWriteExceptionDiagnostic) METRIC(MXAppLaunchDiagnostic) METRIC(MXCrashDiagnostic)
@implementation MXHangDiagnostic {
	NSInteger _hangType;
}
@end

@implementation MXDiagnosticPayload
CODING DICTIONARY REPRESENTATIONS
@end

@implementation MXMetricPayload
CODING DICTIONARY REPRESENTATIONS
- (NSDictionary *)DictionaryRepresentation { return [self toDictionary]; }
@end

#define SAME(name, kind) { #name, #name, kind, 0 }
#define HISTOGRAM(name, key) { #name, #key, Part, "MXHistogram" }
#define AVERAGE(name, key) { #name, #key, Part, "MXAverage" }
#define PART(name, class) { #name, #name, Part, #class }
#define PARTS(name, class) { #name, #name, Parts, #class }

static const struct {
	const char *class;
	Field fields[21];
} table[] = {
	{ "MXAverage", { { "averageMeasurement", "averageValue", Measurement, 0 }, SAME(sampleCount, Count) } },
	{ "MXHistogramBucket", { SAME(bucketStart, Measurement), SAME(bucketEnd, Measurement), SAME(bucketCount, CountObject) } },
	{ "MXHistogram", { { "histogramData", "histogramValue", Parts, "MXHistogramBucket" }, { "totalBucketCount", "histogramNumBuckets", CountObject, 0 } } },
	{ "MXMetaData", { SAME(regionFormat, Text), SAME(osVersion, Text), SAME(deviceType, Text), { "applicationBuildVersion", "appBuildVersion", Text, 0 }, SAME(platformArchitecture, Text),
		SAME(bundleIdentifier, Text), SAME(lowPowerModeEnabled, Flag), SAME(isTestFlightApp, Flag), SAME(pid, CountObject) } },
	{ "MXCPUMetric", { SAME(cumulativeCPUTime, Measurement), SAME(cumulativeCPUInstructions, Measurement) } },
	{ "MXGPUMetric", { SAME(cumulativeGPUTime, Measurement) } },
	{ "MXCellularConditionMetric", { HISTOGRAM(histogrammedCellularConditionTime, cellConditionTime) } },
	{ "MXAppRunTimeMetric", { SAME(cumulativeForegroundTime, Measurement), SAME(cumulativeBackgroundTime, Measurement), SAME(cumulativeBackgroundAudioTime, Measurement),
		SAME(cumulativeBackgroundLocationTime, Measurement) } },
	{ "MXLocationActivityMetric", { SAME(cumulativeBestAccuracyTime, Measurement), SAME(cumulativeBestAccuracyForNavigationTime, Measurement),
		SAME(cumulativeNearestTenMetersAccuracyTime, Measurement), SAME(cumulativeHundredMetersAccuracyTime, Measurement), SAME(cumulativeKilometerAccuracyTime, Measurement),
		SAME(cumulativeThreeKilometersAccuracyTime, Measurement) } },
	{ "MXNetworkTransferMetric", { SAME(cumulativeWifiUpload, Measurement), SAME(cumulativeWifiDownload, Measurement), SAME(cumulativeCellularUpload, Measurement),
		SAME(cumulativeCellularDownload, Measurement) } },
	{ "MXAppLaunchMetric", { HISTOGRAM(histogrammedTimeToFirstDraw, histogrammedTimeToFirstDrawKey), HISTOGRAM(histogrammedApplicationResumeTime, histogrammedResumeTime),
		HISTOGRAM(histogrammedOptimizedTimeToFirstDraw, histogrammedOptimizedTimeToFirstDrawKey), HISTOGRAM(histogrammedExtendedLaunch, histogrammedExtendedLaunch) } },
	{ "MXAppResponsivenessMetric", { HISTOGRAM(histogrammedApplicationHangTime, histogrammedAppHangTime) } },
	{ "MXDiskIOMetric", { SAME(cumulativeLogicalWrites, Measurement) } },
	{ "MXMemoryMetric", { SAME(peakMemoryUsage, Measurement), AVERAGE(averageSuspendedMemory, averageSuspendedMemory) } },
	{ "MXDisplayMetric", { AVERAGE(averagePixelLuminance, averagePixelLuminance) } },
	{ "MXAnimationMetric", { SAME(scrollHitchTimeRatio, Measurement), SAME(hitchTimeRatio, Measurement) } },
	{ "MXAppExitMetric", { PART(foregroundExitData, MXForegroundExitData), PART(backgroundExitData, MXBackgroundExitData) } },
	{ "MXForegroundExitData", { SAME(cumulativeNormalAppExitCount, Count), SAME(cumulativeMemoryResourceLimitExitCount, Count), SAME(cumulativeCPUResourceLimitExitCount, Count),
		SAME(cumulativeBadAccessExitCount, Count), SAME(cumulativeAbnormalExitCount, Count), SAME(cumulativeIllegalInstructionExitCount, Count), SAME(cumulativeAppWatchdogExitCount, Count) } },
	{ "MXBackgroundExitData", { SAME(cumulativeNormalAppExitCount, Count), SAME(cumulativeMemoryResourceLimitExitCount, Count), SAME(cumulativeCPUResourceLimitExitCount, Count),
		SAME(cumulativeMemoryPressureExitCount, Count), SAME(cumulativeBadAccessExitCount, Count), SAME(cumulativeAbnormalExitCount, Count),
		SAME(cumulativeIllegalInstructionExitCount, Count), SAME(cumulativeAppWatchdogExitCount, Count), SAME(cumulativeSuspendedWithLockedFileExitCount, Count),
		SAME(cumulativeBackgroundTaskAssertionTimeoutExitCount, Count), SAME(cumulativeBackgroundURLSessionCompletionTimeoutExitCount, Count),
		SAME(cumulativeBackgroundFetchCompletionTimeoutExitCount, Count) } },
	{ "MXDiskSpaceUsageMetric", { SAME(totalBinaryFileSize, Measurement), SAME(totalBinaryFileCount, Count), SAME(totalDataFileSize, Measurement), SAME(totalDataFileCount, Count),
		SAME(totalCacheFolderSize, Measurement), SAME(totalCloneSize, Measurement), SAME(totalDiskSpaceUsedSize, Measurement), SAME(totalDiskSpaceCapacity, Measurement) } },
	{ "MXSignpostMetric", { SAME(signpostName, Text), SAME(signpostCategory, Text), { "totalCount", "totalSignpostCount", Count, 0 }, PART(signpostIntervalData, MXSignpostIntervalData) } },
	{ "MXSignpostIntervalData", { HISTOGRAM(histogrammedSignpostDuration, histogrammedSignpostDurations), { "cumulativeCPUTime", "signpostCumulativeCPUTime", Measurement, 0 },
		AVERAGE(averageMemory, signpostAverageMemory), { "cumulativeLogicalWrites", "signpostCumulativeLogicalWrites", Measurement, 0 },
		{ "cumulativeHitchTimeRatio", "signpostCumulativeHitchTimeRatio", Measurement, 0 } } },
	{ "MXSignpostRecord", { SAME(subsystem, Text), SAME(category, Text), SAME(name, Text), SAME(beginTimeStamp, Date), SAME(endTimeStamp, Date), SAME(duration, Exactly), SAME(isInterval, Flag) } },
	{ "MXCrashDiagnosticObjectiveCExceptionReason", { SAME(composedMessage, Text), SAME(formatString, Text), SAME(arguments, Texts), SAME(exceptionType, Text), SAME(className, Text),
		SAME(exceptionName, Text) } },
	{ "MXCallStackFrame", { SAME(binaryName, Text), SAME(binaryUUID, UUID), SAME(address, Number), { "offsetInBinary", "offsetIntoBinaryTextSegment", Number, 0 }, SAME(sampleCount, Number),
		PARTS(subFrames, MXCallStackFrame) } },
	{ "MXCallStackThread", { { "topFrames", "callStackRootFrames", Parts, "MXCallStackFrame" }, { "attributedThread", "threadAttributed", Flag, 0 } } },
	{ "MXCallStackTree", { { "callStackThreads", "callStacks", Parts, "MXCallStackThread" }, SAME(callStackPerThread, Flag) } },
	{ "MXCPUExceptionDiagnostic", { PART(callStackTree, MXCallStackTree), SAME(totalCPUTime, Measurement), SAME(totalSampledTime, Measurement) } },
	{ "MXDiskWriteExceptionDiagnostic", { PART(callStackTree, MXCallStackTree), { "totalWritesCaused", "writesCaused", Measurement, 0 } } },
	{ "MXHangDiagnostic", { PART(callStackTree, MXCallStackTree), SAME(hangDuration, Measurement), SAME(hangType, HangType) } },
	{ "MXAppLaunchDiagnostic", { PART(callStackTree, MXCallStackTree), SAME(launchDuration, Milliseconds) } },
	{ "MXCrashDiagnostic", { PART(callStackTree, MXCallStackTree), SAME(terminationReason, Text), SAME(virtualMemoryRegionInfo, Text), SAME(exceptionType, Number), SAME(exceptionCode, Number),
		SAME(signal, Number), { "exceptionReason", "objectiveCexceptionReason", Part, "MXCrashDiagnosticObjectiveCExceptionReason" } } },
	{ "MXDiagnosticPayload", { PARTS(cpuExceptionDiagnostics, MXCPUExceptionDiagnostic), PARTS(diskWriteExceptionDiagnostics, MXDiskWriteExceptionDiagnostic),
		PARTS(hangDiagnostics, MXHangDiagnostic), PARTS(appLaunchDiagnostics, MXAppLaunchDiagnostic), PARTS(crashDiagnostics, MXCrashDiagnostic), SAME(timeStampBegin, Date),
		SAME(timeStampEnd, Date) } },
	{ "MXMetricPayload", { { "latestApplicationVersion", "appVersion", Text, 0 }, { "includesMultipleApplicationVersions", "multipleAppVersions", FlagObject, 0 }, SAME(timeStampBegin, Date),
		SAME(timeStampEnd, Date), PART(cpuMetrics, MXCPUMetric), PART(gpuMetrics, MXGPUMetric), PART(cellularConditionMetrics, MXCellularConditionMetric),
		PART(applicationTimeMetrics, MXAppRunTimeMetric), PART(locationActivityMetrics, MXLocationActivityMetric), PART(networkTransferMetrics, MXNetworkTransferMetric),
		PART(applicationLaunchMetrics, MXAppLaunchMetric), PART(applicationResponsivenessMetrics, MXAppResponsivenessMetric), PART(diskIOMetrics, MXDiskIOMetric),
		PART(memoryMetrics, MXMemoryMetric), PART(displayMetrics, MXDisplayMetric), PART(animationMetrics, MXAnimationMetric), PART(applicationExitMetrics, MXAppExitMetric),
		PART(diskSpaceUsageMetrics, MXDiskSpaceUsageMetric), PARTS(signpostMetrics, MXSignpostMetric), PART(metaData, MXMetaData) } },
};

static const Field *fieldsOf(Class class)
{
	static const Field none[1];
	for (; class; class = class_getSuperclass(class))
		for (size_t i = 0; i < sizeof(table) / sizeof(table[0]); i++)
			if (strcmp(table[i].class, class_getName(class)) == 0) return table[i].fields;
	return none;
}
