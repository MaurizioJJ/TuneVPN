#include <errno.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>

// Runs a command in a new session, detached from the caller's terminal and
// process group.
//
// setsid() refuses a process-group leader. That happens when bash execs its
// last command in place, as `bash -c` does in the helper, where bash leads
// its own group. Then fork once: the child starts the session and runs the
// command, and the parent waits and passes its exit status back. A child
// that is not a leader (the nohup path in up.sh) execs directly, so the PID
// up.sh recorded stays the PID of wireguard-go.
static int run_in_new_session(char **command) {
    if (setsid() == -1) {
        perror("tunevpn-detach: setsid");
        return 126;
    }
    execvp(command[0], command);
    perror("tunevpn-detach: execvp");
    return errno == ENOENT ? 127 : 126;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fputs("tunevpn-detach: missing command\n", stderr);
        return 64;
    }

    if (getpgrp() != getpid()) {
        return run_in_new_session(&argv[1]);
    }

    pid_t child = fork();
    if (child == -1) {
        perror("tunevpn-detach: fork");
        return 126;
    }
    if (child == 0) {
        _exit(run_in_new_session(&argv[1]));
    }

    int status;
    while (waitpid(child, &status, 0) == -1) {
        if (errno != EINTR) {
            perror("tunevpn-detach: waitpid");
            return 126;
        }
    }
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 126;
}
