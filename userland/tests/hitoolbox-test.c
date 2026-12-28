/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HIToolbox's objects (HIObject.h): classes and their base classes, construction, delegates and
 * how events go through them; and its small calls: events, the UI mode, interaction, coordinates.
 * Run with Apple's and Finch's and compare. Nothing here shows anything.
 */
#include <Carbon/Carbon.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const char *four(OSType t)
{
	static char s[8][5];
	static int n;
	char *p = s[n++ & 7];

	for (int i = 0; i < 4; i++) p[i] = (char)(t >> (24 - 8 * i));
	return p;
}

struct Data {
	const char *class;
	HIObjectRef object;
};

static OSStatus answers[2] = { eventNotHandledErr, eventNotHandledErr }; /* A's and B's to 'fnch' 1 */
static OSStatus refuse_construct, refuse_initialize;
static int depth;

static OSStatus handler(EventHandlerCallRef call, EventRef e, void *user)
{
	UInt32 kind = GetEventKind(e);

	if (GetEventClass(e) == kEventClassHIObject && kind == kEventHIObjectConstruct) {
		HIObjectRef o = NULL;
		EventParamType type = 0;
		struct Data *d;

		GetEventParameter(e, kEventParamHIObjectInstance, typeHIObjectRef, &type, sizeof o, NULL, &o);
		printf("    %s constructs: call %d, base %d of type %s\n", (char *)user, call != NULL, o != NULL, four(type));
		if (refuse_construct) return refuse_construct;
		CFStringRef id = HIObjectCopyClassID(o);
		printf("      it is a "), fflush(stdout), CFShow(id ?: CFSTR("(null)"));
		if (id) CFRelease(id);
		d = malloc(sizeof *d);
		d->class = user;
		d->object = o;
		return SetEventParameter(e, kEventParamHIObjectInstance, typeVoidPtr, sizeof d, &d);
	}
	struct Data *d = user;
	int which = d->class[0] == 'B';

	printf("    %*s%s: %s %u\n", depth, "", d->class, four(GetEventClass(e)), (unsigned)kind);
	if (GetEventClass(e) == kEventClassHIObject && kind == kEventHIObjectInitialize) {
		UInt32 n = 0;
		OSStatus s;

		if (refuse_initialize) return refuse_initialize;
		depth += 2;
		s = CallNextEventHandler(call, e);
		depth -= 2;
		GetEventParameter(e, 'numb', typeUInt32, NULL, sizeof n, NULL, &n);
		printf("    %s initialized: %d, with %u\n", d->class, (int)s, (unsigned)n);
		return s;
	}
	if (GetEventClass(e) == kEventClassDelegate) {
		HIObjectRef a = NULL, b = NULL;
		OSStatus s1 = GetEventParameter(e, kEventParamDirectObject, typeHIObjectRef, NULL, sizeof a, NULL, &a);
		OSStatus s2 = GetEventParameter(e, kEventParamDelegateTarget, typeHIObjectRef, NULL, sizeof b, NULL, &b);

		printf("      the delegate %d %d, a target %d %d\n", (int)s1, a == d->object, (int)s2, b != NULL && b != a);
		return eventNotHandledErr;
	}
	if (GetEventClass(e) == 'fnch' && kind == 2) {
		OSStatus s;

		depth += 2;
		s = CallNextEventHandler(call, e);
		depth -= 2;
		printf("    %*s%s's next: %d\n", depth, "", d->class, (int)s);
		return s;
	}
	if (GetEventClass(e) == 'fnch') return answers[which];
	if (GetEventClass(e) == kEventClassHIObject && kind == kEventHIObjectDestruct) {
		HIObjectRef o = NULL;

		/* (a delegate before an object hears of the object's end) */
		GetEventParameter(e, kEventParamHIObjectInstance, typeHIObjectRef, NULL, sizeof o, NULL, &o);
		printf("      its own %d\n", o == d->object);
		if (o != d->object) return eventNotHandledErr;
		free(d);
		return noErr;
	}
	return eventNotHandledErr;
}

static const EventTypeSpec types[] = {
	{ kEventClassHIObject, kEventHIObjectConstruct }, { kEventClassHIObject, kEventHIObjectInitialize },
	{ kEventClassHIObject, kEventHIObjectDestruct }, { kEventClassHIObject, kEventHIObjectPrintDebugInfo },
	{ kEventClassDelegate, kEventDelegateInstalled }, { kEventClassDelegate, kEventDelegateRemoved }, { 'fnch', 1 }, { 'fnch', 2 },
};
#define COUNT (sizeof types / sizeof types[0])
#define ID(n) CFSTR("org.finch.test." n)

static void classes(void)
{
	HIObjectClassRef a = NULL, b = NULL, none = (void *)1;
	EventTypeSpec half[] = { { kEventClassHIObject, kEventHIObjectConstruct }, { 'fnch', 1 } };
	HIObjectRef o = NULL, p = NULL;

	puts("== classes");
	printf("no destruct: %d\n", (int)HIObjectRegisterSubclass(ID("x"), NULL, 0, handler, 2, half, "x", &none));
	printf("no events: %d %d\n", (int)HIObjectRegisterSubclass(ID("x"), NULL, 0, handler, 0, types, "x", NULL),
	    (int)HIObjectRegisterSubclass(ID("x"), NULL, 0, handler, COUNT, NULL, "x", NULL));
	printf("options: %d %d\n", (int)HIObjectRegisterSubclass(ID("x"), NULL, 2, handler, COUNT, types, "x", NULL),
	    (int)HIObjectRegisterSubclass(ID("x"), ID("none"), 0, handler, COUNT, types, "x", NULL));
	printf("A: %d %d\n", (int)HIObjectRegisterSubclass(ID("A"), NULL, 0, handler, COUNT, types, "A", &a), a != NULL);
	printf("again: %d\n", (int)HIObjectRegisterSubclass(ID("A"), NULL, 0, handler, COUNT, types, "A", NULL));
	printf("B: %d\n", (int)HIObjectRegisterSubclass(ID("B"), ID("A"), 0, handler, COUNT, types, "B", &b));
	printf("A has a subclass: %d\n", (int)HIObjectUnregisterClass(a));

	puts("create B");
	EventRef e = NULL;
	UInt32 n = 42;
	CreateEvent(NULL, kEventClassHIObject, kEventHIObjectInitialize, 0, kEventAttributeNone, &e);
	SetEventParameter(e, 'numb', typeUInt32, sizeof n, &n);
	printf("  %d", (int)HIObjectCreate(ID("B"), e, &o));
	printf(" %d\n", o != NULL);
	ReleaseEvent(e);
	CreateEvent(NULL, 'fnch', 1, 0, kEventAttributeNone, &e);
	printf("  with another event: %d %d\n", (int)HIObjectCreate(ID("B"), e, &p), p != NULL);
	ReleaseEvent(e);
	printf("  A has %d, B %d\n", (int)HIObjectUnregisterClass(a), (int)HIObjectUnregisterClass(b));

	CFStringRef id = HIObjectCopyClassID(o), t = CFCopyTypeIDDescription(CFGetTypeID(o));
	CFShow(id), CFShow(t);
	CFStringRef d = CFCopyDescription(o);
	printf("described: %d\n", CFStringHasPrefix(d, CFSTR("HIObjectRef 0x")));
	printf("of B %d, of A %d, of none %d, of NULL %d, NULL %d\n", HIObjectIsOfClass(o, ID("B")), HIObjectIsOfClass(o, ID("A")),
	    HIObjectIsOfClass(o, ID("none")), HIObjectIsOfClass(o, NULL), HIObjectIsOfClass(NULL, ID("B")));
	struct Data *da = HIObjectDynamicCast(o, ID("A")), *db = HIObjectDynamicCast(o, ID("B"));
	printf("cast: %s %s %d\n", da ? da->class : "-", db ? db->class : "-", HIObjectDynamicCast(o, ID("none")) != NULL);
	EventTargetRef target = HIObjectGetEventTarget(o);
	printf("target %d, its object %d; NULL's %d; the application's %d\n", target != NULL, HIObjectFromEventTarget(target) == o,
	    HIObjectGetEventTarget(NULL) != NULL, HIObjectFromEventTarget(GetApplicationEventTarget()) != NULL);
	printf("ignored by archives: %d %d\n", HIObjectIsArchivingIgnored(o), HIObjectIsArchivingIgnored(NULL));
	printf("retained %ld, equal %d\n", CFGetRetainCount(o), CFEqual(o, o));
	CFRelease(id), CFRelease(t), CFRelease(d);

	puts("send");
	OSStatus tried[][2] = { { eventNotHandledErr, eventNotHandledErr }, { noErr, eventNotHandledErr }, { eventNotHandledErr, -5 }, { 7, 8 } };
	OptionBits options[] = { kNilOptions, kEventTargetDontPropagate, kEventTargetSendToAllHandlers };
	for (int i = 0; i < 4; i++) {
		memcpy(answers, tried[i], sizeof answers);
		CreateEvent(NULL, 'fnch', 1, 0, kEventAttributeNone, &e);
		for (int j = 0; j < 3; j++) {
			printf("  %d %d, options %d:\n", (int)answers[0], (int)answers[1], (int)options[j]);
			printf("  %d\n", (int)SendEventToEventTargetWithOptions(e, target, options[j]));
		}
		ReleaseEvent(e);
	}
	CreateEvent(NULL, 'fnch', 2, 0, kEventAttributeNone, &e);
	printf("  next handlers: %d\n", (int)SendEventToEventTarget(e, target));
	ReleaseEvent(e);
	answers[0] = answers[1] = eventNotHandledErr;

	puts("release");
	CFRetain(o), CFRelease(o);
	CFRelease(o);

	puts("refused");
	refuse_construct = -77;
	printf("  %d\n", (int)HIObjectCreate(ID("B"), NULL, &o));
	refuse_construct = 0, refuse_initialize = -78;
	printf("  %d\n", (int)HIObjectCreate(ID("B"), NULL, &o));
	refuse_initialize = 0;
	printf("unregistered: A %d", (int)HIObjectUnregisterClass(a)), printf(", B %d", (int)HIObjectUnregisterClass(b));
	printf(", A %d, NULL %d\n", (int)HIObjectUnregisterClass(a), (int)HIObjectUnregisterClass(NULL));
	printf("gone: %d\n", (int)HIObjectCreate(ID("A"), NULL, &o));

	puts("abstract");
	printf("%d", (int)HIObjectRegisterSubclass(ID("P"), NULL, 0, NULL, 0, NULL, NULL, &a));
	printf(" %d\n", (int)HIObjectCreate(ID("P"), NULL, &o));
	printf("%d\n", (int)HIObjectRegisterSubclass(ID("C"), ID("P"), 0, handler, COUNT, types, "C", &b));
	printf("%d\n", (int)HIObjectCreate(ID("C"), NULL, &o));
	printf("of P %d, its data %d\n", HIObjectIsOfClass(o, ID("P")), HIObjectDynamicCast(o, ID("P")) != NULL);
	CFRelease(o);
	printf("%d", (int)HIObjectUnregisterClass(b)), printf(" %d\n", (int)HIObjectUnregisterClass(a));

	puts("one only");
	printf("%d\n", (int)HIObjectRegisterSubclass(ID("S"), NULL, kHIClassOptionSingleton, handler, COUNT, types, "S", &a));
	printf("%d\n", (int)HIObjectRegisterSubclass(ID("T"), ID("S"), 0, handler, COUNT, types, "T", &b));
	printf("%d\n", (int)HIObjectCreate(ID("S"), NULL, &o));
	printf("%d", (int)HIObjectCreate(ID("S"), NULL, &p));
	printf(" %d retained %ld\n", o == p, CFGetRetainCount(o));
	printf("%d\n", (int)HIObjectUnregisterClass(a));
	CFRelease(o), CFRelease(p);
	printf("%d\n", (int)HIObjectUnregisterClass(a));

	printf("a bundle: %d %d\n", (int)HIObjectCreateFromBundle(NULL, &o), (int)HIObjectCreateFromBundle(CFBundleGetMainBundle(), &o));
}

static void show_delegates(HIObjectRef o)
{
	CFDictionaryRef d = NULL;
	OSStatus s = HIObjectCopyDelegates(o, &d);
	CFArrayRef before = d ? CFDictionaryGetValue(d, CFSTR("HIDelegateBefore")) : NULL, after = d ? CFDictionaryGetValue(d, CFSTR("HIDelegateAfter")) : NULL;

	printf("  delegates: %d, before %ld after %ld\n", (int)s, before ? CFArrayGetCount(before) : -1L, after ? CFArrayGetCount(after) : -1L);
	if (d) CFRelease(d);
}

static void delegates(void)
{
	HIObjectClassRef c[4];
	HIObjectRef o[4];
	const char *names[] = { "O", "B1", "D2", "D3" };
	CFStringRef ids[] = { ID("O"), ID("D1"), ID("D2"), ID("D3") };
	EventRef e;

	puts("== delegates");
	for (int i = 0; i < 4; i++) {
		HIObjectRegisterSubclass(ids[i], NULL, 0, handler, COUNT, types, (void *)names[i], &c[i]);
		HIObjectCreate(ids[i], NULL, &o[i]);
	}
	show_delegates(o[0]);
	printf("wrong: %d %d %d %d\n", (int)HIObjectAddDelegate(o[0], NULL, 1), (int)HIObjectAddDelegate(NULL, o[1], 1),
	    (int)HIObjectAddDelegate(o[0], o[1], kHIDelegateAll), (int)HIObjectAddDelegate(o[0], o[1], 3));
	printf("D1 before: %d\n", (int)HIObjectAddDelegate(o[0], o[1], kHIDelegateBefore));
	printf("D2 before: %d\n", (int)HIObjectAddDelegate(o[0], o[2], kHIDelegateBefore));
	printf("D3 after: %d\n", (int)HIObjectAddDelegate(o[0], o[3], kHIDelegateAfter));
	printf("D2 after: %d\n", (int)HIObjectAddDelegate(o[0], o[2], kHIDelegateAfter));
	printf("D2 again: %d\n", (int)HIObjectAddDelegate(o[0], o[2], kHIDelegateAfter));
	show_delegates(o[0]);
	printf("retained: %ld %ld %ld %ld\n", CFGetRetainCount(o[0]), CFGetRetainCount(o[1]), CFGetRetainCount(o[2]), CFGetRetainCount(o[3]));
	for (UInt32 kind = 1; kind < 3; kind++) {
		/* (with one that is on both sides, macOS's CallNextEventHandler goes round for ever) */
		if (kind == 2) printf("not D2 after: %d\n", (int)HIObjectRemoveDelegate(o[0], o[2], kHIDelegateAfter));
		for (OptionBits options = 0; options < 4; options++) {
			CreateEvent(NULL, 'fnch', kind, 0, kEventAttributeNone, &e);
			printf("send %d, options %d\n", (int)kind, (int)options);
			printf("  %d\n", (int)SendEventToEventTargetWithOptions(e, HIObjectGetEventTarget(o[0]), options));
			ReleaseEvent(e);
		}
	}
	answers[1] = noErr; /* (B1's) */
	CreateEvent(NULL, 'fnch', 1, 0, kEventAttributeNone, &e);
	puts("D1 handles it"), printf("  %d\n", (int)SendEventToEventTarget(e, HIObjectGetEventTarget(o[0])));
	ReleaseEvent(e);
	answers[1] = eventNotHandledErr;

	printf("remove D1 after: %d, before: %d, again: %d, NULL %d, 3 %d\n", (int)HIObjectRemoveDelegate(o[0], o[1], kHIDelegateAfter),
	    (int)HIObjectRemoveDelegate(o[0], o[1], kHIDelegateBefore), (int)HIObjectRemoveDelegate(o[0], o[1], kHIDelegateAll),
	    (int)HIObjectRemoveDelegate(o[0], NULL, 0), (int)HIObjectRemoveDelegate(o[0], o[1], 3));
	printf("remove D2: %d\n", (int)HIObjectRemoveDelegate(o[0], o[2], kHIDelegateAll));
	show_delegates(o[0]);
	printf("retained: %ld %ld %ld %ld\n", CFGetRetainCount(o[0]), CFGetRetainCount(o[1]), CFGetRetainCount(o[2]), CFGetRetainCount(o[3]));
	puts("release O"), CFRelease(o[0]);
	printf("D3 is retained %ld\n", CFGetRetainCount(o[3]));
	puts("release them"), CFRelease(o[1]), CFRelease(o[2]), CFRelease(o[3]);

	puts("made with delegates");
	HIObjectCreate(ids[1], NULL, &o[1]);
	CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	CFArrayAppendValue(list, o[1]);
	CreateEvent(NULL, kEventClassHIObject, kEventHIObjectInitialize, 0, kEventAttributeNone, &e);
	SetEventParameter(e, kEventParamBeforeDelegates, typeCFArrayRef, sizeof list, &list);
	printf("  %d\n", (int)HIObjectCreate(ids[0], e, &o[0]));
	ReleaseEvent(e);
	show_delegates(o[0]);
	CFRelease(list);
	puts("released"), CFRelease(o[0]), CFRelease(o[1]);
	for (int i = 0; i < 4; i++) printf("%d ", (int)HIObjectUnregisterClass(c[i]));
	puts("");
}

/* What a call prints, with the addresses left out. */
static void printed(void (^call)(void))
{
	char path[] = "/tmp/hitoolbox-test.XXXXXX", line[512];
	int file = mkstemp(path), old = dup(1); /* (macOS prints to stderr) */

	fflush(stdout);
	dup2(file, 1), dup2(file, 2);
	call();
	fflush(stdout);
	dup2(old, 1), dup2(old, 2);
	lseek(file, 0, SEEK_SET);
	FILE *f = fdopen(file, "r");
	while (fgets(line, sizeof line, f)) {
		char out[600], *q = out;
		/* (macOS's attributes have a character of whatever was there, and its handlers have numbers) */
		if (strstr(line, "Attributes:") || strstr(line, "Event Handler")) continue;
		line[strcspn(line, "\n")] = 0;
		for (char *p = line; *p;)
			if (!strncmp(p, "0x", 2) && strspn(p + 2, "0123456789abcdef") >= 8)
				p += 2 + strspn(p + 2, "0123456789abcdef"), q = stpcpy(q, "<address>");
			else
				*q++ = *p++;
		while (q > out && q[-1] == ' ') q--;
		*q = 0;
		printf("  |%s\n", out);
	}
	fclose(f);
	close(old);
	unlink(path);
}

static EventRef key(UInt32 code, UInt32 modifiers, UInt32 kind)
{
	EventRef e = NULL;

	CreateEvent(NULL, kEventClassKeyboard, kind, 2.5, kEventAttributeNone, &e);
	SetEventParameter(e, kEventParamKeyCode, typeUInt32, sizeof code, &code);
	SetEventParameter(e, kEventParamKeyModifiers, typeUInt32, sizeof modifiers, &modifiers);
	return e;
}

static OSStatus command(EventHandlerCallRef call, EventRef e, void *user)
{
	HICommand c = { 0 };
	UInt32 modifiers = 0, context = 0;
	OSStatus s = GetEventParameter(e, kEventParamDirectObject, typeHICommand, NULL, sizeof c, NULL, &c);

	printf("  command: %s %u, %d %s %x; modifiers %d context %d\n", four(GetEventClass(e)), (unsigned)GetEventKind(e), (int)s, four(c.commandID),
	    (unsigned)c.attributes, (int)GetEventParameter(e, kEventParamKeyModifiers, typeUInt32, NULL, 4, NULL, &modifiers),
	    (int)GetEventParameter(e, kEventParamMenuContext, typeUInt32, NULL, 4, NULL, &context));
	return c.commandID == 'mine' ? noErr : eventNotHandledErr;
}

static void small(void)
{
	EventRef e;

	puts("== cancelling");
	struct { UInt32 code, modifiers, kind; } keys[] = { { 53, 0, 1 }, { 53, 0, 2 }, { 53, 0, 3 }, { 47, cmdKey, 1 }, { 47, 0, 1 }, { 47, cmdKey | shiftKey, 1 },
		{ 71, 0, 1 }, { 0, cmdKey, 1 }, { 47, cmdKey | optionKey, 1 } };
	for (size_t i = 0; i < sizeof keys / sizeof keys[0]; i++) {
		e = key(keys[i].code, keys[i].modifiers, keys[i].kind);
		printf("key %u %x, kind %u: %d\n", (unsigned)keys[i].code, (unsigned)keys[i].modifiers, (unsigned)keys[i].kind, IsUserCancelEventRef(e));
		ReleaseEvent(e);
	}
	printf("no event: %d\n", IsUserCancelEventRef(NULL));

	puts("== tracking");
	OSType which[] = { kMouseParamsSticky, kMouseParamsProxyIcon, kMouseParamsClickAndHold, kMouseParamsDragInitiation, 'none' };
	for (int i = 0; i < 5; i++) {
		EventTime t = -1;
		HISize d = { -1, -1 };
		printf("%s: %d", four(which[i]), (int)HIMouseTrackingGetParameters(which[i], &t, &d));
		printf(" %g %g,%g; %d\n", t, d.width, d.height, (int)HIMouseTrackingGetParameters(which[i], NULL, NULL));
	}
	MenuTrackingData menu;
	printf("no menu: %d\n", (int)GetMenuTrackingData(NULL, &menu));
	printf("button %d, keys %d %d\n", Button(), LMGetKeyThresh(), LMGetKeyRepThresh());

	puts("== commands");
	HICommand c = { 0, 'zzzz' };
	EventTypeSpec process[] = { { kEventClassCommand, kEventCommandProcess } };
	EventHandlerRef h;
	printf("nobody's: %d\n", (int)ProcessHICommand(&c));
	InstallEventHandler(GetApplicationEventTarget(), command, 1, process, NULL, &h);
	printf("%d\n", (int)ProcessHICommand(&c));
	c.commandID = 'mine';
	printf("%d\n", (int)ProcessHICommand(&c));
	UInt32 attributes[] = { kHICommandFromMenu, kHICommandFromControl, kHICommandFromWindow, 0x20 };
	for (int i = 0; i < 4; i++) {
		c.attributes = attributes[i];
		printf("%x with nothing: %d\n", (unsigned)attributes[i], (int)ProcessHICommand(&c));
	}
	c.attributes = 0, c.commandID = 0;
	printf("none: %d\n", (int)ProcessHICommand(&c));
	printf("no command: %d\n", (int)ProcessHICommand(NULL));
	RemoveEventHandler(h);

	puts("== coordinates");
	for (HICoordinateSpace from = 0; from < 3; from++)
		for (HICoordinateSpace to = 0; to < 3; to++) {
			HIPoint p = { 10, 20 };
			HISize s = { 30, 40 };
			HIRect r = { { 1, 2 }, { 3, 4 } };
			HIPointConvert(&p, from, NULL, to, NULL);
			HISizeConvert(&s, from, NULL, to, NULL);
			HIRectConvert(&r, from, NULL, to, NULL);
			printf("%u to %u: %g,%g %gx%g %g,%g %gx%g\n", (unsigned)from, (unsigned)to, p.x, p.y, s.width, s.height, r.origin.x, r.origin.y, r.size.width, r.size.height);
		}

	puts("== the process");
	SystemUIMode mode = 9;
	SystemUIOptions options = 9;
	GetSystemUIMode(&mode, &options);
	printf("UI mode %u %x; wrong: %d %d\n", (unsigned)mode, (unsigned)options, (int)SetSystemUIMode(5, 0), (int)SetSystemUIMode(0, 1 << 15));
	GetSystemUIMode(&mode, NULL), GetSystemUIMode(NULL, &options);
	printf("UI mode %u %x\n", (unsigned)mode, (unsigned)options);
	printf("text encoding %u\n", (unsigned)GetApplicationTextEncoding());
	printf("document %d\n", TSMGetActiveDocument() != NULL);

	puts("== interaction");
	AEInteractAllowed level = 9;
	printf("%d", AEGetInteractionAllowed(&level)), printf(" %d\n", level);
	for (int i = 0; i < 4; i++) {
		printf("set %d: %d", i, AESetInteractionAllowed((AEInteractAllowed)i));
		AEGetInteractionAllowed(&level);
		printf(" %d\n", level);
	}
	AESetInteractionAllowed(kAEInteractWithLocal);
	AppleEvent none = { typeNull, NULL };
	EventRecord record = { kHighLevelEvent };
	printf("timers: %d %d\n", AEResetTimer(NULL), AEResetTimer(&none));
	printf("no Apple event: %d\n", AEProcessAppleEvent(&record));
	/* the one that an app is opened with, taken from the event queue the classic way */
	EventTypeSpec type = { kEventClassAppleEvent, kEventAppleEvent };
	e = NULL;
	printf("opened: %d", (int)ReceiveNextEvent(1, &type, 5, true, &e));
	printf(" processed %d", AEProcessAppleEvent(&record));
	printf(" again %d\n", AEProcessAppleEvent(&record));
	if (e) ReleaseEvent(e);

	puts("== flushing");
	EventQueueRef q = GetMainEventQueue();
	struct { UInt16 mask, stop; } flush[] = { { keyDownMask, 0 }, { keyUpMask, 0 }, { autoKeyMask, 0 }, { everyEvent, keyUpMask }, { mDownMask, 0 }, { updateMask, 0 },
		{ highLevelEventMask, 0 }, { osMask, 0 }, { activMask, 0 }, { everyEvent, 0 } };
	for (size_t i = 0; i < sizeof flush / sizeof flush[0]; i++) {
		struct { OSType class; UInt32 kind; } posted[] = { { 'keyb', 1 }, { 'keyb', 2 }, { 'keyb', 3 }, { 'mous', 1 }, { 'mous', 2 }, { 'mous', 5 }, { 'wind', 5 }, { 'wind', 1 },
			{ 'wind', 0x28 }, { 'appl', 1 }, { 'appl', 2 }, { 'appl', 3 }, { 'eppc', 1 }, { 'eppc', 2 }, { 'fnch', 1 } };
		FlushEventQueue(q);
		for (int j = 0; j < 15; j++) {
			CreateEvent(NULL, posted[j].class, posted[j].kind, 1 + j, kEventAttributeNone, &e);
			UInt16 button = 1;
			if (j == 3 || j == 4) SetEventParameter(e, kEventParamMouseButton, typeMouseButton, 2, &button);
			PostEventToQueue(q, e, kEventPriorityStandard);
			ReleaseEvent(e);
		}
		FlushEvents(flush[i].mask, flush[i].stop);
		printf("mask %x until %x leaves", flush[i].mask, flush[i].stop);
		for (int j = 0; j < 15; j++) {
			EventTypeSpec one = { posted[j].class, posted[j].kind };
			while ((e = AcquireFirstMatchingEventInQueue(q, 1, &one, kEventQueueOptionsNone))) {
				if (GetEventTime(e) == 1 + j) printf(" %s%u", four(one.eventClass), (unsigned)one.eventKind);
				RemoveEventFromQueue(q, e);
				ReleaseEvent(e);
			}
		}
		puts("");
	}
	FlushEventQueue(q);

	puts("== debugging");
	e = key(47, cmdKey, kEventRawKeyDown);
	CFStringRef text = CFSTR("a");
	char bytes[20] = "twenty bytes of it";
	SetEventParameter(e, 'strg', typeCFStringRef, sizeof text, &text);
	SetEventParameter(e, 'data', typeChar, sizeof bytes, bytes);
	RemoveEventParameter(e, 'strg');
	printed(^{ DebugPrintEvent(e); });
	printed(^{ DebugPrintEvent(NULL); });
	ReleaseEvent(e);
	CreateEvent(NULL, 'fnch', 'kind', 1234.5, kEventAttributeNone, &e);
	SetEventParameter(e, 'none', typeNull, 0, bytes);
	PostEventToQueue(q, e, kEventPriorityHigh);
	printed(^{ DebugPrintEvent(e); });
	RemoveEventFromQueue(q, e);
	ReleaseEvent(e);
	HIObjectClassRef class;
	HIObjectRef o, d;
	HIObjectRegisterSubclass(ID("O"), NULL, 0, handler, COUNT, types, "O", &class);
	HIObjectCreate(ID("O"), NULL, &o), HIObjectCreate(ID("O"), NULL, &d);
	printed(^{ HIObjectPrintDebugInfo(o); });
	HIObjectAddDelegate(o, d, kHIDelegateAfter);
	printed(^{ HIObjectPrintDebugInfo(o); });
	printed(^{ HIObjectPrintDebugInfo(NULL); });
	CFRelease(o), CFRelease(d);
	printf("%d\n", (int)HIObjectUnregisterClass(class));
}

int main(void)
{
	Dl_info info;

	setvbuf(stdout, NULL, _IONBF, 0);
	dup2(1, 2); /* (CFShow's) */
	dladdr((void *)HIObjectCreate, &info);
	fprintf(stdout, "library: %s\n", info.dli_fname);
	classes();
	delegates();
	small();
	return 0;
}
