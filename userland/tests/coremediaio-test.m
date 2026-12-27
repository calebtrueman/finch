/* SPDX-License-Identifier: MIT OR Apache-2.0
 * CoreMediaIO: the system object's properties and listeners, what's said to objects that
 * don't exist, sample buffer helpers, stream clocks, and the classes of a camera extension.
 * No device is used and no stream started: what depends on the cameras plugged in (how many,
 * the default ones) isn't printed. */
#import <CoreMedia/CoreMedia.h>
#import <CoreMediaIO/CMIOExtension.h>
#import <CoreMediaIO/CMIOHardware.h>
#import <CoreMediaIO/CMIOHardwarePlugIn.h>
#import <CoreMediaIO/CMIOSampleBuffer.h>
#import <CoreAudio/CoreAudioTypes.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <objc/runtime.h>

@interface CMIOExtensionPropertyState (Private)
@property (readonly) NSInteger objectType;
@end

static NSString *clean(NSString *s)
{
	NSRange time = [s rangeOfString:@" current time:"];
	if (time.length)
		s = [s substringToIndex:time.location];
	return [s stringByReplacingOccurrencesOfString:@"0x[0-9a-f]+( \\[0x[0-9a-f]+\\])?" withString:@"PTR" options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)];
}
#define SHOW(...) @try { id v_ = (__VA_ARGS__); printf("%s = %s\n", #__VA_ARGS__, v_ ? clean([v_ description]).UTF8String : "nil"); } \
	@catch (NSException *x) { printf("%s raises %s: %s\n", #__VA_ARGS__, x.name.UTF8String, clean(x.reason).UTF8String); }
#define ASK(e) @try { NSError *error = nil; BOOL b_ = (e); printf("%s = %d %s %ld %s\n", #e, b_, error.domain.UTF8String ?: "-", (long)error.code, error.localizedDescription.UTF8String ?: "-"); } \
	@catch (NSException *x) { printf("%s raises %s: %s\n", #e, x.name.UTF8String, clean(x.reason).UTF8String); }

static const char *code(OSStatus v)
{
	static char s[4][16];
	static int i;
	char *out = s[i++ & 3];
	unsigned u = (unsigned)v;
	if ((u >> 24) >= 32 && (u >> 24) < 127)
		snprintf(out, 16, "'%c%c%c%c'", u >> 24, u >> 16 & 255, u >> 8 & 255, u & 255);
	else
		snprintf(out, 16, "%d", (int)v);
	return out;
}
#define STATUS(e) printf("%s = %s\n", #e, code(e))

/* --- the system object --- */

static void test_properties(void)
{
	static const UInt32 selectors[] = {'clas','stdv','oplg','ownd','dev#','dIn ','dOut','duid','pibi','main','mast','inot','slep','unld','user','sbys','yes ','wscd',
		'lnam','lmak','lchn','lccn','lcnn','lisa','lisr','bcls','uid ','stm#','****','nope',0};
	for (size_t i = 0; i < sizeof selectors / sizeof *selectors; i++) {
		UInt32 s = selectors[i];
		CMIOObjectPropertyAddress a = {s, 'glob', 0}, odd = {s, 'inpt', 7};
		Boolean settable = 9;
		UInt32 size = 99;
		OSStatus r = CMIOObjectIsPropertySettable(1, &a, &settable);
		printf("%s: has %d %d, settable %s %d", code((OSStatus)s), CMIOObjectHasProperty(1, &a), CMIOObjectHasProperty(1, &odd), code(r), r ? 0 : settable);
		r = CMIOObjectGetPropertyDataSize(1, &a, 0, NULL, &size);
		if (s == 'dev#' || s == 'ownd')
			printf(", size %s\n", code(r)); /* there may be a camera */
		else
			printf(", size %s %u\n", code(r), r ? 0 : size);
		if (s == 'dev#' || s == 'ownd' || s == 'dIn ' || s == 'dOut' || s == 'duid' || s == 'pibi')
			continue;
		for (UInt32 n = 0; n <= 12; n += 4) {
			unsigned char data[16];
			UInt32 used = 77;
			memset(data, 0xaa, sizeof data);
			r = CMIOObjectGetPropertyData(1, &a, 0, NULL, n, &used, data);
			printf("  read %u: %s used %d", n, code(r), (int)used);
			if (!r && n == 4)
				printf(" %s", code(*(OSStatus *)data));
			else if (!r)
				printf(" %s", [(__bridge id)*(CFTypeRef *)data description].UTF8String);
			else
				printf(" %02x %02x", data[0], data[n]);
			printf("\n");
		}
	}
	for (int which = 0; which < 2; which++) {
		CMIOObjectPropertyAddress a = {which ? 'pibi' : 'duid', 'glob', 0};
		CFStringRef name = CFSTR("org.finch.none"), none = NULL;
		CMIOObjectID found = 5;
		UInt32 used;
		AudioValueTranslation t[] = {{&name, 8, &found, 4}, {&name, 4, &found, 4}, {&name, 8, &found, 8}, {&none, 8, &found, 4}};
		for (int i = 0; i < 4; i++) {
			found = 5;
			used = 77;
			OSStatus r = CMIOObjectGetPropertyData(1, &a, 0, NULL, sizeof t[i], &used, &t[i]);
			printf("translate %s %d: %s used %u found %u\n", which ? "plug-in" : "device", i, code(r), used, found);
		}
	}
	CMIOObjectPropertyAddress a = {'slep', 'glob', 0};
	Boolean settable;
	UInt32 n = 5, used = 5;
	for (CMIOObjectID object = 0; object <= 99999999; object += 99999999) {
		printf("object %u: has %d", object, CMIOObjectHasProperty(object, &a));
		printf(" settable %s", code(CMIOObjectIsPropertySettable(object, &a, &settable)));
		printf(" size %s", code(CMIOObjectGetPropertyDataSize(object, &a, 0, NULL, &n)));
		printf(" get %s", code(CMIOObjectGetPropertyData(object, &a, 0, NULL, 4, &used, &n)));
		printf(" used %u %u set %s\n", used, n, code(CMIOObjectSetPropertyData(object, &a, 0, NULL, 4, &n)));
	}
	CMSimpleQueueRef queue = (void *)5;
	CMIODeviceAVCCommand avc = {0};
	CMIODeviceRS422Command rs = {0};
	STATUS(CMIODeviceStartStream(99999999, 99999999));
	STATUS(CMIODeviceStopStream(99999999, 99999999));
	STATUS(CMIODeviceProcessAVCCommand(99999999, &avc));
	STATUS(CMIODeviceProcessRS422Command(99999999, &rs));
	STATUS(CMIOStreamCopyBufferQueue(99999999, NULL, NULL, &queue));
	printf("queue %p\n", (void *)queue);
	STATUS(CMIOStreamDeckPlay(99999999));
	STATUS(CMIOStreamDeckStop(99999999));
	STATUS(CMIOStreamDeckJog(99999999, 1));
	STATUS(CMIOStreamDeckCueTo(99999999, 1, false));
	CMIOObjectShow(1);
	CMIOObjectShow(99999999);
	fflush(stdout);
}

static OSStatus heard(CMIOObjectID object, UInt32 n, const CMIOObjectPropertyAddress *a, void *client)
{
	printf("  %s hears %u %u %s %s %d\n", (char *)client, object, n, code((OSStatus)a->mSelector), code((OSStatus)a->mScope), (int)a->mElement);
	return 0;
}

static dispatch_queue_t queue;
static int blocks_called;
static void set(UInt32 selector, UInt32 value)
{
	CMIOObjectPropertyAddress a = {selector, 'glob', 0};
	UInt32 now = 9, used;
	printf("set %s %u\n", code((OSStatus)selector), value);
	blocks_called = 0;
	OSStatus r = CMIOObjectSetPropertyData(1, &a, 0, NULL, 4, &value);
	usleep(60000);
	dispatch_sync(queue, ^{});
	CMIOObjectGetPropertyData(1, &a, 0, NULL, 4, &used, &now);
	printf("  %s, now %u, blocks called %d\n", code(r), now, blocks_called);
}

static void test_listeners(void)
{
	queue = dispatch_queue_create("listeners", NULL);
	CMIOObjectPropertyAddress slep = {'slep', 'glob', 0}, nope = {'nope', 'glob', 0}, any = {'****', '****', 0xffffffff}, input = {'unld', 'inpt', 3}, unld = {'unld', 'glob', 0};
	CMIOObjectPropertyListenerBlock block = ^(UInt32 n, const CMIOObjectPropertyAddress *a) {
		blocks_called += n;
		if (a->mScope != 'glob' || a->mElement)
			printf("  odd address\n");
	};
	char a[] = "a", b[] = "b", everything[] = "everything", scoped[] = "scoped";
	STATUS(CMIOObjectAddPropertyListener(1, &slep, heard, a));
	STATUS(CMIOObjectAddPropertyListener(1, &slep, heard, a));
	STATUS(CMIOObjectAddPropertyListener(1, &slep, heard, b));
	STATUS(CMIOObjectAddPropertyListener(1, &any, heard, everything));
	STATUS(CMIOObjectAddPropertyListener(1, &nope, heard, a));
	STATUS(CMIOObjectAddPropertyListener(1, &input, heard, scoped));
	STATUS(CMIOObjectAddPropertyListener(99999999, &slep, heard, a));
	STATUS(CMIOObjectAddPropertyListenerBlock(1, &slep, queue, block));
	STATUS(CMIOObjectAddPropertyListenerBlock(99999999, &slep, queue, block));
	set('slep', 0);
	set('slep', 0);
	set('slep', 5);
	set('unld', 1);
	set('unld', 1);
	set('unld', 0);
	set('yes ', 1);
	set('yes ', 0);
	set('wscd', 3);
	set('wscd', 0);
	set('main', 1);
	set('nope', 1);
	STATUS(CMIOObjectAddPropertyListenerBlock(1, &slep, queue, block));
	set('slep', 0);
	STATUS(CMIOObjectRemovePropertyListenerBlock(1, &slep, dispatch_get_main_queue(), block));
	set('slep', 1);
	STATUS(CMIOObjectRemovePropertyListenerBlock(1, &unld, queue, block));
	set('slep', 0);
	STATUS(CMIOObjectRemovePropertyListenerBlock(1, &slep, queue, block));
	set('slep', 1);
	STATUS(CMIOObjectRemovePropertyListenerBlock(1, &slep, queue, block));
	STATUS(CMIOObjectAddPropertyListenerBlock(1, &slep, NULL, block));
	set('slep', 0);
	STATUS(CMIOObjectRemovePropertyListenerBlock(1, &slep, NULL, block));
	set('slep', 1);
	STATUS(CMIOObjectRemovePropertyListener(1, &slep, heard, everything));
	STATUS(CMIOObjectRemovePropertyListener(1, &slep, heard, a));
	set('slep', 0);
	STATUS(CMIOObjectRemovePropertyListener(1, &any, heard, everything));
	STATUS(CMIOObjectRemovePropertyListener(1, &slep, heard, b));
	STATUS(CMIOObjectRemovePropertyListener(99999999, &slep, heard, b));
	STATUS(CMIOObjectRemovePropertyListenerBlock(99999999, &slep, queue, block));
	set('slep', 1);
	UInt32 value = 1;
	STATUS(CMIOObjectSetPropertyData(1, &slep, 0, NULL, 8, &value));
	STATUS(CMIOObjectSetPropertyData(1, &slep, 0, NULL, 0, &value));

	/* Plug-ins only: this isn't one that was loaded. */
	static CMIOHardwarePlugInInterface interface;
	CMIOHardwarePlugInInterface *plug_in = &interface;
	CMIOObjectID object = 77;
	STATUS(CMIOObjectCreate(&plug_in, 1, 'adev', &object));
	printf("created %u\n", object);
	STATUS(CMIOObjectsPublishedAndDied(&plug_in, 1, 0, NULL, 0, NULL));
	STATUS(CMIOObjectPropertiesChanged(&plug_in, 1, 1, &slep));
}

/* --- sample buffers --- */

static void say_buffer(const char *what, OSStatus r, CMSampleBufferRef b)
{
	printf("%s: %d", what, (int)r);
	if (!r) {
		printf(" sequence %llu flags %u", CMIOSampleBufferGetSequenceNumber(b), CMIOSampleBufferGetDiscontinuityFlags(b));
		NSDictionary *d = CFBridgingRelease(CMCopyDictionaryOfAttachments(NULL, b, kCMAttachmentMode_ShouldPropagate));
		for (id k in [d.allKeys sortedArrayUsingSelector:@selector(compare:)])
			printf(" %s=%s", [k UTF8String], [d[k] isKindOfClass:NSDictionary.class] ? "{}" : [d[k] description].UTF8String);
		printf(" samples %ld ready %d", CMSampleBufferGetNumSamples(b), CMSampleBufferDataIsReady(b));
	}
	printf("\n");
}

static void test_buffers(void)
{
	CMVideoFormatDescriptionRef video;
	CMFormatDescriptionRef audio;
	CMVideoFormatDescriptionCreate(NULL, 'BGRA', 16, 16, NULL, &video);
	AudioStreamBasicDescription pcm = {48000, 'lpcm', 9, 4, 1, 4, 1, 32, 0};
	CMAudioFormatDescriptionCreate(NULL, &pcm, 0, NULL, 0, NULL, NULL, &audio);
	CMSampleTimingInfo timing = {CMTimeMake(1, 30), CMTimeMake(5, 30), kCMTimeInvalid};
	CMBlockBufferRef data;
	CMBlockBufferCreateWithMemoryBlock(NULL, NULL, 1024, NULL, NULL, 0, 1024, kCMBlockBufferAssureMemoryNowFlag, &data);
	size_t size = 1024, sample = 4;
	CMSampleBufferRef b = NULL, c = NULL;
	say_buffer("video", CMIOSampleBufferCreate(NULL, data, video, 1, 1, &timing, 1, &size, 12, 3, &b), b);
	say_buffer("two video samples", CMIOSampleBufferCreate(NULL, data, video, 2, 1, &timing, 1, &sample, 12, 3, &c), c);
	say_buffer("video, no sizes", CMIOSampleBufferCreate(NULL, data, video, 1, 1, &timing, 0, NULL, 12, 3, &c), c);
	say_buffer("no format", CMIOSampleBufferCreate(NULL, data, NULL, 1, 1, &timing, 1, &size, 12, 3, &c), c);
	say_buffer("no timing", CMIOSampleBufferCreate(NULL, data, video, 1, 0, NULL, 1, &size, 12, 3, &c), c);
	say_buffer("no out", CMIOSampleBufferCreate(NULL, data, video, 1, 1, &timing, 1, &size, 12, 3, NULL), NULL);
	c = NULL;
	say_buffer("audio", CMIOSampleBufferCreate(NULL, data, audio, 256, 1, &timing, 1, &sample, UINT64_MAX, 0, &c), c);
	CVPixelBufferRef pixels;
	CVPixelBufferCreate(NULL, 16, 16, 'BGRA', NULL, &pixels);
	CMVideoFormatDescriptionRef right;
	CMVideoFormatDescriptionCreateForImageBuffer(NULL, pixels, &right);
	CMSampleBufferRef image = NULL, marker = NULL;
	say_buffer("image", CMIOSampleBufferCreateForImageBuffer(NULL, pixels, right, &timing, 7, 1u << 31, &image), image);
	say_buffer("image, no timing", CMIOSampleBufferCreateForImageBuffer(NULL, pixels, right, NULL, 7, 0, &c), c);
	say_buffer("image, no format", CMIOSampleBufferCreateForImageBuffer(NULL, pixels, NULL, &timing, 7, 0, &c), c);
	say_buffer("marker", CMIOSampleBufferCreateNoDataMarker(NULL, 3, video, 8, 2, &marker), marker);
	say_buffer("marker without a format", CMIOSampleBufferCreateNoDataMarker(NULL, 3, NULL, 8, 2, &c), c);
	say_buffer("marker without a number", CMIOSampleBufferCreateNoDataMarker(NULL, 3, video, UINT64_MAX, 2, &c), c);
	say_buffer("marker, no out", CMIOSampleBufferCreateNoDataMarker(NULL, 3, video, 8, 2, NULL), NULL);

	CMSampleBufferRef plain = NULL;
	CMSampleBufferCreate(NULL, data, true, NULL, NULL, audio, 256, 1, &timing, 1, &sample, &plain);
	say_buffer("plain", 0, plain);
	printf("of nothing: %llu %u\n", CMIOSampleBufferGetSequenceNumber(NULL), CMIOSampleBufferGetDiscontinuityFlags(NULL));
	CMIOSampleBufferSetSequenceNumber(NULL, NULL, 1);
	CMIOSampleBufferSetDiscontinuityFlags(NULL, NULL, 1);
	CMSetAttachment(plain, kCMIOSampleBufferAttachmentKey_SequenceNumber, CFSTR("text"), kCMAttachmentMode_ShouldPropagate);
	say_buffer("not a number", 0, plain);
	CMIOSampleBufferSetSequenceNumber(NULL, plain, 1ull << 40);
	CMIOSampleBufferSetDiscontinuityFlags(NULL, plain, 0xffffffff);
	say_buffer("set", 0, plain);
	CMSetAttachment(b, CFSTR("other"), CFSTR("x"), kCMAttachmentMode_ShouldPropagate);
	CMSetAttachment(b, CFSTR("secret"), CFSTR("y"), kCMAttachmentMode_ShouldNotPropagate);
	STATUS(CMIOSampleBufferCopyNonRequiredAttachments(b, plain, kCMAttachmentMode_ShouldPropagate));
	say_buffer("copied", 0, plain);
	STATUS(CMIOSampleBufferCopyNonRequiredAttachments(b, plain, kCMAttachmentMode_ShouldNotPropagate));
	printf("secret %d\n", CMGetAttachment(plain, CFSTR("secret"), NULL) != NULL);
	STATUS(CMIOSampleBufferCopyNonRequiredAttachments(image, plain, kCMAttachmentMode_ShouldPropagate));
	STATUS(CMIOSampleBufferCopyNonRequiredAttachments(NULL, plain, 1));
	STATUS(CMIOSampleBufferCopyNonRequiredAttachments(b, NULL, 1));
	STATUS(CMIOSampleBufferCopySampleAttachments(b, plain));
	printf("none made %d\n", CMSampleBufferGetSampleAttachmentsArray(plain, false) == NULL);
	CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(CMSampleBufferGetSampleAttachmentsArray(b, true), 0), kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
	STATUS(CMIOSampleBufferCopySampleAttachments(b, plain));
	NSArray *samples = (__bridge NSArray *)CMSampleBufferGetSampleAttachmentsArray(plain, false);
	printf("%lu: %s %lu\n", samples.count, [samples[0] description].UTF8String, [samples[1] count]);
	STATUS(CMIOSampleBufferCopySampleAttachments(NULL, plain));
	STATUS(CMIOSampleBufferCopySampleAttachments(b, NULL));
}

/* --- stream clocks: only times in the past are posted, and only differences printed --- */

static double span(CFTypeRef clock, uint64_t from, uint64_t to)
{
	return CMTimeGetSeconds(CMTimeSubtract(CMIOStreamClockConvertHostTimeToDeviceTime(to, clock), CMIOStreamClockConvertHostTimeToDeviceTime(from, clock)));
}

static void test_clocks(void)
{
	CFTypeRef c;
	CMTime minimum = CMTimeMake(1, 10);
	const struct { CMTime minimum; UInt32 events, averages; } makes[] = {{kCMTimeInvalid, 10, 0}, {kCMTimeZero, 10, 0}, {kCMTimeIndefinite, 10, 0},
		{kCMTimePositiveInfinity, 10, 0}, {minimum, 0, 0}, {minimum, 0, 5}, {CMTimeMake(-1, 10), 1, 0}, {minimum, 1, 1}};
	for (int i = 0; i < 8; i++) {
		c = (void *)5;
		OSStatus r = CMIOStreamClockCreate(NULL, CFSTR("n"), "s", makes[i].minimum, makes[i].events, makes[i].averages, &c);
		printf("make %d: %d %d\n", i, (int)r, c != NULL);
		if (c) CFRelease(c);
	}
	STATUS(CMIOStreamClockCreate(NULL, CFSTR("n"), NULL, minimum, 3, 0, NULL));
	STATUS(CMIOStreamClockCreate(NULL, NULL, NULL, minimum, 1, 1, &c));
	SHOW((__bridge id)c);
	printf("a clock: %d\n", CFGetTypeID(c) == CMClockGetTypeID());
	STATUS(CMIOStreamClockPostTimingEvent(minimum, 1, 0, NULL));
	STATUS(CMIOStreamClockPostTimingEvent(minimum, 1, 0, CMClockGetHostTimeClock()));
	STATUS(CMIOStreamClockInvalidate(NULL));
	STATUS(CMIOStreamClockInvalidate(CMClockGetHostTimeClock()));
	CFRelease(c);

	mach_timebase_info_data_t base;
	mach_timebase_info(&base);
	uint64_t now = mach_absolute_time(), second = 1000000000ull * base.denom / base.numer;
	for (UInt32 events = 1; events < 5; events++) for (UInt32 averages = 0; averages < 4; averages++) {
		CFTypeRef other, cousin;
		CMIOStreamClockCreate(NULL, CFSTR("half"), "source", minimum, events, averages, &c);
		SHOW((__bridge id)c);
		printf("%u events, %u averages:", events, averages);
		for (int i = 0; i < 24; i++) {
			/* half speed, with some jitter */
			CMIOStreamClockPostTimingEvent(CMTimeMake(600 * i / 2 + 100 + i % 3, 600), now - (uint64_t)(40 - i) * second, false, c);
			double rate = 0;
			CMTime a, b;
			CMSyncGetRelativeRateAndAnchorTime(c, CMClockGetHostTimeClock(), &rate, &a, &b);
			printf(" %.5f/%.3f", rate, span(c, now, now + 10 * second));
		}
		printf("\n");
		CMIOStreamClockCreate(NULL, CFSTR("other"), "source", minimum, events, averages, &other);
		CMIOStreamClockCreate(NULL, CFSTR("cousin"), "elsewhere", minimum, events, averages, &cousin);
		printf("drift: host %d self %d same source %d another %d\n", CMClockMightDrift((CMClockRef)c, CMClockGetHostTimeClock()), CMClockMightDrift((CMClockRef)c, (CMClockRef)c),
			CMClockMightDrift((CMClockRef)c, (CMClockRef)other), CMClockMightDrift((CMClockRef)c, (CMClockRef)cousin));
		const struct { CMTime time; int seconds; Boolean resynchronize; } later[] = {{CMTimeMake(10, 600), 15, false}, {CMTimeMake(300, 600), 14, false}, {CMTimeMake(5000, 1000), 13, false},
			{CMTimeMake(9000, 1000), 12, true}, {kCMTimeInvalid, 11, true}, {kCMTimePositiveInfinity, 11, false}, {CMTimeMake(9500, 1000), 10, false}, {CMTimeMake(10100, 1000), 9, false}};
		for (int i = 0; i < 8; i++) {
			OSStatus r = CMIOStreamClockPostTimingEvent(later[i].time, now - (uint64_t)later[i].seconds * second, later[i].resynchronize, c);
			printf("later %d: %d %.3f\n", i, (int)r, span(c, now, now + 10 * second));
		}
		STATUS(CMIOStreamClockInvalidate(c));
		printf("drift: self %d same source %d %d\n", CMClockMightDrift((CMClockRef)c, (CMClockRef)c), CMClockMightDrift((CMClockRef)c, (CMClockRef)other), CMClockMightDrift((CMClockRef)other, (CMClockRef)c));
		STATUS(CMIOStreamClockPostTimingEvent(CMTimeMake(10700, 1000), now - 8 * second, false, c));
		STATUS(CMIOStreamClockInvalidate(c));
		CMClockInvalidate((CMClockRef)c);
		STATUS(CMIOStreamClockPostTimingEvent(CMTimeMake(11700, 1000), now - 7 * second, false, c));
		CFRelease(c);
		CFRelease(other);
		CFRelease(cousin);
	}
}

/* --- extensions --- */

typedef CMIOExtensionPropertyAttributes Attributes;
typedef CMIOExtensionPropertyState State;
typedef CMIOExtensionStreamCustomClockConfiguration ClockSettings;
typedef CMIOExtensionStreamFormat Format;
typedef CMIOExtensionScheduledOutput Output;
typedef CMIOExtensionStream Stream;
typedef CMIOExtensionDevice Device;
typedef CMIOExtensionProvider Provider;

@interface Source : NSObject <CMIOExtensionProviderSource, CMIOExtensionDeviceSource, CMIOExtensionStreamSource>
@end
@implementation Source
#define ASKED printf("  asked %s\n", sel_getName(_cmd))
- (NSArray *)formats { ASKED; return @[]; }
- (NSSet *)availableProperties { ASKED; return [NSSet set]; }
- (BOOL)connectClient:(CMIOExtensionClient *)c error:(NSError **)e { ASKED; return YES; }
- (void)disconnectClient:(CMIOExtensionClient *)c { ASKED; }
- (CMIOExtensionProviderProperties *)providerPropertiesForProperties:(NSSet *)p error:(NSError **)e { ASKED; return nil; }
- (BOOL)setProviderProperties:(CMIOExtensionProviderProperties *)p error:(NSError **)e { ASKED; return YES; }
- (CMIOExtensionDeviceProperties *)devicePropertiesForProperties:(NSSet *)p error:(NSError **)e { ASKED; return nil; }
- (BOOL)setDeviceProperties:(CMIOExtensionDeviceProperties *)p error:(NSError **)e { ASKED; return YES; }
- (CMIOExtensionStreamProperties *)streamPropertiesForProperties:(NSSet *)p error:(NSError **)e { ASKED; return nil; }
- (BOOL)setStreamProperties:(CMIOExtensionStreamProperties *)p error:(NSError **)e { ASKED; return YES; }
- (BOOL)authorizedToStartStreamForClient:(CMIOExtensionClient *)c { ASKED; return YES; }
- (BOOL)startStreamAndReturnError:(NSError **)e { ASKED; return YES; }
- (BOOL)stopStreamAndReturnError:(NSError **)e { ASKED; return YES; }
@end

static id keys(id object)
{
	NSKeyedArchiver *a = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
	[a encodeObject:object forKey:@"r"];
	NSDictionary *d = [NSPropertyListSerialization propertyListWithData:a.encodedData options:0 format:NULL error:NULL];
	NSMutableArray *all = [NSMutableArray new];
	for (id o in d[@"$objects"])
		[all addObject:[o isKindOfClass:NSDictionary.class] ? [[[o allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "] : o];
	return [all componentsJoinedByString:@"; "];
}

static id again(id object)
{
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:object requiringSecureCoding:YES error:NULL];
	id back = [NSKeyedUnarchiver unarchivedObjectOfClass:[object class] fromData:data error:NULL];
	return [NSString stringWithFormat:@"%@, equal %d", back, [object isEqual:back]];
}

static Attributes *limits(id min, id max, NSArray *valid, BOOL read_only) { return [Attributes propertyAttributesWithMinValue:min maxValue:max validValues:valid readOnly:read_only]; }

static CMFormatDescriptionRef video, audio;
static Format *format(CMFormatDescriptionRef f, CMTime max, CMTime min, NSArray *valid) { return [Format streamFormatWithFormatDescription:f maxFrameDuration:max minFrameDuration:min validFrameDurations:valid]; }

static ClockSettings *clock_settings(NSString *name, NSUUID *source, CMTime interval, uint32_t events, uint32_t averages)
{
	return [ClockSettings customClockConfigurationWithClockName:name sourceIdentifier:source getTimeCallMinimumInterval:interval numberOfEventsForRateSmoothing:events numberOfAveragesForRateSmoothing:averages];
}

static void test_values(void)
{
	SHOW([Attributes readOnlyPropertyAttribute]);
	SHOW(limits(@1, @5, nil, NO));
	SHOW(limits(@1, @5, @[@1, @2], YES));
	SHOW(limits(nil, nil, nil, NO));
	SHOW(limits(@1, @"x", nil, NO));
	SHOW(limits(@5, @1, nil, NO));
	SHOW(limits(@"a", nil, nil, NO));
	SHOW(limits([NSDate dateWithTimeIntervalSince1970:0], nil, nil, NO));
	SHOW(limits(nil, nil, @[], NO));
	SHOW(limits(nil, nil, @[@1, @"x"], NO));
	SHOW(limits(@1, nil, @[@"x"], NO));
	SHOW(limits(nil, nil, @[NSNull.null], NO));
	SHOW(limits(@{@"a" : @1}, @{}, nil, NO));
	SHOW(limits(@[@1], nil, nil, NO));
	printf("one read only object %d, equal to another %d, to a writable one %d\n", [Attributes readOnlyPropertyAttribute] == [Attributes readOnlyPropertyAttribute],
		[limits(nil, nil, nil, YES) isEqual:[Attributes readOnlyPropertyAttribute]], [limits(nil, nil, nil, NO) isEqual:[Attributes readOnlyPropertyAttribute]]);
	for (id value in @[@3, @"text", [NSData dataWithBytes:"ab" length:2], @{@"a" : @1}, @[@1], [NSDate dateWithTimeIntervalSince1970:0], [NSUUID UUID], NSNull.null, @YES])
		SHOW([State propertyStateWithValue:value]);
	SHOW([State propertyStateWithValue:nil]);
	SHOW([State propertyStateWithValue:@30 attributes:limits(@1, @5, nil, NO)]);
	SHOW([State propertyStateWithValue:@"x" attributes:limits(@1, @5, nil, NO)]);
	SHOW([State propertyStateWithValue:nil attributes:limits(@1, @5, nil, NO)]);
	SHOW([State propertyStateWithValue:@"x" attributes:[Attributes readOnlyPropertyAttribute]]);
	State *state = [State propertyStateWithValue:@3 attributes:limits(@1, @5, @[@1], YES)];
	SHOW(keys(state));
	SHOW(again(state));
	SHOW(keys([State propertyStateWithValue:nil]));
	SHOW(again([State propertyStateWithValue:nil]));
	SHOW(again([State propertyStateWithValue:@{@"k" : @[@1, @"s"]}]));
	printf("copy same %d equal %d; without attributes %d; attributes' copy same %d\n", [state copy] == state, [[state copy] isEqual:state], [state isEqual:[State propertyStateWithValue:@3]], [state.attributes copy] == state.attributes);

	NSUUID *u = [[NSUUID alloc] initWithUUIDString:@"01234567-0000-0000-0000-000000000001"];
	ClockSettings *s = clock_settings(@"clock", u, CMTimeMake(1, 10), 3, 4);
	SHOW(s);
	SHOW(keys(s));
	SHOW(clock_settings(nil, u, CMTimeMake(1, 10), 3, 4));
	SHOW(clock_settings(@"", nil, CMTimeMake(1, 10), 3, 4));
	SHOW(clock_settings(@"c", u, kCMTimeInvalid, 0, 4));
	SHOW(clock_settings(@"c", u, kCMTimeInvalid, 1, 0));
	printf("equal %d, by interval %d, by name %d, copy same %d\n", [s isEqual:clock_settings(@"clock", u, CMTimeMake(2, 20), 3, 4)], [s isEqual:clock_settings(@"clock", u, CMTimeMake(1, 20), 3, 4)], [s isEqual:clock_settings(@"cl", u, CMTimeMake(1, 10), 3, 4)], [s copy] == s);
	Output *o = [Output scheduledOutputWithSequenceNumber:7 hostTimeInNanoseconds:2500000000];
	SHOW(o);
	SHOW([Output scheduledOutputWithSequenceNumber:UINT64_MAX hostTimeInNanoseconds:123456789012345]);
	SHOW(keys(o));
	SHOW(again(o));

	CMVideoFormatDescriptionCreate(NULL, '420v', 640, 480, NULL, &video);
	AudioStreamBasicDescription pcm = {48000, 'lpcm', 9, 4, 1, 4, 1, 32, 0};
	CMAudioFormatDescriptionCreate(NULL, &pcm, 0, NULL, 0, NULL, NULL, &audio);
	NSDictionary *slow = CFBridgingRelease(CMTimeCopyAsDictionary(CMTimeMake(1, 30), NULL)), *fast = CFBridgingRelease(CMTimeCopyAsDictionary(CMTimeMake(1, 60), NULL));
	Format *f = format(video, CMTimeMake(1, 30), CMTimeMake(1, 60), @[slow, fast]);
	SHOW(f);
	SHOW(format(NULL, CMTimeMake(1, 30), CMTimeMake(1, 60), nil));
	SHOW(format(video, CMTimeMake(1, 60), CMTimeMake(1, 30), nil));
	SHOW(format(video, kCMTimeInvalid, kCMTimeInvalid, nil));
	SHOW(format(video, CMTimeMake(1, 30), kCMTimeInvalid, nil));
	SHOW(format(video, kCMTimeZero, CMTimeMake(1, 60), nil));
	SHOW(format(video, CMTimeMake(1, 30), kCMTimeZero, nil));
	SHOW(format(audio, kCMTimeInvalid, kCMTimeInvalid, @[]).validFrameDurations);
	SHOW(keys(f));
	printf("equal %d, without durations %d, other format %d, copy same %d equal %d\n", [f isEqual:format(video, CMTimeMake(2, 60), CMTimeMake(1, 60), @[slow, fast])], [f isEqual:format(video, CMTimeMake(1, 30), CMTimeMake(1, 60), nil)],
		[f isEqual:format(audio, CMTimeMake(1, 30), CMTimeMake(1, 60), @[slow, fast])], [f copy] == f, [[f copy] isEqual:f]);
	SHOW(limits(f, @1, nil, NO));
}

static void say_states(NSDictionary *states)
{
	printf("%s", states ? "" : "nil");
	for (id k in [states.allKeys sortedArrayUsingSelector:@selector(compare:)])
		printf("  %s: %s\n", [k UTF8String], [states[k] description].UTF8String);
	printf("\n");
}

static void test_property_sets(void)
{
	CMIOExtensionDeviceProperties *d = [CMIOExtensionDeviceProperties devicePropertiesWithDictionary:@{}];
	SHOW(d);
	SHOW(d.model);
	d.model = @"M";
	d.suspended = @1;
	d.transportType = @7;
	d.linkedCoreAudioDeviceUID = @"uid";
	say_states(d.propertiesDictionary);
	printf("%s %s %s %s\n", d.model.UTF8String, d.suspended.stringValue.UTF8String, d.transportType.stringValue.UTF8String, d.linkedCoreAudioDeviceUID.UTF8String);
	d.model = nil;
	d.suspended = (NSNumber *)@"text";
	[d setPropertyState:[State propertyStateWithValue:@"x"] forProperty:@"custom"];
	[d setPropertyState:[State propertyStateWithValue:@3] forProperty:CMIOExtensionPropertyDeviceLinkedCoreAudioDeviceUID];
	say_states(d.propertiesDictionary);
	SHOW(d.linkedCoreAudioDeviceUID);
	[d setPropertyState:nil forProperty:@"custom"];
	say_states(d.propertiesDictionary);
	NSDictionary *none = nil;
	d.propertiesDictionary = none;
	d.model = @"lost";
	say_states(d.propertiesDictionary);
	d.propertiesDictionary = @{CMIOExtensionPropertyDeviceModel : [State propertyStateWithValue:@"new"]};
	SHOW(d.model);
	SHOW([CMIOExtensionDeviceProperties devicePropertiesWithDictionary:none].propertiesDictionary);

	CMIOExtensionStreamProperties *s = [CMIOExtensionStreamProperties streamPropertiesWithDictionary:@{}];
	s.activeFormatIndex = @1;
	s.frameDuration = @{@"a" : @1};
	s.maxFrameDuration = @{@"b" : @1};
	s.sinkBufferQueueSize = @2;
	s.sinkBuffersRequiredForStartup = @3;
	s.sinkBufferUnderrunCount = @4;
	s.sinkEndOfData = @5;
	say_states(s.propertiesDictionary);
	printf("%s %lu %lu %s %s %s %s\n", s.activeFormatIndex.stringValue.UTF8String, s.frameDuration.count, s.maxFrameDuration.count, s.sinkBufferQueueSize.stringValue.UTF8String,
		s.sinkBuffersRequiredForStartup.stringValue.UTF8String, s.sinkBufferUnderrunCount.stringValue.UTF8String, s.sinkEndOfData.stringValue.UTF8String);
	s.frameDuration = nil;
	s.sinkEndOfData = nil;
	printf("%lu left\n", s.propertiesDictionary.count);

	CMIOExtensionProviderProperties *p = [CMIOExtensionProviderProperties providerPropertiesWithDictionary:@{}];
	p.name = @"N";
	p.manufacturer = @"Ma";
	say_states(p.propertiesDictionary);
	printf("%s %s\n", p.name.UTF8String, p.manufacturer.UTF8String);
}

static Stream *stream(NSString *name, NSUUID *u, int direction, int clock, id source) { return [Stream streamWithLocalizedName:name streamID:u direction:direction clockType:clock source:source]; }
static Device *device(NSString *name, NSUUID *u, NSString *legacy, id source) { return [Device deviceWithLocalizedName:name deviceID:u legacyDeviceID:legacy source:source]; }

static void test_provider(void)
{
	Source *source = [Source new];
	NSUUID *u[5];
	for (int i = 0; i < 5; i++)
		u[i] = [[NSUUID alloc] initWithUUIDString:[NSString stringWithFormat:@"01234567-0000-0000-0000-00000000000%d", i]];
	ClockSettings *clock = clock_settings(@"clock", u[0], CMTimeMake(1, 10), 3, 4), *no_clock = nil;
	Stream *no_stream = nil;
	Device *no_device = nil;

	dispatch_queue_t client_queue = dispatch_queue_create("clients", NULL);
	Provider *p = [Provider providerWithSource:source clientQueue:client_queue];
	SHOW(p);
	printf("queue kept %d, source kept %d, clients %lu, devices %lu\n", p.clientQueue == client_queue, p.source == (id)source, p.connectedClients.count, p.devices.count);

	SHOW(stream(@"s", u[1], 0, 0, source));
	SHOW(stream(nil, u[1], 0, 0, source));
	SHOW(stream(@"s", nil, 0, 0, source));
	SHOW(stream(@"s", u[1], 0, 0, nil));
	SHOW(stream(@"s", u[1], 5, 9, source));
	SHOW(stream(@"s", u[1], 0, CMIOExtensionStreamClockTypeCustom, source));
	SHOW([Stream streamWithLocalizedName:@"s" streamID:u[1] direction:1 customClockConfiguration:no_clock source:source]);
	Stream *first = stream(@"first", u[1], 0, 1, source), *second = stream(@"second", u[2], 0, 0, source), *twin = stream(@"twin", u[1], 0, 0, source);
	Stream *sink = [Stream streamWithLocalizedName:@"sink" streamID:u[3] direction:CMIOExtensionStreamDirectionSink customClockConfiguration:clock source:source];
	printf("clock types %ld %ld, settings %d %d, direction %ld, clients %lu\n", (long)first.clockType, (long)sink.clockType, first.customClockConfiguration == nil, [sink.customClockConfiguration isEqual:clock], (long)sink.direction, sink.streamingClients.count);

	SHOW(device(nil, nil, nil, nil));
	Device *a = device(@"a", u[1], nil, source), *b = device(@"b", u[2], @"old", source), *same = device(@"same", u[1], nil, source);
	printf("legacy %s %s\n", a.legacyDeviceID.UTF8String ?: "nil", b.legacyDeviceID.UTF8String);
	ASK([a addStream:first error:&error]);
	ASK([a addStream:first error:&error]);
	ASK([a addStream:no_stream error:&error]);
	ASK([a addStream:(Stream *)@"x" error:&error]);
	ASK([a removeStream:second error:&error]);
	ASK([a removeStream:no_stream error:&error]);
	ASK([b addStream:twin error:&error]);
	SHOW(a.streams);
	ASK([p addDevice:a error:&error]);
	ASK([p addDevice:a error:&error]);
	ASK([p addDevice:no_device error:&error]);
	ASK([p addDevice:same error:&error]);
	ASK([p addDevice:b error:&error]);
	SHOW(p.devices);
	ASK([a addStream:twin error:&error]);
	ASK([a addStream:second error:&error]);
	SHOW(a.streams);
	ASK([b removeStream:twin error:&error]);
	ASK([p addDevice:b error:&error]);
	ASK([b addStream:twin error:&error]);
	ASK([b addStream:sink error:&error]);
	ASK([a removeStream:first error:&error]);
	ASK([b addStream:twin error:&error]);
	SHOW(p.devices);
	ASK([p removeDevice:same error:&error]);
	ASK([p removeDevice:no_device error:&error]);
	ASK([p removeDevice:a error:&error]);
	ASK([p removeDevice:a error:&error]);
	ASK([a removeStream:second error:&error]);
	ASK([p addDevice:same error:&error]);
	SHOW(p.devices);

	[p notifyPropertiesChanged:@{CMIOExtensionPropertyProviderName : [State propertyStateWithValue:@"x"]}];
	[b notifyPropertiesChanged:@{@"4cc_x" : [State propertyStateWithValue:@"x"]}];
	[sink notifyPropertiesChanged:@{}];
	[sink notifyScheduledOutputChanged:[Output scheduledOutputWithSequenceNumber:1 hostTimeInNanoseconds:1]];

	CMSampleTimingInfo timing = {CMTimeMake(1, 30), CMTimeMake(5, 30), kCMTimeInvalid};
	CMFormatDescriptionRef metadata;
	CMFormatDescriptionCreate(NULL, kCMMediaType_Metadata, 'mebx', NULL, &metadata);
	for (int i = 0; i < 8; i++) {
		CMSampleBufferRef buffer;
		CMSampleBufferCreate(NULL, NULL, true, NULL, NULL, i > 5 ? metadata : i & 1 ? audio : video, 1, 1, &timing, 0, NULL, &buffer);
		if (i == 3)
			CMIOSampleBufferSetDiscontinuityFlags(NULL, buffer, 0x40);
		[twin sendSampleBuffer:buffer discontinuity:i hostTimeInNanoseconds:(uint64_t)(i / 2) * 1000];
		say_buffer("sent", 0, buffer);
		CFRelease(buffer);
	}
	CMSampleBufferRef nothing = NULL;
	SHOW(([sink sendSampleBuffer:nothing discontinuity:0 hostTimeInNanoseconds:0], @"sent"));
	CMIOExtensionClient *nobody = nil;
	SHOW(([twin consumeSampleBufferFromClient:nobody completionHandler:^(CMSampleBufferRef s, uint64_t n, CMIOExtensionStreamDiscontinuityFlags d, BOOL more, NSError *e) { (void)s, (void)n, (void)d, (void)more, (void)e; }], @"asked"));
	[sink consumeSampleBufferFromClient:nobody completionHandler:^(CMSampleBufferRef s, uint64_t n, CMIOExtensionStreamDiscontinuityFlags d, BOOL more, NSError *e) {
		printf("consumed %d %llu %u %d %s %ld %s\n", s != NULL, n, (unsigned)d, more, e.domain.UTF8String, (long)e.code, e.localizedDescription.UTF8String);
	}];
	dispatch_sync(client_queue, ^{});
	usleep(100000);
	dispatch_sync(client_queue, ^{});

	Provider *none = nil;
	SHOW(([Provider startServiceWithProvider:none], @"started"));
	SHOW(([Provider startServiceWithProvider:p], @"started"));
	SHOW(([Provider stopServiceWithProvider:none], @"stopped"));
	/* Last: in Apple's the refused one takes the first one's place away. */
	SHOW([Provider providerWithSource:source clientQueue:nil]);
}

int main(void)
{
	@autoreleasepool {
		setvbuf(stdout, NULL, _IOLBF, 0);
		Dl_info info;
		dladdr((void *)CMIOObjectShow, &info);
		printf("%s\n", info.dli_fname);
		test_properties();
		test_listeners();
		test_buffers();
		test_clocks();
		test_values();
		test_property_sets();
		test_provider();
	}
	return 0;
}
