/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* IOKit's HID library and the plug-in it reaches devices through (IOHIDLib.plugin).
 *
 *   finch-hid-test           managers, transactions, preferences, access, and the
 *                            plug-in's interfaces with no device behind them
 *   finch-hid-test devices   this computer's devices: their properties and elements
 *
 * Devices are never opened: opening a keyboard asks the user for permission. */
#include <CoreFoundation/CoreFoundation.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/hid/IOHIDLib.h>
#include <IOKit/hid/IOHIDDevicePlugIn.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char root[1024];   /* where the IOKit in use is installed: "" or build/root */

static void show(const char *what, CFTypeRef object)
{
	char text[512] = "(null)";
	CFStringRef s = object ? CFCopyDescription(object) : NULL;

	if (s != NULL) {
		CFStringGetCString(s, text, sizeof(text), kCFStringEncodingUTF8);
		CFRelease(s);
	}
	/* pointers differ */
	for (char *p = text; (p = strstr(p, "0x")) != NULL;) {
		char *end = p + 2;
		while (strchr("0123456789abcdef", *end) && *end) end++;
		if (end - p > 6) memmove(p + 2, end, strlen(end) + 1);
		p += 2;
	}
	printf("%s: %s\n", what, text);
}

static CFMutableDictionaryRef matching(int page, int usage)
{
	CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
	    &kCFTypeDictionaryValueCallBacks);
	CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &page), m = CFNumberCreate(NULL, kCFNumberIntType, &usage);

	CFDictionarySetValue(d, CFSTR(kIOHIDDeviceUsagePageKey), n);
	CFDictionarySetValue(d, CFSTR(kIOHIDDeviceUsageKey), m);
	CFRelease(n);
	CFRelease(m);
	return d;
}

static void managers(void)
{
	puts("== managers");
	IOHIDManagerRef m = IOHIDManagerCreate(NULL, kIOHIDOptionsTypeNone);
	CFMutableDictionaryRef none = matching(0xfade, 0xfade);
	CFArrayRef two = CFArrayCreate(NULL, (const void *[]){ none, none }, 2, &kCFTypeArrayCallBacks);
	dispatch_queue_t q = dispatch_queue_create("hid", NULL);
	dispatch_semaphore_t done = dispatch_semaphore_create(0);

	show("types", CFCopyTypeIDDescription(IOHIDManagerGetTypeID()));
	show("types", CFCopyTypeIDDescription(IOHIDValueGetTypeID()));
	show("types", CFCopyTypeIDDescription(IOHIDQueueGetTypeID()));
	show("types", CFCopyTypeIDDescription(IOHIDTransactionGetTypeID()));
	printf("before matching: devices %p\n", (void *)IOHIDManagerCopyDevices(m));
	IOHIDManagerSetDeviceMatchingMultiple(m, two);
	CFSetRef devices = IOHIDManagerCopyDevices(m);
	printf("matching nothing: devices %ld\n", devices ? CFSetGetCount(devices) : -1L);
	printf("open %#x\n", IOHIDManagerOpen(m, kIOHIDOptionsTypeNone));
	printf("close %#x\n", IOHIDManagerClose(m, kIOHIDOptionsTypeNone));
	printf("close again %#x\n", IOHIDManagerClose(m, kIOHIDOptionsTypeNone));
	show("no such property", IOHIDManagerGetProperty(m, CFSTR("Nothing")));
	printf("set %d\n", IOHIDManagerSetProperty(m, CFSTR("Something"), CFSTR("here")));
	show("property", IOHIDManagerGetProperty(m, CFSTR("Something")));
	IOHIDManagerSetDispatchQueue(m, q);
	IOHIDManagerSetCancelHandler(m, ^{ puts("canceled"); dispatch_semaphore_signal(done); });
	IOHIDManagerActivate(m);
	IOHIDManagerCancel(m);
	printf("cancel handler %s\n", dispatch_semaphore_wait(done, dispatch_time(0, 5 * NSEC_PER_SEC)) ? "not called" : "called");
	CFRelease(m);
	CFRelease(two);
	CFRelease(none);
	printf("no service: device %p\n", (void *)IOHIDDeviceCreate(NULL, IO_OBJECT_NULL));
}

static CFPlugInRef load(void)
{
	char path[1200];

	snprintf(path, sizeof(path), "%s/System/Library/Extensions/IOHIDFamily.kext/Contents/PlugIns/IOHIDLib.plugin", root);
	CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), true);
	CFPlugInRef p = CFPlugInCreate(NULL, url);
	CFRelease(url);
	return p;
}

/* The plug-in's interface; its factory gives whichever suits the type. */
static IOCFPlugInInterface **instance(CFUUIDRef factory, CFUUIDRef type)
{
	IUnknownVTbl **unknown = CFPlugInInstanceCreate(NULL, factory, type);
	IOCFPlugInInterface **plug = NULL;

	if (unknown == NULL) return NULL;
	(*unknown)->QueryInterface(unknown, CFUUIDGetUUIDBytes(kIOCFPlugInInterfaceID), (LPVOID *)&plug);
	(*unknown)->Release(unknown);
	return plug;
}

static void plugin(void)
{
	static const struct { const char *name; } names[] = { { "device" }, { "older device" } };
	SInt32 score = 0;

	puts("== plug-in");
	CFPlugInRef p = load();
	printf("loads: %s\n", p ? "yes" : "no");
	if (p == NULL) return;
	show("identifier", CFBundleGetIdentifier(CFPlugInGetBundle(p)));

	CFUUIDRef type = kIOHIDDeviceTypeID, old = CFUUIDCreateFromString(NULL, CFSTR("FA12FA38-6F1A-11D4-BA0C-0005028F18D5"));
	CFUUIDRef types[] = { type, old };
	for (int i = 0; i < 2; i++) {
		CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(types[i], p);
		printf("%s: %ld factories\n", names[i].name, factories ? CFArrayGetCount(factories) : -1L);
		if (factories == NULL || CFArrayGetCount(factories) == 0) continue;
		IOCFPlugInInterface **plug = instance(CFArrayGetValueAtIndex(factories, 0), types[i]);
		printf("  instance: %s\n", plug ? "yes" : "no");
		if (plug) printf("  version %d revision %d\n", (*plug)->version, (*plug)->revision);
		CFRelease(factories);
		if (plug == NULL) continue;
		void *found = NULL;
		static const struct { const char *name; CFUUIDBytes id; } asked[] = {
			{ "IUnknown", { 0, 0, 0, 0, 0, 0, 0, 0, 0xc0, 0, 0, 0, 0, 0, 0, 0x46 } },
			{ "nothing", { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 } },
		};
		for (int k = 0; k < 2; k++) {
			found = NULL;
			HRESULT r = (*plug)->QueryInterface(plug, asked[k].id, &found);
			printf("  %s: %#x %s\n", asked[k].name, (unsigned)r, found ? "interface" : "none");
			if (found) (*plug)->Release(found);
		}
		if (i == 0) {
			CFUUIDRef ids[] = { kIOHIDDeviceDeviceInterfaceID, kIOHIDDeviceQueueInterfaceID, kIOHIDDeviceTransactionInterfaceID };
			static const char *const what[] = { "device", "queue", "transaction" };
			for (int k = 0; k < 3; k++) {
				found = NULL;
				HRESULT r = (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(ids[k]), &found);
				printf("  %s: %#x %s\n", what[k], (unsigned)r, found ? "interface" : "none");
				if (found) (*(IUnknownVTbl **)found)->Release(found);
			}
		}
		printf("  probe %#x score %d\n", (*plug)->Probe(plug, NULL, IO_OBJECT_NULL, &score), (int)score);
		if (i == 0) printf("  start %#x\n", (*plug)->Start(plug, NULL, IO_OBJECT_NULL));
		(*plug)->Release(plug);
	}
	CFRelease(old);
	CFRelease(p);
}

static int by_id(const void *a, const void *b)
{
	uint64_t x = IOHIDDeviceGetService(*(IOHIDDeviceRef *)a), y = IOHIDDeviceGetService(*(IOHIDDeviceRef *)b), i = 0, j = 0;

	IORegistryEntryGetRegistryEntryID((io_registry_entry_t)x, &i);
	IORegistryEntryGetRegistryEntryID((io_registry_entry_t)y, &j);
	return i < j ? -1 : i > j;
}

static void devices(void)
{
	IOHIDManagerRef m = IOHIDManagerCreate(NULL, kIOHIDOptionsTypeNone);
	IOHIDManagerSetDeviceMatching(m, NULL);
	CFSetRef set = IOHIDManagerCopyDevices(m);
	CFIndex n = set ? CFSetGetCount(set) : 0;
	IOHIDDeviceRef *all = calloc((size_t)n + 1, sizeof(*all));

	printf("%ld devices\n", n);
	if (n) CFSetGetValues(set, (const void **)all);
	qsort(all, (size_t)n, sizeof(*all), by_id);
	for (CFIndex i = 0; i < n; i++) {
		static const CFStringRef keys[] = { CFSTR(kIOHIDPrimaryUsagePageKey), CFSTR(kIOHIDPrimaryUsageKey), CFSTR(kIOHIDVendorIDKey),
			CFSTR(kIOHIDMaxInputReportSizeKey), CFSTR(kIOHIDMaxOutputReportSizeKey), CFSTR(kIOHIDMaxFeatureReportSizeKey) };
		printf("device %ld:", i);
		for (size_t k = 0; k < sizeof(keys) / sizeof(keys[0]); k++) {
			CFTypeRef v = IOHIDDeviceGetProperty(all[i], keys[k]);
			int number = -1;
			if (v && CFGetTypeID(v) == CFNumberGetTypeID()) CFNumberGetValue(v, kCFNumberIntType, &number);
			printf(" %d", number);
		}
		printf(" keyboard %d", IOHIDDeviceConformsTo(all[i], kHIDPage_GenericDesktop, kHIDUsage_GD_Keyboard));
		CFArrayRef elements = IOHIDDeviceCopyMatchingElements(all[i], NULL, kIOHIDOptionsTypeNone);
		CFIndex count = elements ? CFArrayGetCount(elements) : 0;
		uint64_t hash = 14695981039346656037u;
		for (CFIndex k = 0; k < count; k++) {
			IOHIDElementRef e = (IOHIDElementRef)CFArrayGetValueAtIndex(elements, k);
			uint64_t facts[] = { IOHIDElementGetCookie(e), IOHIDElementGetType(e), IOHIDElementGetUsagePage(e), IOHIDElementGetUsage(e),
				IOHIDElementGetReportID(e), IOHIDElementGetReportSize(e), IOHIDElementGetReportCount(e), IOHIDElementIsArray(e),
				(uint64_t)IOHIDElementGetLogicalMin(e), (uint64_t)IOHIDElementGetLogicalMax(e), (uint64_t)IOHIDElementGetPhysicalMax(e),
				IOHIDElementGetParent(e) ? IOHIDElementGetCookie(IOHIDElementGetParent(e)) : 0 };
			for (size_t f = 0; f < sizeof(facts) / sizeof(facts[0]); f++) hash = (hash ^ facts[f]) * 1099511628211u;
		}
		printf(" elements %ld %016llx\n", count, hash);
		IOHIDQueueRef queue = IOHIDQueueCreate(NULL, all[i], 8, kIOHIDOptionsTypeNone);
		IOHIDTransactionRef t = IOHIDTransactionCreate(NULL, all[i], kIOHIDTransactionDirectionTypeOutput, kIOHIDOptionsTypeNone);
		printf("  queue depth %ld", queue ? IOHIDQueueGetDepth(queue) : -1L);
		if (queue && count) {
			IOHIDElementRef e = NULL;
			for (CFIndex k = 0; k < count && !e; k++) {
				IOHIDElementRef c = (IOHIDElementRef)CFArrayGetValueAtIndex(elements, k);
				if (IOHIDElementGetType(c) <= kIOHIDElementTypeInput_ScanCodes) e = c;
			}
			if (e) {
				IOHIDQueueAddElement(queue, e);
				printf(" has %d", IOHIDQueueContainsElement(queue, e));
				IOHIDQueueRemoveElement(queue, e);
				printf(" then %d", IOHIDQueueContainsElement(queue, e));
			}
		}
		printf("; transaction direction %d\n", t ? (int)IOHIDTransactionGetDirection(t) : -1);
		if (queue) CFRelease(queue);
		if (t) CFRelease(t);
		if (elements) CFRelease(elements);
	}
}

int main(int argc, char *argv[])
{
	Dl_info info;

	setvbuf(stdout, NULL, _IOLBF, 0);
	if (dladdr((void *)IOHIDManagerCreate, &info) == 0) return 1;
	printf("%s\n", info.dli_fname);
	strlcpy(root, info.dli_fname, sizeof(root));
	char *system = strstr(root, "/System/Library/Frameworks/");
	if (system != NULL) *system = 0;
	if (argc > 1 && strcmp(argv[1], "devices") == 0) {
		devices();
		return 0;
	}
	managers();
	plugin();
	return 0;
}
