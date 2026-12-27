/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * network-diff: (remote ...) and (local ...), macOS's sandbox against Finch's.
 * For each rule a child applies it with the host's sandbox and connects or
 * binds sockets of its own on the loopback interface only; the same rule goes
 * through Finch's compiler and evaluator, asked as Finch's kernel asks. Then
 * the same for sockets bound to a port of their own, for sending and listening,
 * and for the ways to write a loopback address. Fails where the two differ.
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

static const struct { const char *op, *filter; } rules[] = {
	{ "network-outbound", "" }, { "network-outbound", "(remote tcp)" }, { "network-outbound", "(remote udp)" },
	{ "network-outbound", "(remote ip)" }, { "network-outbound", "(remote tcp4)" }, { "network-outbound", "(remote tcp6)" },
	{ "network-outbound", "(remote udp4)" }, { "network-outbound", "(remote udp6)" }, { "network-outbound", "(remote ip4)" },
	{ "network-outbound", "(remote ip6)" }, { "network-outbound", "(remote ip \"*:*\")" },
	{ "network-outbound", "(remote ip \"localhost:*\")" }, { "network-outbound", "(remote ip \"*:9\")" },
	{ "network-outbound", "(remote ip \"localhost:9\")" }, { "network-outbound", "(remote tcp \"*:80\" \"*:9\")" },
	{ "network-outbound", "(remote unix-socket)" }, { "network-outbound", "(local udp)" },
	{ "network-outbound", "(local ip \"*:9\")" }, { "network-outbound", "(local ip \"localhost:*\")" },
	{ "network-outbound", "(require-not (remote udp))" },
	{ "network-bind", "(local tcp)" }, { "network-bind", "(local udp \"*:*\")" }, { "network-bind", "(local ip \"localhost:*\")" },
	{ "network-bind", "(remote ip)" }, { "network*", "(remote tcp)" },
	/* refused by both */
	{ "network-outbound", "(remote ip \"127.0.0.1:9\")" }, { "network-outbound", "(remote ip \"*\")" },
	{ "network-outbound", "(remote ip \"localhost\")" }, { "network-bind", "(local ip \"*:0\")" },
	{ "network-outbound", "(remote ip \"*:99999\")" },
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

/* An address as the kernel policy names it (finch_sb_ip_name). */
static size_t
ip_name(const struct sockaddr_storage *s, char *buf, size_t size)
{
	const struct sockaddr_in *in = (const struct sockaddr_in *)s;
	const struct sockaddr_in6 *in6 = (const struct sockaddr_in6 *)s;
	int localhost = s->ss_family == AF_INET ?
	    in->sin_addr.s_addr == htonl(INADDR_LOOPBACK) || in->sin_addr.s_addr == htonl(INADDR_ANY) :
	    IN6_IS_ADDR_LOOPBACK(&in6->sin6_addr) || IN6_IS_ADDR_UNSPECIFIED(&in6->sin6_addr);
	return (size_t)snprintf(buf, size, "%s:%u", localhost ? "localhost" : "*",
	    ntohs(s->ss_family == AF_INET ? in->sin_port : in6->sin6_port));
}

enum { CONNECT, SEND, LISTEN, BIND };
#define ALLOW "(deny network*)(allow network-outbound "
/* %d in a rule is the port the socket is bound to, plus 'off' */
static const struct { int act, type; const char *local, *remote, *rule; int off; } cases[] = {
	/* the local port and host */
	{ CONNECT, SOCK_STREAM, "127.0.0.1", "127.0.0.1", "(deny network-outbound (local tcp \"*:%d\"))", 0 },
	{ CONNECT, SOCK_STREAM, "127.0.0.1", "127.0.0.1", "(deny network-outbound (local tcp \"*:%d\"))", 1 },
	{ CONNECT, SOCK_STREAM, "127.0.0.1", "127.0.0.1", "(deny network-outbound (local tcp \"localhost:%d\"))", 0 },
	{ CONNECT, SOCK_STREAM, "::1", "::1", "(deny network-outbound (local tcp \"*:%d\"))", 0 },
	{ CONNECT, SOCK_STREAM, NULL, "127.0.0.1", "(deny network-outbound (local tcp \"localhost:*\"))", 0 },
	{ CONNECT, SOCK_DGRAM, "127.0.0.1", "127.0.0.1", "(deny network-outbound (local udp \"*:%d\"))", 0 },
	{ CONNECT, SOCK_DGRAM, "127.0.0.1", "127.0.0.1", "(deny network-outbound (local udp \"*:%d\"))", 1 },
	{ CONNECT, SOCK_DGRAM, "127.0.0.1", "127.0.0.1", ALLOW "(local udp \"*:%d\"))", 0 },
	{ SEND, SOCK_DGRAM, "127.0.0.1", "127.0.0.1", "(deny network-outbound (local udp \"*:%d\"))", 0 },
	{ SEND, SOCK_DGRAM, "127.0.0.1", "127.0.0.1", "(deny network-outbound (local udp \"*:%d\"))", 1 },
	{ SEND, SOCK_DGRAM, "127.0.0.1", "127.0.0.1", "(deny network-outbound (local udp \"localhost:%d\"))", 0 },
	{ SEND, SOCK_DGRAM, NULL, "127.0.0.1", "(deny network-outbound)", 0 },
	{ SEND, SOCK_DGRAM, NULL, "127.0.0.1", ALLOW "(remote tcp))", 0 },
	{ SEND, SOCK_DGRAM, NULL, "127.0.0.1", ALLOW "(remote udp \"localhost:*\"))", 0 },
	{ LISTEN, SOCK_STREAM, "127.0.0.1", NULL, "(deny network-inbound (local tcp \"*:%d\"))", 0 },
	{ LISTEN, SOCK_STREAM, "127.0.0.1", NULL, "(deny network-inbound (local tcp \"*:%d\"))", 1 },
	{ LISTEN, SOCK_STREAM, "127.0.0.1", NULL, "(deny network-inbound (local tcp \"localhost:%d\"))", 0 },
	{ LISTEN, SOCK_STREAM, "127.0.0.1", NULL, "(deny network-inbound (local udp))", 0 },
	/* which addresses are localhost */
#define HOST(h) \
	{ CONNECT, SOCK_STREAM, NULL, h, "(deny network-outbound (remote ip \"localhost:*\"))", 0 }, \
	{ CONNECT, SOCK_STREAM, NULL, h, ALLOW "(remote ip \"localhost:*\"))", 0 }, \
	{ CONNECT, SOCK_STREAM, NULL, h, "(deny network-outbound (remote ip4))", 0 }, \
	{ CONNECT, SOCK_STREAM, NULL, h, "(deny network-outbound (remote ip6))", 0 }, \
	{ SEND, SOCK_DGRAM, NULL, h, "(deny network-outbound (remote ip \"localhost:*\"))", 0 }
	HOST("127.0.0.1"), HOST("0.0.0.0"), HOST("::1"), HOST("::"), HOST("::ffff:127.0.0.1"), HOST("::ffff:0.0.0.0"),
	{ BIND, SOCK_STREAM, NULL, "127.0.0.1", "(deny network-bind (local ip \"localhost:*\"))", 0 },
	{ BIND, SOCK_STREAM, NULL, "::1", "(deny network-bind (local ip \"localhost:*\"))", 0 },
	{ BIND, SOCK_STREAM, NULL, "::ffff:127.0.0.1", "(deny network-bind (local ip \"localhost:*\"))", 0 },
};

static socklen_t
parse(struct sockaddr_storage *s, const char *host, int port)
{
	socklen_t n = address(s, strchr(host, ':') != NULL, port);
	inet_pton(s->ss_family, host, s->ss_family == AF_INET ? (void *)&((struct sockaddr_in *)s)->sin_addr :
	    (void *)&((struct sockaddr_in6 *)s)->sin6_addr);
	return n;
}

/* One case: 'Y' or '-' from each side; the child makes the socket, so both see the same one. */
static int
run_case(size_t i, uint64_t *scratch)
{
	int fds[2];
	char both[3] = "??";

	if (pipe(fds) != 0) {
		return 1;
	}
	fflush(stdout);
	pid_t child = fork();
	if (child == 0) {
		struct sockaddr_storage local, remote;
		char text[600], rule[400], name[64], *error = NULL;
		const char *family = cases[i].local ? cases[i].local : cases[i].remote, *none[] = { NULL };
		int v6 = strchr(family, ':') != NULL, off = 0, act = cases[i].act;
		int s = socket(v6 ? AF_INET6 : AF_INET, cases[i].type, 0);
		socklen_t n = sizeof(local);

		if (v6) {
			setsockopt(s, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof(off));
		}
		if (cases[i].local != NULL) {
			n = parse(&local, cases[i].local, 0);
			if (bind(s, (struct sockaddr *)&local, n) != 0) {
				_exit(1);
			}
		}
		n = sizeof(local);
		getsockname(s, (struct sockaddr *)&local, &n);
		int port = ntohs(((struct sockaddr_in *)&local)->sin_port);	/* (in6's is at the same place) */
#pragma clang diagnostic ignored "-Wformat-nonliteral"
		snprintf(rule, sizeof(rule), cases[i].rule, port + cases[i].off);
		snprintf(text, sizeof(text), "(version 1)(allow default)%s", rule);

		/* Finch's answer first */
		static const char *ops[] = { "network-outbound", "network-outbound", "network-inbound", "network-bind" };
		struct sbpl_options options = { 0 };
		void *profile = NULL;
		size_t size = 0;
		struct fsb_request r;
		if (sbpl_compile_string(text, strlen(text), "rule", &options, &profile, &size, &error) != 0) {
			_exit(1);
		}
		fsb_request_init(&r, fsb_op_lookup(ops[act], strlen(ops[act])));
		n = cases[i].remote ? parse(&remote, cases[i].remote, act == BIND ? 0 : 9) : 0;
		char local_name[64];
		size_t len = ip_name(act == BIND ? &remote : &local, local_name, sizeof(local_name));
		fsb_request_string(&r, FSB_F_LOCAL, local_name, len);
		if (act == CONNECT || act == SEND) {
			len = ip_name(&remote, name, sizeof(name));
			fsb_request_string(&r, FSB_F_REMOTE, name, len);
		}
		fsb_request_number(&r, FSB_F_SOCKET_DOMAIN, v6 ? AF_INET6 : AF_INET);
		fsb_request_number(&r, FSB_F_SOCKET_TYPE, (uint64_t)cases[i].type);
		both[1] = fsb_evaluate(profile, &r, scratch, NULL) == FSB_ALLOW ? 'Y' : '-';

		if (sandbox_init_with_parameters(text, 0, none, &error) != 0) {
			_exit(1);
		}
		int result = act == CONNECT ? connect(s, (struct sockaddr *)&remote, n) :
		    act == SEND ? (int)sendto(s, "x", 1, 0, (struct sockaddr *)&remote, n) :
		    act == LISTEN ? listen(s, 1) : bind(s, (struct sockaddr *)&remote, n);
		both[0] = result < 0 && errno == EPERM ? '-' : 'Y';
		write(fds[1], both, 2);
		_exit(0);
	}
	close(fds[1]);
	read(fds[0], both, 2);
	close(fds[0]);
	waitpid(child, NULL, 0);
	if (both[0] != both[1] || both[0] == '?') {
		static const char *acts[] = { "connect", "send", "listen", "bind" };
		printf("%s from %s to %s, %s (+%d): macOS %c, Finch %c\n", acts[cases[i].act], cases[i].local ? cases[i].local : "-",
		    cases[i].remote ? cases[i].remote : "-", cases[i].rule, cases[i].off, both[0], both[1]);
		return 1;
	}
	return 0;
}

int
main(void)
{
	static uint64_t scratch[(FSB_SCRATCH_BYTES + 7) / 8];
	int differ = 0, checks = 0;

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
					fsb_request_string(&r, FSB_F_LOCAL, "localhost:0", 11);	/* not bound */
				}
				fsb_request_number(&r, FSB_F_SOCKET_DOMAIN, k / 4 ? AF_INET6 : AF_INET);
				fsb_request_number(&r, FSB_F_SOCKET_TYPE, k / 2 % 2 ? SOCK_DGRAM : SOCK_STREAM);
				finch[k] = fsb_evaluate(profile, &r, scratch, NULL) == FSB_ALLOW ? 'Y' : '-';
			}
			free(profile);
		}
		checks++;
		if (strcmp(apple, finch) != 0) {
			differ++;
			printf("(allow %s %s): macOS %s, Finch %s\n", rules[i].op, rules[i].filter, apple, finch);
		}
	}
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		checks++;
		differ += run_case(i, scratch);
	}
	printf("%d checks, %d differ\n", checks, differ);
	return differ != 0;
}
