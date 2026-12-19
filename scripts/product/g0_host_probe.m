// Test-only. Compare one configured Cardputer chord in memory and report
// only whether the host observed the expected press followed by release.
#import <Foundation/Foundation.h>
#import <IOKit/hid/IOHIDManager.h>

typedef struct {
    uint8_t expected[8];
    bool pressed;
    bool released;
    bool mismatch;
} Probe;

static void observe(void *context, IOReturn status, void *sender,
                    IOHIDReportType type, uint32_t reportID,
                    uint8_t *report, CFIndex length) {
    Probe *probe = context;
    (void)sender;
    if (status != kIOReturnSuccess || type != kIOHIDReportTypeInput ||
        reportID != 1) return;
    if (length == 9 && report[0] == 1) {
        ++report;
        --length;
    }
    const uint8_t empty[8] = {0};
    if (length == 8 && !memcmp(report, empty, sizeof(empty))) {
        if (probe->pressed) probe->released = true;
    } else if (length == 8 && !probe->pressed &&
               !memcmp(report, probe->expected, sizeof(probe->expected))) {
        probe->pressed = true;
    } else {
        probe->mismatch = true;
    }
    if (probe->released || probe->mismatch) CFRunLoopStop(CFRunLoopGetCurrent());
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 3) return 2;
        int modifiers = atoi(argv[1]), usage = atoi(argv[2]);
        if (modifiers < 0 || modifiers > 15 || usage < 4 || usage > 101) return 2;
        Probe probe = {.expected = {(uint8_t)modifiers, 0, (uint8_t)usage}};
        IOHIDManagerRef manager = IOHIDManagerCreate(kCFAllocatorDefault, 0);
        if (!manager) return 3;
        NSDictionary *match = @{
            @kIOHIDProductKey: @"Cardputer Codex",
            @kIOHIDDeviceUsagePageKey: @1,
            @kIOHIDDeviceUsageKey: @6
        };
        IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)match);
        if (IOHIDManagerOpen(manager, 0) != kIOReturnSuccess) return 4;
        CFSetRef devices = IOHIDManagerCopyDevices(manager);
        if (!devices || CFSetGetCount(devices) != 1) return 5;
        CFRelease(devices);
        IOHIDManagerRegisterInputReportCallback(manager, observe, &probe);
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(),
                                        kCFRunLoopDefaultMode);
        puts("READY");
        fflush(stdout);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 4, false);
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(),
                                          kCFRunLoopDefaultMode);
        IOHIDManagerClose(manager, 0);
        CFRelease(manager);
        return probe.released && !probe.mismatch ? 0 : 6;
    }
}
