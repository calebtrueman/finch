/* SPDX-License-Identifier: MIT OR Apache-2.0
 * A force feedback plug-in of the test's own, in place of IOKit's: service 0x1234 names
 * the bundle the test makes, and gets this one, which prints what it's asked. */
#include <CoreFoundation/CoreFoundation.h>
#include <ForceFeedback/IOForceFeedbackLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <stdio.h>
#include "forcefeedback-plugin.h"

struct ff_plugin ff_plugin = { .caps = {
	.ffSpecVer = { .majorRev = 1 }, .supportedEffects = 0xfff, .emulatedEffects = FFCAP_ET_SINE | FFCAP_ET_CUSTOMFORCE,
	.subType = FFCAP_ST_VIBRATION, .numFfAxes = 2, .ffAxes = { FFJOFS_X, FFJOFS_Y }, .storageCapacity = 7, .playbackCapacity = 3,
	.firmwareVer = { .majorRev = 2 }, .hardwareVer = { .majorRev = 3 }, .driverVer = { .majorRev = 4 } } };
static HRESULT answer(int call) { return ff_plugin.fail == call ? ff_plugin.error : S_OK; }

static HRESULT query(void *self, REFIID iid, LPVOID *out);
static ULONG retain(void *self) { return ++ff_plugin.references; }
static ULONG release(void *self) { printf("    plug-in: release\n"); return --ff_plugin.references; }

static HRESULT version(void *self, ForceFeedbackVersion *v) { printf("    plug-in: version\n"); return S_OK; }
static HRESULT initialize(void *self, NumVersion api, io_object_t device, boolean_t begin)
{
	printf("    plug-in: %s api %d.%d stage %#x rev %d device %#x\n", begin ? "initialize" : "terminate", api.majorRev,
	    api.minorAndBugRev, api.stage, api.nonRelRev, device);
	return answer(begin ? ff_initialize : ff_terminate);
}
static HRESULT destroy(void *self, FFEffectDownloadID id) { printf("    plug-in: destroy %u\n", id); return answer(ff_destroy); }

static HRESULT download(void *self, CFUUIDRef type, FFEffectDownloadID *id, FFEFFECT *e, FFEffectParameterFlag flags)
{
	printf("    plug-in: download id %u type %02x flags %#x: size %u flags %#x duration %u period %u gain %u trigger %#x repeat %u delay %u\n",
	    *id, CFUUIDGetUUIDBytes(type).byte3, (unsigned)flags, e->dwSize, e->dwFlags, e->dwDuration, e->dwSamplePeriod, e->dwGain,
	    e->dwTriggerButton, e->dwTriggerRepeatInterval, e->dwStartDelay);
	printf("      axes %u:", e->cAxes);
	for (DWORD i = 0; e->rgdwAxes && i < e->cAxes; i++) printf(" %u", e->rgdwAxes[i]);
	printf(", direction:");
	for (DWORD i = 0; e->rglDirection && i < e->cAxes; i++) printf(" %d", e->rglDirection[i]);
	if (e->lpEnvelope) printf(", envelope %u %u %u %u %u", e->lpEnvelope->dwSize, e->lpEnvelope->dwAttackLevel,
	    e->lpEnvelope->dwAttackTime, e->lpEnvelope->dwFadeLevel, e->lpEnvelope->dwFadeTime);
	printf(", specifics %u:", e->cbTypeSpecificParams);
	for (DWORD i = 0; e->lpvTypeSpecificParams && i < e->cbTypeSpecificParams / 4 && i < 4; i++)
		printf(" %d", ((int *)e->lpvTypeSpecificParams)[i]);
	printf("\n");
	if (answer(ff_download) != S_OK) return answer(ff_download);
	if (!*id) *id = ++ff_plugin.next_id;
	return S_OK;
}
static HRESULT escape(void *self, FFEffectDownloadID id, FFEFFESCAPE *e)
{
	printf("    plug-in: escape %u command %d\n", id, e ? (int)e->dwCommand : -1);
	return answer(ff_escape);
}
static HRESULT status(void *self, FFEffectDownloadID id, FFEffectStatusFlag *s)
{
	printf("    plug-in: status %u (was %u)\n", id, (unsigned)*s);
	*s = FFEGES_PLAYING;
	return answer(ff_status);
}
static HRESULT capabilities(void *self, FFCAPABILITIES *c)
{
	printf("    plug-in: capabilities\n");
	*c = ff_plugin.caps;
	return answer(ff_capabilities);
}
static HRESULT state(void *self, ForceFeedbackDeviceState *s)
{
	printf("    plug-in: state size %u\n", s->dwSize);
	s->dwState = FFGFFS_POWERON | FFGFFS_ACTUATORSON;
	s->dwLoad = 50;
	return answer(ff_state);
}
static HRESULT command(void *self, FFCommandFlag c) { printf("    plug-in: command %#x\n", (unsigned)c); return answer(ff_command); }
static HRESULT property(void *self, FFProperty p, void *value)
{
	printf("    plug-in: property %u = %u\n", (unsigned)p, *(UInt32 *)value);
	return answer(ff_property);
}
static HRESULT start(void *self, FFEffectDownloadID id, FFEffectStartFlag mode, UInt32 iterations)
{
	printf("    plug-in: start %u mode %#x iterations %u\n", id, (unsigned)mode, iterations);
	return answer(ff_start);
}
static HRESULT stop(void *self, FFEffectDownloadID id) { printf("    plug-in: stop %u\n", id); return answer(ff_stop); }

static IOForceFeedbackDeviceInterface device = { NULL, query, retain, release, version, initialize, destroy, download, escape,
	status, capabilities, state, command, property, start, stop };
static IOForceFeedbackDeviceInterface *device_object = &device;

static HRESULT query(void *self, REFIID iid, LPVOID *out)
{
	CFUUIDRef asked = CFUUIDCreateFromUUIDBytes(NULL, iid);
	bool ours = CFEqual(asked, kIOForceFeedbackDeviceInterfaceID);
	CFRelease(asked);
	printf("    plug-in: query %s\n", ours ? "device interface" : "something else");
	if (!ours || ff_plugin.fail == ff_query) return E_NOINTERFACE;
	ff_plugin.references++;
	*out = &device_object;
	return S_OK;
}

static IOCFPlugInInterface factory = { NULL, query, retain, release, 1, 0, NULL, NULL, NULL };
static IOCFPlugInInterface *factory_object = &factory;

static IOReturn create(io_service_t service, CFUUIDRef type, CFUUIDRef interface, IOCFPlugInInterface ***out, SInt32 *score)
{
	if (service != FF_TEST_SERVICE) return IOCreatePlugInInterfaceForService(service, type, interface, out, score);
	printf("    IOKit: create plug-in, %s, %s\n", CFEqual(type, kIOForceFeedbackLibTypeID) ? "force feedback" : "another type",
	    CFEqual(interface, kIOCFPlugInInterfaceID) ? "plug-in interface" : "another interface");
	if (ff_plugin.fail == ff_create) return kIOReturnNoResources;
	*out = &factory_object;
	*score = 0;
	return kIOReturnSuccess;
}
static kern_return_t destroy_plugin(IOCFPlugInInterface **plugin)
{
	if (plugin != &factory_object) return IODestroyPlugInInterface(plugin);
	printf("    IOKit: destroy plug-in\n");
	return KERN_SUCCESS;
}
static kern_return_t properties(io_registry_entry_t entry, CFMutableDictionaryRef *out, CFAllocatorRef allocator, IOOptionBits options)
{
	if (entry != FF_TEST_SERVICE) return IORegistryEntryCreateCFProperties(entry, out, allocator, options);
	if (ff_plugin.fail == ff_properties) return kIOReturnNoResources;
	*out = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	if (!ff_plugin.bundle) return KERN_SUCCESS;
	CFMutableDictionaryRef types = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(types, CFSTR("F4545CE5-BF5B-11D6-A4BB-0003933E3E3E"), ff_plugin.bundle);
	CFDictionarySetValue(types, CFSTR("00000000-BF5B-11D6-A4BB-0003933E3E3E"), CFSTR("Other.plugin"));
	CFDictionarySetValue(*out, CFSTR(kIOCFPlugInTypesKey), types);
	CFRelease(types);
	return KERN_SUCCESS;
}

#define INTERPOSE(new, old) \
	__attribute__((used, section("__DATA,__interpose"))) static struct { const void *n, *o; } interpose_##old = { new, old }
INTERPOSE(create, IOCreatePlugInInterfaceForService);
INTERPOSE(destroy_plugin, IODestroyPlugInInterface);
INTERPOSE(properties, IORegistryEntryCreateCFProperties);
