/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch's fseventsd for a test on macOS: over one temporary folder, fed by finch-fsevents-feed, under a name of its own.
 * Call it before anything uses FSEvents. In the VM the system's own does it all, and tests don't call this.
 */
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
static pid_t fsevents_host_pids[2];
static char fsevents_host_folder[1024];

static pid_t
fsevents_host_spawn(char *const argv[], int out)
{
    char *clean[256];
    int n = 0;
    for (char **e = environ; *e && n < 255; e++)
        if (strncmp(*e, "DYLD_", 5)) /* (the feed's FSEvents are macOS's) */
            clean[n++] = *e;
    clean[n] = NULL;
    posix_spawn_file_actions_t a;
    posix_spawn_file_actions_init(&a);
    if (out >= 0)
        posix_spawn_file_actions_adddup2(&a, out, 1);
    pid_t pid = 0;
    int e = posix_spawn(&pid, argv[0], &a, NULL, argv, clean);
    posix_spawn_file_actions_destroy(&a);
    return e ? 0 : pid;
}

static void
fsevents_host_end(void)
{
    for (int i = 0; i < 2; i++)
        if (fsevents_host_pids[i] > 0) {
            kill(fsevents_host_pids[i], SIGKILL);
            waitpid(fsevents_host_pids[i], NULL, 0);
            fsevents_host_pids[i] = 0;
        }
    if (*fsevents_host_folder) {
        char *rm[] = {"/bin/rm", "-rf", fsevents_host_folder, NULL};
        pid_t pid = fsevents_host_spawn(rm, -1);
        waitpid(pid, NULL, 0);
        *fsevents_host_folder = 0;
    }
}

static int
fsevents_host_daemon(const char *daemon, const char *state, const char *pipe, const char *name)
{
    setenv("FINCH_FSEVENTSD", name, 1);
    char *d[] = {(char *)daemon, "--service", (char *)name, "--source", (char *)pipe, "--state", (char *)state, NULL};
    fsevents_host_pids[0] = fsevents_host_spawn(d, -1);
    for (int i = 0; i < 200; i++) {
        mach_port_t port = MACH_PORT_NULL;
        if (bootstrap_look_up(bootstrap_port, name, &port) == KERN_SUCCESS) {
            mach_port_deallocate(mach_task_self(), port);
            return 1;
        }
        usleep(20000);
    }
    return 0;
}

static int fsevents_host(const char *daemon, const char *feed, const char *watched);

/* The same with the programs beside the test's; where they aren't, as in the VM, the system has its own. */
static int __attribute__((unused))
fsevents_host_beside(const char *watched)
{
    char exe[4096], real[4096], daemon[4200], feed[4200];
    uint32_t size = sizeof exe;
    if (_NSGetExecutablePath(exe, &size) || !realpath(exe, real))
        return 0;
    *strrchr(real, '/') = 0;
    snprintf(daemon, sizeof daemon, "%s/finch-fseventsd-unentitled", real);
    snprintf(feed, sizeof feed, "%s/finch-fsevents-feed", real);
    return access(daemon, X_OK) || fsevents_host(daemon, feed, watched);
}

static int
fsevents_host(const char *daemon, const char *feed, const char *watched)
{
    char pipe_path[1100], state[1100], name[64], line[16] = "";
    const char *tmp = getenv("TMPDIR") ?: "/tmp";
    snprintf(fsevents_host_folder, sizeof fsevents_host_folder, "%s/finch-fseventsd-XXXXXX", tmp);
    if (!mkdtemp(fsevents_host_folder))
        return 0;
    snprintf(pipe_path, sizeof pipe_path, "%s/pipe", fsevents_host_folder);
    snprintf(state, sizeof state, "%s/state", fsevents_host_folder);
    snprintf(name, sizeof name, "org.finch.fseventsd.%d", getpid());
    atexit(fsevents_host_end);
    if (mkfifo(pipe_path, 0600) || !fsevents_host_daemon(daemon, state, pipe_path, name))
        return 0;
    int said[2];
    pipe(said);
    fcntl(said[0], F_SETFD, FD_CLOEXEC);
    fcntl(said[1], F_SETFD, FD_CLOEXEC);
    char *f[] = {(char *)feed, (char *)watched, pipe_path, NULL};
    fsevents_host_pids[1] = fsevents_host_spawn(f, said[1]);
    close(said[1]);
    ssize_t n = read(said[0], line, sizeof line - 1);
    close(said[0]);
    usleep(300000);
    return n > 0;
}
