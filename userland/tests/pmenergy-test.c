/* SPDX-License-Identifier: MIT OR Apache-2.0
 * libpmenergy and libpmsample: sums and energy of made-up samples, and this process's own. */
#include "../libpmenergy/pmenergy.h"
#include <arpa/inet.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static void dump(const char *title, const void *p)
{
	uint32_t words[sizeof(pm_task_t) / 4];
	memcpy(words, p, sizeof(words));
	printf("%s:", title);
	for (size_t i = 0; i < sizeof(words) / 4; i++)
		printf(" %x", words[i]);
	printf("\n");
}

static void fill(pm_task_t *t, uint32_t seed)
{
	uint32_t *w = (uint32_t *)t;
	for (size_t i = 0; i < sizeof(*t) / 4; i++) {
		seed = seed * 1103515245 + 12345;
		w[i] = seed >> 4;
	}
	memset(t->name, 0, sizeof(t->name));
	snprintf(t->name, sizeof(t->name), "task %u", seed & 0xff);
}

static void aborted(int number)
{
	(void)number;
	_exit(9);
}

static void arithmetic(void)
{
	pm_task_t a, b, out;
	fill(&a, 1);
	fill(&b, 2);
	for (int version = 0; version <= 4; version++) {
		bool under = 7;
		memset(&out, 0x55, sizeof(out));
		pm_task_add_version(&a, &b, &out, version);
		dump("add", &out);
		memset(&out, 0x55, sizeof(out));
		pm_task_subtract_version(&a, &b, &out, &under, version);
		printf("%d ", under);
		dump("subtract", &out);
	}
	memset(&out, 0x55, sizeof(out));
	pm_task_add(&a, &b, &out);
	dump("add", &out);
	pm_task_subtract(&out, &b, &out, NULL);
	dump("in place", &out);
	bool under = true;
	pm_task_subtract(&a, &a, &out, &under);
	printf("%d ", under);
	dump("nothing", &out);
	fflush(stdout);
	pid_t child = fork();
	if (!child) {
		signal(SIGABRT, aborted);
		close(2);
		pm_task_subtract(&out, &a, &out, NULL);
		_exit(0);
	}
	int status = 0;
	waitpid(child, &status, 0);
	printf("less than nothing: %d\n", WEXITSTATUS(status));
}

static void energy(void)
{
	pm_task_t t;
	for (uint32_t seed = 0; seed < 8; seed++) {
		fill(&t, seed);
		printf("%.17g ", pm_energy_impact(&t));
		t.task_energy = 0;
		printf("%.17g %.17g\n", pm_energy_impact(&t), pm_energy_impact_internal(&t, seed));
	}
	uint64_t *fields[] = {&t.total_user, &t.total_system, &t.task_interrupt_wakeups, &t.task_platform_idle_wakeups, &t.gpu_ns, &t.diskio_bytesread,
		&t.diskio_byteswritten, &t.pageins, &t.network.recv_packets, &t.network.sent_packets, &t.network.recv_bytes, &t.network.sent_bytes, &t.task_ptime,
		&t.qos_background};
	for (size_t i = 0; i < sizeof(fields) / sizeof(*fields); i++) {
		memset(&t, 0, sizeof(t));
		*fields[i] = 1000003;
		printf("field %zu: %.17g\n", i, pm_energy_impact(&t));
	}
	printf("time: %.17g %.17g\n", pm_mach_time_to_ns(24000000), pm_mach_time_to_ns(UINT64_MAX));
}

/* Which fields have something in them; the numbers differ from run to run. */
static void show(const char *title, int result, const pm_task_t *t)
{
	const unsigned char *p = (const void *)t;
	printf("%s: %d %s", title, result, t->pid == getpid() ? "me" : t->pid ? "other" : "0");
	for (size_t i = 0; i < 32 && t->name[i]; i++)
		putchar(t->name[i]);
	for (size_t at = 0x84; at < sizeof(*t);) {
		size_t size = at == 0xb4 ? 4 : 8;
		bool some = false, same = true;
		for (size_t i = 0; i < size; i++) {
			some |= p[at + i] != 0;
			same &= p[at + i] == 0x55;
		}
		/* These may or may not have moved yet. */
		bool varies = (at >= 0x94 && at < 0xb4) || at == 0xe0 || at == 0xe8 || (at >= 0x100 && at < 0x150) || at == 0x180;
		if (same)
			printf(" %zx:untouched", at);
		else if (some && !varies)
			printf(" %zx", at);
		at += size;
	}
	printf("\n");
}

static void sampling(void)
{
	pm_task_t t;
	static const uint64_t flags[] = {0, 1, 2, 4, 16, 32, 64, 1 | 2 | 4 | 16 | 32, 128 | 4, 256};
	uint64_t end = mach_absolute_time() + 2000000;
	while (mach_absolute_time() < end)
		;
	for (size_t i = 0; i < sizeof(flags) / sizeof(*flags); i++) {
		char title[32];
		snprintf(title, sizeof(title), "what %llx", flags[i]);
		for (int version = 1; version <= 3; version++) {
			memset(&t, 0x55, sizeof(t));
			int r = pm_sample_task_and_pid_version(mach_task_self(), getpid(), &t, 0, flags[i], version);
			show(title, r, &t);
		}
		memset(&t, 0x55, sizeof(t));
		int r = pm_sample_task(mach_task_self(), &t, 0, flags[i]);
		show("  task", r, &t);
		memset(&t, 0x55, sizeof(t));
		if (!(flags[i] & 128)) {
			r = pm_sample_pid(getpid(), &t, 0, flags[i]);
			show("  pid", r, &t);
		}
	}
	int saved = dup(2);
	dup2(1, 2);
	fflush(stdout);
	setvbuf(stdout, NULL, _IONBF, 0);
	for (uint64_t what = 1; what <= 16; what <<= 1) {
		if (what == 8)
			continue;
		memset(&t, 0x55, sizeof(t));
		int r = pm_sample_pid(99999999, &t, 0, what);
		printf("no such process, %llx: %d pid %d\n", what, r, t.pid);
	}
	int r = pm_sample_task(MACH_PORT_NULL, &t, 0, 1);
	printf("no task: %d\n", r);
	dup2(saved, 2);
	memset(&t, 0x55, sizeof(t));
	r = pm_sample_pid(0, &t, 0, 1);
	show("the kernel", r, &t);
	uint64_t now = mach_absolute_time();
	pm_task_t u;
	pm_sample_task_and_pid(mach_task_self(), getpid(), &t, now, 2);
	pm_sample_task_and_pid(mach_task_self(), getpid(), &u, now + 1000, 2);
	printf("interval: %llu\n", u.interval - t.interval);
}

/* Datagrams from this process to itself. */
static void network(void)
{
	pm_task_t t;
	int from = socket(AF_INET, SOCK_DGRAM, 0), to = socket(AF_INET, SOCK_DGRAM, 0);
	struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
	socklen_t size = sizeof(address);
	bind(to, (struct sockaddr *)&address, sizeof(address));
	getsockname(to, (struct sockaddr *)&address, &size);
	connect(from, (struct sockaddr *)&address, sizeof(address));
	uint64_t now = mach_absolute_time();
	char data[100] = {0};
	for (int round = 1; round <= 2; round++) {
		for (int i = 0; i < 7; i++) {
			send(from, data, sizeof(data), 0);
			recv(to, data, sizeof(data), 0);
		}
		/* Apple's answers come in on another thread. */
		for (int i = 0; i < 4; i++) {
			usleep(100000);
			now += 2000000000;
			pm_sample_task_and_pid(mach_task_self(), getpid(), &t, now, 8);
		}
		printf("network %d: pid %s, received %llu %llu, sent %llu %llu\n", round, t.network.pid == getpid() ? "me" : "other", t.network.recv_packets,
		    t.network.recv_bytes, t.network.sent_packets, t.network.sent_bytes);
	}
	for (int i = 0; i < 3; i++) {
		send(from, data, sizeof(data), 0);
		recv(to, data, sizeof(data), 0);
	}
	pm_sample_task_and_pid(mach_task_self(), getpid(), &t, now + 1000, 8);
	printf("too soon: %llu %llu\n", t.network.recv_packets, t.network.sent_packets);
	pm_sample_task_and_pid(mach_task_self(), 99999999, &t, now + 1000, 8);
	printf("nobody: %d %llu\n", t.network.pid, t.network.recv_packets);
}

int main(void)
{
	Dl_info energyInfo, sampleInfo;
	dladdr((void *)pm_energy_impact, &energyInfo);
	dladdr((void *)pm_sample_pid, &sampleInfo);
	printf("%s %s\n", energyInfo.dli_fname, sampleInfo.dli_fname);
	arithmetic();
	energy();
	sampling();
	network();
	return 0;
}
