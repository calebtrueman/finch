/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The pool behind NSURLSessionHTTP1_Finch.h. Loads run on threads of their own and wait here for
   a turn, first come first served. An idle connection the server has closed, or has written to
   unasked, isn't used again. */
#import "NSURLSessionHTTP1_Finch.h"
#include <errno.h>
#include <fcntl.h>
#include <openssl/err.h>
#include "FinchSocketWait.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef struct Idle {
    struct Idle *next;
    Connection connection;
    double until;
} Idle;

typedef struct Waiter {
    struct Waiter *next;
} Waiter;

typedef struct Host {
    struct Host *next;
    char *name;
    NSInteger open; /* connections in use and idle */
    NSInteger preconnecting; /* of those, being opened for whoever comes next */
    Idle *idle;     /* the last used first */
    Waiter *waiting;
} Host;

struct HTTP1Pool {
    pthread_mutex_t lock;
    pthread_cond_t changed;
    int references; /* the session's, and the expiry timer's */
    NSInteger perHost;
    BOOL closed, timed;
    Host *hosts;
};

static double
now(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9;
}

HTTP1Pool *
http1_pool_create(NSInteger perHost)
{
    HTTP1Pool *pool = calloc(1, sizeof *pool);
    pthread_mutex_init(&pool->lock, NULL);
    pthread_cond_init(&pool->changed, NULL);
    pool->references = 1;
    pool->perHost = MAX(perHost, 1);
    return pool;
}

/* (with the lock held; what is to be closed goes on *closing, for after it) */
static Host *
pool_host(HTTP1Pool *pool, NSString *name)
{
    const char *n = [name UTF8String];
    for (Host *h = pool->hosts; h; h = h->next)
        if (!strcmp(h->name, n))
            return h;
    Host *h = calloc(1, sizeof *h);
    h->name = strdup(n);
    h->next = pool->hosts;
    return pool->hosts = h;
}

/* Take idle connections past their time (or all) off their hosts. */
static void
pool_expire(HTTP1Pool *pool, double time, Idle **closing)
{
    for (Host *h = pool->hosts; h; h = h->next)
        for (Idle **at = &h->idle; *at;) {
            Idle *i = *at;
            if (i->until > time) {
                at = &i->next;
                continue;
            }
            *at = i->next;
            i->next = *closing;
            *closing = i;
            h->open--;
        }
}

static void
close_all(Idle *closing)
{
    for (Idle *i = closing, *next; i; i = next) {
        next = i->next;
        conn_close(&i->connection);
        free(i);
    }
}

static void
pool_release(HTTP1Pool *pool)
{
    pthread_mutex_lock(&pool->lock);
    BOOL last = !--pool->references;
    pthread_mutex_unlock(&pool->lock);
    if (!last)
        return;
    for (Host *h = pool->hosts, *next; h; h = next) {
        next = h->next;
        free(h->name);
        free(h);
    }
    pthread_cond_destroy(&pool->changed);
    pthread_mutex_destroy(&pool->lock);
    free(pool);
}

/* (with the lock held) Look again when the first idle connection's time is up. */
static void
pool_time(HTTP1Pool *pool)
{
    double first = INFINITY, time = now();
    for (Host *h = pool->hosts; h; h = h->next)
        for (Idle *i = h->idle; i; i = i->next)
            first = MIN(first, i->until);
    if (pool->timed || first == INFINITY)
        return;
    pool->timed = YES;
    pool->references++;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((MAX(first - time, 0) + 0.01) * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                       Idle *closing = NULL;
                       pthread_mutex_lock(&pool->lock);
                       pool->timed = NO;
                       pool_expire(pool, now(), &closing);
                       pool_time(pool);
                       pthread_cond_broadcast(&pool->changed);
                       pthread_mutex_unlock(&pool->lock);
                       close_all(closing);
                       pool_release(pool);
                   });
}

void
http1_pool_close(HTTP1Pool *pool)
{
    Idle *closing = NULL;
    pthread_mutex_lock(&pool->lock);
    pool->closed = YES;
    pool_expire(pool, INFINITY, &closing);
    pthread_mutex_unlock(&pool->lock);
    close_all(closing);
}

void
http1_pool_free(HTTP1Pool *pool)
{
    http1_pool_close(pool);
    pool_release(pool);
}

/* Nothing should come while a connection is idle, but that it's closing, and TLS 1.3's session tickets. */
static BOOL
still_open(const Connection *c)
{
    struct pollfd p = {.fd = c->fd, .events = POLLIN};
    if (socket_wait(&p, 1, 0) == 0)
        return YES;
    if (!c->ssl)
        return NO;
    int flags = fcntl(c->fd, F_GETFL);
    char byte;
    fcntl(c->fd, F_SETFL, flags | O_NONBLOCK);
    ERR_clear_error();
    int n = SSL_peek(c->ssl, &byte, 1);
    BOOL open = n <= 0 && SSL_get_error(c->ssl, n) == SSL_ERROR_WANT_READ;
    fcntl(c->fd, F_SETFL, flags);
    return open;
}

HTTP1Turn
http1_pool_begin(HTTP1Pool *pool, NSString *origin, Connection *c, BOOL preconnect, BOOL (^cancelled)(void))
{
    Idle *closing = NULL;
    HTTP1Turn turn = HTTP1_CANCELLED;
    Waiter me = {0};
    pthread_mutex_lock(&pool->lock);
    Host *h = pool_host(pool, origin);
    Waiter **last = &h->waiting;
    while (*last)
        last = &(*last)->next;
    *last = &me;
    while (!cancelled()) {
        if (h->waiting == &me) {
            double time = now();
            while (h->idle && turn == HTTP1_CANCELLED) {
                Idle *i = h->idle;
                h->idle = i->next;
                if (i->until > time && still_open(&i->connection)) {
                    *c = i->connection;
                    free(i);
                    turn = HTTP1_REUSE;
                } else {
                    h->open--;
                    i->next = closing;
                    closing = i;
                }
            }
            if (turn == HTTP1_CANCELLED && h->open < pool->perHost && (preconnect || !h->preconnecting)) {
                h->open++;
                h->preconnecting += preconnect;
                turn = HTTP1_CONNECT;
            }
            if (turn != HTTP1_CANCELLED)
                break;
        }
        /* (woken by turns ending; a cancel is noticed within a moment) */
        struct timespec moment = {0, 100 * NSEC_PER_MSEC};
        pthread_cond_timedwait_relative_np(&pool->changed, &pool->lock, &moment);
    }
    for (last = &h->waiting; *last != &me; last = &(*last)->next)
        ;
    *last = me.next;
    pthread_cond_broadcast(&pool->changed);
    pthread_mutex_unlock(&pool->lock);
    close_all(closing);
    return turn;
}

void
http1_pool_preconnected(HTTP1Pool *pool, NSString *origin)
{
    pthread_mutex_lock(&pool->lock);
    pool_host(pool, origin)->preconnecting--;
    pthread_cond_broadcast(&pool->changed);
    pthread_mutex_unlock(&pool->lock);
}

void
http1_pool_end(HTTP1Pool *pool, NSString *origin, Connection *c, NSTimeInterval idle)
{
    Idle *i = idle > 0 ? malloc(sizeof *i) : NULL;
    pthread_mutex_lock(&pool->lock);
    Host *h = pool_host(pool, origin);
    BOOL keep = i && !pool->closed;
    if (keep) {
        i->connection = *c;
        i->until = now() + idle;
        i->next = h->idle;
        h->idle = i;
        pool_time(pool);
    } else {
        h->open--;
    }
    pthread_cond_broadcast(&pool->changed);
    pthread_mutex_unlock(&pool->lock);
    if (!keep) {
        free(i);
        if (idle > 0)
            conn_close(c);
    }
}
