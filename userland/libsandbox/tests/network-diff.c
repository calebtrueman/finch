/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * network-diff: (remote ...) and (local ...), macOS's sandbox against Finch's.
 * For each rule a child applies it with the host's sandbox and connects or
 * binds sockets of its own on the loopback interface only; the same rule goes
 * through Finch's compiler and evaluator, asked as Finch's kernel asks. Fails
 * where the two differ, but for the rules marked as allowing less in Finch.
 */
#include "../sbpl.h"
#include "fsb_format.h"

#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[],
    char **errorbuf);

/* 'less': Finch doesn't know a socket's local address when it connects */
static const struct { const char *op, *filter; int less; } rules[] = {
	{ "network-outbound", "", 0 }, { "network-outbound", "(remote tcp)", 0 }, { "network-outbound", "(remote udp)", 0 },
	{ "network-outbound", "(remote ip)", 0 }, { "network-outbound", "(remote tcp4)", 0 }, { "network-outbound", "(remote tcp6)", 0 },
	{ "network-outbound", "(remote udp4)", 0 }, { "network-outbound", "(remote udp6)", 0 }, { "network-outbound", "(remote ip4)", 0 },
	{ "network-outbound", "(remote ip6)", 0 }, { "network-outbound", "(remote ip \"*:*\")", 0 },
	{ "network-outbound", "(remote ip \"localhost:*\")", 0 }, { "network-outbound", "(remote ip \"*:9\")", 0 },
	{ "network-outbound", "(remote ip \"localhost:9\")", 0 }, { "network-outbound", "(remote tcp \"*:80\" \"*:9\")", 0 },
	{ "network-outbound", "(remote unix-socket)", 0 }, { "network-outbound", "(local udp)", 0 },
	{ "network-outbound", "(local ip \"*:9\")", 0 }, { "network-outbound", "(local ip \"localhost:*\")", 1 },
	{ "network-outbound", "(require-not (remote udp))", 0 },
	{ "network-bind", "(local tcp)", 0 }, { "network-bind", "(local udp \"*:*\")", 0 }, { "network-bind", "(local ip \"localhost:*\")", 0 },
	{ "network-bind", "(remote ip)", 0 }, { "network*", "(remote tcp)", 0 },
	/* refused by both */
	{ "network-outbound", "(remote ip \"127.0.0.1:9\")", 0 }, { "network-outbound", "(remote ip \"*\")", 0 },
	{ "network-outbound", "(remote ip \"localhost\")", 0 }, { "network-bind", "(local ip \"*:0\")", 0 },
	{ "network-outbound", "(remote ip \"*:99999\")", 0 },
};

/* a loopback address and its text, as the kernel policy writes it */
static socklen_t
address(struct sockaddr_storage *s, int v6, int port)
{
	memset(s, 0, sizeof(*s));
	if (v6) {
		struct sockaddr_in6 *a = (struct sockaddr_in6 *)s;
		a->sin6_family = AF_INET6;
		a->sin6_len = sizeof(*a);
		a->sin6_port = htons((uint16_t)port);
		a->sin6_addr = in6addr_loopback;
		return sizeof(*a);
	}
	struct sockaddr_in *a = (struct sockaddr_in *)s;
	a->sin_family = AF_INET;
	a->sin_len = sizeof(*a);
	a->sin_port = htons((uint16_t)port);
	a->sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	return sizeof(*a);
}

int
main(void)
{
	static uint64_t scratch[(FSB_SCRATCH_BYTES + 7) / 8];
	int differ = 0, less = 0, checks = 0;

	for (size_t i = 0; i < sizeof(rules) / sizeof(rules[0]); i++) {
		char text[512], apple[9] = "", finch[9] = "";
		int bind_it = !strcmp(rules[i].op, "network-bind"), fds[2];
		static const int ports[2] = { 9, 10 };	/* 0 (any) for a bind */

		snprintf(text, sizeof(text), "(version 1)(deny default)(allow file* process* sysctl* mach* signal)(allow %s %s)",
		    rules[i].op, rules[i].filter);
		if (pipe(fds) != 0) {
			return 2;
		}
		pid_t child = fork();
		if (child == 0) {
			const char *none[] = { NULL };
			char *error = NULL, out[9] = "refused";
			if (!freopen("/dev/null", "w", stderr) ||
			    sandbox_init_with_parameters(text, 0, none, &error) != 0) {
				write(fds[1], out, 8);
				_exit(0);
			}
			for (int k = 0; k < 8; k++) {
				struct sockaddr_storage a;
				socklen_t n = address(&a, k / 4, bind_it ? 0 : ports[k % 2]);
				int s = socket(k / 4 ? AF_INET6 : AF_INET, k / 2 % 2 ? SOCK_DGRAM : SOCK_STREAM, 0);
				int r = bind_it ? bind(s, (struct sockaddr *)&a, n) : connect(s, (struct sockaddr *)&a, n);
				out[k] = r != 0 && errno == EPERM ? '-' : 'Y';
				close(s);
			}
			write(fds[1], out, 8);
			_exit(0);
		}
		close(fds[1]);
		read(fds[0], apple, 8);
		close(fds[0]);
		waitpid(child, NULL, 0);

		struct sbpl_options options = { 0 };
		void *profile = NULL;
		size_t size = 0;
		char *error = NULL;
		if (sbpl_compile_string(text, strlen(text), "rule", &options, &profile, &size, &error) != 0) {
			strlcpy(finch, "refused", sizeof(finch));
			free(error);
		} else {
			for (int k = 0; k < 8; k++) {
				struct fsb_request r;
				char at[64];
				int n = snprintf(at, sizeof(at), "localhost:%d", bind_it ? 0 : ports[k % 2]);
				const char *op = bind_it ? "network-bind" : "network-outbound";
				fsb_request_init(&r, fsb_op_lookup(op, strlen(op)));
				fsb_request_string(&r, bind_it ? FSB_F_LOCAL : FSB_F_REMOTE, at, (size_t)n);
				if (!bind_it) {
					fsb_request_string(&r, FSB_F_LOCAL, "*:0", 3);
				}
				fsb_request_number(&r, FSB_F_SOCKET_DOMAIN, k / 4 ? AF_INET6 : AF_INET);
				fsb_request_number(&r, FSB_F_SOCKET_TYPE, k / 2 % 2 ? SOCK_DGRAM : SOCK_STREAM);
				finch[k] = fsb_evaluate(profile, &r, scratch, NULL) == FSB_ALLOW ? 'Y' : '-';
			}
			free(profile);
		}
		checks++;
		int more = 0;
		for (int k = 0; k < 8; k++) {
			more |= finch[k] == 'Y' && apple[k] != 'Y';
		}
		if (strcmp(apple, finch) != 0) {
			int known = rules[i].less && !more;
			differ += !known;
			less += known;
			printf("%s(allow %s %s): macOS %s, Finch %s\n", known ? "known: " : "", rules[i].op, rules[i].filter, apple, finch);
		}
	}
	printf("%d rules, %d differ, %d allow less in Finch as known\n", checks, differ, less);
	return differ != 0;
}
