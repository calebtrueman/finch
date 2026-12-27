/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What libpmsample.dylib records about a process and libpmenergy.dylib adds up. Apple has no
 * header for either; the layout is what their callers use. */
#ifndef FINCH_PMENERGY_H
#define FINCH_PMENERGY_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <mach/mach.h>
#include <sys/types.h>

#pragma pack(push, 4)
typedef struct {
	int32_t pid;
	char name[128];
	uint64_t total_user, total_system;   /* these two in Mach time */
	uint64_t task_interrupt_wakeups, task_platform_idle_wakeups, task_timer_wakeups_bin_1, task_timer_wakeups_bin_2;
	uint32_t pad;
	struct pm_network {
		int32_t pid, pad;
		uint64_t recv_packets, sent_packets, recv_bytes, sent_bytes;
	} network;
	uint64_t total_wait_state_time, total_wait_sfi_state_time, wait_reserved[2];
	uint64_t qos_default, qos_maintenance, qos_background, qos_utility, qos_legacy, qos_user_initiated, qos_user_interactive;
	uint64_t diskio_bytesread, diskio_byteswritten, pageins;
	uint64_t gpu_ns, windowserver_gpu_ns, windowserver_work, windowserver_total_work;
	uint64_t task_energy, task_ptime, task_pset_switches;
	uint64_t interval;
	uint64_t task;
	/* Version 2 */
	uint64_t instructions, cycles, pinstructions, pcycles;
	/* Version 3 */
	uint64_t ane_mach_time, ane_energy_nj;
} pm_task_t;
#pragma pack(pop)

_Static_assert(offsetof(pm_task_t, total_user) == 0x84, "");
_Static_assert(offsetof(pm_task_t, network) == 0xb8, "");
_Static_assert(offsetof(pm_task_t, total_wait_state_time) == 0xe0, "");
_Static_assert(offsetof(pm_task_t, qos_default) == 0x100, "");
_Static_assert(offsetof(pm_task_t, diskio_bytesread) == 0x138, "");
_Static_assert(offsetof(pm_task_t, interval) == 0x188, "");
_Static_assert(offsetof(pm_task_t, instructions) == 0x198, "");
_Static_assert(sizeof(pm_task_t) == 0x1c8, "");

/* What to sample. */
enum {
	PM_NAME = 1 << 0, PM_INTERVAL = 1 << 1, PM_CPU = 1 << 2, PM_NETWORK = 1 << 3, PM_DISK = 1 << 4, PM_GPU = 1 << 5, PM_WAIT = 1 << 7,
};

double pm_energy_impact(const pm_task_t *task);
double pm_energy_impact_internal(const pm_task_t *task, double wakeup);
double pm_mach_time_to_ns(uint64_t t);
void pm_task_add(const pm_task_t *a, const pm_task_t *b, pm_task_t *sum);
void pm_task_add_version(const pm_task_t *a, const pm_task_t *b, pm_task_t *sum, int version);
void pm_task_subtract(const pm_task_t *now, const pm_task_t *before, pm_task_t *difference, bool *underflow);
void pm_task_subtract_version(const pm_task_t *now, const pm_task_t *before, pm_task_t *difference, bool *underflow, int version);

int pm_sample_pid(pid_t pid, pm_task_t *out, uint64_t now, uint64_t what);
int pm_sample_pid_version(pid_t pid, pm_task_t *out, uint64_t now, uint64_t what, int version);
int pm_sample_task(task_t task, pm_task_t *out, uint64_t now, uint64_t what);
int pm_sample_task_version(task_t task, pm_task_t *out, uint64_t now, uint64_t what, int version);
int pm_sample_task_and_pid(task_t task, pid_t pid, pm_task_t *out, uint64_t now, uint64_t what);
int pm_sample_task_and_pid_version(task_t task, pid_t pid, pm_task_t *out, uint64_t now, uint64_t what, int version);
#endif
