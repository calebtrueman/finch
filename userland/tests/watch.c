/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-watch: run a program in the VM and see where it crashes or hangs.
 *
 *   finch-watch SECONDS PROGRAM [ARGUMENTS]
 *
 * A crash is reported with a backtrace (crashwatch.c). A program still running after
 * SECONDS has its threads' backtraces printed, three times a second apart, and is killed.
 * Read the console's log with tools/vm/symbolize-crash.py.
 */
#include "crashwatch.h"
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

int
main(int argc, char **argv)
{
    if (argc < 3) {
        fprintf(stderr, "usage: finch-watch SECONDS PROGRAM [ARGUMENTS]\n");
        return 64;
    }
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    crashwatch_spawnattr(&attr);
    pid_t pid;
    int error = posix_spawn(&pid, argv[2], NULL, &attr, argv + 2, environ);
    if (error) {
        fprintf(stderr, "finch-watch: %s: %s\n", argv[2], strerror(error));
        return 71;
    }
    crashwatch_child(pid);
    int status = 0;
    for (long tenths = atol(argv[1]) * 10; tenths > 0; tenths--) {
        if (waitpid(pid, &status, WNOHANG) == pid) {
            if (WIFSIGNALED(status)) printf("finch-watch: signal %d\n", WTERMSIG(status));
            else printf("finch-watch: exit %d\n", WEXITSTATUS(status));
            return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
        }
        usleep(100000);
    }
    printf("finch-watch: still running after %s s\n", argv[1]);
    for (int i = 0; i < 3; i++) {
        crashwatch_sample(pid);
        sleep(1);
    }
    kill(pid, SIGKILL);
    waitpid(pid, &status, 0);
    return 137;
}
