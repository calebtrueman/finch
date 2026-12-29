/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The login window's screen (LoginWindow.m), and what it asks of the system. The system is a
 * table of calls so that the host's test can show the screen over accounts of its own
 * (userland/tests/loginwindow-test.m); the real one is system.m.
 */
#ifndef FINCH_LOGIN_WINDOW_H
#define FINCH_LOGIN_WINDOW_H

#include <stdbool.h>
#include <stddef.h>
#include <sys/types.h>

struct login_person {
    uid_t uid;
    char name[64];  /* the account's */
    char full[256]; /* the person's */
};

enum login_answer {
    LOGIN_YES,
    LOGIN_WRONG,   /* the password isn't that */
    LOGIN_CLOSED,  /* /etc/nologin, or an account that may not log in now */
    LOGIN_FAILED,  /* it couldn't be checked */
};

struct login_system {
    /* Who can log in; none: the first account is to be made. */
    size_t (*people)(struct login_person *out, size_t room);
    void (*computer)(char *out, size_t size);
    /* Is it the password? Called off the main thread, one at a time; it may take its time over a refusal. */
    enum login_answer (*check)(const char *name, const char *password);
    /* After LOGIN_YES: the login. The real one doesn't come back. */
    void (*begin)(const char *name);
    /* The first account, called off the main thread; false with an error to show, or none when there is an account now. */
    /* (made and `error`: the account isn't an administrator's, and why) */
    bool (*create)(const char *full, const char *account, const char *password, const char *computer, char *error, size_t size);
    bool (*account_name_valid)(const char *name);
    void (*suggest_name)(const char *full, char *out, size_t size);
    /* Restart, or shut down; an errno value if the system won't. Null: it isn't offered. */
    int (*power)(bool restart);
    /* A person's own appearance: 1 Night, 0 Day, -1 unknown. Called off the main thread. */
    int (*look)(const char *name);
    /* The keyboard layout that was chosen here is the computer's from now on: the login window's, and that of
       everyone who hasn't chosen their own. Null: it's for this once. */
    void (*keep_layout)(const char *identifier);
    /* It's the lock of a session: the one person is its user, and LOGIN_YES opens it. */
    bool unlocking;
};

/* Shows the screen, with a line to say already if there is one, and runs until begin() has been
   called and come back. */
void login_window_run(const struct login_system *system, const char *say);

/* The real system (system.m). */
extern const struct login_system login_real_system;
/* The account to log in without asking (autoLoginUser), once each time the system starts; false: none. */
bool login_automatic_user(char *out, size_t size);
/* A login without a password for that account. Doesn't come back if it works. */
void login_begin_automatic(const char *name);
/* The rest of a login, in a process that never had the password (main.m --session). */
int login_session(uid_t uid);
/* The lock of that user's session (main.m --lock): asks for their password, and exits with
   LOCK_OPENED when it has been given. Nothing else means that. */
enum { LOCK_OPENED = 77 };
int login_lock(uid_t uid);
/* Prints the user's appearance, as that user (main.m --look): root reads no file of theirs. */
int login_look(uid_t uid);
/* Whether the last login window couldn't start a login (asked once). */
bool login_failed_before(void);
/* Types with the computer's keyboard layout from now on. */
void login_use_layout(void);
/* What a login window that crashed has left running. */
void login_clean_up(void);

#endif
