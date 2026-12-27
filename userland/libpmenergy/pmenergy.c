/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * libpmenergy.dylib: Activity Monitor's "energy impact", from what libpmsample recorded.
 * The weights are a Mac model's, from /usr/share/pmenergy, or the usual ones.
 */
#include "pmenergy.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <assert.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static const struct {
	size_t offset;
	const char *name;
	int version;
} fields[] = {
#define F(name, version) {offsetof(pm_task_t, name), #name, version}
	F(task_interrupt_wakeups, 1), F(task_platform_idle_wakeups, 1), F(task_timer_wakeups_bin_1, 1), F(task_timer_wakeups_bin_2, 1),
	F(total_system, 1), F(total_user, 1),
	F(network.recv_packets, 1), F(network.sent_packets, 1), F(network.recv_bytes, 1), F(network.sent_bytes, 1),
	F(total_wait_state_time, 1), F(total_wait_sfi_state_time, 1),
	F(diskio_bytesread, 1), F(diskio_byteswritten, 1), F(pageins, 1),
	F(qos_default, 1), F(qos_maintenance, 1), F(qos_background, 1), F(qos_utility, 1), F(qos_legacy, 1), F(qos_user_initiated, 1),
	F(qos_user_interactive, 1),
	F(gpu_ns, 1), F(windowserver_gpu_ns, 1), F(windowserver_work, 1), F(windowserver_total_work, 1),
	F(task_energy, 1), F(task_ptime, 1), F(task_pset_switches, 1),
	F(instructions, 2), F(cycles, 2), F(pinstructions, 2), F(pcycles, 2), F(ane_mach_time, 3), F(ane_energy_nj, 3),
	F(interval, 1),
#undef F
};

/* A field that would go below 0 wraps around: the caller is told, or if it doesn't listen, stopped. */
static void combine(const pm_task_t *a, const pm_task_t *b, pm_task_t *out, int factor, bool *underflow, int version)
{
	if (underflow)
		*underflow = false;
	for (size_t i = 0; i < sizeof(fields) / sizeof(*fields); i++) {
		if (fields[i].version > version && fields[i].version > 1)
			continue;
		uint64_t x, y;
		memcpy(&x, (const char *)a + fields[i].offset, 8);
		memcpy(&y, (const char *)b + fields[i].offset, 8);
		if (factor < 0 && x < y) {
			if (!underflow) {
				fprintf(stderr, "Underflow occured!\ncurrent->%s: %llu\nlast->%s: %llu\nfactor: %d\n", fields[i].name, x, fields[i].name, y, factor);
				__assert_rtn(__func__, "pmenergy.c", __LINE__, "false");
			}
			*underflow = true;
		}
		x = factor < 0 ? x - y : x + y;
		memcpy((char *)out + fields[i].offset, &x, 8);
	}
	if (out != a) {
		out->pid = a->pid;
		memcpy(out->name, a->name, sizeof(out->name));
	}
}

void pm_task_add_version(const pm_task_t *a, const pm_task_t *b, pm_task_t *sum, int version)
{
	combine(a, b, sum, 1, NULL, version);
}

void pm_task_add(const pm_task_t *a, const pm_task_t *b, pm_task_t *sum)
{
	combine(a, b, sum, 1, NULL, 1);
}

void pm_task_subtract_version(const pm_task_t *now, const pm_task_t *before, pm_task_t *difference, bool *underflow, int version)
{
	combine(now, before, difference, -1, underflow, version);
}

void pm_task_subtract(const pm_task_t *now, const pm_task_t *before, pm_task_t *difference, bool *underflow)
{
	combine(now, before, difference, -1, underflow, 1);
}

double pm_mach_time_to_ns(uint64_t t)
{
	static double scale;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		mach_timebase_info_data_t base = {0, 0};
		mach_timebase_info(&base);
		scale = (double)base.numer / base.denom;
	});
	return scale * (double)t;
}

enum { kCPU, kWakeups, kGPU, kBytesRead, kBytesWritten, kPacketsReceived, kPacketsSent, kWeights };
static const char *const names[kWeights] = {"kcpu_time", "kcpu_wakeups", "kgpu_time", "kdiskio_bytesread", "kdiskio_byteswritten",
	"knetwork_recv_packets", "knetwork_sent_packets"};
static double weights[kWeights] = {1, 2e-4, 0, 4.5e-10, 2.4e-10, 4e-6, 4e-6};

static CFDictionaryRef copyWeights(const char *model)
{
	char path[255];
	snprintf(path, sizeof(path), "/usr/share/pmenergy/%s.plist", model);
	int fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return NULL;
	struct stat st;
	CFPropertyListRef plist = NULL;
	if (fstat(fd, &st) == 0 && st.st_size > 0) {
		CFMutableDataRef data = CFDataCreateMutable(NULL, 0);
		CFDataSetLength(data, st.st_size);
		if (read(fd, CFDataGetMutableBytePtr(data), (size_t)st.st_size) == st.st_size)
			plist = CFPropertyListCreateWithData(NULL, data, 0, NULL, NULL);
		CFRelease(data);
	}
	close(fd);
	if (plist && CFGetTypeID(plist) != CFDictionaryGetTypeID()) {
		CFRelease(plist);
		plist = NULL;
	}
	return plist;
}

static void loadWeights(void)
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		char model[129] = "";
		io_registry_entry_t root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/");
		if (root) {
			CFTypeRef board = IORegistryEntryCreateCFProperty(root, CFSTR("board-id"), NULL, 0);
			if (board && CFGetTypeID(board) == CFDataGetTypeID() && CFDataGetLength(board) < (CFIndex)sizeof(model))
				CFDataGetBytes(board, CFRangeMake(0, CFDataGetLength(board)), (UInt8 *)model);
			if (board)
				CFRelease(board);
			IOObjectRelease(root);
		}
		CFDictionaryRef plist = copyWeights(model);
		if (!plist)
			plist = copyWeights("default");
		CFTypeRef found = plist ? CFDictionaryGetValue(plist, CFSTR("energy_constants")) : NULL;
		for (int i = 0; found && CFGetTypeID(found) == CFDictionaryGetTypeID() && i < kWeights; i++) {
			CFStringRef key = CFStringCreateWithCString(NULL, names[i], kCFStringEncodingUTF8);
			CFTypeRef n = CFDictionaryGetValue(found, key);
			if (n && CFGetTypeID(n) == CFNumberGetTypeID() && CFNumberIsFloatType(n))
				CFNumberGetValue(n, kCFNumberDoubleType, &weights[i]);
			CFRelease(key);
		}
		if (plist)
			CFRelease(plist);
	});
}

double pm_energy_impact_internal(const pm_task_t *t, double wakeup)
{
	/* Processors that measure energy give it in nanojoules. */
	if (t->task_energy)
		return (double)t->task_energy / 1e6;
	loadWeights();
	double cpu = pm_mach_time_to_ns(t->total_system + t->total_user) * weights[kCPU] / 1e9;
	double wakeups = wakeup * (double)t->task_platform_idle_wakeups;
	double gpu = weights[kGPU] * (double)t->gpu_ns / 1e9;
	uint64_t read = t->diskio_bytesread + t->pageins * (uint32_t)getpagesize();
	double disk = fma(weights[kBytesRead], (double)read, weights[kBytesWritten] * (double)t->diskio_byteswritten);
	double network = fma(weights[kPacketsReceived], (double)t->network.recv_packets, weights[kPacketsSent] * (double)t->network.sent_packets);
	return (wakeups + cpu + gpu + disk + network) * 100;
}

double pm_energy_impact(const pm_task_t *t)
{
	loadWeights();
	return pm_energy_impact_internal(t, weights[kWakeups]);
}
