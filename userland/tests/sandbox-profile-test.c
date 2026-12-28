/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Guest-only test of Finch's sandbox end to end: SBPL compiled by Finch's
 * libsandbox, applied through libsystem_sandbox's sandbox_init, enforced by
 * the FinchSandbox kernel policy, and answered by sandbox_check and the
 * bootstrap server. Each case runs in a child of its own; the parent is
 * never sandboxed. The VM runner checks its exit status; don't run it on the
 * host (macOS's sandbox would answer instead).
 */
#include <errno.h>
#include <fcntl.h>
#include <servers/bootstrap.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <netinet/in.h>
#include <sys/mman.h>
#include <IOKit/IOKitLib.h>
#include <sys/acl.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/sys_domain.h>
#include <termios.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <membership.h>
#include <uuid/uuid.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <mach/mach.h>

/* syscall(2): the system call filter needs one made by number */
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[],
    char **errorbuf);
int sandbox_check(pid_t pid, const char *operation, int type, ...);
void sandbox_free_error(char *errorbuf);
#define SANDBOX_FILTER_PATH 1
#define SANDBOX_FILTER_GLOBAL_NAME 2

#define DIR "/private/tmp/finch-sbpt"

static int failures, checks;

#define CHECK(cond, what) do { \
	checks++; \
	if (!(cond)) { \
		failures++; \
		printf("FAIL: %s (errno %d %s)\n", what, errno, strerror(errno)); \
	} \
} while (0)

static int
apply(const char *profile)
{
	const char *params[] = { "DIR", DIR, NULL };
	char *error = NULL;
	int r = sandbox_init_with_parameters(profile, 0, params, &error);
	if (r != 0) {
		printf("sandbox_init failed: %s\n", error ? error : "?");
		sandbox_free_error(error);
	}
	return r;
}

static int
opens(const char *path, int flags)
{
	int fd = open(path, flags, 0600);
	if (fd < 0) {
		return 0;
	}
	close(fd);
	return 1;
}

/* Run fn in a child; its failures count here. */
static void
in_child(const char *name, void (*fn)(void))
{
	int pipefd[2];
	if (pipe(pipefd) != 0) {
		failures++;
		return;
	}
	pid_t pid = fork();
	if (pid == 0) {
		close(pipefd[0]);
		failures = checks = 0;
		fn();
		int counts[2] = { checks, failures };
		fflush(stdout);
		write(pipefd[1], counts, sizeof(counts));
		_exit(0);
	}
	close(pipefd[1]);
	int counts[2] = { 0, 1 };
	ssize_t n = read(pipefd[0], counts, sizeof(counts));
	close(pipefd[0]);
	int status = 0;
	waitpid(pid, &status, 0);
	if (n != sizeof(counts) || !WIFEXITED(status)) {
		printf("FAIL: %s: the child didn't finish (status %#x)\n", name, status);
		failures++;
		return;
	}
	checks += counts[0];
	failures += counts[1];
	printf("%s: %d checks, %d failed\n", name, counts[0], counts[1]);
}

static void
file_rules(void)
{
	if (apply("(version 1)(allow default)"
	          "(deny file-read-data (literal (string-append (param \"DIR\") \"/secret\")))"
	          "(deny file-read-data (regex #\"\\.hidden$\"))"
	          "(deny file-write* (subpath (string-append (param \"DIR\") \"/ro\")))") != 0) {
		failures++;
		return;
	}
	errno = 0;
	CHECK(!opens(DIR "/secret", O_RDONLY) && errno == EPERM, "reading the literal file is denied with EPERM");
	struct stat st;
	CHECK(stat(DIR "/secret", &st) == 0, "its metadata is still readable");
	CHECK(opens(DIR "/public", O_RDONLY), "another file reads");
	CHECK(!opens(DIR "/x.hidden", O_RDONLY), "the regex denies x.hidden");
	CHECK(!opens(DIR "/ro/new", O_WRONLY | O_CREAT), "creating inside the read-only subpath is denied");
	CHECK(!opens(DIR "/ro/existing", O_WRONLY), "writing inside it is denied");
	CHECK(unlink(DIR "/ro/existing") != 0, "unlinking inside it is denied");
	CHECK(rename(DIR "/public", DIR "/ro/moved") != 0, "renaming into it is denied");
	CHECK(opens(DIR "/ro/existing", O_RDONLY), "reading inside it is allowed");
	CHECK(opens(DIR "/rw-new", O_WRONLY | O_CREAT), "creating elsewhere is allowed");
	unlink(DIR "/rw-new");
	CHECK(opens(DIR "/rodir-sibling", O_WRONLY | O_CREAT), "a name that only starts like the subpath is outside it");
	unlink(DIR "/rodir-sibling");
	/* The sandbox can't be replaced or added to. */
	CHECK(apply("(version 1)(allow default)") != 0, "a second sandbox_init is refused");
	/* Children and programs they run keep it. */
	pid_t pid = fork();
	if (pid == 0) {
		execl("/bin/cat", "cat", DIR "/secret", (char *)NULL);
		_exit(99);
	}
	int status = 0;
	waitpid(pid, &status, 0);
	CHECK(WIFEXITED(status) && WEXITSTATUS(status) != 0 && WEXITSTATUS(status) != 99,
	    "cat in a child still can't read the file");
	/* sandbox_check answers from the same profile. */
	CHECK(sandbox_check(getpid(), "file-read-data", SANDBOX_FILTER_PATH, DIR "/secret") == 1,
	    "sandbox_check reports the denial");
	CHECK(sandbox_check(getpid(), "file-read-data", SANDBOX_FILTER_PATH, DIR "/public") == 0,
	    "sandbox_check reports an allowed path");
	CHECK(sandbox_check(getpid(), NULL, 0) == 1, "sandbox_check says this process is sandboxed");
}

static void
other_rules(void)
{
	if (apply("(version 1)(allow default)"
	          "(deny sysctl-read (sysctl-name \"kern.hostname\"))"
	          "(deny signal (target others))"
	          "(deny ipc-posix-shm* (ipc-posix-name \"finch.sbpt.denied\"))"
	          "(deny mach-lookup (global-name \"com.apple.system.logger\"))") != 0) {
		failures++;
		return;
	}
	char buf[256];
	size_t len = sizeof(buf);
	errno = 0;
	CHECK(sysctlbyname("kern.hostname", buf, &len, NULL, 0) != 0 && errno == EPERM, "kern.hostname is denied");
	len = sizeof(buf);
	CHECK(sysctlbyname("kern.ostype", buf, &len, NULL, 0) == 0, "kern.ostype reads");
	CHECK(kill(getppid(), 0) != 0 && errno == EPERM, "signalling the parent is denied");
	CHECK(kill(getpid(), 0) == 0, "signalling itself is allowed");
	errno = 0;
	CHECK(shm_open("finch.sbpt.denied", O_RDWR | O_CREAT, 0600) < 0 && errno == EPERM,
	    "the denied shared memory name can't be made");
	int fd = shm_open("finch.sbpt.allowed", O_RDWR | O_CREAT, 0600);
	CHECK(fd >= 0, "another shared memory name can");
	if (fd >= 0) {
		close(fd);
		shm_unlink("finch.sbpt.allowed");
	}
	mach_port_t port = MACH_PORT_NULL;
	kern_return_t kr = bootstrap_look_up(bootstrap_port, "com.apple.system.logger", &port);
	CHECK(kr == BOOTSTRAP_NOT_PRIVILEGED, "looking up the denied service is refused (1100)");
	kr = bootstrap_look_up(bootstrap_port, "com.apple.system.notification_center", &port);
	CHECK(kr == KERN_SUCCESS, "another service is found");
	CHECK(sandbox_check(getpid(), "mach-lookup", SANDBOX_FILTER_GLOBAL_NAME, "com.apple.system.logger") == 1,
	    "sandbox_check agrees about the service");
}

static void
deny_default(void)
{
	if (apply("(version 1)(deny default)"
	          "(allow file-read* (literal (string-append (param \"DIR\") \"/public2\")))"
	          "(allow sysctl-read (sysctl-name \"kern.osproductversion\"))") != 0) {
		failures++;
		return;
	}
	CHECK(opens(DIR "/public2", O_RDONLY), "the one allowed file reads");
	CHECK(!opens("/private/etc/hosts", O_RDONLY), "anything else is denied");
	char buf[64];
	size_t len = sizeof(buf);
	CHECK(sysctlbyname("kern.ostype", buf, &len, NULL, 0) != 0, "sysctls are denied by default");
	len = sizeof(buf);
	CHECK(sysctlbyname("kern.osproductversion", buf, &len, NULL, 0) == 0, "the one allowed sysctl reads by name");
	CHECK(fork() < 0 && errno == EPERM, "fork is denied by default");
}

/* What (version 1)'s (deny default) doesn't reach, and rules that name it do. */
static void
newer_operations(void)
{
	if (apply("(version 1)(deny default)") != 0) {
		failures++;
		return;
	}
	CHECK(mmap(NULL, 16384, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0) != MAP_FAILED,
	    "JIT memory is allowed");
	CHECK(sandbox_check(getpid(), "file-map-executable", 0) == 0, "libraries can be mapped");
	CHECK(sandbox_check(getpid(), "iokit-open-service", 0) == 0, "IOKit services can be opened");
	CHECK(sandbox_check(getpid(), "iokit-open-user-client", 0) == 1, "but not their user clients");
	CHECK(sandbox_check(getpid(), "process-info-pidinfo", 0) == 0, "process information is allowed");
	CHECK(sandbox_check(getpid(), "file-read-data", 0) == 1, "reading files is not");
}

static void
newer_operations_named(void)
{
	if (apply("(version 1)(allow default)(deny dynamic-code-generation)(deny process-info-pidinfo)(deny file*)") != 0) {
		failures++;
		return;
	}
	CHECK(mmap(NULL, 16384, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0) == MAP_FAILED &&
	    errno == EINVAL, "a rule for JIT memory refuses it");
	CHECK(sandbox_check(getpid(), "process-info-pidinfo", 0) == 1, "and one for process information that");
	CHECK(sandbox_check(getpid(), "file-map-executable", 0) == 0, "a rule for file* doesn't reach libraries");
}

static void
syscall_filter(void)
{
	/* (version 2) profiles filter system calls by number. */
	if (apply("(version 2)(allow default)"
	          "(deny syscall-unix (syscall-number SYS_getppid))") != 0) {
		failures++;
		return;
	}
	errno = 0;
	CHECK(syscall(SYS_getppid) == -1 && errno == EPERM, "the denied system call fails with EPERM");
	CHECK(syscall(SYS_getpid) == getpid(), "another system call runs");
}

/* With no operation that could allow them, the numbers count. */
static void
numbers_alone(void)
{
	struct sockaddr_in in = { .sin_family = AF_INET, .sin_len = sizeof(in), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };

	int before = socket(AF_INET, SOCK_DGRAM, 0);
	if (apply("(version 2)(allow default)(deny network-bind network-inbound)(deny system-socket)(deny file-write-mode file-write-setugid)"
	          "(deny syscall-unix (syscall-number SYS_socket SYS_connect SYS_bind SYS_fchmod SYS_getpid))") != 0) {
		failures++;
		return;
	}
	CHECK(socket(AF_INET, SOCK_STREAM, 0) < 0 && errno == EPERM, "an IP socket is refused");
	CHECK(socket(AF_UNIX, SOCK_STREAM, 0) < 0 && errno == EPERM, "and a UNIX one");
	CHECK(bind(-1, (struct sockaddr *)&in, sizeof(in)) != 0 && errno == EPERM, "bind before its arguments are looked at");
	CHECK(fchmod(-1, 0600) != 0 && errno == EPERM, "fchmod too");
	CHECK(connect(-1, (struct sockaddr *)&in, sizeof(in)) != 0 && errno == EBADF, "connect isn't, as network-outbound allows");
	CHECK(syscall(SYS_getpid) == getpid(), "getpid never is");
	close(before);
}

char *sandbox_extension_issue_iokit_registry_entry_class(const char *, const char *, uint32_t);
int64_t sandbox_extension_consume(const char *);

/* An extension for an IOKit class opens user clients of that class, and no others. */
static int
open_surface_root(void)
{
	io_service_t service = IOServiceGetMatchingService(0, IOServiceMatching("IOSurfaceRoot"));
	io_connect_t connection = 0;
	if (service == 0) {
		return -1;
	}
	int r = IOServiceOpen(service, mach_task_self(), 0, &connection);
	if (connection != 0) {
		IOServiceClose(connection);
	}
	return r;
}

static char *client_token, *other_token;

static void
iokit_extensions(void)
{
	if (open_surface_root() == -1) {
		printf("(no IOSurfaceRoot here)\n");
		return;
	}
	if (apply("(version 1)(allow default)(deny iokit-open-user-client)(allow iokit-open-user-client (extension \"my.ext\"))") != 0) {
		failures++;
		return;
	}
	CHECK(open_surface_root() == kIOReturnNotPermitted, "a user client is refused");
	CHECK(sandbox_extension_consume(other_token) >= 0 && open_surface_root() == kIOReturnNotPermitted,
	    "an extension for another class doesn't open it");
	CHECK(sandbox_extension_consume(client_token) >= 0 && open_surface_root() == 0, "one for its class does");
}

static void
iokit_extension_issuing(void)
{
	if (apply("(version 1)(allow default)(deny iokit-issue-extension)") != 0) {
		failures++;
		return;
	}
	char *t = sandbox_extension_issue_iokit_registry_entry_class("my.ext", "IOSurfaceRootUserClient", 0);
	CHECK(t == NULL && errno == EPERM, "issuing one needs iokit-issue-extension");
}

/* An ioctl on a socket isn't refused by number; one on a file is file-ioctl's to decide. */
static void
ioctls(void)
{
	int master = posix_openpt(O_RDWR | O_NOCTTY), n = 0;
	int terminal = grantpt(master) == 0 && unlockpt(master) == 0 ? open(ptsname(master), O_RDWR | O_NOCTTY) : -1;
	struct termios settings;
	CHECK(ioctl(terminal, TIOCGETA, &settings) == 0, "a terminal's settings are read without a sandbox");
	if (apply("(version 2)(allow default)(deny file-ioctl)(deny syscall-unix (syscall-number SYS_ioctl))") != 0) {
		failures++;
		return;
	}
	int s = socket(AF_INET, SOCK_DGRAM, 0);
	CHECK(ioctl(s, FIONREAD, &n) == 0, "an ioctl on a socket works");
	CHECK(ioctl(terminal, TIOCGETA, &settings) == 0 && isatty(terminal), "a terminal's settings are still read");
	CHECK(ioctl(terminal, TIOCSETA, &settings) != 0 && errno == EPERM, "but not changed");
}

/* A datagram with an address needs no connect, but the same permission. */
static void
datagrams(void)
{
	char path[64];
	struct sockaddr_in in = { .sin_family = AF_INET, .sin_len = sizeof(in), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
	struct sockaddr_un un = { .sun_family = AF_UNIX };
	socklen_t len = sizeof(in);
	struct iovec v = { "x", 1 };
	struct msghdr m = { .msg_name = &in, .msg_namelen = sizeof(in), .msg_iov = &v, .msg_iovlen = 1 };

	snprintf(path, sizeof(path), "/private/tmp/finch-datagrams.%d", getpid());
	strlcpy(un.sun_path, path, sizeof(un.sun_path));
	un.sun_len = (uint8_t)SUN_LEN(&un);
	int to = socket(AF_INET, SOCK_DGRAM, 0), to_unix = socket(AF_UNIX, SOCK_DGRAM, 0);
	if (bind(to, (struct sockaddr *)&in, sizeof(in)) != 0 || getsockname(to, (struct sockaddr *)&in, &len) != 0 ||
	    bind(to_unix, (struct sockaddr *)&un, un.sun_len) != 0) {
		CHECK(0, "receivers");
		return;
	}
	int before = socket(AF_INET, SOCK_DGRAM, 0);
	CHECK(sendto(before, "x", 1, 0, (struct sockaddr *)&in, sizeof(in)) == 1, "a datagram is sent without a sandbox");
	if (apply("(version 1)(deny default)(allow file-write-unlink)") != 0) {
		failures++;
		return;
	}
	int s = socket(AF_INET, SOCK_DGRAM, 0), u = socket(AF_UNIX, SOCK_DGRAM, 0);
	CHECK(s >= 0 && u >= 0, "sockets are made under deny default");
	CHECK(sendto(s, "x", 1, 0, (struct sockaddr *)&in, sizeof(in)) < 0 && errno == EPERM, "sendto is refused");
	CHECK(sendmsg(s, &m, 0) < 0 && errno == EPERM, "and sendmsg");
	CHECK(sendto(before, "x", 1, 0, (struct sockaddr *)&in, sizeof(in)) < 0 && errno == EPERM, "on an older socket too");
	CHECK(sendto(u, "x", 1, 0, (struct sockaddr *)&un, un.sun_len) < 0 && errno == EPERM, "and to a UNIX socket");
	unlink(path);
}

/* A UNIX socket goes by where its file really is, whatever name is used for it. */
static int
unix_call(int (*call)(int, const struct sockaddr *, socklen_t), const char *path)
{
	struct sockaddr_un un = { .sun_family = AF_UNIX };
	strlcpy(un.sun_path, path, sizeof(un.sun_path));
	un.sun_len = (uint8_t)SUN_LEN(&un);
	int s = socket(AF_UNIX, SOCK_STREAM, 0);
	int error = call(s, (struct sockaddr *)&un, un.sun_len) == 0 ? 0 : errno;
	close(s);
	return error;
}

static void
unix_names(void)
{
	char folder[] = "/private/tmp/finch-names.XXXXXX", profile[900];
	struct sockaddr_un un = { .sun_family = AF_UNIX };

	if (mkdtemp(folder) == NULL || chdir(folder) != 0) {
		CHECK(0, "a folder for the sockets");
		return;
	}
	const char *names[] = { "a", "b" };
	for (int i = 0; i < 2; i++) {
		int s = socket(AF_UNIX, SOCK_STREAM, 0);
		strlcpy(un.sun_path, names[i], sizeof(un.sun_path));
		un.sun_len = (uint8_t)SUN_LEN(&un);
		CHECK(bind(s, (struct sockaddr *)&un, un.sun_len) == 0 && listen(s, 4) == 0, "a listener");
	}
	symlink("a", "link-a");
	symlink("b", "link-b");
	snprintf(profile, sizeof(profile), "(version 1)(allow default)(deny network*)"
	    "(allow network-outbound (literal \"%s/a\") (literal \"%s/link-b\"))"
	    "(allow network-bind (literal \"%s/c\") (literal \"%s/d\"))(deny file-write-create (literal \"%s/d\"))",
	    folder, folder, folder, folder, folder);
	if (apply(profile) != 0) {
		failures++;
		return;
	}
	CHECK(unix_call(connect, "a") == 0, "a rule on the real path allows a short name");
	CHECK(unix_call(connect, "link-a") == 0, "and a link to it");
	CHECK(unix_call(connect, folder + strlen("/private")) != 0, "(a folder is no socket)");
	CHECK(unix_call(connect, "link-b") == EPERM, "a rule on a link's name allows nothing");
	CHECK(unix_call(connect, "b") == EPERM, "nor the file it leads to");
	CHECK(unix_call(connect, "none") == ENOENT, "one that isn't there isn't there");
	CHECK(unix_call(bind, "c") == 0, "a bind goes by the real path too");
	CHECK(unix_call(bind, "e") == EPERM, "and is refused elsewhere");
	CHECK(unix_call(bind, "d") == EPERM, "making the file must be allowed as well");
	CHECK(unix_call(bind, "a") == EADDRINUSE, "a name that is taken is taken");
	const char *made[] = { "a", "b", "c", "link-a", "link-b" };
	for (int i = 0; i < 5; i++) {
		unlink(made[i]);
	}
	rmdir(folder);
}

/* The filters go by the port a socket is bound to, and by what counts as localhost. */
static void
addresses(void)
{
	struct sockaddr_in in = { .sin_family = AF_INET, .sin_len = sizeof(in), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
	struct sockaddr_in to = in, any = in;
	socklen_t len = sizeof(in);
	char profile[300];

	int bound = socket(AF_INET, SOCK_DGRAM, 0), other = socket(AF_INET, SOCK_DGRAM, 0);
	int listener = socket(AF_INET, SOCK_STREAM, 0);
	bind(bound, (struct sockaddr *)&in, sizeof(in));
	getsockname(bound, (struct sockaddr *)&in, &len);
	int port = ntohs(in.sin_port);
	CHECK(bind(listener, (struct sockaddr *)&in, sizeof(in)) == 0, "the same port for TCP");
	in.sin_port = 0;
	bind(other, (struct sockaddr *)&in, sizeof(in));
	to.sin_port = any.sin_port = htons((uint16_t)(port == 65535 ? 1024 : port + 1));
	any.sin_addr.s_addr = htonl(INADDR_ANY);
	snprintf(profile, sizeof(profile), "(version 1)(allow default)(deny network-outbound (local udp \"*:%d\"))"
	         "(deny network-inbound (local tcp \"*:%d\"))(deny network-outbound (remote tcp \"localhost:*\"))", port, port);
	if (apply(profile) != 0) {
		failures++;
		return;
	}
	CHECK(sendto(bound, "x", 1, 0, (struct sockaddr *)&to, sizeof(to)) < 0 && errno == EPERM, "a rule on the local port stops a send");
	CHECK(connect(bound, (struct sockaddr *)&to, sizeof(to)) != 0 && errno == EPERM, "and a connect");
	CHECK(connect(other, (struct sockaddr *)&to, sizeof(to)) == 0, "not from another port");
	CHECK(listen(listener, 1) != 0 && errno == EPERM, "a listen on it is refused");
	int s = socket(AF_INET, SOCK_STREAM, 0);
	CHECK(connect(s, (struct sockaddr *)&any, sizeof(any)) != 0 && errno == EPERM, "0.0.0.0 is localhost");
	close(s);
}

static void
access_lists(void)
{
	char path[] = "/private/tmp/finch-acl.XXXXXX";
	int fd = mkstemp(path);
	acl_t acl = acl_init(1);
	acl_entry_t entry;
	acl_permset_t perms;
	uuid_t who;

	mbr_uid_to_uuid(getuid(), who);
	acl_create_entry(&acl, &entry);
	acl_set_tag_type(entry, ACL_EXTENDED_ALLOW);
	acl_set_qualifier(entry, who);
	acl_get_permset(entry, &perms);
	acl_add_perm(perms, ACL_READ_DATA);
	acl_set_permset(entry, perms);
	CHECK(acl_set_file(path, ACL_TYPE_EXTENDED, acl) == 0, "an access list is set without a sandbox");
	if (apply("(version 1)(allow default)(deny file-write-acl)") != 0) {
		failures++;
		return;
	}
	CHECK(acl_set_file(path, ACL_TYPE_EXTENDED, acl) != 0 && errno == EPERM, "and refused by file-write-acl");
	CHECK(acl_set_fd(fd, acl) != 0 && errno == EPERM, "by descriptor too");
	CHECK(chmod(path, 0640) == 0, "which leaves the mode alone");
	unlink(path);
}

static void
network_calls(void)
{
	struct sockaddr_in in = { .sin_family = AF_INET, .sin_len = sizeof(in), .sin_port = htons(9),
	    .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };

	/* A rule on a number doesn't refuse a call whose own operation may allow something,
	   and system-socket isn't asked for IP and UNIX sockets. */
	if (apply("(version 2)(allow default)(deny network*)(allow network-outbound (remote tcp))"
	          "(deny network-bind (local tcp))(allow network-bind (local tcp \"*:1\"))"
	          "(deny system-socket (socket-domain AF_ROUTE))"
	          "(deny syscall-unix (syscall-number SYS_socket SYS_connect SYS_connectx SYS_bind SYS_getpid SYS_poll))") != 0) {
		failures++;
		return;
	}
	int s = socket(AF_INET, SOCK_STREAM, 0);
	CHECK(s >= 0, "a TCP socket is made");
	CHECK(connect(s, (struct sockaddr *)&in, sizeof(in)) != 0 && errno == ECONNREFUSED, "connect is network-outbound's to decide");
	close(s);
	s = socket(AF_INET, SOCK_DGRAM, 0);
	CHECK(connect(s, (struct sockaddr *)&in, sizeof(in)) != 0 && errno == EPERM, "which allows TCP alone here");
	in.sin_port = 0;
	CHECK(bind(s, (struct sockaddr *)&in, sizeof(in)) != 0 && errno == EPERM, "bind is network-bind's to decide");
	close(s);
	CHECK(socket(AF_ROUTE, SOCK_RAW, 0) < 0 && errno == EPERM, "other sockets are system-socket's");
	CHECK(poll(NULL, 0, 0) != 0 && errno == EPERM, "poll has no operation, so its number counts");
	CHECK(syscall(SYS_getpid) == getpid(), "a process may ask for its own number");
}

static void
version1_unfiltered(void)
{
	/* In a (version 1) profile, syscall rules don't filter system calls. */
	if (apply("(version 1)(allow default)(deny syscall-unix)") != 0) {
		failures++;
		return;
	}
	CHECK(syscall(SYS_getppid) == getppid(), "version 1 leaves system calls alone");
}

/* What the caller, whoever it is, hears about processes that aren't its own. */
static pid_t boxed, gone;

static void
ask_about_others(void)
{
	CHECK(sandbox_check(getppid(), NULL, 0) == 0, "the parent isn't sandboxed");
	CHECK(sandbox_check(1, NULL, 0) == 0, "nor is launchd");
	CHECK(sandbox_check(1, "network-outbound", 0) == 0, "which may use the network");
	CHECK(sandbox_check(boxed, NULL, 0) == 1, "the sandboxed process is");
	CHECK(sandbox_check(boxed, "file-read-data", SANDBOX_FILTER_PATH, DIR "/secret") == 1, "and can't read one file");
	CHECK(sandbox_check(boxed, "file-read-data", SANDBOX_FILTER_PATH, DIR "/public") == 0, "but can read the other");
	errno = 0;
	CHECK(sandbox_check(gone, NULL, 0) == 1 && errno == 0, "a process that is gone counts as sandboxed, without an error");
	CHECK(sandbox_check(gone, "file-read-data", 0) == 1 && errno == 0, "and may do nothing");
}

static void
ask_as_user(void)
{
	CHECK(setgid(20) == 0 && setuid(501) == 0, "an ordinary user asks");
	ask_about_others();
}

static void
ask_from_sandbox(void)
{
	if (apply("(version 1)(allow default)(deny network*)") != 0) {
		failures++;
		return;
	}
	ask_as_user();
}

static void
other_processes(void)
{
	int ready[2], hold[2];
	char c;

	gone = fork();
	if (gone == 0) {
		_exit(0);
	}
	waitpid(gone, NULL, 0);
	if (pipe(ready) != 0 || pipe(hold) != 0) {
		failures++;
		return;
	}
	boxed = fork();
	if (boxed == 0) {
		close(ready[0]);
		close(hold[1]);
		c = apply("(version 1)(allow default)(deny file-read-data (literal \"" DIR "/secret\"))") == 0;
		write(ready[1], &c, 1);
		read(hold[0], &c, 1);	/* until the parent closes it */
		_exit(0);
	}
	close(ready[1]);
	close(hold[0]);
	c = 0;
	CHECK(read(ready[0], &c, 1) == 1 && c, "a process is sandboxed to ask about");
	in_child("asking as root", ask_about_others);
	in_child("asking as a user", ask_as_user);
	in_child("asking from a sandbox", ask_from_sandbox);
	close(ready[0]);
	close(hold[1]);
	waitpid(boxed, NULL, 0);
}

/* The errno of connecting to a kernel control, 0 when it connects, -1 when there is none to try. */
static int
control_connect(const char *name)
{
	struct ctl_info info = { 0 };
	int s = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL), r = -1;

	strlcpy(info.ctl_name, name, sizeof(info.ctl_name));
	if (s >= 0 && ioctl(s, CTLIOCGINFO, &info) == 0) {
		struct sockaddr_ctl a = { .sc_len = sizeof(a), .sc_family = AF_SYSTEM,
			.ss_sysaddr = AF_SYS_CONTROL, .sc_id = info.ctl_id };
		r = connect(s, (struct sockaddr *)&a, sizeof(a)) == 0 ? 0 : errno;
	}
	close(s);
	return r;
}

static void
control_allowed(void)
{
	if (apply("(version 1)(allow default)(deny network-outbound)"
	          "(allow network-outbound (control-name \"com.apple.netsrc\"))") != 0) {
		failures++;
		return;
	}
	CHECK(control_connect("com.apple.netsrc") == 0, "the kernel control that is named connects");
}

static void
control_other(void)
{
	if (apply("(version 1)(allow default)(deny network-outbound)"
	          "(allow network-outbound (control-name \"com.apple.other\"))") != 0) {
		failures++;
		return;
	}
	CHECK(control_connect("com.apple.netsrc") == EPERM, "another doesn't");
}

static void
control_denied(void)
{
	if (apply("(version 1)(allow default)(deny network-outbound (control-name \"com.apple.netsrc\"))") != 0) {
		failures++;
		return;
	}
	CHECK(control_connect("com.apple.netsrc") == EPERM, "one can be refused by name");
}

int
main(void)
{
	mkdir(DIR, 0755);
	mkdir(DIR "/ro", 0755);
	close(open(DIR "/secret", O_WRONLY | O_CREAT, 0644));
	close(open(DIR "/public", O_WRONLY | O_CREAT, 0644));
	close(open(DIR "/public2", O_WRONLY | O_CREAT, 0644));
	close(open(DIR "/x.hidden", O_WRONLY | O_CREAT, 0644));
	close(open(DIR "/ro/existing", O_WRONLY | O_CREAT, 0644));

	CHECK(sandbox_check(getpid(), NULL, 0) == 0, "the test itself isn't sandboxed");
	in_child("files", file_rules);
	in_child("sysctl, signals, shared memory, lookups", other_rules);
	in_child("deny default", deny_default);
	in_child("newer operations", newer_operations);
	in_child("newer operations by name", newer_operations_named);
	in_child("system call filter", syscall_filter);
	in_child("network calls", network_calls);
	in_child("system calls by number alone", numbers_alone);
	client_token = sandbox_extension_issue_iokit_registry_entry_class("my.ext", "IOSurfaceRootUserClient", 0);
	other_token = sandbox_extension_issue_iokit_registry_entry_class("my.ext", "SomeOtherUserClient", 0);
	CHECK(client_token != NULL && other_token != NULL, "IOKit extensions are issued");
	in_child("IOKit extensions", iokit_extensions);
	in_child("issuing IOKit extensions", iokit_extension_issuing);
	in_child("ioctl", ioctls);
	in_child("datagrams", datagrams);
	in_child("UNIX names", unix_names);
	in_child("addresses", addresses);
	in_child("access lists", access_lists);
	in_child("version 1", version1_unfiltered);
	other_processes();
	CHECK(control_connect("com.apple.netsrc") == 0, "a kernel control connects");
	in_child("kernel control allowed", control_allowed);
	in_child("kernel control not named", control_other);
	in_child("kernel control denied", control_denied);

	unlink(DIR "/secret");
	unlink(DIR "/public");
	unlink(DIR "/ro/moved");
	unlink(DIR "/public2");
	unlink(DIR "/x.hidden");
	unlink(DIR "/ro/existing");
	rmdir(DIR "/ro");
	rmdir(DIR);
	printf("sandbox-profile-test: %d checks, %d failed\n", checks, failures);
	return failures != 0;
}
