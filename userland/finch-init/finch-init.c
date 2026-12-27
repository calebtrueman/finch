/*
 * finch-init: Finch's PID 1.
 *
 * Copyright (c) 2026 The Finch Project.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * Apple's launchd is closed source (and, as of macOS 26, written in Swift on top
 * of the closed Swift runtime), so Finch brings its own init. This first version
 * does the minimum a usable system needs from PID 1:
 *
 *   1. attach to /dev/console,
 *   2. publish the OS version sysctls from SystemVersion.plist,
 *   3. serve the Mach bootstrap namespace (bootstrapd.c), which every process
 *      inherits as its bootstrap port,
 *   4. run /etc/finch/rc if present (one-shot boot script),
 *   5. load launchd job plists and run them: at load, kept alive, or on
 *      demand when a message arrives for their Mach services (jobs.c),
 *   6. run login on the console (through finch-setup, which first makes a new
 *      system's first account), respawning it on exit; the development VM
 *      explicitly opts into a root shell with finch_dev_console=1,
 *   7. reap every orphaned process re-parented to PID 1.
 *
 * Service supervision, mounting, and IPC bootstrap (Mach bootstrap port) come
 * later; see docs/ROADMAP.md, Phase 1.
 *
 * On DEVELOPMENT kernels this is selected with the boot-arg launchdsuffix=finch,
 * which makes xnu exec /usr/appleinternal/sbin/launchd.finch as PID 1.
 */

#include <errno.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <fcntl.h>
#include <net/if.h>
#include <netinet/in.h>
#include <netinet6/in6_var.h>
#include <signal.h>
#include <stdbool.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/sockio.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <sys/sysctl.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#include "banner_art.h"
#include "bootstrapd.h"
#include "jobs.h"
#include "console-policy.h"

#define FINCH_INIT_VERSION "0.0.1"
#define CONSOLE            "/dev/console"
#define RC_SCRIPT          "/etc/finch/rc"
#define SYSTEM_VERSION     "/System/Library/CoreServices/SystemVersion.plist"
#define DEFAULT_SHELL      "/bin/zsh"   /* as on macOS */
#define FALLBACK_SHELL     "/bin/bash"
#define LOGIN_PROGRAM      "/usr/bin/login"
#define SETUP_PROGRAM      "/usr/libexec/finch-setup"
#define RESPAWN_DELAY_SEC  1

/* Job plist directories, in load order (launchd's format). */
static const char *const job_dirs[] = {
	"/System/Library/Finch/LaunchDaemons",   /* Finch's own services */
	"/Library/LaunchDaemons",                /* third-party daemons, as on macOS */
};

static dispatch_queue_t init_queue;   /* registry, jobs and the console shell */
static pid_t console_shell;
static bool development_console;

/*
 * Log to the console. The console is opened afresh for every message: when the
 * console shell (the session leader, whose controlling terminal it is) exits,
 * the kernel revokes the terminal, and every descriptor open on it, including
 * any finch-init held, stops working.
 */
static void
logmsg(const char *fmt, ...)
{
	char line[512];
	va_list ap;
	int n, fd;

	n = snprintf(line, sizeof(line), "finch-init: ");
	va_start(ap, fmt);
	n += vsnprintf(line + n, sizeof(line) - (size_t)n - 1, fmt, ap);
	va_end(ap);
	if (n > (int)sizeof(line) - 2) {
		n = (int)sizeof(line) - 2;
	}
	line[n++] = '\n';
	fd = open(CONSOLE, O_WRONLY | O_NOCTTY | O_CLOEXEC);
	if (fd >= 0) {
		(void)write(fd, line, (size_t)n);
		close(fd);
	} else {
		(void)write(STDERR_FILENO, line, (size_t)n);
	}
}

/*
 * XNU opens the console with the historical BSD defaults: 7-bit characters
 * with parity, which strips the top bit of every byte and mangles UTF-8.
 * Switch it to 8-bit, no parity, UTF-8 input, as macOS's launchd does.
 */
static void
console_8bit(int fd)
{
	struct termios t;

	if (tcgetattr(fd, &t) != 0) {
		return;
	}
	t.c_cflag &= ~(CSIZE | PARENB);
	t.c_cflag |= CS8;
	t.c_iflag &= ~ISTRIP;
	t.c_iflag |= IUTF8;
	tcsetattr(fd, TCSANOW, &t);
}

static void
attach_console(void)
{
	int fd = open(CONSOLE, O_RDWR | O_NOCTTY);

	if (fd < 0) {
		return; /* Nowhere to log; keep going with whatever fds we inherited. */
	}
	dup2(fd, STDIN_FILENO);
	dup2(fd, STDOUT_FILENO);
	dup2(fd, STDERR_FILENO);
	if (fd > STDERR_FILENO) {
		close(fd);
	}
	console_8bit(STDIN_FILENO);
}

static void
setup_environment(void)
{
	setenv("PATH", "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", 1);
	setenv("HOME", "/var/root", 0);
	setenv("SHELL", DEFAULT_SHELL, 0);
	setenv("TERM", "vt100", 0);
	umask(022);
}

/*
 * Child-side setup for a console program: own session, console as the
 * controlling terminal, default signal dispositions.
 */
static void
exec_on_console(const char *path, char *const argv[])
{
	sigset_t none;
	int fd;

	sigemptyset(&none);
	sigprocmask(SIG_SETMASK, &none, NULL);
	signal(SIGINT, SIG_DFL);
	signal(SIGQUIT, SIG_DFL);
	signal(SIGTSTP, SIG_DFL);

	setsid();
	fd = open(CONSOLE, O_RDWR);
	if (fd >= 0) {
		ioctl(fd, TIOCSCTTY, 0);
		dup2(fd, STDIN_FILENO);
		dup2(fd, STDOUT_FILENO);
		dup2(fd, STDERR_FILENO);
		if (fd > STDERR_FILENO) {
			close(fd);
		}
	}
	execv(path, argv);
	logmsg("exec %s failed: %s", path, strerror(errno));
	_exit(127);
}

static pid_t
spawn_on_console(const char *path, char *const argv[])
{
	pid_t pid = fork();

	if (pid == 0) {
		exec_on_console(path, argv);
	}
	if (pid < 0) {
		logmsg("fork for %s failed: %s", path, strerror(errno));
	}
	return pid;
}

/* Wait for `target`, reaping any other children (orphans) along the way. */
static int
wait_for(pid_t target)
{
	int status;
	pid_t pid;

	for (;;) {
		pid = waitpid(-1, &status, 0);
		if (pid == target) {
			return status;
		}
		if (pid < 0 && errno != EINTR) {
			return -1;
		}
	}
}

static void
describe_exit(const char *what, int status)
{
	if (WIFEXITED(status)) {
		logmsg("%s exited with status %d", what, WEXITSTATUS(status));
	} else if (WIFSIGNALED(status)) {
		logmsg("%s killed by signal %d", what, WTERMSIG(status));
	}
}

/* Become the bootstrap server; children inherit the port across fork/exec. */
static void
start_bootstrap_server(void)
{
	mach_port_t port;

	init_queue = dispatch_queue_create("org.finch.init", DISPATCH_QUEUE_SERIAL);
	port = jobs_init(init_queue, logmsg);
	if (port == MACH_PORT_NULL) {
		logmsg("bootstrap server failed to start; Mach services unavailable");
		return;
	}
	/* Children inherit the task's bootstrap port. finch-init's own
	 * bootstrap_port global stays MACH_PORT_NULL on purpose: a lookup from
	 * PID 1 (e.g. getpwnam -> Libinfo -> opendirectoryd) would be served on
	 * the very queue making it, and deadlock. Without a bootstrap port,
	 * PID 1's own Libinfo lookups use the files module. */
	task_set_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, port);
}

static void
load_jobs(void)
{
	dispatch_sync(init_queue, ^{
		int n = 0;
		for (size_t i = 0; i < sizeof(job_dirs) / sizeof(job_dirs[0]); i++) {
			n += jobs_load_dir(job_dirs[i]);
		}
		if (n > 0) {
			logmsg("loaded %d job%s", n, n == 1 ? "" : "s");
		}
		jobs_start_all();
	});
}

/* Failed or missing login must never turn into an unauthenticated root shell. */
static void
start_console_shell(void)
{
	const char *path = LOGIN_PROGRAM;
	char *argv[] = { "login", NULL, NULL };
	/* A new system's first account: finch-setup makes it, then becomes login
	   (at once, when there is one). */
	if (!development_console && access(SETUP_PROGRAM, X_OK) == 0) {
		path = SETUP_PROGRAM;
		argv[0] = "finch-setup";
	}
	if (development_console) {
		bool have_zsh = access(DEFAULT_SHELL, X_OK) == 0;
		path = have_zsh ? DEFAULT_SHELL : FALLBACK_SHELL;
		argv[0] = have_zsh ? "-zsh" : "-bash";
		argv[1] = "-i";
		setenv("SHELL", path, 1);
	}

	console_shell = spawn_on_console(path, argv);
	if (console_shell <= 0) {
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, RESPAWN_DELAY_SEC * NSEC_PER_SEC),
		    init_queue, ^{ start_console_shell(); });
	}
}

/* Reap every exited child: the console shell, jobs, and orphans. */
static void
reap_children(void)
{
	pid_t pid;
	int status;

	while ((pid = waitpid(-1, &status, WNOHANG)) > 0) {
		if (pid == console_shell) {
			console_shell = 0;
			if (jobs_shutting_down()) {
				continue;   /* no new shell while the system goes down */
			}
			describe_exit("console shell", status);
			dispatch_after(dispatch_time(DISPATCH_TIME_NOW, RESPAWN_DELAY_SEC * NSEC_PER_SEC),
			    init_queue, ^{ start_console_shell(); });
		} else {
			jobs_child_exited(pid, status);   /* else an orphan: just reaped */
		}
	}
}

static int
run_rc_script(void)
{
	char *argv[] = { "sh", RC_SCRIPT, NULL };
	struct stat st;
	pid_t pid;
	int status;

	if (stat(RC_SCRIPT, &st) != 0) {
		logmsg("required startup script %s is unavailable: %s", RC_SCRIPT,
		    strerror(errno));
		return -1;
	}
	logmsg("running %s", RC_SCRIPT);
	pid = spawn_on_console("/bin/sh", argv);
	if (pid <= 0) {
		return -1;
	}
	status = wait_for(pid);
	if (!finch_rc_startup_succeeded(true, pid, status)) {
		if (status < 0) {
			logmsg("could not wait for %s: %s", RC_SCRIPT, strerror(errno));
		} else {
			describe_exit(RC_SCRIPT, status);
		}
		return -1;
	}
	return 0;
}

/*
 * Find <key>key</key><string>VALUE</string> in an XML plist. Good enough for
 * SystemVersion.plist; init can't depend on CoreFoundation.
 */
static int
plist_string(const char *xml, const char *key, char *out, size_t outlen)
{
	char needle[128];
	const char *p, *end;
	size_t len;

	snprintf(needle, sizeof(needle), "<key>%s</key>", key);
	if ((p = strstr(xml, needle)) == NULL ||
	    (p = strstr(p + strlen(needle), "<string>")) == NULL) {
		return -1;
	}
	p += strlen("<string>");
	if ((end = strstr(p, "</string>")) == NULL) {
		return -1;
	}
	len = (size_t)(end - p);
	if (len >= outlen) {
		return -1;
	}
	memcpy(out, p, len);
	out[len] = '\0';
	return 0;
}

/*
 * xnu lets PID 1 set these once at boot (launchd's job on macOS). Userland
 * reads them through sysctl, e.g. sw_vers and Foundation's
 * operatingSystemVersion.
 */
static void
publish_os_version(void)
{
	static const struct {
		const char *plist_key;
		const char *sysctl;
	} map[] = {
		{ "ProductBuildVersion", "kern.osversion" },
		{ "ProductVersion", "kern.osproductversion" },
		{ "ReleaseType", "kern.osreleasetype" },
		{ "iOSSupportVersion", "kern.iossupportversion" },
	};
	char xml[16384], value[256];
	ssize_t n;
	size_t i;
	int fd;

	fd = open(SYSTEM_VERSION, O_RDONLY);
	if (fd < 0) {
		logmsg("no %s; OS version sysctls left unset", SYSTEM_VERSION);
		return;
	}
	n = read(fd, xml, sizeof(xml) - 1);
	close(fd);
	if (n <= 0) {
		return;
	}
	xml[n] = '\0';

	for (i = 0; i < sizeof(map) / sizeof(map[0]); i++) {
		if (plist_string(xml, map[i].plist_key, value, sizeof(value)) != 0) {
			continue;
		}
		if (sysctlbyname(map[i].sysctl, NULL, NULL, value, strlen(value) + 1) != 0) {
			logmsg("setting %s failed: %s", map[i].sysctl, strerror(errno));
		}
	}
}

static void
print_banner(void)
{
	/* Brand colours (branding/BRAND.md): Paper and Mist, 24-bit ANSI. */
	static const char paper[] = "\033[1;38;2;246;243;236m";
	static const char mist[] = "\033[38;2;164;167;172m";
	static const char reset[] = "\033[0m";
	const size_t rows = sizeof(finch_banner_art) / sizeof(finch_banner_art[0]);
	const size_t text = rows / 2 - 1;
	struct utsname u;
	size_t i;

	/* The mark, with the wordmark and tagline beside it. */
	printf("\n");
	for (i = 0; i < rows; i++) {
		printf("  %s", finch_banner_art[i]);
		if (i == text) {
			printf("   %sfinch%s", paper, reset);
		} else if (i == text + 1) {
			printf("   %sAn open OS for Apple Silicon%s", mist, reset);
		}
		printf("\n");
	}
	printf("\n");
	printf("Finch init %s (pid %d)\n", FINCH_INIT_VERSION, getpid());
	if (uname(&u) == 0) {
		printf("%s%s%s\n\n", mist, u.version, reset);
	}
	fflush(stdout);
}

void os_trace_set_mode(uint32_t mode);   /* libsystem_trace SPI */

/*
 * The clock, when no real-time clock set it: the emulated M4 has none, so the kernel's
 * time starts at the epoch. The VM's launcher passes the host's time as the boot-arg
 * finch_time=SECONDS, and the clock is set from it if it's behind. On a Mac the RTC
 * driver sets the clock, and the boot-arg isn't there.
 */
static void
set_clock_from_boot_args(void)
{
	char args[1024];
	size_t len = sizeof(args);
	const char *arg;
	struct timeval now, boot;

	if (sysctlbyname("kern.bootargs", args, &len, NULL, 0) != 0) {
		return;
	}
	args[sizeof(args) - 1] = '\0';
	for (arg = strstr(args, "finch_time="); arg; arg = strstr(arg + 1, "finch_time=")) {
		if (arg == args || arg[-1] == ' ') {
			break;
		}
	}
	if (!arg) {
		return;
	}
	boot.tv_sec = strtol(arg + strlen("finch_time="), NULL, 10);
	boot.tv_usec = 0;
	if (gettimeofday(&now, NULL) == 0 && now.tv_sec >= boot.tv_sec) {
		return;
	}
	if (settimeofday(&boot, NULL) != 0) {
		logmsg("can't set the clock: %s", strerror(errno));
	}
}

/* XNU's private ioctl that attaches IPv6 to an interface (bsd/netinet6/in6_var.h). */
#ifndef SIOCPROTOATTACH_IN6
#define SIOCPROTOATTACH_IN6 _IOWR('i', 110, struct in6_aliasreq)
#endif

/* As Apple's launchd: the loopback interface is up with 127.0.0.1 and ::1 before any job
 * runs, whatever other network there is. */
static void
start_loopback(void)
{
	struct ifreq ifr = {.ifr_name = "lo0"};
	int fd = socket(AF_INET, SOCK_DGRAM, 0);
	if (fd < 0 || ioctl(fd, SIOCGIFFLAGS, &ifr) != 0) {
		logmsg("lo0: %s", strerror(errno));
	} else {
		ifr.ifr_flags |= IFF_UP;
		if (ioctl(fd, SIOCSIFFLAGS, &ifr) != 0) logmsg("lo0 up: %s", strerror(errno));
		struct sockaddr_in address = {.sin_len = sizeof(address), .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
		struct sockaddr_in mask = {.sin_len = sizeof(mask), .sin_family = AF_INET, .sin_addr.s_addr = htonl(IN_CLASSA_NET)};
		struct ifaliasreq v4 = {.ifra_name = "lo0"};
		memcpy(&v4.ifra_addr, &address, sizeof(address));
		memcpy(&v4.ifra_mask, &mask, sizeof(mask));
		if (ioctl(fd, SIOCAIFADDR, &v4) != 0 && errno != EEXIST) logmsg("lo0 127.0.0.1: %s", strerror(errno));
	}
	if (fd >= 0) close(fd);

	if ((fd = socket(AF_INET6, SOCK_DGRAM, 0)) < 0) {
		logmsg("lo0 IPv6: %s", strerror(errno));
		return;
	}
	struct in6_aliasreq v6 = {.ifra_name = "lo0"};
	if (ioctl(fd, SIOCPROTOATTACH_IN6, &v6) != 0 && errno != EEXIST) logmsg("lo0 IPv6: %s", strerror(errno));
	v6 = (struct in6_aliasreq){
		.ifra_name = "lo0",
		.ifra_addr = {.sin6_len = sizeof(struct sockaddr_in6), .sin6_family = AF_INET6, .sin6_addr = IN6ADDR_LOOPBACK_INIT},
		.ifra_prefixmask = {.sin6_len = sizeof(struct sockaddr_in6), .sin6_family = AF_INET6},
		.ifra_flags = IN6_IFF_NODAD,
		.ifra_lifetime = {.ia6t_vltime = 0xffffffff, .ia6t_pltime = 0xffffffff},
	};
	memset(&v6.ifra_prefixmask.sin6_addr, 0xff, sizeof(struct in6_addr));
	if (ioctl(fd, SIOCAIFADDR_IN6, &v6) != 0 && errno != EEXIST) logmsg("lo0 ::1: %s", strerror(errno));
	close(fd);
}

int
main(void)
{
	dispatch_source_t sigchld;
	enum finch_startup_path startup_path;
	int rc_status;
	char boot_args[1024] = {0};
	size_t boot_args_length = sizeof(boot_args);
	if (sysctlbyname("kern.bootargs", boot_args, &boot_args_length, NULL, 0) == 0) {
		boot_args[sizeof(boot_args) - 1] = '\0';
		development_console = finch_development_console(boot_args);
	}

	/* PID 1 must never die from a stray keyboard signal on the console. */
	signal(SIGINT, SIG_IGN);
	signal(SIGQUIT, SIG_IGN);
	signal(SIGTSTP, SIG_IGN);
	signal(SIGHUP, SIG_IGN);

	/* PID 1 serves the bootstrap namespace, so it can't look up logd through it
	 * (it would wait on itself): no os_log tracing here, as with launchd. Its
	 * own messages go to the console (logmsg). Not inherited by jobs. */
	os_trace_set_mode(0x100);

	attach_console();
	set_clock_from_boot_args();
	publish_os_version();
	setup_environment();
	print_banner();
	if (development_console) logmsg("development root console enabled by boot argument");
	if (getpid() != 1) {
		logmsg("warning: not running as PID 1");
	}

	start_loopback();
	start_bootstrap_server();
	rc_status = run_rc_script();   /* synchronous: services start after it */
	startup_path = finch_startup_path_for_rc(rc_status == 0,
	    development_console);
	if (startup_path != FINCH_STARTUP_NORMAL) {
		logmsg("%s failed; normal services and login will not start", RC_SCRIPT);
		if (startup_path == FINCH_STARTUP_RECOVERY) {
			logmsg("starting recovery shell; finch_dev_console=1 was explicitly enabled");
		} else {
			logmsg("recovery shell is disabled; boot a development system with finch_dev_console=1 to repair startup");
		}
	}

	/* From here on everything happens on init_queue. SIGCHLD keeps its
	 * default disposition (SIG_IGN would auto-reap and lose exit statuses). */
	sigchld = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGCHLD, 0, init_queue);
	dispatch_source_set_event_handler(sigchld, ^{ reap_children(); });
	dispatch_resume(sigchld);

	if (startup_path == FINCH_STARTUP_NORMAL) {
		load_jobs();
		dispatch_async(init_queue, ^{
			start_console_shell();
			reap_children();   /* anything that exited before the source was armed */
		});
	} else if (startup_path == FINCH_STARTUP_RECOVERY) {
		dispatch_async(init_queue, ^{
			start_console_shell();
			reap_children();
		});
	}
	dispatch_main();
}
