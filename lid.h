#pragma once

#include <IOKit/IOKitLib.h>
#include <IOKit/hid/IOHIDManager.h>
#include <assert.h>
#include <os/log.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static IOHIDManagerRef manager;
static IOHIDDeviceRef sensor;
static volatile sig_atomic_t stop;
static void quit(int sig) {
    (void)sig;
    stop = 1;
}

static void disconnect(void) {
    if (sensor)
        CFRelease(sensor);
    if (manager) {
        IOHIDManagerClose(manager, 0);
        CFRelease(manager);
    }
    sensor = NULL;
    manager = NULL;
}

static void connectSensor(void) {
    manager = IOHIDManagerCreate(NULL, 0);
    if (!manager)
        return;
    const void *keys[] = {CFSTR(kIOHIDVendorIDKey), CFSTR(kIOHIDProductIDKey),
                          CFSTR(kIOHIDPrimaryUsagePageKey), CFSTR(kIOHIDPrimaryUsageKey)};
    int values[] = {0x5ac, 0x8104, 0x20, 0x8a};
    CFMutableDictionaryRef match = CFDictionaryCreateMutable(
        NULL, 4, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for (int i = 0; i < 4; i++) {
        CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &values[i]);
        CFDictionarySetValue(match, keys[i], n);
        CFRelease(n);
    }
    IOHIDManagerSetDeviceMatching(manager, match);
    CFRelease(match);
    if (IOHIDManagerOpen(manager, 0))
        return;
    CFSetRef devices = IOHIDManagerCopyDevices(manager);
    if (!devices)
        return;
    if (CFSetGetCount(devices) == 1) {
        const void *dev;
        CFSetGetValues(devices, &dev);
        sensor = (IOHIDDeviceRef)CFRetain(dev);
    }
    CFRelease(devices);
}

static int angle(void) {
    if (!sensor)
        connectSensor();
    uint8_t b[64] = {0};
    CFIndex len = sizeof b;
    if (sensor && !IOHIDDeviceGetReport(sensor, kIOHIDReportTypeFeature, 1, b, &len) && len >= 3 &&
        b[0] == 1) {
        int degrees = (b[1] | (b[2] << 8)) & 511;
        if (degrees <= 180)
            return degrees;
    }
    disconnect();
    return -1;
}

static int flag(CFStringRef key) {
    io_service_t root =
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (!root)
        return -1;
    CFTypeRef v = IORegistryEntryCreateCFProperty(root, key, NULL, 0);
    IOObjectRelease(root);
    if (!v)
        return -1;
    int value = v == kCFBooleanTrue ? 1 : v == kCFBooleanFalse ? 0 : -1;
    CFRelease(v);
    return value;
}

// Require two low readings to close. Give up on a missing sensor after five polls.
struct policy {
    int open, low, errors;
};
static int update(struct policy *p, int a) {
    if (a < 0) {
        p->low = 0;
        if (++p->errors >= 5)
            p->open = 0;
    } else {
        p->errors = 0;
        if (a <= 5) {
            if (++p->low >= 2)
                p->open = 0;
        } else {
            p->low = 0;
            if (a >= 20)
                p->open = 1;
        }
    }
    return p->open;
}
