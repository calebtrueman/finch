/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Foundation's socket_wait(): poll(2)'s answers, from select(2). Each case asks
 * both, with descriptors on either side of FD_SETSIZE.
 */
#include "../Foundation/FinchSocketWait.h"

#include <fcntl.h>
#include <stdio.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <unistd.h>

static int failures, checks;

static void
same(const char *what, struct pollfd *p, unsigned n, int milliseconds)
{
	struct pollfd a[2] = { p[0], n > 1 ? p[1] : p[0] }, b[2] = { a[0], a[1] };
	int x = poll(a, n, milliseconds), y = socket_wait(b, n, milliseconds);

	checks++;
	for (unsigned i = 0; i < n; i++) {
		/* a hang-up reads as POLLIN */
		short expected = (short)(a[i].revents & (POLLIN | POLLOUT));
		if ((a[i].revents & POLLHUP) != 0 && (a[i].events & POLLIN) != 0) {
			expected |= POLLIN;
		}
		if (b[i].revents != expected || x != y) {
			failures++;
			printf("FAIL: %s, descriptor %d: poll %d %#x, socket_wait %d %#x\n", what, a[i].fd, x, a[i].revents, y, b[i].revents);
		}
	}
}

int
main(void)
{
	static const int places[] = { 40, 1023, 1024, 1025, 5000 };
	struct rlimit limit = { 6000, 6000 };

	printf("socket_wait against poll\n");
	setrlimit(RLIMIT_NOFILE, &limit);
	for (unsigned i = 0; i < sizeof(places) / sizeof(places[0]); i++) {
		int s[2], w[2], fd = places[i];
		char full[4096] = { 0 };

		if (socketpair(AF_UNIX, SOCK_STREAM, 0, s) != 0 || pipe(w) != 0 || dup2(s[0], fd) != fd) {
			perror("descriptors");
			return 1;
		}
		close(s[0]);
		struct pollfd p[2] = { { .fd = fd, .events = POLLIN }, { .fd = w[0], .events = POLLIN } };
		same("nothing to read", p, 2, 0);
		same("nothing to read, after a while", p, 2, 20);
		p[0].events = POLLIN | POLLOUT;
		same("room to write", p, 2, -1);
		p[0].events = POLLIN;
		write(w[1], "x", 1);
		same("the other one has something", p, 2, -1);
		write(s[1], "x", 1);
		same("both have something", p, 2, -1);
		fcntl(fd, F_SETFL, O_NONBLOCK);
		while (write(fd, full, sizeof(full)) > 0) {
			;
		}
		p[0].events = POLLOUT;
		same("no room to write", p, 1, 0);
		close(s[1]);
		p[0].events = POLLIN;
		same("closed at the other end", p, 1, -1);
		close(fd);
		close(w[0]);
		close(w[1]);
	}
	struct pollfd none = { .fd = -1, .events = POLLIN };
	checks++;
	if (socket_wait(&none, 1, 0) != -1 || errno != EBADF) {
		failures++;
		printf("FAIL: no descriptor\n");
	}
	printf("%d checks, %d failed\n", checks, failures);
	return failures != 0;
}
