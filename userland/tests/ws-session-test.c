/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-ws-session-test: what the window server does for a graphical login, over its wire
 * protocol, as four clients: the login window, the Instrument Bar, an app and one that
 * watches the keys. Secure input keeps a password's keys from the watcher; a request to log
 * out reaches the login window, and nothing else gets it; when the session ends, the
 * other clients are gone. Finch-only: compare with ws-session-test.expected.
 *
 *   finch-ws-session-test SERVER
 */
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;
static char path[64];

static void
request(int fd, uint32_t type, uint32_t window, const void *body, uint32_t size)
{
    FWSHeader h = {type, size, 7, window};
    write(fd, &h, sizeof h);
    if (size)
        write(fd, body, size);
}

static bool
take(int fd, void *to, size_t size)
{
    for (size_t n = 0; n < size;) {
        ssize_t r = read(fd, (char *)to + n, size - n);
        if (r <= 0)
            return false;
        n += (size_t)r;
    }
    return true;
}

/* The next message, within half a second: its type, or 0 when none comes, -1 when the server has hung up. */
static int
next(int fd, void *body, size_t room)
{
    struct pollfd p = {fd, POLLIN, 0};
    FWSHeader h;
    char data[8192];
    if (poll(&p, 1, 500) <= 0)
        return 0;
    if (!take(fd, &h, sizeof h) || h.size > sizeof data || !take(fd, data, h.size))
        return -1;
    memcpy(body, data, h.size < room ? h.size : room);
    return (int)h.type;
}

static bool
reply(int fd, void *body, size_t room)
{
    int type;
    while ((type = next(fd, body, room)) > 0)
        if (type == FWS_REPLY)
            return true;
    return false;
}

static int
client(const char *name, int pid)
{
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    strcpy(a.sun_path, path);
    int fd = -1;
    for (int i = 0; i < 100; i++) {
        fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (connect(fd, (struct sockaddr *)&a, sizeof a) == 0)
            break;
        close(fd);
        fd = -1;
        usleep(50000);
    }
    if (fd < 0)
        exit(1);
    FWSHello h = {FWS_PROTOCOL_VERSION, pid, {0}};
    strcpy(h.name, name);
    FWSDisplayInfo d;
    request(fd, FWS_HELLO, 0, &h, sizeof h);
    reply(fd, &d, sizeof d);
    return fd;
}

static int
claim(int fd, int role)
{
    FWSInt v = {role};
    request(fd, FWS_CLAIM_ROLE, 0, &v, sizeof v);
    return reply(fd, &v, sizeof v) ? v.value : -1;
}

static FWSInputState
state(int fd)
{
    FWSInputState s = {0};
    request(fd, FWS_INPUT_STATE, 0, NULL, 0);
    reply(fd, &s, sizeof s);
    return s;
}

/* What of a key's press a client sees: "key", "hot key" or nothing. */
static void
heard(const char *who, int fd)
{
    FWSEvent e;
    int type;
    printf("  %s:", who);
    while ((type = next(fd, &e, sizeof e)) > 0)
        if (type == FWS_EVENT && e.type != FWS_EVENT_WINDOWS_CHANGED)
            printf(" %s", e.type == FWS_EVENT_KEY_DOWN ? "key" : e.type == FWS_EVENT_KEY_UP ? "up" : e.type == FWS_EVENT_HOTKEY_DOWN ? "hot key" : e.type == FWS_EVENT_HOTKEY_UP ? "hot key up" : e.type == FWS_EVENT_SESSION_REQUEST ? "session request" : "other");
    printf(type < 0 ? " hung up\n" : "\n");
}

static void
press(int from, uint32_t key, uint64_t modifiers, uint32_t type)
{
    FWSEvent e = {.type = type, .key_code = key, .modifiers = modifiers, .length = 1, .characters = {'a'}};
    request(from, FWS_POST_EVENT, 0, &e, sizeof e);
}

int
main(int argc, char **argv)
{
    if (argc < 2)
        return 2;
    setvbuf(stdout, NULL, _IOLBF, 0);
    signal(SIGPIPE, SIG_IGN);
    snprintf(path, sizeof path, "/tmp/fws-session.%d", getpid());
    char *args[] = {argv[1], "--headless", "--size", "800x600", "--scale", "1", "--socket", path, NULL};
    pid_t server;
    posix_spawn_file_actions_t quiet;
    posix_spawn_file_actions_init(&quiet);
    posix_spawn_file_actions_addopen(&quiet, 2, "/dev/null", 1, 0);
    if (posix_spawn(&server, argv[1], &quiet, NULL, args, environ) != 0)
        return 1;

    int login = client("login", 1001), bar = client("bar", 1002), app = client("app", 1003), spy = client("spy", 1004);
    printf("login window's place: %d, then for another %d\n", claim(login, FWS_ROLE_LOGIN_WINDOW), claim(spy, FWS_ROLE_LOGIN_WINDOW));
    printf("bar's place: %d\n", claim(bar, FWS_ROLE_INSTRUMENT_BAR));

    FWSInt log_out = {FWS_SESSION_LOG_OUT}, on = {1}, off = {0};
    request(bar, FWS_SESSION_REQUEST, 0, &log_out, sizeof log_out);
    printf("no session: flags %u\n", state(bar).flags);
    heard("login", login);
    FWSSession session = {501, 1};
    request(spy, FWS_SET_SESSION, 0, &session, sizeof session);
    printf("one that isn't the login window opens a session: flags %u\n", state(spy).flags);
    request(login, FWS_SET_SESSION, 0, &session, sizeof session);
    state(login);
    printf("the login window does: flags %u\n", state(bar).flags);

    FWSWindowSpec spec = {{10, 10, 200, 100}, 0, 0};
    FWSBuffer buffer = {0};
    request(app, FWS_CREATE_WINDOW, 0, &spec, sizeof spec);
    reply(app, &buffer, sizeof buffer);
    request(app, FWS_MAKE_KEY, buffer.window, NULL, 0);
    FWSHotKey plain = {1, 0, 0}, shifted = {2, 0, 0x20000}, command = {3, 0, 0x100000};
    request(spy, FWS_REGISTER_HOTKEY, 0, &plain, sizeof plain);
    request(spy, FWS_REGISTER_HOTKEY, 0, &shifted, sizeof shifted);
    request(spy, FWS_REGISTER_HOTKEY, 0, &command, sizeof command);
    state(app), state(spy);

    for (int secure = 0; secure < 2; secure++) {
        request(app, FWS_SECURE_INPUT, 0, secure ? &on : &off, sizeof on);
        state(app);
        FWSInputState was = state(spy);
        press(login, 0, 0, FWS_EVENT_KEY_DOWN);
        press(login, 0, 0x20000, FWS_EVENT_KEY_DOWN);
        press(login, 1, 0, FWS_EVENT_KEY_DOWN);
        press(login, 0, 0x100000, FWS_EVENT_KEY_DOWN);
        state(login);
        FWSInputState now = state(spy);
        printf("secure %d: flags %u, keys %02x, %u key presses counted\n", secure, now.flags, now.keys[0],
               now.counts[FWS_EVENT_KEY_DOWN] - was.counts[FWS_EVENT_KEY_DOWN]);
        for (int i = 0; i < 2; i++)
            press(login, (uint32_t)i, 0x100000, FWS_EVENT_KEY_UP);
        state(login);
        printf("  and after: keys %02x\n", state(spy).keys[0]);
        /* (the replies above were waited for, so what the watcher heard went by with them) */
        press(login, 0, 0, FWS_EVENT_KEY_DOWN);
        press(login, 0, 0x100000, FWS_EVENT_KEY_DOWN);
        press(login, 0, 0x100000, FWS_EVENT_KEY_UP);
        heard("app", app);
        heard("watcher", spy);
    }
    /* it's for as long as the keyboard is the password's */
    request(spy, FWS_CREATE_WINDOW, 0, &spec, sizeof spec);
    reply(spy, &buffer, sizeof buffer);
    request(spy, FWS_MAKE_KEY, buffer.window, NULL, 0);
    printf("another window is key: flags %u\n", state(spy).flags);

    request(app, FWS_SESSION_REQUEST, 0, &log_out, sizeof log_out);
    state(app);
    printf("an app asks to log out\n");
    heard("login", login);
    request(bar, FWS_SESSION_REQUEST, 0, &log_out, sizeof log_out);
    printf("the bar does\n");
    heard("login", login);
    session.open = 0;
    request(login, FWS_SET_SESSION, 0, &session, sizeof session);
    printf("the session ends: flags %u\n", state(login).flags);
    heard("login", login);
    heard("bar", bar);
    heard("app", app);
    heard("watcher", spy);

    /* a login window that's gone takes its session with it */
    bar = client("bar", 1002);
    session.open = 1;
    request(login, FWS_SET_SESSION, 0, &session, sizeof session);
    state(login);
    printf("another session: flags %u\n", state(bar).flags);
    close(login);
    printf("its login window goes\n");
    heard("bar", bar);
    login = client("login", 1001);
    printf("the next one has its place: %d, flags %u\n", claim(login, FWS_ROLE_LOGIN_WINDOW), state(login).flags);

    kill(server, SIGTERM);
    waitpid(server, NULL, 0);
    unlink(path);
    return 0;
}
