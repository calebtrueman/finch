/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * The lock of an object that threads may share, kept in its _lock.
 */
#pragma once
#include <pthread.h>

/* Threads may share a formatter (as on macOS): each has a lock, held while its CF formatter is made, used or
   dropped. Recursive, as one method asks another. */
static inline void
lock_init(pthread_mutex_t *m)
{
    pthread_mutexattr_t a;
    pthread_mutexattr_init(&a);
    pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(m, &a);
    pthread_mutexattr_destroy(&a);
}
static inline pthread_mutex_t *
lock_take(pthread_mutex_t *m)
{
    pthread_mutex_lock(m);
    return m;
}
static inline void
lock_leave(pthread_mutex_t **m)
{
    pthread_mutex_unlock(*m);
}
#define HOLD(object) pthread_mutex_t *held __attribute__((cleanup(lock_leave), unused)) = lock_take(&(object)->_lock)
