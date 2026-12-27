/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * ForceFeedback, Finch's. A device's service names, under IOCFPlugInTypes, a plug-in in
 * /System/Library/Extensions that speaks IOForceFeedbackDeviceInterface. The framework
 * loads it, checks and keeps each effect's definition, and hands the plug-in whole effects
 * to download, play and stop.
 *
 * An effect outlives its device: releasing a device only cuts its effects loose, and calls
 * on them then fail with FFERR_DEVICERELEASED. Devices still open at exit are released, so that
 * no motor is left running.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <ForceFeedback/IOForceFeedbackLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#define EXPORT __attribute__((visibility("default")))

extern IOReturn IOCreatePlugInInterfaceForService(io_service_t, CFUUIDRef, CFUUIDRef, IOCFPlugInInterface ***, SInt32 *)
    __attribute__((weak_import));
extern kern_return_t IODestroyPlugInInterface(IOCFPlugInInterface **) __attribute__((weak_import));

typedef struct __FFEHIDDEN Effect;
typedef struct __FFDHIDDEN Device;

struct __FFDHIDDEN {
	UInt32 gain;
	UInt32 autocenter;
	IOForceFeedbackDeviceInterface **plugin;
	Effect *effects;
	Device *next;
	FFCAPABILITIES caps;
};

struct __FFEHIDDEN {
	CFUUIDRef type; /* as given, not retained (callers pass the constant UUIDs) */
	FFEffectDownloadID download; /* 0: not in the device */
	Device *device; /* NULL once the device is released */
	Effect *next;
	FFEFFECT def; /* its pointers are the effect's own copies */
};

static Device *devices;

static const NumVersion api_version = { .majorRev = kFFAPIMajorRev, .minorAndBugRev = kFFAPIMinorAndBugRev,
	.stage = kFFAPIStage, .nonRelRev = kFFAPINonRelRev };

/* MARK: - Plug-ins */

struct type_search { CFUUIDRef wanted; CFStringRef path; };

static void match_type(const void *key, const void *value, void *context)
{
	struct type_search *search = context;
	CFUUIDRef uuid = CFUUIDCreateFromString(NULL, key);
	if (!uuid) return;
	if (CFEqual(uuid, search->wanted)) search->path = value;
	CFRelease(uuid);
}

/* Whether the service names a force feedback plug-in whose code is there and loads. */
static bool has_plugin(io_service_t service)
{
	CFMutableDictionaryRef properties = NULL;
	if (IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) != KERN_SUCCESS || !properties)
		return false;
	bool found = false;
	struct type_search search = { kIOForceFeedbackLibTypeID, NULL };
	CFDictionaryRef types = CFDictionaryGetValue(properties, CFSTR(kIOCFPlugInTypesKey));
	if (types) CFDictionaryApplyFunction(types, match_type, &search);
	if (search.path) {
		CFStringRef bundle = CFStringCreateWithFormat(NULL, NULL, CFSTR("/System/Library/Extensions/%@"), search.path);
		CFURLRef url = CFURLCreateWithFileSystemPath(NULL, bundle, kCFURLPOSIXPathStyle, true);
		CFDictionaryRef info = url ? CFBundleCopyInfoDictionaryInDirectory(url) : NULL;
		CFStringRef executable = info ? CFDictionaryGetValue(info, kCFBundleExecutableKey) : NULL;
		if (executable) {
			CFStringRef path = CFStringCreateWithFormat(NULL, NULL, CFSTR("%@/Contents/MacOS/%@"), bundle, executable);
			char file[PATH_MAX];
			struct stat st;
			if (CFStringGetFileSystemRepresentation(path, file, sizeof file) && stat(file, &st) == 0) {
				void *image = dlopen(file, RTLD_LAZY);
				found = image != NULL;
				if (image) dlclose(image);
			}
			CFRelease(path);
		}
		if (info) CFRelease(info);
		if (url) CFRelease(url);
		CFRelease(bundle);
	}
	CFRelease(properties);
	return found;
}

static IOForceFeedbackDeviceInterface **open_plugin(io_service_t service)
{
	if (!has_plugin(service) || !IOCreatePlugInInterfaceForService || !IODestroyPlugInInterface) return NULL;
	IOCFPlugInInterface **factory = NULL;
	SInt32 score = 0;
	if (IOCreatePlugInInterfaceForService(service, kIOForceFeedbackLibTypeID, kIOCFPlugInInterfaceID, &factory, &score) != kIOReturnSuccess)
		return NULL;
	void *plugin = NULL;
	HRESULT result = (*factory)->QueryInterface(factory, CFUUIDGetUUIDBytes(kIOForceFeedbackDeviceInterfaceID), &plugin);
	IODestroyPlugInInterface(factory);
	return result == S_OK ? plugin : NULL;
}

/* MARK: - Effects' definitions */

enum { et_periodic = FFCAP_ET_SQUARE | FFCAP_ET_SINE | FFCAP_ET_TRIANGLE | FFCAP_ET_SAWTOOTHUP | FFCAP_ET_SAWTOOTHDOWN,
	et_condition = FFCAP_ET_SPRING | FFCAP_ET_DAMPER | FFCAP_ET_INERTIA | FFCAP_ET_FRICTION };

/* The FFCAP_ET_ bit for an effect's type, 0 for one that isn't the API's. */
static UInt32 type_bit(CFUUIDRef type)
{
	/* the types' UUIDs differ in one byte, and count up in the bits' order */
	CFUUIDBytes first = CFUUIDGetUUIDBytes(kFFEffectType_ConstantForce_ID), bytes = CFUUIDGetUUIDBytes(type);
	int index = bytes.byte3 - first.byte3;
	bytes.byte3 = first.byte3;
	if (memcmp(&bytes, &first, sizeof bytes) != 0 || index < 0 || index > 11) return 0;
	return 1u << index;
}

static bool within(LONG value) { return value >= -FF_FFNOMINALMAX && value <= FF_FFNOMINALMAX; }

static bool valid_specifics(CFUUIDRef type, const FFEFFECT *def)
{
	const void *params = def->lpvTypeSpecificParams;
	DWORD size = def->cbTypeSpecificParams;
	if (!params || !size) return false;
	UInt32 bit = type_bit(type);
	if (bit == FFCAP_ET_CONSTANTFORCE) {
		const FFCONSTANTFORCE *force = params;
		return size >= sizeof *force && within(force->lMagnitude);
	}
	if (bit == FFCAP_ET_RAMPFORCE) {
		const FFRAMPFORCE *force = params;
		return def->dwDuration != FF_INFINITE && size >= sizeof *force && within(force->lStart) && within(force->lEnd);
	}
	if (bit & et_periodic) {
		const FFPERIODIC *wave = params;
		return size >= sizeof *wave && wave->dwMagnitude <= FF_FFNOMINALMAX && wave->dwPhase < 360 * FF_DEGREES;
	}
	if (bit & et_condition) {
		/* one for each axis may follow; only the first is looked at */
		const FFCONDITION *c = params;
		return size >= sizeof *c && within(c->lOffset) && within(c->lPositiveCoefficient) && within(c->lNegativeCoefficient) &&
		    c->dwPositiveSaturation <= FF_FFNOMINALMAX && c->dwNegativeSaturation <= FF_FFNOMINALMAX &&
		    (DWORD)c->lDeadBand <= FF_FFNOMINALMAX;
	}
	if (bit == FFCAP_ET_CUSTOMFORCE) {
		const FFCUSTOMFORCE *force = params;
		return size >= sizeof *force && force->cChannels && force->cSamples % force->cChannels == 0;
	}
	return false;
}

static bool valid_envelope(const FFENVELOPE *envelope)
{
	return envelope->dwSize >= sizeof *envelope && envelope->dwAttackLevel <= FF_FFNOMINALMAX && envelope->dwFadeLevel <= FF_FFNOMINALMAX;
}

/* Whether the device has all of these axes (as FFJOFS_ offsets). */
static bool has_axes(const Device *device, const DWORD *axes, DWORD count)
{
	if (count > device->caps.numFfAxes) return false;
	for (DWORD i = 0; i < count; i++) {
		UInt32 n = 0;
		while (n < device->caps.numFfAxes && device->caps.ffAxes[n] != axes[i]) n++;
		if (n == device->caps.numFfAxes) return false;
	}
	return true;
}

/* A copy of `size` bytes in *slot, in place of what it held. */
static bool keep(void **slot, const void *bytes, size_t size)
{
	void *copy = malloc(size);
	free(*slot);
	*slot = copy;
	if (copy) memcpy(copy, bytes, size);
	return copy != NULL;
}
#define KEEP(field, bytes, size) keep((void **)&(field), bytes, size)

static void drop_definition(Effect *effect)
{
	free(effect->def.rgdwAxes);
	free(effect->def.rglDirection);
	free(effect->def.lpEnvelope);
	free(effect->def.lpvTypeSpecificParams);
	effect->def.rgdwAxes = NULL;
	effect->def.rglDirection = NULL;
	effect->def.lpEnvelope = NULL;
	effect->def.lpvTypeSpecificParams = NULL;
}

/* Take a whole definition; the effect holds none before. */
static HRESULT take_definition(Effect *effect, const FFEFFECT *def)
{
	if (def->dwGain > FF_FFNOMINALMAX || !def->cAxes || !def->rgdwAxes) return FFERR_INVALIDPARAM;
	if (!has_axes(effect->device, def->rgdwAxes, def->cAxes)) return (HRESULT)FFERR_UNSUPPORTEDAXIS;
	if (!def->rglDirection || (def->lpEnvelope && !valid_envelope(def->lpEnvelope)) || !valid_specifics(effect->type, def))
		return FFERR_INVALIDPARAM;
	effect->def = *def;
	effect->def.rgdwAxes = NULL;
	effect->def.rglDirection = NULL;
	effect->def.lpEnvelope = NULL;
	effect->def.lpvTypeSpecificParams = NULL;
	if (!KEEP(effect->def.rgdwAxes, def->rgdwAxes, def->cAxes * sizeof(DWORD)) ||
	    !KEEP(effect->def.rglDirection, def->rglDirection, def->cAxes * sizeof(LONG)) ||
	    (def->lpEnvelope && !KEEP(effect->def.lpEnvelope, def->lpEnvelope, sizeof(FFENVELOPE))))
		return FFERR_OUTOFMEMORY;
	if (!KEEP(effect->def.lpvTypeSpecificParams, def->lpvTypeSpecificParams, def->cbTypeSpecificParams)) {
		effect->def.cbTypeSpecificParams = 0;
		return FFERR_OUTOFMEMORY;
	}
	return FF_OK;
}

static HRESULT download(Effect *effect, FFEffectParameterFlag flags)
{
	IOForceFeedbackDeviceInterface **plugin = effect->device->plugin;
	return (*plugin)->DownloadEffect(plugin, effect->type, &effect->download, &effect->def, flags);
}

/* MARK: - Devices */

__attribute__((destructor)) static void release_devices(void)
{
	while (devices && FFReleaseDevice(devices) == FF_OK) {}
}

EXPORT HRESULT FFIsForceFeedback(io_service_t service)
{
	IOForceFeedbackDeviceInterface **plugin = service ? open_plugin(service) : NULL;
	if (!plugin) return FFERR_INVALIDPARAM;
	(*plugin)->Release(plugin);
	return FF_OK;
}

EXPORT HRESULT FFCreateDevice(io_service_t service, FFDeviceObjectReference *out)
{
	if (!service || !out) return FFERR_INVALIDPARAM;
	IOForceFeedbackDeviceInterface **plugin = open_plugin(service);
	if (!plugin) return (HRESULT)FFERR_NOINTERFACE;
	Device *device = calloc(1, sizeof *device);
	if (!device) {
		(*plugin)->Release(plugin);
		return FFERR_OUTOFMEMORY;
	}
	device->gain = FF_FFNOMINALMAX;
	device->plugin = plugin;
	HRESULT result = (*plugin)->InitializeTerminate(plugin, api_version, service, true);
	if (result == FF_OK) result = (*plugin)->GetForceFeedbackCapabilities(plugin, &device->caps);
	if (result != FF_OK) {
		free(device);
		return result;
	}
	device->next = devices;
	devices = device;
	*out = device;
	return FF_OK;
}

EXPORT HRESULT FFReleaseDevice(FFDeviceObjectReference device)
{
	if (!device) return FFERR_INVALIDPARAM;
	for (Effect *effect = device->effects; effect; effect = effect->next) effect->device = NULL;
	for (Device **link = &devices; *link; link = &(*link)->next) {
		if (*link == device) {
			*link = device->next;
			break;
		}
	}
	IOForceFeedbackDeviceInterface **plugin = device->plugin;
	(*plugin)->SendForceFeedbackCommand(plugin, FFSFFC_STOPALL);
	(*plugin)->SendForceFeedbackCommand(plugin, FFSFFC_RESET);
	HRESULT result = (*plugin)->InitializeTerminate(plugin, api_version, 0, false);
	(*plugin)->Release(plugin);
	free(device);
	return result;
}

EXPORT HRESULT FFDeviceEscape(FFDeviceObjectReference device, FFEFFESCAPE *escape)
{
	if (!device || !escape || !escape->dwSize) return FFERR_INVALIDPARAM;
	return (*device->plugin)->Escape(device->plugin, 0, escape);
}

EXPORT HRESULT FFDeviceGetForceFeedbackState(FFDeviceObjectReference device, FFState *state)
{
	if (!device || !state) return FFERR_INVALIDPARAM;
	ForceFeedbackDeviceState now = { .dwSize = sizeof now };
	HRESULT result = (*device->plugin)->GetForceFeedbackState(device->plugin, &now);
	if (result == FF_OK) *state = now.dwState;
	return result;
}

EXPORT HRESULT FFDeviceSendForceFeedbackCommand(FFDeviceObjectReference device, FFCommandFlag command)
{
	if (!device) return FFERR_INVALIDPARAM;
	return (*device->plugin)->SendForceFeedbackCommand(device->plugin, command);
}

EXPORT HRESULT FFDeviceSetForceFeedbackProperty(FFDeviceObjectReference device, FFProperty property, void *value)
{
	if (!device || !value || !property) return FFERR_INVALIDPARAM;
	if (property == FFPROP_FFGAIN && *(UInt32 *)value > FF_FFNOMINALMAX) return FFERR_INVALIDPARAM;
	if (property == FFPROP_AUTOCENTER && *(UInt32 *)value > 1) return FFERR_INVALIDPARAM;
	/* (other properties are the plug-in's to judge) */
	HRESULT result = (*device->plugin)->SetProperty(device->plugin, property, value);
	if (result != FF_OK) return result;
	if (property == FFPROP_FFGAIN) device->gain = *(UInt32 *)value;
	if (property == FFPROP_AUTOCENTER) device->autocenter = *(UInt32 *)value;
	return FF_OK;
}

EXPORT HRESULT FFDeviceGetForceFeedbackProperty(FFDeviceObjectReference device, FFProperty property, void *value, IOByteCount size)
{
	if (!device || !value) return FFERR_INVALIDPARAM;
	if (property != FFPROP_FFGAIN && property != FFPROP_AUTOCENTER) return (HRESULT)FFERR_UNSUPPORTED;
	if (size != sizeof(UInt32)) return FFERR_INVALIDPARAM;
	*(UInt32 *)value = property == FFPROP_FFGAIN ? device->gain : device->autocenter;
	return FF_OK;
}

EXPORT HRESULT FFDeviceSetCooperativeLevel(FFDeviceObjectReference device, void *task, FFCooperativeLevelFlag flags)
{
	bool exclusive = flags & FFSCL_EXCLUSIVE, shared = flags & FFSCL_NONEXCLUSIVE;
	bool foreground = flags & FFSCL_FOREGROUND, background = flags & FFSCL_BACKGROUND;
	if (!device || !task || exclusive == shared || foreground == background) return FFERR_INVALIDPARAM;
	return (HRESULT)FFERR_UNSUPPORTED; /* (macOS never had the levels) */
}

EXPORT HRESULT FFDeviceGetForceFeedbackCapabilities(FFDeviceObjectReference device, FFCAPABILITIES *caps)
{
	if (!device || !caps) return FFERR_INVALIDPARAM;
	*caps = device->caps;
	return FF_OK;
}

/* MARK: - Effects */

EXPORT HRESULT FFDeviceCreateEffect(FFDeviceObjectReference device, CFUUIDRef type, FFEFFECT *def, FFEffectObjectReference *out)
{
	*out = NULL;
	if (!device) return FFERR_INVALIDPARAM;
	Effect *effect = calloc(1, sizeof *effect);
	if (!effect) return FFERR_OUTOFMEMORY;
	effect->type = type;
	effect->device = device;
	if (def) {
		HRESULT result = take_definition(effect, def);
		if (result != FF_OK) {
			drop_definition(effect);
			free(effect);
			return result;
		}
	} else {
		effect->def = (FFEFFECT){ .dwSize = sizeof(FFEFFECT), .dwFlags = FFEFF_CARTESIAN, .dwGain = FF_FFNOMINALMAX,
			.dwTriggerButton = FFEB_NOTRIGGER };
	}
	effect->next = device->effects;
	device->effects = effect;
	*out = effect;
	/* a definition goes to the device at once; if that fails the effect is still the caller's */
	return def ? download(effect, FFEP_ALLPARAMS) : FF_OK;
}

EXPORT HRESULT FFDeviceReleaseEffect(FFDeviceObjectReference device, FFEffectObjectReference effect)
{
	if (!device || !effect) return FFERR_INVALIDPARAM;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	Effect **link = &device->effects;
	while (*link && *link != effect) link = &(*link)->next;
	if (!*link) return FFERR_INVALIDPARAM;
	*link = effect->next;
	HRESULT result = FF_OK;
	if (effect->download) {
		(*device->plugin)->StopEffect(device->plugin, effect->download);
		result = (*device->plugin)->DestroyEffect(device->plugin, effect->download);
	}
	drop_definition(effect);
	free(effect);
	return result;
}

EXPORT HRESULT FFEffectDownload(FFEffectObjectReference effect)
{
	if (!effect) return FFERR_INVALIDPARAM;
	if (effect->download) return FF_FALSE;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	return download(effect, FFEP_ALLPARAMS);
}

EXPORT HRESULT FFEffectUnload(FFEffectObjectReference effect)
{
	if (!effect) return FFERR_INVALIDPARAM;
	if (!effect->download) return (HRESULT)FFERR_NOTDOWNLOADED;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	IOForceFeedbackDeviceInterface **plugin = effect->device->plugin;
	HRESULT result = (*plugin)->DestroyEffect(plugin, effect->download);
	if (result == FF_OK) effect->download = 0;
	return result;
}

EXPORT HRESULT FFEffectEscape(FFEffectObjectReference effect, FFEFFESCAPE *escape)
{
	if (!effect) return FFERR_INVALIDPARAM;
	if (!effect->download) return (HRESULT)FFERR_NOTDOWNLOADED;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	return (*effect->device->plugin)->Escape(effect->device->plugin, effect->download, escape);
}

EXPORT HRESULT FFEffectStart(FFEffectObjectReference effect, UInt32 iterations, FFEffectStartFlag flags)
{
	if (!effect || !iterations) return FFERR_INVALIDPARAM;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	if (!effect->download) {
		if (flags & FFES_NODOWNLOAD) return (HRESULT)FFERR_NOTDOWNLOADED;
		HRESULT result = download(effect, FFEP_ALLPARAMS);
		if (result != FF_OK) return result;
	}
	return (*effect->device->plugin)->StartEffect(effect->device->plugin, effect->download, flags & FFES_SOLO, iterations);
}

EXPORT HRESULT FFEffectStop(FFEffectObjectReference effect)
{
	if (!effect) return FFERR_INVALIDPARAM;
	if (!effect->download) return (HRESULT)FFERR_NOTDOWNLOADED;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	return (*effect->device->plugin)->StopEffect(effect->device->plugin, effect->download);
}

EXPORT HRESULT FFEffectGetEffectStatus(FFEffectObjectReference effect, FFEffectStatusFlag *status)
{
	if (!effect || !status) return FFERR_INVALIDPARAM;
	if (!effect->download) return (HRESULT)FFERR_NOTDOWNLOADED;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	*status = FFEGES_NOTPLAYING;
	HRESULT result = (*effect->device->plugin)->GetEffectStatus(effect->device->plugin, effect->download, status);
	if (effect->device->caps.emulatedEffects & type_bit(effect->type)) *status |= FFEGES_EMULATED;
	return result;
}

EXPORT HRESULT FFEffectGetParameters(FFEffectObjectReference effect, FFEFFECT *out, FFEffectParameterFlag flags)
{
	if (!effect || !out) return FFERR_INVALIDPARAM;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	const FFEFFECT *def = &effect->def;
	/* The caller's counts say how much room its arrays have, and come back as the effect's own.
	 * What was asked for before the one that doesn't fit has been written by then. */
	if (flags & FFEP_DURATION) out->dwDuration = def->dwDuration;
	if (flags & (FFEP_AXES | FFEP_DIRECTION)) {
		DWORD room = out->cAxes;
		out->cAxes = def->cAxes;
		if (room < def->cAxes) return (HRESULT)FFERR_MOREDATA;
		if (flags & FFEP_AXES) {
			if (!out->rgdwAxes) return FFERR_INVALIDPARAM;
			if (def->rgdwAxes) memcpy(out->rgdwAxes, def->rgdwAxes, def->cAxes * sizeof(DWORD));
		}
		if (flags & FFEP_DIRECTION) {
			if (!out->rglDirection) return FFERR_INVALIDPARAM;
			if (def->rglDirection) memcpy(out->rglDirection, def->rglDirection, def->cAxes * sizeof(LONG));
		}
	}
	if (flags & FFEP_TRIGGERBUTTON) out->dwTriggerButton = def->dwTriggerButton;
	if (flags & FFEP_TRIGGERREPEATINTERVAL) out->dwTriggerRepeatInterval = def->dwTriggerRepeatInterval;
	if (flags & FFEP_ENVELOPE) {
		if (!out->lpEnvelope) return FFERR_INVALIDPARAM;
		/* (Apple's copies 80 bytes here, 60 past the end of both) */
		if (def->lpEnvelope) *out->lpEnvelope = *def->lpEnvelope;
		else out->lpEnvelope = NULL;
	}
	if (flags & FFEP_GAIN) out->dwGain = def->dwGain;
	if (flags & FFEP_SAMPLEPERIOD) out->dwSamplePeriod = def->dwSamplePeriod;
	if (flags & FFEP_TYPESPECIFICPARAMS) {
		DWORD room = out->cbTypeSpecificParams;
		out->cbTypeSpecificParams = def->cbTypeSpecificParams;
		if (room < def->cbTypeSpecificParams) return (HRESULT)FFERR_MOREDATA;
		if (!out->lpvTypeSpecificParams) return FFERR_INVALIDPARAM;
		if (def->lpvTypeSpecificParams) memcpy(out->lpvTypeSpecificParams, def->lpvTypeSpecificParams, def->cbTypeSpecificParams);
		else out->lpvTypeSpecificParams = NULL;
	}
	if (flags & FFEP_STARTDELAY) out->dwStartDelay = def->dwStartDelay;
	return FF_OK;
}

/* A new number of axes: the other array keeps its values, with zeros for the added ones. */
static bool resize(DWORD **array, DWORD from, DWORD to)
{
	if (!*array || to <= from) return true;
	DWORD *grown = realloc(*array, to * sizeof **array);
	if (!grown) return false;
	memset(grown + from, 0, (to - from) * sizeof *grown);
	*array = grown;
	return true;
}

EXPORT HRESULT FFEffectSetParameters(FFEffectObjectReference effect, FFEFFECT *from, FFEffectParameterFlag flags)
{
	if (!effect || !from) return FFERR_INVALIDPARAM;
	if (!effect->device) return (HRESULT)FFERR_DEVICERELEASED;
	FFEFFECT *def = &effect->def;
	if (flags == FFEP_ALLPARAMS) {
		drop_definition(effect);
		HRESULT result = take_definition(effect, from);
		return result == FF_OK ? download(effect, flags) : result;
	}
	/* One at a time; those before the one that's refused stay set. */
	if (flags & FFEP_DURATION) def->dwDuration = from->dwDuration;
	if (flags & FFEP_AXES) {
		if (!from->cAxes || !from->rgdwAxes) return FFERR_INVALIDPARAM;
		if (!has_axes(effect->device, from->rgdwAxes, from->cAxes)) return (HRESULT)FFERR_UNSUPPORTEDAXIS;
		if (!resize((DWORD **)&def->rglDirection, def->cAxes, from->cAxes) ||
		    !KEEP(def->rgdwAxes, from->rgdwAxes, from->cAxes * sizeof(DWORD)))
			return FFERR_OUTOFMEMORY;
		def->cAxes = from->cAxes;
	}
	if (flags & FFEP_DIRECTION) {
		if (!from->cAxes || !from->rglDirection) return FFERR_INVALIDPARAM;
		if (from->cAxes > effect->device->caps.numFfAxes) return (HRESULT)FFERR_UNSUPPORTEDAXIS;
		if (!resize((DWORD **)&def->rgdwAxes, def->cAxes, from->cAxes) ||
		    !KEEP(def->rglDirection, from->rglDirection, from->cAxes * sizeof(LONG)))
			return FFERR_OUTOFMEMORY;
		def->cAxes = from->cAxes;
	}
	if (flags & FFEP_TRIGGERBUTTON) def->dwTriggerButton = from->dwTriggerButton;
	if (flags & FFEP_TRIGGERREPEATINTERVAL) def->dwTriggerRepeatInterval = from->dwTriggerRepeatInterval;
	if (flags & FFEP_ENVELOPE) {
		free(def->lpEnvelope);
		def->lpEnvelope = NULL;
		if (from->lpEnvelope) {
			if (!valid_envelope(from->lpEnvelope)) return FFERR_INVALIDPARAM;
			if (!KEEP(def->lpEnvelope, from->lpEnvelope, sizeof(FFENVELOPE))) return FFERR_OUTOFMEMORY;
		}
	}
	if (flags & FFEP_GAIN) {
		if (from->dwGain > FF_FFNOMINALMAX) return FFERR_INVALIDPARAM;
		def->dwGain = from->dwGain;
	}
	if (flags & FFEP_SAMPLEPERIOD) def->dwSamplePeriod = from->dwSamplePeriod;
	if (flags & FFEP_TYPESPECIFICPARAMS) {
		if (!valid_specifics(effect->type, from)) return FFERR_INVALIDPARAM;
		if (!KEEP(def->lpvTypeSpecificParams, from->lpvTypeSpecificParams, from->cbTypeSpecificParams)) {
			def->cbTypeSpecificParams = 0;
			return FFERR_OUTOFMEMORY;
		}
		def->cbTypeSpecificParams = from->cbTypeSpecificParams;
	}
	if (flags & FFEP_STARTDELAY) def->dwStartDelay = from->dwStartDelay;
	return flags & FFEP_NODOWNLOAD ? FF_OK : download(effect, flags);
}
