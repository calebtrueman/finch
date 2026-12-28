/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Apple events between processes that find each other through finch-appleeventsd: by process
 * ID, bundle identifier, process serial number and URL; HIToolbox's Carbon events for them;
 * Foundation's NSAppleEventManager; and an app Launch Services opens, new and running, whose
 * delegate hears of it. It starts a server under a name of its own, so on a Mac nothing here
 * reaches the Mac's own (tools/host-tests.sh, appleevents-finch-test.expected):
 *
 *   finch-appleevents-finch-test WINDOWSERVER APPLEEVENTSD
 *   finch-appleevents-finch-test WINDOWSERVER system    the system's finch-appleeventsd
 *                                                       (tools/vm/test-appleevents.sh)
 *
 * The other processes are this program again, or a copy of it in an app bundle.
 */
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;
static const char *logPath;

static void
say(NSString *format, ...)
{
	va_list args;
	va_start(args, format);
	NSString *s = [[[NSString alloc] initWithFormat:format arguments:args] stringByAppendingString:@"\n"];
	va_end(args);
	int fd = open(logPath, O_WRONLY | O_APPEND | O_CREAT, 0644);
	write(fd, s.UTF8String, strlen(s.UTF8String));
	close(fd);
}

/* What the other processes said, when they've said `lines` things (or 10 seconds passed). */
static void
heard(int lines)
{
	NSString *s = nil;
	for (int i = 0; i < 1000; i++) {
		s = [NSString stringWithContentsOfFile:@(logPath) encoding:NSUTF8StringEncoding error:nil];
		if ((int)[s componentsSeparatedByString:@"\n"].count > lines)
			break;
		[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	}
	usleep(100000);
	s = [NSString stringWithContentsOfFile:@(logPath) encoding:NSUTF8StringEncoding error:nil];
	for (NSString *line in [s componentsSeparatedByString:@"\n"])
		if (line.length)
			printf("  | %s\n", line.UTF8String);
	truncate(logPath, 0);
}

/* --- the tool that handles events on its run loop --- */

@interface Tool : NSObject
@end

@implementation Tool {
	NSAppleEventManagerSuspensionID _suspended;
}

- (void)handle:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply
{
	SInt32 v = [event paramDescriptorForKeyword:keyDirectObject].int32Value;
	pid_t sender = [event attributeDescriptorForKeyword:keySenderPIDAttr].int32Value;
	uid_t uid = (uid_t)[event attributeDescriptorForKeyword:keySenderEUIDAttr].int32Value;
	say(@"tool: %d, main thread %d, from its parent %d, same user %d, reply wanted %d", v, [NSThread isMainThread], sender == getppid(),
	    uid == geteuid(), reply.descriptorType == typeAppleEvent);
	if (v == 2) { /* a forged sender: only the kernel's counts */
		say(@"tool: claims pid 1: %d", [event attributeDescriptorForKeyword:keySenderPIDAttr].int32Value == 1);
	} else if (v == 3) {
		NSAppleEventManager *m = [NSAppleEventManager sharedAppleEventManager];
		_suspended = [m suspendCurrentAppleEvent];
		say(@"tool: suspended %d, current %d, its event %d", _suspended != NULL, m.currentAppleEvent != nil,
		    [[m appleEventForSuspensionID:_suspended] paramDescriptorForKeyword:keyDirectObject].int32Value);
		[self performSelector:@selector(resume) withObject:nil afterDelay:0.2];
		return;
	} else if (v == 4) {
		_exit(0);
	} else if (v == 5) {
		sleep(2);
	} else if (v == 7) { /* (not compared with macOS, whose sender can wait for ever once the timer is reset) */
		int errors = 0;
		for (int i = 0; i < 3; i++) {
			usleep(300000);
			errors += AEResetTimer(reply.aeDesc) != noErr;
		}
		say(@"tool: asked for time three times, errors %d", errors);
	}
	if (reply.descriptorType == typeAppleEvent)
		[reply setParamDescriptor:[NSAppleEventDescriptor descriptorWithInt32:v * 10] forKeyword:keyDirectObject];
}

- (void)resume
{
	NSAppleEventManager *m = [NSAppleEventManager sharedAppleEventManager];
	[m setCurrentAppleEventAndReplyEventWithSuspensionID:_suspended];
	say(@"tool: current again %d", [m.currentAppleEvent paramDescriptorForKeyword:keyDirectObject].int32Value);
	[[m replyAppleEventForSuspensionID:_suspended] setParamDescriptor:[NSAppleEventDescriptor descriptorWithInt32:33]
	                                                       forKeyword:keyDirectObject];
	[m resumeWithSuspensionID:_suspended];
	say(@"tool: resumed, current %d", m.currentAppleEvent != nil);
}

@end

static int
tool(void)
{
	static Tool *t;
	t = [Tool new];
	[[NSAppleEventManager sharedAppleEventManager] setEventHandler:t andSelector:@selector(handle:reply:) forEventClass:'Fnch' andEventID:'test'];
	say(@"tool: ready");
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:30]];
	return 0;
}

/* --- the one that takes them from the Carbon event queue --- */

static OSErr
carbon_handler(const AppleEvent *event, AppleEvent *reply, SRefCon refcon)
{
	say(@"carbon: handler %s", (const char *)refcon);
	SInt32 v = 77;
	if (reply->descriptorType != typeNull)
		AEPutParamPtr(reply, keyDirectObject, typeSInt32, &v, sizeof v);
	return noErr;
}

static int
carbon(void)
{
	static const EventTypeSpec type = {kEventClassAppleEvent, kEventAppleEvent};
	AEInstallEventHandler(kCoreEventClass, kAEOpenApplication, NewAEEventHandlerUPP(carbon_handler), (SRefCon) "open", false);
	AEInstallEventHandler('Fnch', 'test', NewAEEventHandlerUPP(carbon_handler), (SRefCon) "test", false);
	for (int i = 0; i < 2; i++) {
		EventRef e = NULL;
		OSStatus r = ReceiveNextEvent(1, &type, 10, true, &e);
		AEEventID eid = 0;
		if (r) {
			say(@"carbon: receive %d", (int)r);
			return 1;
		}
		GetEventParameter(e, kEventParamAEEventID, typeType, NULL, sizeof eid, NULL, &eid);
		say(@"carbon: received %@", NSFileTypeForHFSTypeCode(eid));
		r = AEProcessEvent(e);
		say(@"carbon: processed %d, again %d", (int)r, (int)AEProcessEvent(e));
		ReleaseEvent(e);
	}
	/* and now nobody asks for them */
	say(@"carbon: run loop");
	CFRunLoopRunInMode(kCFRunLoopDefaultMode, 5, true);
	CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.5, false);
	return 0;
}

/* --- the app --- */

@interface Delegate : NSObject <NSApplicationDelegate>
@end

@implementation Delegate

- (void)applicationWillFinishLaunching:(NSNotification *)n { say(@"app: will finish launching"); }

- (void)applicationDidFinishLaunching:(NSNotification *)n
{
	say(@"app: did finish launching, default launch %d, arguments %d", [n.userInfo[NSApplicationLaunchIsDefaultLaunchKey] boolValue],
	    (int)NSProcessInfo.processInfo.arguments.count - 1);
}

- (BOOL)applicationShouldOpenUntitledFile:(NSApplication *)a
{
	say(@"app: untitled");
	return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)a hasVisibleWindows:(BOOL)visible
{
	say(@"app: reopen, visible windows %d", visible);
	return NO;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)a
{
	static int asked;
	say(@"app: should terminate");
	if (asked++)
		return NSTerminateNow;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{ [NSApp replyToApplicationShouldTerminate:NO]; });
	return NSTerminateLater;
}

- (void)applicationWillTerminate:(NSNotification *)n { say(@"app: will terminate"); }

@end

@interface URLDelegate : Delegate
@end

@implementation URLDelegate
- (void)application:(NSApplication *)a openURLs:(NSArray<NSURL *> *)urls
{
	NSMutableArray *names = [NSMutableArray array];
	for (NSURL *u in urls)
		[names addObject:u.isFileURL ? u.lastPathComponent : u.absoluteString];
	say(@"app: open URLs %@", [names componentsJoinedByString:@" "]);
}
@end

@interface FileDelegate : Delegate
@end

@implementation FileDelegate
- (void)application:(NSApplication *)a openFiles:(NSArray<NSString *> *)files
{
	say(@"app: open files %@", [[files valueForKey:@"lastPathComponent"] componentsJoinedByString:@" "]);
	[a performSelector:@selector(finchReply) withObject:nil afterDelay:0.1];
}
@end

@implementation NSApplication (Reply)
- (void)finchReply { [self replyToOpenOrPrint:NSApplicationDelegateReplyCancel]; }
@end

static int
app(void)
{
	static Delegate *d;
	d = getenv("FINCH_AE_FILES") ? [FileDelegate new] : [URLDelegate new];
	[NSApplication sharedApplication];
	[NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
	NSApp.delegate = d;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ _exit(3); });
	[NSApp run];
	return 0;
}

/* --- this side --- */

static NSAppleEventDescriptor *
event_to(NSAppleEventDescriptor *target, AEEventClass cls, AEEventID eid)
{
	return [NSAppleEventDescriptor appleEventWithEventClass:cls eventID:eid targetDescriptor:target returnID:kAutoGenerateReturnID
	                                          transactionID:kAnyTransactionID];
}

static void
ask(const char *name, NSAppleEventDescriptor *target, SInt32 v, NSAppleEventSendOptions options, double timeout)
{
	NSAppleEventDescriptor *e = event_to(target, 'Fnch', 'test');
	[e setParamDescriptor:[NSAppleEventDescriptor descriptorWithInt32:v] forKeyword:keyDirectObject];
	if (v == 2)
		[e setAttributeDescriptor:[NSAppleEventDescriptor descriptorWithInt32:1] forKeyword:keySenderPIDAttr];
	NSError *error = nil;
	NSAppleEventDescriptor *reply = [e sendEventWithOptions:options timeout:timeout error:&error];
	printf("%s: reply %d, error %d\n", name, [reply paramDescriptorForKeyword:keyDirectObject].int32Value, (int)error.code);
}

static pid_t
start(const char *self, const char *mode, int lines)
{
	char *args[] = {(char *)self, (char *)mode, NULL};
	pid_t pid = 0;
	posix_spawn(&pid, self, NULL, NULL, args, environ);
	heard(lines);
	return pid;
}

static void
queued(NSAppleEventDescriptor *target)
{
	AEInstallEventHandler(kCoreEventClass, kAEAnswer, NewAEEventHandlerUPP(carbon_handler), (SRefCon) "the reply", false);
	NSAppleEventDescriptor *e = event_to(target, 'Fnch', 'test');
	[e setParamDescriptor:[NSAppleEventDescriptor descriptorWithInt32:6] forKeyword:keyDirectObject];
	AppleEvent reply = {typeNull, NULL};
	printf("queued: %d, reply now %d\n", (int)AESendMessage(e.aeDesc, &reply, kAEQueueReply, 300), reply.descriptorType != typeNull);
	heard(2);
}

static void
permission(const char *name, NSAppleEventDescriptor *target)
{
	printf("%s: may automate %d\n", name, (int)AEDeterminePermissionToAutomateTarget(target.aeDesc, 'Fnch', 'test', true));
}

static void
tools(const char *self)
{
	printf("== a tool\n");
	pid_t pid = start(self, "tool", 1);
	NSAppleEventDescriptor *target = [NSAppleEventDescriptor descriptorWithProcessIdentifier:pid];
	ask("wait", target, 1, NSAppleEventSendWaitForReply, 5);
	heard(1);
	ask("no reply", target, 1, NSAppleEventSendNoReply, 5);
	heard(1);
	ask("forged sender", target, 2, NSAppleEventSendWaitForReply, 5);
	heard(2);
	ask("suspended", target, 3, NSAppleEventSendWaitForReply, 5);
	heard(4);
	ProcessSerialNumber psn = {1, (UInt32)pid};
	ask("serial number", [NSAppleEventDescriptor descriptorWithDescriptorType:typeProcessSerialNumber bytes:&psn length:sizeof psn], 1,
	    NSAppleEventSendWaitForReply, 5);
	heard(1);
	queued(target);
	permission("the tool", target);
	ask("asks for time", target, 7, NSAppleEventSendWaitForReply, 0.5);
	heard(2);
	ask("too slow", target, 5, NSAppleEventSendWaitForReply, 0.5);
	heard(1);
	ask("dies", target, 4, NSAppleEventSendWaitForReply, 5);
	heard(1);
	waitpid(pid, NULL, 0);
	usleep(200000);
	ask("gone", target, 1, NSAppleEventSendWaitForReply, 5);
	permission("gone", target);
	ask("no such bundle", [NSAppleEventDescriptor descriptorWithBundleIdentifier:@"org.finch.nosuch"], 1, NSAppleEventSendWaitForReply, 5);

	printf("== the Carbon event queue\n");
	pid = start(self, "carbon", 3);
	target = [NSAppleEventDescriptor descriptorWithProcessIdentifier:pid];
	ask("received", target, 1, NSAppleEventSendWaitForReply, 5);
	heard(4);
	ask("dispatched", target, 1, NSAppleEventSendWaitForReply, 5);
	heard(1);
	waitpid(pid, NULL, 0);
}

static NSURL *
make_app(NSString *root, const char *self)
{
	NSString *path = [root stringByAppendingPathComponent:@"Catcher.app"], *macos = [path stringByAppendingPathComponent:@"Contents/MacOS"];
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:macos withIntermediateDirectories:YES attributes:nil error:nil];
	[@{
		@"CFBundleIdentifier" : @"org.finch.test.catcher",
		@"CFBundleExecutable" : @"catcher",
		@"CFBundleName" : @"Catcher",
		@"CFBundlePackageType" : @"APPL",
		@"LSUIElement" : @YES,
	} writeToFile:[path stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:NO];
	[fm copyItemAtPath:@(self) toPath:[macos stringByAppendingPathComponent:@"catcher"] error:nil];
	return [NSURL fileURLWithPath:path];
}

static OSStatus
ls_open(NSURL *app, NSArray *urls)
{
	LSLaunchURLSpec spec = {.appURL = (__bridge CFURLRef)app, .itemURLs = (__bridge CFArrayRef)urls,
		.launchFlags = kLSLaunchDefaults | kLSLaunchDontSwitch};
	return LSOpenFromURLSpec(&spec, NULL);
}

static NSRunningApplication *
ws_open(NSURL *app, NSArray *urls)
{
	__block NSRunningApplication *running;
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	NSWorkspaceOpenConfiguration *c = [NSWorkspaceOpenConfiguration configuration];
	c.activates = NO;
	void (^then)(NSRunningApplication *, NSError *) = ^(NSRunningApplication *a, NSError *e) {
		if (e)
			printf("error %s\n", e.description.UTF8String);
		running = a;
		dispatch_semaphore_signal(done);
	};
	if (urls)
		[NSWorkspace.sharedWorkspace openURLs:urls withApplicationAtURL:app configuration:c completionHandler:then];
	else
		[NSWorkspace.sharedWorkspace openApplicationAtURL:app configuration:c completionHandler:then];
	dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
	return running;
}

static void
quit(NSAppleEventDescriptor *target)
{
	NSError *error = nil;
	[event_to(target, kCoreEventClass, kAEQuitApplication) sendEventWithOptions:NSAppleEventSendWaitForReply timeout:5 error:&error];
	printf("quit: error %d\n", (int)error.code);
}

static void
apps(NSString *root, const char *self)
{
	NSURL *url = make_app(root, self);
	NSString *one = [root stringByAppendingPathComponent:@"one.txt"], *two = [root stringByAppendingPathComponent:@"two é.txt"];
	[@"1" writeToFile:one atomically:NO encoding:NSUTF8StringEncoding error:nil];
	[@"2" writeToFile:two atomically:NO encoding:NSUTF8StringEncoding error:nil];
	NSArray *files = @[ [NSURL fileURLWithPath:one], [NSURL fileURLWithPath:two] ];
	NSAppleEventDescriptor *target = [NSAppleEventDescriptor descriptorWithBundleIdentifier:@"org.finch.test.catcher"];

	printf("== an app, launched with files by Launch Services\n");
	printf("open %d\n", (int)ls_open(url, files));
	heard(3);
	printf("open again %d\n", (int)ls_open(url, @[]));
	heard(1);
	printf("open a file and a URL %d\n", (int)ls_open(url, @[ files[0], [NSURL URLWithString:@"finch-test://hello?a=b"] ]));
	heard(2);
	quit(target);
	heard(1);
	quit(target);
	heard(2);

	printf("== launched with nothing by NSWorkspace\n");
	NSRunningApplication *a = ws_open(url, nil);
	heard(3);
	ws_open(url, nil);
	heard(1);
	ws_open(url, files);
	heard(1);
	printf("terminate %d\n", [a terminate]);
	heard(1);
	printf("terminate %d\n", [a terminate]);
	heard(2);
	for (int i = 0; i < 500 && !a.terminated; i++)
		[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	printf("terminated %d\n", a.terminated);

	printf("== a delegate that opens files and answers later\n");
	setenv("FINCH_AE_FILES", "1", 1);
	a = ws_open(url, @[ files[0] ]);
	heard(3);
	NSAppleEventDescriptor *open = event_to([NSAppleEventDescriptor descriptorWithProcessIdentifier:a.processIdentifier], kCoreEventClass,
	    kAEOpenDocuments);
	[open setParamDescriptor:[NSAppleEventDescriptor descriptorWithFileURL:files[1]] forKeyword:keyDirectObject];
	NSError *error = nil;
	[open sendEventWithOptions:NSAppleEventSendWaitForReply timeout:5 error:&error];
	printf("cancelled: error %d\n", (int)error.code);
	heard(1);
	NSAppleEventDescriptor *web = event_to([NSAppleEventDescriptor descriptorWithProcessIdentifier:a.processIdentifier], kInternetEventClass,
	    kAEGetURL);
	[web setParamDescriptor:[NSAppleEventDescriptor descriptorWithString:@"finch-test://x"] forKeyword:keyDirectObject];
	error = nil;
	[web sendEventWithOptions:NSAppleEventSendWaitForReply timeout:5 error:&error];
	printf("a URL it can't open: error %d\n", (int)error.code);
	[a forceTerminate];
}

/* A process makes itself known to Launch Services, as WebKit's do, and its names agree. */
static void
check_in(void)
{
	extern CFDictionaryRef _LSApplicationCheckIn(int session, CFDictionaryRef info) __attribute__((weak_import));
	extern CFTypeRef _LSGetCurrentApplicationASN(void) __attribute__((weak_import));
	extern Boolean _LSASNExtractHighAndLowParts(CFTypeRef asn, UInt32 *high, UInt32 *low) __attribute__((weak_import));
	NSDictionary *known = CFBridgingRelease(_LSApplicationCheckIn(-2, (__bridge CFDictionaryRef)@{@"CFBundleIdentifier" : @"org.finch.test.said"}));
	ProcessSerialNumber psn = {0, 0}, mine = {0, 0};
	pid_t pid = 0;

	printf("== check-in\nidentifier %s, pid %d\n", [known[@"CFBundleIdentifier"] UTF8String], [known[@"pid"] intValue] == getpid());
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	_LSASNExtractHighAndLowParts(_LSGetCurrentApplicationASN(), &psn.highLongOfPSN, &psn.lowLongOfPSN);
	GetProcessForPID(getpid(), &mine);
	printf("serial number agrees %d, leads back %d\n", !memcmp(&psn, &mine, sizeof psn), GetProcessPID(&psn, &pid) == noErr && pid == getpid());
#pragma clang diagnostic pop
}

int
main(int argc, char **argv)
{
	@autoreleasepool {
		setvbuf(stdout, NULL, _IOLBF, 0);
		logPath = getenv("FINCH_AE_LOG");
		if (logPath && !strcmp(getprogname(), "catcher"))
			return app();
		if (logPath && argc == 2)
			return !strcmp(argv[1], "tool") ? tool() : carbon();

		/* (Apple's has no such function, and none of this would work) */
		printf("Finch's AE: %d\n", dlsym(RTLD_DEFAULT, "_FinchAEAvailable") != NULL);
		NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-ae.%d", getpid()]];
		[[NSFileManager defaultManager] createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
		NSString *log = [root stringByAppendingPathComponent:@"log"];
		setenv("FINCH_AE_LOG", log.fileSystemRepresentation, 1);
		logPath = getenv("FINCH_AE_LOG");
		char self[PATH_MAX];
		uint32_t size = sizeof self;
		_NSGetExecutablePath(self, &size);

		pid_t windows = 0, events = 0;
		char sock[64], service[64];
		snprintf(sock, sizeof sock, "/tmp/finch-ae-ws.%d", getpid());
		if (argc == 3) {
			setenv("FINCH_WINDOWSERVER_SOCKET", sock, 1);
			char *w[] = {argv[1], "--headless", "--size", "800x600", NULL};
			int failed = posix_spawn(&windows, argv[1], NULL, NULL, w, environ);
			if (strcmp(argv[2], "system")) {
				snprintf(service, sizeof service, "org.finch.test.appleeventsd.%d", getpid());
				setenv("FINCH_APPLEEVENTSD", service, 1);
				char *e[] = {argv[2], "--service", service, NULL};
				failed |= posix_spawn(&events, argv[2], NULL, NULL, e, environ);
			}
			if (failed) {
				printf("can't start the servers\n");
				return 1;
			}
			usleep(500000);
		}
		tools(self);
		apps(root, self);
		check_in();
		if (windows)
			kill(windows, SIGTERM);
		if (events)
			kill(events, SIGTERM);
		unlink(sock);
		[[NSFileManager defaultManager] removeItemAtPath:root error:nil];
	}
	return 0;
}
