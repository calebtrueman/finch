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
#include <libproc.h>
#include <mach/mach.h>
#include <os/log.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <signal.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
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
    if (r == FIRST_ACCOUNT_MADE && !named)
        os_log_error(logs(), "the computer's name couldn't be set");
    if (r == FIRST_ACCOUNT_EXISTS)
        error[0] = '\0';
    return r == FIRST_ACCOUNT_MADE;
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
start(const char *name)
{
    static struct pam_conv conv = {converse, NULL};
    if (pam)
        finish(PAM_SUCCESS);
    int status = pam_start("loginwindow", name, &conv, &pam);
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

/* Is it the password, and may the account log in? On yes PAM's handle is kept for begin(). */
static enum login_answer
check(const char *name, const char *password)
{
    static unsigned refusals;
    uid_t uid = uid_of(name);
    int status = uid ? start(name) : PAM_USER_UNKNOWN;
    enum login_answer answer = LOGIN_YES;
    if (status == PAM_SUCCESS) {
        answering = password;
        status = pam_authenticate(pam, PAM_DISALLOW_NULL_AUTHTOK);
        answering = NULL;
        if (status != PAM_SUCCESS)
            answer = status == PAM_AUTH_ERR || status == PAM_USER_UNKNOWN || status == PAM_MAXTRIES ? LOGIN_WRONG : LOGIN_FAILED;
        else if ((status = pam_acct_mgmt(pam, 0)) != PAM_SUCCESS)
            answer = LOGIN_CLOSED;
    } else {
        answer = LOGIN_FAILED;
    }
    if (answer == LOGIN_YES) {
        refusals = 0;
        return answer;
    }
    os_log(logs(), "login refused for uid %u: %{public}s", uid, pam ? pam_strerror(pam, status) : "PAM didn't start");
    if (pam)
        finish(status);
    /* guessing gets slower: nothing for the first three, then a second more each time, to ten */
    if (answer == LOGIN_WRONG && ++refusals > 3)
        sleep(MIN(refusals - 3, 10));
    return answer;
}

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
    uid_t uid = uid_of(name);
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
    if (start(name) == PAM_SUCCESS && pam_acct_mgmt(pam, 0) == PAM_SUCCESS)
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

static void
server_event(const FWSEvent *e, void *info)
{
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
    .account_name_valid = first_account_name_valid, .suggest_name = first_account_suggest_name, .power = power,
};
