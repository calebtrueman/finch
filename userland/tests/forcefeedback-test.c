/* SPDX-License-Identifier: MIT OR Apache-2.0
 * ForceFeedback against a plug-in of the test's own (forcefeedback-plugin.c, which stands in
 * for IOKit's plug-in calls): what each call checks, what it asks the plug-in and what it
 * gives back. No real device is looked for. */
#include <CoreFoundation/CoreFoundation.h>
#include <ForceFeedback/ForceFeedback.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "forcefeedback-plugin.h"

#define CALL(call) do { HRESULT r_ = (call); printf("%s: %#x\n", #call, (unsigned)r_); } while (0)
#define FAILING(what, code, call) do { ff_plugin.fail = what; ff_plugin.error = (HRESULT)(code); printf("(%s fails) ", #what); \
	CALL(call); ff_plugin.fail = ff_nothing; } while (0)

static CFUUIDRef types[12];

static void try_specifics(FFDeviceObjectReference device, int type, const char *what, void *params, DWORD size, DWORD duration)
{
	DWORD axes[] = { FFJOFS_X };
	LONG direction[] = { 1 };
	FFEFFECT e = { .dwSize = sizeof e, .dwFlags = FFEFF_CARTESIAN | FFEFF_OBJECTOFFSETS, .dwDuration = duration, .dwGain = 5000,
		.dwTriggerButton = FFEB_NOTRIGGER, .cAxes = 1, .rgdwAxes = axes, .rglDirection = direction, .cbTypeSpecificParams = size,
		.lpvTypeSpecificParams = params };
	FFEffectObjectReference effect = NULL;
	HRESULT r = FFDeviceCreateEffect(device, types[type], &e, &effect);
	printf("type %d %s: %#x %s\n", type, what, (unsigned)r, effect ? "made" : "none");
	if (!effect) return;
	FFEffectStatusFlag status = 99;
	CALL(FFEffectGetEffectStatus(effect, &status));
	printf("  status %#x\n", (unsigned)status);
	CALL(FFDeviceReleaseEffect(device, effect));
}

static void print_effect(const FFEFFECT *e)
{
	printf("  duration %u period %u gain %u trigger %#x repeat %u delay %u axes %u (%s, %s) envelope %s specifics %u %s\n", e->dwDuration,
	    e->dwSamplePeriod, e->dwGain, e->dwTriggerButton, e->dwTriggerRepeatInterval, e->dwStartDelay, e->cAxes,
	    e->rgdwAxes ? "axes" : "-", e->rglDirection ? "direction" : "-", e->lpEnvelope ? "yes" : "no", e->cbTypeSpecificParams,
	    e->lpvTypeSpecificParams ? "yes" : "no");
	if (e->rgdwAxes) printf("  axes %u %u\n", e->rgdwAxes[0], e->rgdwAxes[1]);
	if (e->rglDirection) printf("  direction %d %d\n", e->rglDirection[0], e->rglDirection[1]);
	if (e->lpEnvelope) printf("  envelope %u %u %u %u %u\n", e->lpEnvelope->dwSize, e->lpEnvelope->dwAttackLevel,
	    e->lpEnvelope->dwAttackTime, e->lpEnvelope->dwFadeLevel, e->lpEnvelope->dwFadeTime);
	if (e->lpvTypeSpecificParams) printf("  specifics %d\n", *(int *)e->lpvTypeSpecificParams);
}

static void get(FFEffectObjectReference effect, const char *what, FFEffectParameterFlag flags, DWORD axes_room, DWORD specifics_room, int with)
{
	DWORD axes[2] = { 77, 77 };
	LONG direction[2] = { 77, 77 };
	/* (room for the 80 bytes Apple's writes for an envelope) */
	union { FFENVELOPE e; char room[80]; } envelope = { { 1, 1, 1, 1, 1 } };
	int specifics[16] = { 77 };
	FFEFFECT e = { .dwDuration = 77, .dwSamplePeriod = 77, .dwGain = 77, .dwTriggerButton = 77, .dwTriggerRepeatInterval = 77, .dwStartDelay = 77,
		.cAxes = axes_room, .cbTypeSpecificParams = specifics_room };
	if (with & 1) e.rgdwAxes = axes;
	if (with & 2) e.rglDirection = direction;
	if (with & 4) e.lpEnvelope = &envelope.e;
	if (with & 8) e.lpvTypeSpecificParams = specifics;
	printf("get %s: %#x\n", what, (unsigned)FFEffectGetParameters(effect, &e, flags));
	print_effect(&e);
}

/* A plug-in bundle in a temporary folder, whose code is the test's own plug-in library:
 * named from /System/Library/Extensions, where the framework looks. */
static char folder[64];
static CFStringRef make_bundle(void)
{
	Dl_info info = { 0 };
	char path[128];
	dladdr(&ff_plugin, &info);
	strcpy(folder, "/private/tmp/finch-ff.XXXXXX");
	if (!mkdtemp(folder)) return NULL;
	for (int i = 0; i < 2; i++) {
		snprintf(path, sizeof path, "%s/%s", folder, i ? "Contents/MacOS" : "Contents");
		mkdir(path, 0700);
	}
	snprintf(path, sizeof path, "%s/Contents/MacOS/Plug", folder);
	symlink(realpath(info.dli_fname, NULL), path);
	snprintf(path, sizeof path, "%s/Contents/Info.plist", folder);
	FILE *f = fopen(path, "w");
	fputs("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>Plug</string></dict></plist>", f);
	fclose(f);
	return CFStringCreateWithFormat(NULL, NULL, CFSTR("../../..%s"), folder);
}
static void remove_bundle(void)
{
	const char *names[] = { "/Contents/MacOS/Plug", "/Contents/Info.plist", "/Contents/MacOS", "/Contents", "" };
	char path[128];
	for (int i = 0; i < 5; i++) {
		snprintf(path, sizeof path, "%s%s", folder, names[i]);
		remove(path);
	}
}

int main(void)
{
	setvbuf(stdout, NULL, _IONBF, 0);
	Dl_info info = { 0 };
	dladdr((const void *)FFCreateDevice, &info);
	printf("%s\n", info.dli_fname);

	types[0] = kFFEffectType_ConstantForce_ID; types[1] = kFFEffectType_RampForce_ID; types[2] = kFFEffectType_Square_ID;
	types[3] = kFFEffectType_Sine_ID; types[4] = kFFEffectType_Triangle_ID; types[5] = kFFEffectType_SawtoothUp_ID;
	types[6] = kFFEffectType_SawtoothDown_ID; types[7] = kFFEffectType_Spring_ID; types[8] = kFFEffectType_Damper_ID;
	types[9] = kFFEffectType_Inertia_ID; types[10] = kFFEffectType_Friction_ID; types[11] = kFFEffectType_CustomForce_ID;

	puts("-- devices");
	const io_service_t service = FF_TEST_SERVICE;
	FFDeviceObjectReference device = NULL;
	CALL(FFIsForceFeedback(0));
	CALL(FFIsForceFeedback(service));
	CALL(FFCreateDevice(0, &device));
	CALL(FFCreateDevice(service, NULL));
	CALL(FFCreateDevice(service, &device));
	CALL(FFReleaseDevice(NULL));
	ff_plugin.bundle = CFSTR("Missing.plugin");
	CALL(FFIsForceFeedback(service));
	CALL(FFCreateDevice(service, &device));
	ff_plugin.bundle = make_bundle();
	CALL(FFIsForceFeedback(service));
	FAILING(ff_properties, 0, FFCreateDevice(service, &device));
	FAILING(ff_create, 0, FFCreateDevice(service, &device));
	FAILING(ff_create, 0, FFIsForceFeedback(service));
	FAILING(ff_query, 0, FFCreateDevice(service, &device));
	FAILING(ff_query, 0, FFIsForceFeedback(service));
	FAILING(ff_initialize, FFERR_UNPLUGGED, FFCreateDevice(service, &device));
	FAILING(ff_capabilities, FFERR_GENERIC, FFCreateDevice(service, &device));
	printf("device %s\n", device ? "set" : "still NULL");
	CALL(FFCreateDevice(service, &device));

	puts("-- capabilities, state, commands");
	FFCAPABILITIES caps;
	memset(&caps, 0xee, sizeof caps);
	CALL(FFDeviceGetForceFeedbackCapabilities(device, NULL));
	CALL(FFDeviceGetForceFeedbackCapabilities(NULL, &caps));
	CALL(FFDeviceGetForceFeedbackCapabilities(device, &caps));
	printf("  same as the plug-in's: %d\n", memcmp(&caps, &ff_plugin.caps, sizeof caps) == 0);
	FFState state = 99;
	CALL(FFDeviceGetForceFeedbackState(NULL, &state));
	CALL(FFDeviceGetForceFeedbackState(device, NULL));
	FAILING(ff_state, FFERR_GENERIC, FFDeviceGetForceFeedbackState(device, &state));
	printf("  state %#x\n", (unsigned)state);
	CALL(FFDeviceGetForceFeedbackState(device, &state));
	printf("  state %#x\n", (unsigned)state);
	CALL(FFDeviceSendForceFeedbackCommand(NULL, FFSFFC_PAUSE));
	CALL(FFDeviceSendForceFeedbackCommand(device, FFSFFC_PAUSE));
	CALL(FFDeviceSendForceFeedbackCommand(device, 0));
	FAILING(ff_command, FFERR_UNPLUGGED, FFDeviceSendForceFeedbackCommand(device, FFSFFC_CONTINUE));

	puts("-- cooperative levels");
	for (FFCooperativeLevelFlag flags = 0; flags < 18; flags++) printf("  %u: %#x\n", (unsigned)flags, (unsigned)FFDeviceSetCooperativeLevel(device, &state, flags));
	CALL(FFDeviceSetCooperativeLevel(NULL, &state, 5));
	CALL(FFDeviceSetCooperativeLevel(device, NULL, 5));

	puts("-- properties");
	UInt32 value = 99;
	CALL(FFDeviceGetForceFeedbackProperty(device, FFPROP_FFGAIN, &value, 4)); printf("  %u\n", value);
	CALL(FFDeviceGetForceFeedbackProperty(device, FFPROP_AUTOCENTER, &value, 4)); printf("  %u\n", value);
	CALL(FFDeviceGetForceFeedbackProperty(device, FFPROP_FFGAIN, &value, 8));
	CALL(FFDeviceGetForceFeedbackProperty(device, FFPROP_AUTOCENTER, &value, 2));
	CALL(FFDeviceGetForceFeedbackProperty(device, 2, &value, 4));
	CALL(FFDeviceGetForceFeedbackProperty(device, 2, NULL, 4));
	CALL(FFDeviceGetForceFeedbackProperty(NULL, 1, &value, 4));
	UInt32 values[] = { 0, 1, 2, 4000, 10000, 10001 };
	for (unsigned p = 0; p < 5; p++)
		for (unsigned i = 0; i < 6; i++) {
			printf("set %u to %u: %#x\n", p, values[i], (unsigned)FFDeviceSetForceFeedbackProperty(device, p, &values[i]));
			value = 99;
			FFDeviceGetForceFeedbackProperty(device, p, &value, 4);
			printf("  now %u\n", value);
		}
	value = 3;
	CALL(FFDeviceSetForceFeedbackProperty(NULL, FFPROP_FFGAIN, &value));
	CALL(FFDeviceSetForceFeedbackProperty(device, FFPROP_FFGAIN, NULL));
	FAILING(ff_property, FFERR_GENERIC, FFDeviceSetForceFeedbackProperty(device, FFPROP_FFGAIN, &value));
	CALL(FFDeviceGetForceFeedbackProperty(device, FFPROP_FFGAIN, &value, 4)); printf("  %u\n", value);

	puts("-- escapes");
	FFEFFESCAPE escape = { .dwSize = 0, .dwCommand = 5 };
	CALL(FFDeviceEscape(device, &escape));
	escape.dwSize = 1;
	CALL(FFDeviceEscape(device, &escape));
	CALL(FFDeviceEscape(device, NULL));
	CALL(FFDeviceEscape(NULL, &escape));

	puts("-- effects' own parameters");
	LONG magnitudes[] = { 0, 10000, 10001, -10000, -10001, INT32_MIN, INT32_MAX };
	for (int i = 0; i < 7; i++) {
		char name[32];
		snprintf(name, sizeof name, "magnitude %d", magnitudes[i]);
		FFCONSTANTFORCE force = { magnitudes[i] };
		try_specifics(device, 0, name, &force, sizeof force, 1000);
		FFRAMPFORCE ramp = { magnitudes[i], 5 }, down = { 5, magnitudes[i] };
		try_specifics(device, 1, name, &ramp, sizeof ramp, 1000);
		try_specifics(device, 1, name, &down, sizeof down, 1000);
		FFCONDITION c = { magnitudes[i], 1, 1, 1, 1, 1 };
		try_specifics(device, 7, name, &c, sizeof c, 1000);
		c = (FFCONDITION){ 1, magnitudes[i], 1, 1, 1, 1 };
		try_specifics(device, 8, name, &c, sizeof c, 1000);
		c = (FFCONDITION){ 1, 1, magnitudes[i], 1, 1, 1 };
		try_specifics(device, 9, name, &c, sizeof c, 1000);
		c = (FFCONDITION){ 1, 1, 1, (DWORD)magnitudes[i], 1, 1 };
		try_specifics(device, 10, name, &c, sizeof c, 1000);
		c = (FFCONDITION){ 1, 1, 1, 1, (DWORD)magnitudes[i], 1 };
		try_specifics(device, 7, name, &c, sizeof c, 1000);
		c = (FFCONDITION){ 1, 1, 1, 1, 1, magnitudes[i] };
		try_specifics(device, 7, name, &c, sizeof c, 1000);
		FFPERIODIC wave = { (DWORD)magnitudes[i], -99999, 0, 0 };
		try_specifics(device, 3, name, &wave, sizeof wave, 1000);
	}
	FFCONSTANTFORCE force = { 100 };
	FFRAMPFORCE ramp = { 1, 2 };
	try_specifics(device, 0, "forever", &force, sizeof force, FF_INFINITE);
	try_specifics(device, 0, "short", &force, 3, 1000);
	try_specifics(device, 0, "none", NULL, 4, 1000);
	try_specifics(device, 0, "empty", &force, 0, 1000);
	try_specifics(device, 1, "forever", &ramp, sizeof ramp, FF_INFINITE);
	try_specifics(device, 1, "short", &ramp, 4, 1000);
	DWORD phases[] = { 35999, 36000, 36001 };
	for (int type = 2; type <= 6; type++)
		for (int i = 0; i < 3; i++) {
			FFPERIODIC wave = { 1, 2, phases[i], 4 };
			try_specifics(device, type, i == 0 ? "phase 35999" : i == 1 ? "phase 36000" : "phase 36001", &wave, sizeof wave, 1000);
		}
	FFPERIODIC wave = { 1, 2, 3, 4 };
	try_specifics(device, 2, "short", &wave, 12, 1000);
	FFCONDITION two[2] = { { 1, 1, 1, 1, 1, 1 }, { 99999, 1, 1, 1, 1, 1 } };
	try_specifics(device, 7, "two", two, sizeof two, 1000);
	try_specifics(device, 7, "short", two, 20, 1000);
	LONG samples[6] = { 1, 2, 3, 4, 5, 6 };
	DWORD counts[][2] = { { 0, 6 }, { 1, 6 }, { 2, 6 }, { 4, 6 }, { 6, 0 }, { 0, 0 } };
	for (int i = 0; i < 6; i++) {
		FFCUSTOMFORCE custom = { counts[i][0], 100, counts[i][1], NULL };
		char name[32];
		snprintf(name, sizeof name, "%u channels %u samples", counts[i][0], counts[i][1]);
		try_specifics(device, 11, name, &custom, sizeof custom, 1000);
	}
	FFCUSTOMFORCE custom = { 1, 100, 6, samples };
	try_specifics(device, 11, "short", &custom, 16, 1000);

	puts("-- effects' definitions");
	DWORD axes[] = { FFJOFS_X, FFJOFS_Y, FFJOFS_Z }, backwards[] = { FFJOFS_Y, FFJOFS_X }, wrong[] = { FFJOFS_X, FFJOFS_RX };
	LONG direction[] = { 1, -1, 0 };
	FFENVELOPE envelope = { sizeof envelope, 100, 200, 300, 400 };
	const FFEFFECT good = { .dwSize = sizeof good, .dwFlags = FFEFF_POLAR, .dwDuration = 10, .dwSamplePeriod = 20, .dwGain = 30,
		.dwTriggerButton = 48, .dwTriggerRepeatInterval = 50, .cAxes = 2, .rgdwAxes = axes, .rglDirection = direction,
		.lpEnvelope = &envelope, .cbTypeSpecificParams = sizeof force, .lpvTypeSpecificParams = &force, .dwStartDelay = 60 };
	FFEFFECT e;
	FFEffectObjectReference effect = NULL;
#define TRY(change) do { e = good; envelope = (FFENVELOPE){ sizeof envelope, 100, 200, 300, 400 }; change; effect = (void *)1; \
	HRESULT r_ = FFDeviceCreateEffect(device, types[0], &e, &effect); printf("%s: %#x %s\n", #change, (unsigned)r_, effect ? "made" : "none"); \
	if (effect) CALL(FFDeviceReleaseEffect(device, effect)); } while (0)
	TRY(e.dwSize = 0);
	TRY(e.dwSize = 1);
	TRY(e.dwFlags = 0);
	TRY(e.dwFlags = FFEFF_CARTESIAN | FFEFF_POLAR);
	TRY(e.dwGain = 10000);
	TRY(e.dwGain = 10001);
	TRY(e.cAxes = 0);
	TRY(e.cAxes = 1);
	TRY(e.cAxes = 3);
	TRY(e.rgdwAxes = NULL);
	TRY(e.rgdwAxes = backwards);
	TRY(e.rgdwAxes = wrong);
	TRY((e.rgdwAxes = wrong, e.rglDirection = NULL));
	TRY(e.rglDirection = NULL);
	TRY(e.lpEnvelope = NULL);
	TRY(envelope.dwSize = 19);
	TRY(envelope.dwSize = 24);
	TRY(envelope.dwAttackLevel = 10000);
	TRY(envelope.dwAttackLevel = 10001);
	TRY(envelope.dwFadeLevel = 10001);
	TRY((envelope.dwAttackTime = 99999, envelope.dwFadeTime = 99999));
	envelope = (FFENVELOPE){ sizeof envelope, 100, 200, 300, 400 };
	e = good;
	CALL(FFDeviceCreateEffect(NULL, types[0], &e, &effect));
	CFUUIDRef unknown = CFUUIDCreate(NULL);
	CALL(FFDeviceCreateEffect(device, unknown, &e, &effect));
	FAILING(ff_download, FFERR_DEVICEFULL, FFDeviceCreateEffect(device, types[0], &e, &effect));
	printf("  effect %s\n", effect ? "made" : "none");
	FFEffectStatusFlag status = 99;
	CALL(FFEffectGetEffectStatus(effect, &status)); printf("  status %u\n", (unsigned)status);
	CALL(FFEffectStop(effect));
	CALL(FFEffectUnload(effect));
	CALL(FFEffectEscape(effect, &escape));
	CALL(FFEffectStart(effect, 1, FFES_NODOWNLOAD));
	FAILING(ff_download, FFERR_DEVICEFULL, FFEffectStart(effect, 1, 0));
	CALL(FFEffectStart(effect, 0, 0));
	CALL(FFEffectStart(effect, 3, FFES_SOLO));
	CALL(FFEffectStart(effect, FF_INFINITE, FFES_NODOWNLOAD | FFES_SOLO | 6));
	FAILING(ff_start, FFERR_GENERIC, FFEffectStart(effect, 1, 0));
	CALL(FFEffectDownload(effect));
	CALL(FFEffectEscape(effect, &escape));
	CALL(FFEffectEscape(effect, NULL));
	FAILING(ff_status, FFERR_GENERIC, FFEffectGetEffectStatus(effect, &status)); printf("  status %u\n", (unsigned)status);
	CALL(FFEffectStop(effect));
	FAILING(ff_stop, FFERR_GENERIC, FFEffectStop(effect));
	FAILING(ff_destroy, FFERR_GENERIC, FFEffectUnload(effect));
	CALL(FFEffectUnload(effect));
	CALL(FFEffectUnload(effect));
	CALL(FFEffectDownload(effect));

	puts("-- getting parameters");
	get(effect, "all", FFEP_ALLPARAMS, 2, 4, 15);
	get(effect, "all, more room", FFEP_ALLPARAMS, 3, 40, 15);
	get(effect, "nothing", 0, 2, 4, 15);
	for (int bit = 0; bit < 10; bit++) {
		char name[16];
		snprintf(name, sizeof name, "bit %d", bit);
		get(effect, name, 1u << bit, 2, 4, 15);
	}
	get(effect, "all, one axis", FFEP_ALLPARAMS, 1, 4, 15);
	get(effect, "direction, one axis", FFEP_DIRECTION, 1, 4, 15);
	get(effect, "all, no axes", FFEP_ALLPARAMS, 2, 4, 14);
	get(effect, "all, no direction", FFEP_ALLPARAMS, 2, 4, 13);
	get(effect, "all, no envelope", FFEP_ALLPARAMS, 2, 4, 11);
	get(effect, "all, no specifics", FFEP_ALLPARAMS, 2, 4, 7);
	get(effect, "all, small specifics", FFEP_ALLPARAMS, 2, 3, 15);
	CALL(FFEffectGetParameters(NULL, &e, 0));
	CALL(FFEffectGetParameters(effect, NULL, 0));

	puts("-- setting parameters");
	FFCONSTANTFORCE stronger = { 9000 };
	LONG turned[] = { 5, 6, 7 };
	FFENVELOPE other = { sizeof other, 1, 2, 3, 4 };
	const FFEFFECT changed = { .dwSize = 1, .dwFlags = 2, .dwDuration = 1010, .dwSamplePeriod = 1020, .dwGain = 1030, .dwTriggerButton = 49,
		.dwTriggerRepeatInterval = 1050, .cAxes = 2, .rgdwAxes = backwards, .rglDirection = turned, .lpEnvelope = &other,
		.cbTypeSpecificParams = sizeof stronger, .lpvTypeSpecificParams = &stronger, .dwStartDelay = 1060 };
#define SET(flags, change) do { e = changed; other = (FFENVELOPE){ sizeof other, 1, 2, 3, 4 }; change; \
	printf("set " #flags " " #change ": %#x\n", (unsigned)FFEffectSetParameters(effect, &e, flags)); } while (0)
	for (int bit = 0; bit < 10; bit++) {
		CALL(FFEffectSetParameters(effect, (FFEFFECT *)&good, FFEP_ALLPARAMS));
		SET(1u << bit, (void)0);
	}
	SET(FFEP_ALLPARAMS, (void)0);
	get(effect, "after", FFEP_ALLPARAMS, 2, 4, 15);
	CALL(FFEffectSetParameters(effect, (FFEFFECT *)&good, FFEP_ALLPARAMS | FFEP_NODOWNLOAD));
	get(effect, "after, not downloaded", FFEP_ALLPARAMS, 2, 4, 15);
	SET(FFEP_DURATION | FFEP_START, (void)0);
	SET(FFEP_DURATION | FFEP_NORESTART, (void)0);
	SET(FFEP_GAIN | FFEP_NODOWNLOAD, e.dwGain = 10001);
	SET(FFEP_DURATION | FFEP_GAIN | FFEP_STARTDELAY, (e.dwGain = 10001, e.dwDuration = 5));
	SET(FFEP_AXES, e.cAxes = 0);
	SET(FFEP_AXES, e.cAxes = 3);
	SET(FFEP_AXES, e.rgdwAxes = NULL);
	SET(FFEP_AXES, e.rgdwAxes = wrong);
	SET(FFEP_DIRECTION, e.cAxes = 0);
	SET(FFEP_DIRECTION, e.cAxes = 3);
	SET(FFEP_DIRECTION, e.rglDirection = NULL);
	SET(FFEP_AXES | FFEP_DIRECTION, e.cAxes = 1);
	SET(FFEP_AXES | FFEP_DIRECTION, (void)0);
	SET(FFEP_ENVELOPE, e.lpEnvelope = NULL);
	get(effect, "no envelope", FFEP_ENVELOPE, 2, 4, 15);
	SET(FFEP_ENVELOPE, (void)0);
	SET(FFEP_ENVELOPE, other.dwSize = 19);
	SET(FFEP_ENVELOPE, other.dwAttackLevel = 10001);
	SET(FFEP_ENVELOPE, other.dwFadeLevel = 10001);
	get(effect, "refused envelope", FFEP_ENVELOPE, 2, 4, 15);
	SET(FFEP_TYPESPECIFICPARAMS, e.cbTypeSpecificParams = 0);
	SET(FFEP_TYPESPECIFICPARAMS, e.lpvTypeSpecificParams = NULL);
	SET(FFEP_ALLPARAMS, e.dwGain = 10001);
	SET(FFEP_ALLPARAMS, e.rgdwAxes = wrong);
	SET(FFEP_ALLPARAMS, (void)0);
	CALL(FFEffectSetParameters(NULL, &e, 0));
	CALL(FFEffectSetParameters(effect, NULL, 0));
	CALL(FFEffectSetParameters(effect, &e, 0));

	puts("-- an empty effect");
	FFEffectObjectReference empty = NULL;
	CALL(FFDeviceCreateEffect(device, types[0], NULL, &empty));
	{
		e = (FFEFFECT){ 0 };
		CALL(FFEffectGetParameters(empty, &e, FFEP_DURATION | FFEP_SAMPLEPERIOD | FFEP_GAIN | FFEP_TRIGGERBUTTON | FFEP_TRIGGERREPEATINTERVAL | FFEP_STARTDELAY));
		print_effect(&e);
	}
	CALL(FFEffectDownload(empty));
	CALL(FFDeviceReleaseEffect(device, empty));

	puts("-- releasing");
	CALL(FFEffectDownload(NULL));
	CALL(FFEffectEscape(NULL, &escape));
	CALL(FFEffectGetEffectStatus(NULL, &status));
	CALL(FFEffectGetEffectStatus(effect, NULL));
	CALL(FFEffectStart(NULL, 1, 0));
	CALL(FFEffectStop(NULL));
	CALL(FFEffectUnload(NULL));
	CALL(FFDeviceReleaseEffect(NULL, effect));
	CALL(FFDeviceReleaseEffect(device, NULL));
	FFDeviceObjectReference second = NULL;
	CALL(FFCreateDevice(service, &second));
	CALL(FFDeviceReleaseEffect(second, effect));
	CALL(FFReleaseDevice(second));
	FFEffectObjectReference more[3];
	e = good;
	for (int i = 0; i < 3; i++) CALL(FFDeviceCreateEffect(device, types[0], &e, &more[i]));
	CALL(FFDeviceReleaseEffect(device, more[1]));
	FAILING(ff_destroy, FFERR_GENERIC, FFDeviceReleaseEffect(device, more[2]));
	CALL(FFEffectUnload(more[0]));
	CALL(FFDeviceReleaseEffect(device, more[0]));
	FFEffectObjectReference unloaded = NULL;
	CALL(FFDeviceCreateEffect(device, types[0], &e, &unloaded));
	CALL(FFEffectUnload(unloaded));
	FAILING(ff_terminate, FFERR_GENERIC, FFReleaseDevice(device));
	CALL(FFEffectStart(effect, 1, 0));
	CALL(FFEffectStop(effect));
	CALL(FFEffectDownload(effect));
	CALL(FFEffectDownload(unloaded));
	CALL(FFEffectStart(unloaded, 1, 0));
	CALL(FFEffectStop(unloaded));
	CALL(FFEffectUnload(effect));
	CALL(FFEffectEscape(effect, &escape));
	CALL(FFEffectGetEffectStatus(effect, &status));
	CALL(FFEffectGetParameters(effect, &e, 0));
	CALL(FFEffectSetParameters(effect, &e, 0));
	printf("references %d\n", ff_plugin.references);

	puts("-- left open at exit");
	CALL(FFCreateDevice(service, &device));
	CALL(FFCreateDevice(service, &second));
	remove_bundle();
	return 0;
}
