#include "lid.h"

// Report 0xc2 belongs to the shared SPI top case, not the keyboard interface.
static IOHIDManagerRef tm;
static IOHIDDeviceRef top;
static void dropTop(void) {
    if (top)
        CFRelease(top);
    if (tm) {
        IOHIDManagerClose(tm, 0);
        CFRelease(tm);
    }
    top = NULL;
    tm = NULL;
}

static void connectTop(void) {
    tm = IOHIDManagerCreate(NULL, 0);
    if (!tm)
        return;
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks,
                                                         &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(d, CFSTR(kIOHIDTransportKey), CFSTR("SPI"));
    const void *k[] = {CFSTR(kIOHIDVendorIDKey), CFSTR(kIOHIDProductIDKey),
                       CFSTR(kIOHIDPrimaryUsagePageKey), CFSTR(kIOHIDPrimaryUsageKey)};
    int values[] = {0x5ac, 0x343, 0xff00, 11};
    for (int i = 0; i < 4; ++i) {
        CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &values[i]);
        CFDictionarySetValue(d, k[i], n);
        CFRelease(n);
    }
    IOHIDManagerSetDeviceMatching(tm, d);
    CFRelease(d);
    if (IOHIDManagerOpen(tm, 0))
        return;
    CFSetRef all = IOHIDManagerCopyDevices(tm);
    if (!all)
        return;
    if (CFSetGetCount(all) == 1) {
        const void *one;
        CFSetGetValues(all, &one);
        top = (IOHIDDeviceRef)CFRetain(one);
    }
    CFRelease(all);
}
// GET returns the lid state and override separately. SET takes just the mode:
// 0 = automatic, 1 = open, 2 = closed. Leave an existing forced close alone.
static int readMode(int *closed) {
    if (!top)
        connectTop();
    uint8_t b[33] = {0xc2};
    CFIndex n = sizeof b;
    if (!top || IOHIDDeviceGetReport(top, kIOHIDReportTypeFeature, 0xc2, b, &n) || n != 3 ||
        b[0] != 0xc2 || b[1] > 1 || b[2] > 2) {
        dropTop();
        return -1;
    }
    *closed = b[1];
    return b[2];
}

static int change(int open) {
    if (!top)
        return 0;
    uint8_t req[] = {0xc2, open};
    int c;
    return !IOHIDDeviceSetReport(top, kIOHIDReportTypeFeature, 0xc2, req, sizeof req) &&
           readMode(&c) == open;
}

static int desired(int open, int mode, int closed) {
    if (mode < 0 || mode == 2)
        return mode;
    if (!open)
        return 0;
    return mode == 1 || closed;
}

static void tests(void) {
    struct policy p = {0};
    assert(!update(&p, 5));
    assert(!update(&p, 19));
    assert(update(&p, 20));
    assert(update(&p, 7));
    assert(update(&p, 4));
    assert(!update(&p, 3));
    assert(update(&p, 96));
    for (int i = 0; i < 4; i++)
        assert(update(&p, -1));
    assert(!update(&p, -1));
    assert(desired(1, 0, 1) == 1);
    assert(desired(1, 1, 0) == 1);
    assert(desired(1, 0, 0) == 0);
    assert(desired(0, 1, 0) == 0);
    assert(desired(1, 2, 1) == 2);
    assert(desired(1, -1, 1) == -1);
    puts("angle and override tests passed");
}

int main(int argc, char **argv) {
    if (argc != 2)
        return 2;
    if (!strcmp(argv[1], "test")) {
        tests();
        return 0;
    }
    if (!strcmp(argv[1], "status")) {
        int c = -1;
        int m = readMode(&c);
        printf("angle=%d systemClosed=%d inputClosed=%d override=%d\n", angle(),
               flag(CFSTR("AppleClamshellState")), c, m);
        dropTop();
        disconnect();
        return m < 0;
    }
    if (strcmp(argv[1], "watch"))
        return 2;
    signal(SIGTERM, quit);
    signal(SIGINT, quit);
    signal(SIGHUP, quit);
    struct policy p = {0};
    int tick = 0, last = -1, active = 0;
    while (!stop) {
        @autoreleasepool {
            int a = angle();
            int open = update(&p, a);
            if (open != last || tick++ >= 20) {
                int c = -1;
                int m = readMode(&c);
                int next = desired(open, m, c);
                if (m == 1)
                    active = 1;
                if (m != next) {
                    if (next == 1)
                        active = 1;
                    if (change(next)) {
                        active = next;
                        os_log(OS_LOG_DEFAULT, "Input lid override=%d at %d degrees", next, a);
                    } else {
                        dropTop();
                        m = -1;
                    }
                }
                last = m < 0 ? -1 : open;
                tick = 0;
            }
        }
        usleep(200000);
    }
    if (active)
        for (int i = 0; i < 3; i++) {
            int c, m = readMode(&c);
            if (m == 0 || m == 2 || (m == 1 && change(0)))
                break;
            usleep(100000);
        }
    dropTop();
    disconnect();
    return 0;
}
