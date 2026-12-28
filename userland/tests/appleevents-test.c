/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Apple events, compared with Apple's (tools/host-tests.sh): the flattened form of descriptors,
 * events a process sends itself, suspended and resumed ones, and events between two processes,
 * this program and a copy of itself, which hands its port over under a bootstrap name of the
 * test's own. Every send says never to ask for consent, and none goes to another program.
 * How the processes of a system find each other is Finch's own: appleevents-finch-test.m.
 */
#include <limits.h>
#include <mach-o/dyld.h>
#include <Carbon/Carbon.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

extern char **environ;
#define SEND_OPTIONS (kAEDoNotPromptForUserConsent | kAENeverInteract)

/* An event or a reply without the attributes AE adds: class, ID and parameters. */
static const char *
text(const AppleEvent *e)
{
	static char s[4][512];
	static int n;
	char *out = s[n++ % 4];
	AEEventClass cls = 0;
	AEEventID eid = 0;
	Size size;
	DescType type;
	long count = 0;

	if (e->descriptorType == typeNull)
		return "none";
	AEGetAttributePtr(e, keyEventClassAttr, typeType, &type, &cls, sizeof cls, &size);
	AEGetAttributePtr(e, keyEventIDAttr, typeType, &type, &eid, sizeof eid, &size);
	cls = CFSwapInt32HostToBig(cls), eid = CFSwapInt32HostToBig(eid);
	int at = snprintf(out, 512, "%.4s/%.4s", (char *)&cls, (char *)&eid);
	AECountItems(e, &count);
	for (long i = 1; i <= count && at < 450; i++) {
		AEKeyword key;
		SInt32 v = 0;
		if (AEGetNthPtr(e, i, typeSInt32, &key, &type, &v, sizeof v, &size))
			continue;
		key = CFSwapInt32HostToBig(key);
		at += snprintf(out + at, 512 - (size_t)at, " %.4s=%d", (char *)&key, (int)v);
	}
	return out;
}

static SInt32
direct(const AppleEvent *e)
{
	SInt32 v = 0;
	Size size;
	DescType type;
	AEGetParamPtr(e, keyDirectObject, typeSInt32, &type, &v, sizeof v, &size);
	return v;
}

static void
put(AppleEvent *e, SInt32 v)
{
	if (e->descriptorType != typeNull)
		AEPutParamPtr(e, keyDirectObject, typeSInt32, &v, sizeof v);
}

/* --- flattening --- */

static void
flat(const char *name, const AEDesc *d)
{
	Size size = AESizeOfFlattenedDesc(d), actual = 0;
	Ptr b = calloc(1, (size_t)size + 16);
	OSStatus e = AEFlattenDesc(d, b, size, &actual);
	printf("%s: size %ld flatten %d actual %ld:", name, (long)size, (int)e, (long)actual);
	for (Size i = 0; i < actual; i++)
		printf("%s%02x", i % 4 ? "" : " ", (unsigned char)b[i]);
	AEDesc u;
	Handle h;
	e = AEUnflattenDesc(b, &u);
	printf("\n  back %d", (int)e);
	if (!e && !AEPrintDescToHandle(&u, &h)) {
		printf(" %s", *h);
		DisposeHandle(h);
	}
	printf(", no room %d", (int)AEFlattenDesc(d, b, size - 1, &actual));
	printf(", cut short %d\n", (int)AEUnflattenDescFromBytes(b, (size_t)size - 1, &u));
	free(b);
}

static void
flattening(void)
{
	AEDesc d, list, record, back;
	SInt32 v = 0x01020304;
	SInt16 w = 0x0102;
	FourCharCode code = 'abcd';
	double real = 1.5;

	printf("== flattening\n");
	AEInitializeDesc(&d);
	flat("null", &d);
	AECreateDesc(typeChar, "abc", 3, &d);
	flat("text", &d);
	AECreateDesc(typeSInt32, &v, sizeof v, &d);
	flat("integer", &d);
	AECreateDesc(typeSInt16, &w, sizeof w, &d);
	flat("short", &d);
	AECreateDesc(typeType, &code, sizeof code, &d);
	flat("type", &d);
	AECreateDesc(typeIEEE64BitFloatingPoint, &real, sizeof real, &d);
	flat("double", &d);
	AECreateDesc('Fnch', "raw data", 8, &d);
	flat("other", &d);
	AECreateList(NULL, 0, false, &list);
	flat("empty list", &list);
	AEPutPtr(&list, 0, typeChar, "hello", 5);
	AEPutPtr(&list, 0, typeSInt32, &v, sizeof v);
	flat("list", &list);
	AECreateList(NULL, 0, true, &record);
	AEPutParamPtr(&record, 'abcd', typeSInt16, &w, sizeof w);
	AEPutParamDesc(&record, 'list', &list);
	flat("record", &record);
	record.descriptorType = typeObjectSpecifier;
	flat("object", &record);
	printf("wrong start %d\n", (int)AEUnflattenDescFromBytes("not a descriptor", 16, &back));

	/* an event's attributes are each implementation's, so only that it comes back */
	pid_t pid = 1234;
	AppleEvent event;
	AECreateDesc(typeKernelProcessID, &pid, sizeof pid, &d);
	AECreateAppleEvent('Fnch', 'test', &d, 77, 88, &event);
	put(&event, 5);
	AEPutAttributePtr(&event, keySubjectAttr, typeSInt32, &v, sizeof v);
	Size size = AESizeOfFlattenedDesc(&event), actual;
	Ptr b = malloc((size_t)size);
	printf("event %d", (int)AEFlattenDesc(&event, b, size, &actual));
	printf(" back %d %s", (int)AEUnflattenDesc(b, &back), text(&back));
	SInt32 id = 0, transaction = 0, subject = 0;
	DescType type;
	AEGetAttributePtr(&back, keyReturnIDAttr, typeSInt32, &type, &id, sizeof id, &actual);
	AEGetAttributePtr(&back, keyTransactionIDAttr, typeSInt32, &type, &transaction, sizeof transaction, &actual);
	AEGetAttributePtr(&back, keySubjectAttr, typeSInt32, &type, &subject, sizeof subject, &actual);
	printf(" return ID %d transaction %d subject %x\n", (int)id, (int)transaction, (int)subject);
}

/* --- handlers, suspending --- */

enum { SUSPENDS = 10, SUSPENDS_RETURNING, REDISPATCHED, OWN_DISPATCHER, RESUMED_INSIDE = 20, FAILS = 30, DIES = 31, SLOW = 32, ASKS_TIME = 33 };

static AppleEvent kept, kept_reply;
static int calls;

static OSErr
dispatcher(const AppleEvent *e, AppleEvent *reply, SRefCon refcon)
{
	printf("  dispatcher %s, refcon %ld\n", text(e), (long)refcon);
	put(reply, 99);
	return -55;
}

static OSErr
handler(const AppleEvent *e, AppleEvent *reply, SRefCon refcon)
{
	SInt32 v = direct(e);
	AppleEvent now;
	OSErr r = AEGetTheCurrentEvent(&now);
	printf("  handler %d, reply %s, current %d %d\n", (int)v, text(reply), r, now.dataHandle == e->dataHandle);
	if (calls++) {
		put(reply, v + 1000);
		return noErr;
	}
	if (v >= SUSPENDS && v <= OWN_DISPATCHER) {
		kept = *e, kept_reply = *reply;
		printf("  suspend %d", AESuspendTheCurrentEvent(e));
		printf(" again %d", AESuspendTheCurrentEvent(e));
		r = AEGetTheCurrentEvent(&now);
		printf(" current %d %x\n", r, (int)now.descriptorType);
		return v == SUSPENDS_RETURNING ? -77 : noErr;
	}
	if (v == RESUMED_INSIDE) {
		printf("  suspend %d", AESuspendTheCurrentEvent(e));
		put(reply, v);
		printf(" resume %d\n", AEResumeTheCurrentEvent(e, reply, (AEEventHandlerUPP)kAENoDispatch, 0));
		return noErr;
	}
	if (v == DIES)
		_exit(0);
	if (v == SLOW)
		sleep(3);
	if (v == ASKS_TIME) {
		/* (once: asked twice, macOS's sender waits for ever) */
		usleep(700000);
		printf("  more time: %d\n", AEResetTimer(reply));
		usleep(700000);
	}
	put(reply, v + 1);
	return v == FAILS ? -1234 : noErr;
}

static void
resume(void)
{
	SInt32 v = direct(&kept);
	AppleEvent now;
	printf("  set current %d", AESetTheCurrentEvent(&kept));
	OSErr r = AEGetTheCurrentEvent(&now);
	printf(" get %d %d", r, now.dataHandle == kept.dataHandle);
	if (v < REDISPATCHED)
		put(&kept_reply, v + 100);
	printf("\n");
	r = AEResumeTheCurrentEvent(&kept, &kept_reply,
	    v == REDISPATCHED ? (AEEventHandlerUPP)kAEUseStandardDispatch
	    : v == OWN_DISPATCHER ? (AEEventHandlerUPP)dispatcher : (AEEventHandlerUPP)kAENoDispatch,
	    (SRefCon)(v == OWN_DISPATCHER ? 7L : 0L));
	printf("  resume %d\n", r);
	/* (Apple's leaves the disposed event current after a dispatch; Finch's none) */
	if (v < REDISPATCHED) {
		r = AEGetTheCurrentEvent(&now);
		printf("  current %d %x\n", r, (int)now.descriptorType);
	}
}

/* --- sending --- */

/* (`child`: waited for before anything is said, so that its lines come first) */
static void
ask_child(const char *name, const AEAddressDesc *to, AEEventID eid, SInt32 v, AESendMode mode, long ticks, pid_t child)
{
	AppleEvent e, reply = {typeNull, NULL};
	OSStatus r = AECreateAppleEvent('Fnch', eid, to, kAutoGenerateReturnID, 7, &e);
	put(&e, v);
	if (!r)
		r = AESendMessage(&e, &reply, mode | SEND_OPTIONS, ticks);
	if (child)
		waitpid(child, NULL, 0);
	printf("%s: %d, reply %s\n", name, (int)r, text(&reply));
	AEDisposeDesc(&e);
	AEDisposeDesc(&reply);
}

static void
ask(const char *name, const AEAddressDesc *to, AEEventID eid, SInt32 v, AESendMode mode, long ticks)
{
	ask_child(name, to, eid, v, mode, ticks, 0);
}

static void
to_self(void)
{
	ProcessSerialNumber me = {0, kCurrentProcess};
	AEAddressDesc to;
	AECreateDesc(typeProcessSerialNumber, &me, sizeof me, &to);
	printf("== to itself\n");
	calls = 0;
	ask("wait", &to, 'test', 1, kAEWaitReply, 60);
	ask("no reply", &to, 'test', 1, kAENoReply, 60);
	calls = 0;
	ask("fails", &to, 'test', FAILS, kAEWaitReply, 60);
	ask("no handler", &to, 'none', 1, kAEWaitReply, 60);
	calls = 0;
	ask("suspends", &to, 'test', SUSPENDS, kAEWaitReply, 60);
}

static void
addresses(void)
{
	AEAddressDesc to;
	pid_t none = 99999;
	mach_port_t null = MACH_PORT_NULL;
	const char *missing = "file:///nonexistent/Finch.app/";
	printf("== addresses\n");
	AECreateDesc(typeKernelProcessID, &none, sizeof none, &to);
	ask("no such process", &to, 'test', 1, kAEWaitReply, 60);
	AECreateDesc(typeApplicationBundleID, "org.finch.nosuch", 16, &to);
	ask("no such bundle", &to, 'test', 1, kAEWaitReply, 60);
	AECreateDesc(typeApplicationURL, missing, (Size)strlen(missing), &to);
	ask("no such application", &to, 'test', 1, kAEWaitReply, 60);
	AECreateDesc(typeMachPort, &null, sizeof null, &to);
	ask("null port", &to, 'test', 1, kAEWaitReply, 60);
	ask("no address", NULL, 'test', 1, kAEWaitReply, 60);
	AECreateDesc(typeChar, "abcd", 4, &to);
	ask("text", &to, 'test', 1, kAEWaitReply, 60);
}

static void
port_name(char *name, pid_t parent)
{
	snprintf(name, 64, "org.finch.test.ae.%d", parent);
}

/* The other process: one event, handled from a message loop of its own. */
static int
receiver(void)
{
	static union {
		mach_msg_header_t header;
		char bytes[65536];
	} m;
	char name[64];
	mach_port_t port = AEGetRegisteredMachPort();
	mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
	port_name(name, getppid());
	if (bootstrap_register(bootstrap_port, name, port))
		return 1;
	if (mach_msg(&m.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT | MACH_RCV_TRAILER_TYPE(0) | MACH_RCV_TRAILER_ELEMENTS(MACH_RCV_TRAILER_AUDIT),
	        0, sizeof m, port, 10000, MACH_PORT_NULL))
		return 1;
	printf("  processed %d\n", (int)AEProcessMessage(&m.header));
	if (kept.dataHandle)
		resume();
	return 0;
}

static void
to_another(char *self, const char *title, AEEventID eid, SInt32 v, AESendMode mode, long ticks)
{
	char name[64], *args[] = {self, "receive", NULL};
	pid_t child;
	mach_port_t port = MACH_PORT_NULL;
	AEAddressDesc to;
	port_name(name, getpid());
	if (posix_spawn(&child, self, NULL, NULL, args, environ))
		return;
	for (int i = 0; i < 500 && bootstrap_look_up(bootstrap_port, name, &port); i++)
		usleep(10000);
	AECreateDesc(typeMachPort, &port, sizeof port, &to);
	ask_child(title, &to, eid, v, mode, ticks, child);
	if (v == DIES)
		ask("  it's gone", &to, eid, v, mode, ticks);
	mach_port_deallocate(mach_task_self(), port);
}

int
main(int argc, char **argv)
{
	Dl_info info;
	AEEventHandlerUPP other;
	SRefCon refcon;

	setvbuf(stdout, NULL, _IONBF, 0);
	AEInstallEventHandler('Fnch', 'test', NewAEEventHandlerUPP(handler), 0, false);
	if (argc > 1)
		return receiver();
	dladdr((void *)AESendMessage, &info);
	printf("%s\n", info.dli_fname);
	flattening();
	to_self();
	addresses();
	printf("installed %d\n", (int)AEGetEventHandler('Fnch', 'test', &other, &refcon, false));
	printf("== to another process\n");
	/* (argv[0] is only a name when the shell found it in PATH) */
	char self[PATH_MAX];
	uint32_t size = sizeof self;
	_NSGetExecutablePath(self, &size);
	to_another(self, "wait", 'test', 1, kAEWaitReply, 300);
	to_another(self, "no reply", 'test', 1, kAENoReply, 300);
	to_another(self, "fails", 'test', FAILS, kAEWaitReply, 300);
	to_another(self, "no handler", 'none', 1, kAEWaitReply, 300);
	to_another(self, "suspends", 'test', SUSPENDS, kAEWaitReply, 300);
	to_another(self, "suspends, returning an error", 'test', SUSPENDS_RETURNING, kAEWaitReply, 300);
	to_another(self, "dispatched again", 'test', REDISPATCHED, kAEWaitReply, 300);
	to_another(self, "its own dispatcher", 'test', OWN_DISPATCHER, kAEWaitReply, 300);
	to_another(self, "resumed inside", 'test', RESUMED_INSIDE, kAEWaitReply, 300);
	to_another(self, "too slow", 'test', SLOW, kAEWaitReply, 60);
	to_another(self, "asks for time", 'test', ASKS_TIME, kAEWaitReply, 60);
	to_another(self, "dies", 'test', DIES, kAEWaitReply, 300);
	return 0;
}
