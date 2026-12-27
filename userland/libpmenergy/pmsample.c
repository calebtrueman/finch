/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * libpmsample.dylib: what a process has used so far, for libpmenergy.
 *
 * Not here: pm_samples_*, which sample every process and only work for root.
 */
#include "pmenergy.h"
#include <errno.h>
#include <libproc.h>
#include <mach/mach_error.h>
#include <mach/mach_time.h>
#include <net/ntstat.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/sys_domain.h>
#include <unistd.h>

/* ---- Network use, which the kernel counts by connection (com.apple.network.statistics) ---- */

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct pm_network *processes;
static size_t processCount;
static int control = -1;

static uint64_t larger(uint64_t a, uint64_t b)
{
	return a > b ? a : b;
}

/* As with Apple's, a process has its busiest connection's counts, not the sum of them all. */
static void record(int32_t pid, const nstat_counts *c)
{
	size_t i = 0;
	while (i < processCount && processes[i].pid != pid)
		i++;
	if (i == processCount) {
		struct pm_network *more = realloc(processes, (processCount + 1) * sizeof(*more));
		if (!more)
			return;
		processes = more;
		processes[processCount++] = (struct pm_network){.pid = pid};
	}
	struct pm_network *p = &processes[i];
	p->recv_packets = larger(p->recv_packets, c->nstat_rxpackets);
	p->sent_packets = larger(p->sent_packets, c->nstat_txpackets);
	p->recv_bytes = larger(p->recv_bytes, c->nstat_rxbytes);
	p->sent_bytes = larger(p->sent_bytes, c->nstat_txbytes);
}

/* Reads what has come, until the answer to a request; false if none comes. */
static bool readUntil(uint64_t context, bool *more)
{
	static _Alignas(8) char buffer[65536];
	for (;;) {
		ssize_t n = recv(control, buffer, sizeof(buffer), 0);
		if (n < 0 && errno == EINTR)
			continue;
		if (n <= 0)
			return false;
		bool answered = false, ok = true;
		for (ssize_t at = 0; n - at >= (ssize_t)sizeof(nstat_msg_hdr);) {
			const nstat_msg_hdr *h = (void *)(buffer + at);
			ssize_t size = h->length ? h->length : n - at;
			if (size < (ssize_t)sizeof(*h) || size > n - at)
				break;
			const nstat_msg_src_update_hdr *u = (void *)h;
			if (h->type == NSTAT_MSG_TYPE_SRC_UPDATE && size >= (ssize_t)sizeof(*u)) {
				if ((u->provider == NSTAT_PROVIDER_TCP_KERNEL || u->provider == NSTAT_PROVIDER_TCP_USERLAND) &&
				    size >= (ssize_t)sizeof(nstat_msg_src_update_tcp))
					record((int32_t)((const nstat_msg_src_update_tcp *)u)->tcp_desc.pid, &u->counts);
				else if ((u->provider == NSTAT_PROVIDER_UDP_KERNEL || u->provider == NSTAT_PROVIDER_UDP_USERLAND) &&
				    size >= (ssize_t)sizeof(nstat_msg_src_update_udp))
					record((int32_t)((const nstat_msg_src_update_udp *)u)->udp_desc.pid, &u->counts);
			} else if (h->context == context && (h->type == NSTAT_MSG_TYPE_SUCCESS || h->type == NSTAT_MSG_TYPE_ERROR)) {
				answered = true;
				ok = h->type == NSTAT_MSG_TYPE_SUCCESS;
				*more = h->flags & NSTAT_MSG_HDR_FLAG_CONTINUATION;
			}
			at += (size + 7) & ~7;
		}
		if (answered)
			return ok;
	}
}

static bool openControl(void)
{
	struct ctl_info info = {.ctl_name = NET_STAT_CONTROL_NAME};
	struct sockaddr_ctl address = {.sc_len = sizeof(address), .sc_family = AF_SYSTEM, .ss_sysaddr = AF_SYS_CONTROL};
	struct timeval limit = {.tv_sec = 1};
	int room = 1 << 20;
	control = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
	if (control < 0)
		return false;
	setsockopt(control, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
	bool ok = ioctl(control, CTLIOCGINFO, &info) == 0;
	address.sc_id = info.ctl_id;
	ok = ok && connect(control, (struct sockaddr *)&address, sizeof(address)) == 0;
	/* Connecting sets it to 8 KB, and the kernel drops what doesn't fit. */
	ok = ok && setsockopt(control, SOL_SOCKET, SO_RCVBUF, &room, sizeof(room)) == 0;
	static const nstat_provider_id_t providers[] = {NSTAT_PROVIDER_TCP_KERNEL, NSTAT_PROVIDER_TCP_USERLAND, NSTAT_PROVIDER_UDP_KERNEL,
		NSTAT_PROVIDER_UDP_USERLAND};
	for (size_t i = 0; ok && i < sizeof(providers) / sizeof(*providers); i++) {
		nstat_msg_add_all_srcs add = {.hdr = {.context = i + 1, .type = NSTAT_MSG_TYPE_ADD_ALL_SRCS, .length = sizeof(add)},
			.filter = NSTAT_FILTER_SUPPRESS_SRC_ADDED, .provider = providers[i]};
		bool more, sent = send(control, &add, sizeof(add), 0) == sizeof(add);
		/* A kernel without user-space networking has no such provider. */
		if (sent)
			readUntil(i + 1, &more);
		ok = sent;
	}
	if (!ok) {
		close(control);
		control = -1;
	}
	return ok;
}

static void sampleNetwork(int32_t pid, struct pm_network *out, uint64_t now)
{
	static uint64_t last, context = 100;
	pthread_mutex_lock(&lock);
	/* Asking is slow, so not for every process of a round. */
	if (now - last >= 1000000000) {
		last = now;
		if (control >= 0 || openControl()) {
			nstat_msg_query_src_req query = {.hdr = {.context = ++context, .type = NSTAT_MSG_TYPE_GET_UPDATE, .length = sizeof(query),
				.flags = NSTAT_MSG_HDR_FLAG_CONTINUATION}, .srcref = NSTAT_SRC_REF_ALL};
			/* The kernel answers in parts; the next is asked for with the same context. */
			bool more;
			do
				more = false;
			while (send(control, &query, sizeof(query), 0) == sizeof(query) && readUntil(context, &more) && more);
		}
	}
	for (size_t i = 0; i < processCount; i++)
		if (processes[i].pid == pid)
			*out = processes[i];
	pthread_mutex_unlock(&lock);
}

/* ---- Processes ---- */

static int sample(pm_task_t *out, uint64_t now, uint64_t what, pid_t pid, task_t task, int version)
{
	memset(out, 0, version == 1 ? offsetof(pm_task_t, instructions) : version == 2 ? offsetof(pm_task_t, ane_mach_time) : sizeof(*out));
	out->pid = pid;
	if (what & PM_NAME) {
		char path[PROC_PIDPATHINFO_MAXSIZE];
		int n = pid ? proc_pidpath(pid, path, sizeof(path)) : 0;
		if (pid && n <= 0) {
			fprintf(stderr, "proc_pidpath %u failed(%u)\n", pid, n);
			return -1;
		}
		const char *slash = pid ? strrchr(path, '/') : NULL;
		strlcpy(out->name, !pid ? "kernel_task" : slash ? slash + 1 : path, sizeof(out->name));
	}

	kern_return_t kr;
	bool own = !task && (what & (PM_CPU | PM_GPU | PM_WAIT));
	if (own && (kr = task_name_for_pid(mach_task_self(), pid, &task))) {
		fprintf(stderr, "task_name_for_pid failed %u %s\n", kr, mach_error_string(kr));
		return -1;
	}
	kr = 0;
	if (what & (PM_CPU | PM_GPU)) {
		task_power_info_v2_data_t power = {0};
		mach_msg_type_number_t count = TASK_POWER_INFO_V2_COUNT;
		if (!(kr = task_info(task, TASK_POWER_INFO_V2, (task_info_t)&power, &count))) {
			if (what & PM_CPU) {
				memcpy(&out->total_user, &power.cpu_energy, sizeof(power.cpu_energy));
#if defined(__arm64__)
				out->task_energy = power.task_energy;
#endif
				out->task_ptime = power.task_ptime;
				out->task_pset_switches = power.task_pset_switches;
			}
			if (what & PM_GPU)
				out->gpu_ns = power.gpu_energy.task_gpu_utilisation;
		}
	}
	if (!kr && (what & PM_WAIT)) {
		mach_msg_type_number_t count = TASK_WAIT_STATE_INFO_COUNT;
		kr = task_info(task, TASK_WAIT_STATE_INFO, (task_info_t)&out->total_wait_state_time, &count);
	}
	if (own)
		mach_port_deallocate(mach_task_self(), task);
	if (kr) {
		fprintf(stderr, "task_info failed %u %s\n", kr, mach_error_string(kr));
		return -1;
	}

	if (!now && (what & (PM_INTERVAL | PM_NETWORK)))
		now = mach_absolute_time();
	if (what & (PM_CPU | PM_DISK | PM_INTERVAL)) {
		struct rusage_info_v6 r = {0};
		int failed = proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&r);
		if (failed) {
			fprintf(stderr, "proc_pid_rusage %u failed(%u)\n", pid, failed);
			return -1;
		}
		if (what & PM_CPU) {
			out->qos_default = r.ri_cpu_time_qos_default;
			out->qos_maintenance = r.ri_cpu_time_qos_maintenance;
			out->qos_background = r.ri_cpu_time_qos_background;
			out->qos_utility = r.ri_cpu_time_qos_utility;
			out->qos_legacy = r.ri_cpu_time_qos_legacy;
			out->qos_user_initiated = r.ri_cpu_time_qos_user_initiated;
			out->qos_user_interactive = r.ri_cpu_time_qos_user_interactive;
			if (version >= 2) {
				out->instructions = r.ri_instructions;
				out->cycles = r.ri_cycles;
				out->pinstructions = r.ri_pinstructions;
				out->pcycles = r.ri_pcycles;
			}
		}
		if (what & PM_DISK) {
			out->diskio_bytesread = r.ri_diskio_bytesread;
			out->diskio_byteswritten = r.ri_diskio_byteswritten;
			out->pageins = r.ri_pageins;
		}
		if (what & PM_INTERVAL)
			out->interval = now - r.ri_proc_start_abstime;
	}
	if (what & PM_NETWORK)
		sampleNetwork(pid, &out->network, now);
	return 0;
}

int pm_sample_pid_version(pid_t pid, pm_task_t *out, uint64_t now, uint64_t what, int version)
{
	return sample(out, now, what, pid, TASK_NULL, version);
}

int pm_sample_pid(pid_t pid, pm_task_t *out, uint64_t now, uint64_t what)
{
	return sample(out, now, what, pid, TASK_NULL, 1);
}

int pm_sample_task_and_pid_version(task_t task, pid_t pid, pm_task_t *out, uint64_t now, uint64_t what, int version)
{
	return sample(out, now, what, pid, task, version);
}

int pm_sample_task_and_pid(task_t task, pid_t pid, pm_task_t *out, uint64_t now, uint64_t what)
{
	return sample(out, now, what, pid, task, 1);
}

int pm_sample_task_version(task_t task, pm_task_t *out, uint64_t now, uint64_t what, int version)
{
	pid_t pid = 0;
	return pid_for_task(task, &pid) ? -1 : sample(out, now, what, pid, task, version);
}

int pm_sample_task(task_t task, pm_task_t *out, uint64_t now, uint64_t what)
{
	return pm_sample_task_version(task, out, now, what, 1);
}
