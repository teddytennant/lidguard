#include "lid.h"
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <dlfcn.h>
#include <errno.h>
#include <spawn.h>
#include <sys/wait.h>

static int setGuard(int on) {
    char *args[] = {"/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0", NULL};
    char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", NULL};
    pid_t pid;
    int status;
    if (posix_spawn(&pid, args[0], NULL, NULL, args, env))
        return -1;
    while (waitpid(pid, &status, 0) < 0)
        if (errno != EINTR)
            return -1;
    return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

static bool mismatch(int a, int closed) { return a >= 20 && a <= 160 && closed == 1; }

static IOPMAssertionID hold, activity;
static void releaseDisplay(void) {
    if (hold)
        IOPMAssertionRelease(hold);
    if (activity)
        IOPMAssertionRelease(activity);
    hold = activity = kIOPMNullAssertionID;
}

static void display(bool wake) {
    static void *h, *fb;
    static int (*getMain)(void **);
    static int (*setState)(void *, int);
    if (!h) {
        h = dlopen(
            "/System/Library/PrivateFrameworks/IOMobileFramebuffer.framework/IOMobileFramebuffer",
            RTLD_NOW);
        if (!h)
            return;
        getMain = dlsym(h, "IOMobileFramebufferGetMainDisplay");
        setState = dlsym(h, "IOMobileFramebufferSetClamshellState");
    }
    if (!getMain || !setState)
        return;
    if (!fb && (getMain(&fb) || !fb))
        return;
    int rc = setState(fb, 1);
    if (!hold)
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep,
                                    kIOPMAssertionLevelOn, CFSTR("LidGuard open panel"), &hold);
    if (wake) {
        IOReturn r = IOPMAssertionDeclareUserActivity(CFSTR("LidGuard lid opened"),
                                                      kIOPMUserActiveLocal, &activity);
        os_log(OS_LOG_DEFAULT, "LidGuard: panel open result=%d wake=%d", rc, r);
    }
}

static void test(void) {
    struct policy p = {-1, 0, 0};
    int angles[] = {20, 12, 5, 10, 5, 4, 10, 19, 20, -1, -1, -1, -1, -1, 100};
    int states[] = {1, 1, 1, 1, 1, 0, 0, 0, 1, 1, 1, 1, 1, 0, 1};
    for (unsigned i = 0; i < sizeof angles / sizeof *angles; i++)
        assert(update(&p, angles[i]) == states[i]);
    assert(mismatch(20, 1) && mismatch(100, 1) && mismatch(160, 1));
    assert(!mismatch(-1, 1) && !mismatch(19, 1) && !mismatch(161, 1));
    assert(!mismatch(100, 0) && !mismatch(100, -1));
    puts("15 sleep and 8 panel checks passed");
}

int main(int argc, char **argv) {
    if (argc != 2)
        return 2;
    if (!strcmp(argv[1], "test")) {
        test();
        return 0;
    }
    if (!strcmp(argv[1], "check")) {
        bool needed = mismatch(angle(), flag(CFSTR("AppleClamshellState")));
        disconnect();
        return !needed;
    }
    if (!strcmp(argv[1], "status")) {
        int a = angle(), guard = flag(CFSTR("SleepDisabled"));
        printf("angle=%d clamshellClosed=%d sleepDisabled=%d\n", a,
               flag(CFSTR("AppleClamshellState")), guard);
        disconnect();
        return a < 20 || guard != 1;
    }
    bool power = !strcmp(argv[1], "power");
    if (power ? geteuid() != 0 : (geteuid() == 0 || strcmp(argv[1], "display")))
        return 2;
    signal(SIGTERM, quit);
    signal(SIGINT, quit);
    struct policy p = {-1, 0, 0};
    int window = 0, cooldown = 0;
    while (!stop) {
        int a = angle(), was = p.open, open = update(&p, a);
        if (was != open)
            os_log(OS_LOG_DEFAULT, "LidGuard: power=%d angle=%d open=%d", power, a, open);
        if (power) {
            if (cooldown > 0)
                --cooldown;
            if (open >= 0 && (was != open || !cooldown) && flag(CFSTR("SleepDisabled")) != open) {
                int rc = setGuard(open);
                os_log(OS_LOG_DEFAULT, "LidGuard: disablesleep=%d result=%d", open, rc);
                cooldown = 10;
            }
        } else if (!mismatch(a, flag(CFSTR("AppleClamshellState")))) {
            releaseDisplay();
            window = 0;
        } else if (window == 0 || window == 2) {
            display(window == 0);
            window = 1;
        } else {
            window = 2;
        }
        if (!stop)
            sleep(1);
    }
    releaseDisplay();
    disconnect();
    if (power && flag(CFSTR("SleepDisabled")) == 1)
        return setGuard(0);
    return 0;
}
