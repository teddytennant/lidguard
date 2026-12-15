#import <Foundation/Foundation.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <dlfcn.h>
#include "lid.h"

@protocol HidClient
- (id)initWithType:(NSInteger)type;
- (void)setMatching:(NSDictionary *)match;
- (NSArray *)services;
- (BOOL)setProperty:(id)value forKey:(NSString *)key;
@end

// The controller can report open while macOS still marks the surface covered.
static BOOL uncover(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!dlopen("/System/Library/PrivateFrameworks/HID.framework/HID", RTLD_NOW))
            dlopen("/System/Library/Frameworks/HID.framework/HID", RTLD_NOW);
    });
    Class cls = NSClassFromString(@"HIDEventSystemClient");
    id<HidClient> client = [(id<HidClient>)[cls alloc] initWithType:2];
    [client setMatching:@{@"Transport": @"SPI", @"PrimaryUsagePage": @13, @"PrimaryUsage": @12}];
    NSArray *devices = client.services;
    if (devices.count != 1 || angle() < 20)
        return NO;
    id<HidClient> pad = devices.firstObject;
    return [pad setProperty:@{@"DigitizerSurfaceCovered": @NO, @"ScreenOn": @YES}
                     forKey:@"HostStateNotification"];
}

static BOOL onAC(void) {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info)
        return NO;
    CFStringRef source = IOPSGetProvidingPowerSourceType(info);
    BOOL ac = source && CFEqual(source, CFSTR(kIOPSACPowerValue));
    CFRelease(info);
    return ac;
}

static CFStringRef const owner = CFSTR("local.lidguard.cycle");
static CFStringRef const wake = CFSTR(kIOPMAutoWake);

static BOOL scheduled(NSDate *date) {
    NSArray *events = CFBridgingRelease(IOPMCopyScheduledPowerEvents());
    for (NSDictionary *event in events) {
        if ([event[@kIOPMPowerEventAppNameKey] isEqual:(__bridge NSString *)owner] &&
            [event[@kIOPMPowerEventTypeKey] isEqual:(__bridge NSString *)wake] &&
            [date isEqual:event[@kIOPMPowerEventTimeKey]])
            return YES;
    }
    return NO;
}

static void cancel(NSDate *date) {
    if (date.timeIntervalSinceNow > 0 && scheduled(date))
        IOPMCancelScheduledPowerEvent((__bridge CFDateRef)date, owner, wake);
}

static NSDate *backup(void) {
    NSDate *date = [NSDate dateWithTimeIntervalSinceReferenceDate:ceil(CFAbsoluteTimeGetCurrent()) + 60];
    if (IOPMSchedulePowerEvent((__bridge CFDateRef)date, owner, wake) != kIOReturnSuccess)
        return nil;
    if (scheduled(date))
        return date;
    IOPMCancelScheduledPowerEvent((__bridge CFDateRef)date, owner, wake);
    return nil;
}

static BOOL safeToSleep(int a, int guard, BOOL ac, double remaining) {
    return a >= 0 && a <= 5 && guard == 0 && ac && remaining > 50;
}

static NSDate *sleepOnce(void) {
    if (!onAC() || flag(CFSTR("SleepDisabled")) != 0)
        return nil;
    NSDate *alarm = backup();
    if (!alarm)
        return nil;
    io_connect_t pm = IOPMFindPowerManagement(kIOMainPortDefault);
    IOReturn rc = kIOReturnAborted;
    if (pm) {
        if (!stop && safeToSleep(angle(), flag(CFSTR("SleepDisabled")), onAC(), alarm.timeIntervalSinceNow))
            rc = IOPMSleepSystem(pm);
        IOServiceClose(pm);
    }
    os_log(OS_LOG_DEFAULT, "LidGuard: sleep request result=%x", rc);
    if (rc == kIOReturnSuccess)
        return alarm;
    cancel(alarm);
    return nil;
}

// Never sleep on startup, a failed reading, or a dark wake with the lid still shut.
struct cycle {
    int armed, low;
};
static BOOL closing(struct cycle *c, int a, int guard) {
    if (a < 0) {
        *c = (struct cycle){0};
    } else if (a > 5) {
        c->low = 0;
        if (a >= 20 && guard == 1)
            c->armed = 1;
    } else if (c->armed && ++c->low >= 5) {
        c->armed = 0;
        return guard == 0;
    }
    return NO;
}

static void tests(void) {
    struct cycle c = {0};
    for (int i = 0; i < 8; i++)
        assert(!closing(&c, 0, 0));
    assert(!closing(&c, 90, 1));
    assert(!closing(&c, 0, 1));
    assert(!closing(&c, -1, 0));
    for (int i = 0; i < 6; i++)
        assert(!closing(&c, 0, 0));
    for (int guard = 0; guard <= 1; guard++) {
        assert(!closing(&c, 20, 1));
        assert(!closing(&c, 2, 1));
        assert(!closing(&c, 8, 1));
        for (int i = 0; i < 10; i++)
            assert(closing(&c, 5, guard) == (i == 4 && !guard));
    }
    assert(safeToSleep(0, 0, YES, 60));
    assert(!safeToSleep(-1, 0, YES, 60));
    assert(!safeToSleep(21, 0, YES, 60));
    assert(!safeToSleep(0, 1, YES, 60));
    assert(!safeToSleep(0, 0, NO, 60));
    assert(!safeToSleep(0, 0, YES, 0));
    puts("sleep cycle tests passed");
}

int main(int argc, char **argv) {
    if (argc != 2)
        return 2;
    if (!strcmp(argv[1], "test")) {
        tests();
        return 0;
    }
    if (geteuid() != 0)
        return 2;
    if (!strcmp(argv[1], "check")) {
        @autoreleasepool {
            if (!onAC() || angle() < 20 || flag(CFSTR("SleepDisabled")) != 1 || !uncover())
                return 1;
            NSDate *alarm = backup();
            cancel(alarm);
            if (!alarm || scheduled(alarm))
                return 1;
            puts("AC, open hinge, trackpad notification and backup alarm checked");
            return 0;
        }
    }
    if (strcmp(argv[1], "watch"))
        return 2;
    signal(SIGTERM, quit);
    signal(SIGINT, quit);
    struct cycle c = {0};
    struct policy lid = {0};
    NSDate *alarm = nil;
    int pending = 0;
    while (!stop) {
        @autoreleasepool {
            int a = angle(), guard = flag(CFSTR("SleepDisabled"));
            int was = lid.open;
            if (update(&lid, a) && !was)
                pending = 1;
            if (pending && a >= 20 && guard == 1) {
                cancel(alarm);
                alarm = nil;
                os_log(OS_LOG_DEFAULT, "LidGuard: trackpad uncovered=%d", uncover());
                pending = 0;
            }
            if (closing(&c, a, guard))
                alarm = sleepOnce();
        }
        sleep(1);
    }
    disconnect();
    return 0;
}
