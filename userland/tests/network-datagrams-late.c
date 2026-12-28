/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Has what other peers sent to a listener's port come late to a connection's socket: after
 * connect(2), and after it was read empty. The kernel does so now and then, as it looks up a
 * datagram's socket first and puts the datagram in it later; here it happens each time. */
#include <errno.h>
#include <stdatomic.h>
#include <sys/socket.h>
#include <unistd.h>

static atomic_int lateReads, lateSockets;
static atomic_int bound[4096], hidden[4096];

/* That many first reads find nothing from now on; how many sockets it was done to until now. */
int finch_test_late(int reads) {
	lateReads = reads;
	return atomic_exchange(&lateSockets, 0);
}

static int is_datagram(int fd) {
	int type = 0;
	socklen_t length = sizeof(type);
	return fd >= 0 && fd < 4096 && !getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &length) && type == SOCK_DGRAM;
}

static int late_bind(int fd, const struct sockaddr *address, socklen_t length) {
	int result = bind(fd, address, length);
	if (is_datagram(fd))
		bound[fd] = result == 0;
	return result;
}

static int late_connect(int fd, const struct sockaddr *address, socklen_t length) {
	int late = lateReads && is_datagram(fd) && atomic_exchange(&bound[fd], 0);
	if (late)
		usleep(5000);
	int result = connect(fd, address, length);
	if (late) {
		hidden[fd] = lateReads;
		lateSockets++;
	}
	return result;
}

static ssize_t late_recvfrom(int fd, void *data, size_t size, int flags, struct sockaddr *address, socklen_t *length) {
	if (fd >= 0 && fd < 4096 && hidden[fd] > 0) {
		hidden[fd]--;
		errno = EAGAIN;
		return -1;
	}
	return recvfrom(fd, data, size, flags, address, length);
}

#define INSTEAD(new, old) \
	__attribute__((used, section("__DATA,__interpose"))) static const void *const instead_of_##old[] = {(const void *)new, (const void *)old}
INSTEAD(late_bind, bind);
INSTEAD(late_connect, connect);
INSTEAD(late_recvfrom, recvfrom);
