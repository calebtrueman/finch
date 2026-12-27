/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * socket_wait(): poll(2) for POLLIN and POLLOUT, over select(2). The sandbox of
 * WebKit's network process refuses poll and allows select, on macOS too, so
 * URL loading waits with this one. A closed connection reads as POLLIN.
 */
#pragma once
#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <sys/select.h>
#include <sys/time.h>

int finch_select(int, fd_set *restrict, fd_set *restrict, fd_set *restrict, struct timeval *restrict)
    __asm("_select$DARWIN_EXTSN"); /* the one that takes descriptors over FD_SETSIZE */

static inline int
socket_wait(struct pollfd *p, unsigned count, int milliseconds)
{
    int top = -1, ready = 0;
    for (unsigned i = 0; i < count; i++) {
        p[i].revents = 0;
        if (p[i].fd < 0) {
            errno = EBADF;
            return -1;
        }
        if (p[i].fd > top)
            top = p[i].fd;
    }
    size_t words = (size_t)top / 32 + 1;
    uint32_t small[2 * 32], *sets = words <= 32 ? small : malloc(2 * words * sizeof(uint32_t));
    if (!sets)
        return -1;
    memset(sets, 0, 2 * words * sizeof(uint32_t));
    uint32_t *in = sets, *out = sets + words;
    for (unsigned i = 0; i < count; i++) {
        uint32_t bit = 1u << (p[i].fd % 32);
        if (p[i].events & POLLIN)
            in[p[i].fd / 32] |= bit;
        if (p[i].events & POLLOUT)
            out[p[i].fd / 32] |= bit;
    }
    struct timeval limit = {milliseconds / 1000, milliseconds % 1000 * 1000};
    int r = finch_select(top + 1, (fd_set *)in, (fd_set *)out, NULL, milliseconds < 0 ? NULL : &limit);
    int error = errno;
    for (unsigned i = 0; r > 0 && i < count; i++) {
        uint32_t bit = 1u << (p[i].fd % 32);
        if (in[p[i].fd / 32] & bit)
            p[i].revents |= POLLIN;
        if (out[p[i].fd / 32] & bit)
            p[i].revents |= POLLOUT;
        ready += p[i].revents != 0;
    }
    if (sets != small)
        free(sets);
    errno = error;
    return r <= 0 ? r : ready;
}
