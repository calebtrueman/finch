/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the login window does to the system, as root: accounts from the directory, passwords
 * through PAM (/etc/pam.d/loginwindow), and the login itself.
 *
 * A login is in two processes that are one: with the password right, this one makes the
 * user's audit session, opens the PAM session (which unlocks the login keychain) and then
 * becomes "loginwindow --session UID" by exec, so nothing of the password is left in memory for as
 * long as the session lasts. That one opens gui/UID in finch-init, says who is at the console, and
 * waits for the Instrument Bar's request to log out, restart or shut down. At the end it exits,
 * and launchd starts a new login window: the kernel lets a process have one audit user only.
 *
 * Nothing here logs a password, or what was typed; a refusal is logged with the account's uid.
 */
#define __STDC_WANT_LIB_EXT1__ 1
#import <Foundation/Foundation.h>
#import <SystemConfiguration/SystemConfiguration.h>
#include <bsm/audit.h>
#include <bsm/audit_session.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <libproc.h>
#include <mach/mach.h>
#include <os/log.h>
#include <poll.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <utmpx.h>
#include <xpc/xpc.h>
#include "../../WindowServer/FinchWSProtocol.h"
#include "../../finch-setup/first_account.h"
#include "../../pam/console_user.h"
#import "LoginWindow.h"

#define SELF "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"
#define RECORD "/var/run/loginwindow.session"        /* the session there is: its user and audit session */
#define AUTOMATIC "/var/run/loginwindow.automatic"   /* the start of the system that had its automatic login */
#define FAILED "/var/run/loginwindow.failed"
#define SETTINGS "/Library/Preferences/com.apple.loginwindow.plist"

typedef struct xpc_pipe_s *xpc_pipe_t;
xpc_pipe_t xpc_pipe_create_from_port(mach_port_t port, uint64_t flags);
int xpc_pipe_routine(xpc_pipe_t pipe, xpc_object_t message, xpc_object_t *reply);
void xpc_dictionary_set_mach_send(xpc_object_t dictionary, const char *key, mach_port_t port);
int reboot3(uint64_t howto, ...);

bool FWSConnect(void);
bool FWSClaimRole(int32_t role);
void FWSSetSession(uid_t uid, bool open);
void FWSUnlock(void);
void FWSSetKeyLayout(const char *identifier);
void FWSSetServerGoneHandler(void (*callback)(void));
bool FWSSetEventHandler(void (*callback)(const FWSEvent *, void *), void *info);

static os_log_t
logs(void)
{
    static os_log_t l;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ l = os_log_create("org.finch.loginwindow", "login"); });
    return l;
}

#pragma mark - Accounts

static size_t
people(struct login_person *out, size_t room)
{
    size_t n = 0;
    struct passwd *pw;
    setpwent();
    while (n < room && (pw = getpwent())) {
        if (!first_account_is_person(pw))
            continue;
        struct login_person *p = &out[n++];
        p->uid = pw->pw_uid;
        strlcpy(p->name, pw->pw_name, sizeof p->name);
        strlcpy(p->full, pw->pw_gecos ?: "", sizeof p->full);
        p->full[strcspn(p->full, ",")] = '\0'; /* (the rest of a GECOS field is office and telephone) */
    }
    endpwent();
    return n;
}

static void
computer(char *out, size_t size)
{
    NSString *name = CFBridgingRelease(SCDynamicStoreCopyComputerName(NULL, NULL));
    strlcpy(out, name.length ? name.UTF8String : "Finch", size);
}

static bool
create(const char *full, const char *account, const char *password, const char *computer_name, char *error, size_t size)
{
    bool named = false;
    enum first_account_result r = first_account_create(full, account, password, computer_name, &named, error, size);
    bool made = r == FIRST_ACCOUNT_MADE || r == FIRST_ACCOUNT_MADE_ORDINARY;
    if (made && !named)
        os_log_error(logs(), "the computer's name couldn't be set");
    if (r == FIRST_ACCOUNT_EXISTS || r == FIRST_ACCOUNT_MADE)
        error[0] = '\0';
    return made;
}

/* The appearance is in a file that the user may write, or make a link or a pipe of, so a process
   that is them reads it, for no longer than two seconds. */
int
login_look(uid_t uid)
{
    struct passwd *pw = getpwuid(uid);
    if (!pw || !uid)
        return 1;
    NSString *file = [@(pw->pw_dir) stringByAppendingPathComponent:@"Library/Preferences/.GlobalPreferences.plist"];
    gid_t gid = pw->pw_gid;
    if (setgroups(1, &gid) != 0 || setgid(gid) != 0 || setuid(uid) != 0 || setuid(0) == 0)
        return 1;
    id style = [NSDictionary dictionaryWithContentsOfFile:file][@"AppleInterfaceStyle"];
    putchar([style isEqual:@"Dark"] ? 'N' : 'D');
    return 0;
}

static int
run_self(char *mode, uid_t uid, int out, pid_t *pid)
{
    char number[16];
    snprintf(number, sizeof number, "%u", uid);
    char *args[] = {"loginwindow", mode, number, NULL}, *environment[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL};
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t files;
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0);
    if (out >= 0)
        posix_spawn_file_actions_adddup2(&files, out, 1);
    else
        posix_spawn_file_actions_addopen(&files, 1, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addinherit_np(&files, 2);
    int error = posix_spawn(pid, SELF, &files, &attributes, args, environment);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attributes);
    return error;
}

/* The computer's keyboard layout, where macOS has it: everyone's preferences fall back to it. */
#define KEYBOARD CFSTR("com.apple.HIToolbox")
#define LAYOUT CFSTR("AppleCurrentKeyboardLayoutInputSourceID")

static void
keep_layout(const char *identifier)
{
    CFStringRef s = CFStringCreateWithCString(NULL, identifier, kCFStringEncodingUTF8);
    CFPreferencesSetValue(LAYOUT, s, KEYBOARD, kCFPreferencesAnyUser, kCFPreferencesCurrentHost);
    if (!CFPreferencesSynchronize(KEYBOARD, kCFPreferencesAnyUser, kCFPreferencesCurrentHost))
        os_log_error(logs(), "the keyboard layout couldn't be kept");
    CFRelease(s);
}

/* The login window types with the computer's, whatever the session before it had. */
void
login_use_layout(void)
{
    char identifier[64] = "";
    CFPropertyListRef v = CFPreferencesCopyValue(LAYOUT, KEYBOARD, kCFPreferencesAnyUser, kCFPreferencesCurrentHost);
    if (!v || CFGetTypeID(v) != CFStringGetTypeID() || !CFStringGetCString(v, identifier, sizeof identifier, kCFStringEncodingUTF8))
        strlcpy(identifier, "com.apple.keylayout.US", sizeof identifier);
    if (v)
        CFRelease(v);
    FWSSetKeyLayout(identifier);
}

static int
look(const char *name)
{
    struct passwd *pw = getpwnam(name);
    int ends[2];
    pid_t pid;
    char answer = 0;
    if (!pw || !pw->pw_uid || pipe(ends) != 0)
        return -1;
    int error = run_self("--look", pw->pw_uid, ends[1], &pid);
    close(ends[1]);
    if (!error) {
        struct pollfd p = {ends[0], POLLIN, 0};
        if (poll(&p, 1, 2000) > 0 && read(ends[0], &answer, 1) != 1)
            answer = 0;
        kill(pid, SIGKILL);
        waitpid(pid, NULL, 0);
    }
    close(ends[0]);
    return answer == 'N' ? 1 : answer == 'D' ? 0 : -1;
}

#pragma mark - The password

static const char *answering; /* during a check: the password field's own bytes */
static pam_handle_t *pam;

static int
converse(int count, const struct pam_message **messages, struct pam_response **out, void *info)
{
    if (count <= 0 || count > PAM_MAX_NUM_MSG)
        return PAM_CONV_ERR;
    struct pam_response *r = calloc((size_t)count, sizeof *r);
    if (!r)
        return PAM_BUF_ERR;
    for (int i = 0; i < count; i++) {
        int style = messages[i]->msg_style;
        if (style == PAM_TEXT_INFO || style == PAM_ERROR_MSG)
            continue;
        if (style == PAM_PROMPT_ECHO_OFF && answering && (r[i].resp = strdup(answering)))
            continue; /* (PAM clears and frees it) */
        for (int j = 0; j < i; j++)
            if (r[j].resp) {
                memset_s(r[j].resp, strlen(r[j].resp), 0, strlen(r[j].resp));
                free(r[j].resp);
            }
        free(r);
        return PAM_CONV_ERR;
    }
    *out = r;
    return PAM_SUCCESS;
}

static void
finish(int status)
{
    pam_end(pam, status);
    pam = NULL;
}

static int
start(const char *service, const char *name)
{
    static struct pam_conv conv = {converse, NULL};
    if (pam)
        finish(PAM_SUCCESS);
    int status = pam_start(service, name, &conv, &pam);
    if (status == PAM_SUCCESS)
        status = pam_set_item(pam, PAM_TTY, "console");
    return status;
}

static uid_t
uid_of(const char *name)
{
    struct passwd *pw = getpwnam(name);
    return pw && first_account_is_person(pw) ? pw->pw_uid : 0;
}

/* Of any account that can log in, listed or not; root's work is done from an administrator's. */
static uid_t
any_uid_of(const char *name)
{
    struct passwd *pw = getpwnam(name);
    const char *shell = pw && pw->pw_shell ? pw->pw_shell : "";
    return pw && strcmp(shell, "/usr/bin/false") && strcmp(shell, "/sbin/nologin") && strcmp(shell, "/usr/sbin/nologin") ? pw->pw_uid : 0;
}

static enum login_answer
check_with(const char *service, const char *name, const char *password)
{
    static unsigned refusals;
    uid_t uid = any_uid_of(name);
    int status = uid ? start(service, name) : PAM_USER_UNKNOWN;
    enum login_answer answer = LOGIN_YES;
    if (status == PAM_SUCCESS) {
        answering = password;
        status = pam_authenticate(pam, PAM_DISALLOW_NULL_AUTHTOK);
        answering = NULL;
        if (status != PAM_SUCCESS)
            answer = status == PAM_AUTH_ERR || status == PAM_USER_UNKNOWN || status == PAM_MAXTRIES ? LOGIN_WRONG : LOGIN_FAILED;
        else if (!strcmp(service, "loginwindow") && (status = pam_acct_mgmt(pam, 0)) != PAM_SUCCESS)
            answer = LOGIN_CLOSED;
    } else {
        answer = uid ? LOGIN_FAILED : LOGIN_WRONG; /* (that there's no such account isn't said) */
    }
    if (answer == LOGIN_YES) {
        refusals = 0;
        return answer;
    }
    os_log(logs(), "login refused for uid %u: %{public}s", uid, pam ? pam_strerror(pam, status) : uid ? "PAM didn't start" : "no such account");
    if (pam)
        finish(status);
    /* guessing gets slower: nothing for the first three, then a second more each time, to ten */
    if (answer == LOGIN_WRONG && ++refusals > 3)
        sleep(MIN(refusals - 3, 10));
    return answer;
}

/* Is it the password, and may the account log in? On yes PAM's handle is kept for begin(). */
static enum login_answer check(const char *name, const char *password) { return check_with("loginwindow", name, password); }

/* The session's user has logged in already: an account closed since still gets back to its work. */
static enum login_answer check_lock(const char *name, const char *password) { return check_with("screensaver", name, password); }

#pragma mark - Beginning

/* This login window is done: the next one says so if a login failed. */
static void
leave(bool failed)
{
    if (failed)
        close(open(FAILED, O_WRONLY | O_CREAT | O_NOFOLLOW, 0600));
    _exit(1); /* launchd starts another, which cleans up what there is */
}

bool login_failed_before(void) { return unlink(FAILED) == 0; }

/* An audit session for the user, at the screen: what's in it is what ends with the login. */
static bool
new_audit_session(uid_t uid)
{
    auditinfo_addr_t info = {.ai_auid = uid, .ai_asid = AU_ASSIGN_ASID};
    info.ai_termid.at_type = AU_IPv4;
    info.ai_flags = AU_SESSION_FLAG_HAS_GRAPHIC_ACCESS | AU_SESSION_FLAG_HAS_CONSOLE_ACCESS |
                    AU_SESSION_FLAG_HAS_AUTHENTICATED;
    return setaudit_addr(&info, sizeof info) == 0;
}

static void
begin(const char *name)
{
    uid_t uid = any_uid_of(name);
    char number[16];
    snprintf(number, sizeof number, "%u", uid);
    int status = PAM_SYSTEM_ERR;
    if (!uid || !pam || !new_audit_session(uid) || (status = pam_setcred(pam, PAM_ESTABLISH_CRED)) != PAM_SUCCESS ||
        (status = pam_open_session(pam, 0)) != PAM_SUCCESS) {
        os_log_error(logs(), "can't begin a session for uid %u: %{public}s", uid, pam ? pam_strerror(pam, status) : strerror(errno));
        leave(true);
    }
    finish(PAM_SUCCESS);
    os_log(logs(), "uid %u logged in", uid);
    char *argv[] = {"loginwindow", "--session", number, NULL};
    execv(SELF, argv);
    os_log_error(logs(), "can't start %{public}s: %{public}s", SELF, strerror(errno));
    leave(true);
}

/* This start of the system, for the automatic login to happen once in it. */
static bool
this_start(char *out, size_t size)
{
    return sysctlbyname("kern.bootsessionuuid", out, &size, NULL, 0) == 0;
}

bool
login_automatic_user(char *out, size_t size)
{
    struct stat st;
    char now[64] = "", then[64] = "";
    /* the setting is root's alone to make */
    if (lstat(SETTINGS, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != 0 || (st.st_mode & (S_IWGRP | S_IWOTH)))
        return false;
    id name = [NSDictionary dictionaryWithContentsOfFile:@SETTINGS][@"autoLoginUser"];
    if (![name isKindOfClass:[NSString class]] || ![name length] || !uid_of([name UTF8String]) || !this_start(now, sizeof now))
        return false;
    int fd = open(AUTOMATIC, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0)
        return false;
    ssize_t n = read(fd, then, sizeof then - 1);
    bool first = n < 0 || strcmp(then, now) != 0;
    if (first && (ftruncate(fd, 0) != 0 || pwrite(fd, now, strlen(now), 0) != (ssize_t)strlen(now)))
        first = false;
    close(fd);
    return first && strlcpy(out, [name UTF8String], size) < size;
}

void
login_begin_automatic(const char *name)
{
    if (start("loginwindow", name) == PAM_SUCCESS && pam_acct_mgmt(pam, 0) == PAM_SUCCESS)
        begin(name);
    os_log_error(logs(), "no automatic login for uid %u", uid_of(name));
    if (pam)
        finish(PAM_SUCCESS);
}

#pragma mark - The session

static int
ask_init(const char *op, uid_t uid, mach_port_t audit)
{
    xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0), reply = NULL;
    xpc_dictionary_set_string(m, "op", op);
    xpc_dictionary_set_uint64(m, "uid", uid);
    if (MACH_PORT_VALID(audit))
        xpc_dictionary_set_mach_send(m, "audit-session", audit);
    xpc_pipe_t pipe = xpc_pipe_create_from_port(bootstrap_port, 0);
    int error = pipe ? xpc_pipe_routine(pipe, m, &reply) : EIO;
    return error ?: (int)xpc_dictionary_get_int64(reply, "error");
}

/* Processes of an audit session, but this one; `signal` goes to each. How many there are. */
static int
session_processes(au_asid_t asid, int signal)
{
    int count = 0, size = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0) + 256 * (int)sizeof(pid_t);
    pid_t *all = calloc(1, (size_t)size);
    int n = proc_listpids(PROC_ALL_PIDS, 0, all, size) / (int)sizeof(pid_t);
    for (int i = 0; i < n; i++) {
        auditpinfo_addr_t info = {.ap_pid = all[i]};
        if (all[i] <= 1 || all[i] == getpid() || auditon(A_GETPINFO_ADDR, &info, sizeof info) != 0 || info.ap_asid != asid)
            continue;
        count++;
        if (signal)
            kill(all[i], signal);
    }
    free(all);
    return count;
}

static void
end_processes(au_asid_t asid)
{
    if (asid == AU_DEFAUDITSID || asid == AU_ASSIGN_ASID)
        return;
    session_processes(asid, SIGTERM);
    for (int i = 0; i < 50 && session_processes(asid, 0); i++)
        usleep(100000);
    /* (one that's starting another may be a step ahead) */
    for (int i = 0; i < 10 && session_processes(asid, SIGKILL); i++)
        usleep(100000);
}

/* Who is logged in, for `who` and `last`. */
static void
record_login(const char *name, bool in)
{
    struct utmpx u = {.ut_type = in ? USER_PROCESS : DEAD_PROCESS, .ut_pid = getpid(), .ut_id = {'g', 'u', 'i', 0}};
    strlcpy(u.ut_line, "console", sizeof u.ut_line);
    if (in)
        strlcpy(u.ut_user, name, sizeof u.ut_user);
    gettimeofday(&u.ut_tv, NULL);
    pututxline(&u);
}

/* The user's agents, then what else the login had started; and nobody is at the console. */
static void
end_session(au_asid_t asid)
{
    ask_init("session-end", 0, MACH_PORT_NULL);
    end_processes(asid);
    console_user_set(NULL);
    record_login("", false);
    unlink(RECORD);
}

void
login_clean_up(void)
{
    unsigned uid;
    int asid;
    char start_then[64] = "", start_now[64] = "";
    FILE *f = fopen(RECORD, "r");
    if (!f)
        return;
    bool ours = fscanf(f, "%u %d %63s", &uid, &asid, start_then) == 3 && this_start(start_now, sizeof start_now) &&
                !strcmp(start_then, start_now);
    fclose(f);
    if (ours) {
        os_log(logs(), "ending the session that uid %u's login window left", uid);
        end_session(asid);
    } else {
        unlink(RECORD); /* (of an earlier start: its numbers mean nothing now) */
    }
}

static au_asid_t session_asid;
static uid_t session_uid;

static void
session_over(int request)
{
    os_log(logs(), "uid %u's session ends (%d)", session_uid, request);
    FWSSetServerGoneHandler(NULL);
    end_session(session_asid);
    FWSSetSession(session_uid, false);
    if (request == FWS_SESSION_RESTART || request == FWS_SESSION_SHUT_DOWN) {
        int error = reboot3(request == FWS_SESSION_RESTART ? RB_AUTOBOOT : RB_HALT);
        if (!error)
            for (;;)
                pause(); /* finch-init takes it from here, this process too */
        os_log_error(logs(), "can't restart or shut down: %{public}s", strerror(error));
    }
    leave(request < 0);
}

/* The server has covered the screen already. This process asks for the password in another, which
   it starts again for as long as that ends any other way than with the password. */
static void
ask_to_unlock(void)
{
    static dispatch_source_t ends;
    pid_t pid;
    int error = run_self("--lock", session_uid, -1, &pid);
    if (error) {
        os_log_error(logs(), "can't start the lock: %{public}s", strerror(error));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ ask_to_unlock(); });
        return;
    }
    ends = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(ends, ^{
        int status = 0;
        if (waitpid(pid, &status, 0) != pid)
            status = 0;
        dispatch_source_cancel(ends);
        if (WIFEXITED(status) && WEXITSTATUS(status) == LOCK_OPENED) {
            os_log(logs(), "uid %u unlocked the screen", session_uid);
            FWSUnlock();
            return;
        }
        os_log_error(logs(), "the lock ended without the password; starting it again");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ ask_to_unlock(); });
    });
    dispatch_resume(ends);
}

static void
server_event(const FWSEvent *e, void *info)
{
    if (e->type == FWS_EVENT_SESSION_REQUEST && e->button == FWS_SESSION_LOCK)
        ask_to_unlock(); /* (the server asks once for each time it locks) */
    if (e->type == FWS_EVENT_SESSION_REQUEST && e->button >= FWS_SESSION_LOG_OUT && e->button <= FWS_SESSION_SHUT_DOWN)
        session_over((int)e->button);
}

static void
server_gone(void)
{
    session_over(0); /* the screen went, and its apps with it */
}

int
login_session(uid_t uid)
{
    struct passwd *pw = getpwuid(uid);
    auditinfo_addr_t info;
    char now[64] = "";
    if (!pw || getaudit_addr(&info, sizeof info) != 0 || info.ai_auid != uid) {
        os_log_error(logs(), "--session is for loginwindow itself");
        return 1;
    }
    session_uid = uid, session_asid = info.ai_asid;
    this_start(now, sizeof now);
    int fd = open(RECORD, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd >= 0) {
        dprintf(fd, "%u %d %s\n", uid, info.ai_asid, now);
        close(fd);
    }
    /* the screen is the user's before their agents look for it */
    bool screen = FWSConnect() && FWSClaimRole(FWS_ROLE_LOGIN_WINDOW);
    int error = EIO;
    if (screen) {
        FWSSetServerGoneHandler(server_gone);
        FWSSetEventHandler(server_event, NULL);
        FWSSetSession(uid, true);
        console_user_set(pw);
        record_login(pw->pw_name, true);
        mach_port_t audit = audit_session_self();
        error = ask_init("session-start", uid, audit);
    }
    if (error) {
        os_log_error(logs(), "no session for uid %u: %{public}s", uid, screen ? strerror(error) : "the window server isn't there");
        session_over(-1);
    }
    CFRunLoopRun();
    return 0;
}

#pragma mark -

static int
power(bool restart)
{
    return reboot3(restart ? RB_AUTOBOOT : RB_HALT);
}

const struct login_system login_real_system = {
    .people = people, .computer = computer, .check = check, .begin = begin, .create = create,
    .account_name_valid = first_account_name_valid, .suggest_name = first_account_suggest_name, .power = power, .look = look, .keep_layout = keep_layout,
};

#pragma mark - The lock

static struct login_person locked_person;

static size_t
only_person(struct login_person *out, size_t room)
{
    *out = locked_person;
    return 1;
}

static void opened(const char *name) { _exit(LOCK_OPENED); }

static void
no_screen(void)
{
    _exit(1);
}

int
login_lock(uid_t uid)
{
    struct passwd *pw = getpwuid(uid);
    auditinfo_addr_t info;
    if (!pw || getaudit_addr(&info, sizeof info) != 0 || info.ai_auid != uid) {
        os_log_error(logs(), "--lock is for loginwindow itself");
        return 1;
    }
    locked_person.uid = uid;
    strlcpy(locked_person.name, pw->pw_name, sizeof locked_person.name);
    strlcpy(locked_person.full, pw->pw_gecos ?: "", sizeof locked_person.full);
    locked_person.full[strcspn(locked_person.full, ",")] = '\0';
    if (!FWSConnect() || !FWSClaimRole(FWS_ROLE_LOCK))
        return 1;
    FWSSetServerGoneHandler(no_screen);
    static const struct login_system system = {.people = only_person, .computer = computer, .check = check_lock, .begin = opened,
                                               .look = look, .unlocking = true};
    login_window_run(&system, NULL);
    return 1;
}
