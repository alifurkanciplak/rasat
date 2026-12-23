#include "CProbe.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <notify.h>
#include <string.h>

// MARK: HID
typedef struct __IOHIDEventSystemClient *HIDClient;
typedef struct __IOHIDServiceClient *HIDService;
typedef struct __IOHIDEvent *HIDEvent;
enum { HID_EVENT_TEMPERATURE = 15, HID_MAX = 128 };

static HIDClient (*hid_create)(CFAllocatorRef);
static int (*hid_match)(HIDClient, CFDictionaryRef);
static CFArrayRef (*hid_services)(HIDClient);
static HIDEvent (*hid_event)(HIDService, int64_t, int32_t, int64_t);
static double (*hid_value)(HIDEvent, int32_t);
static CFTypeRef (*hid_property)(HIDService, CFStringRef);
static HIDClient hid_client;
static CFArrayRef hid_list;

int rs_hid_open(void) {
    if (hid_list) return (int)CFArrayGetCount(hid_list);
    void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!h) return 0;
    hid_create = dlsym(h, "IOHIDEventSystemClientCreate");
    hid_match = dlsym(h, "IOHIDEventSystemClientSetMatching");
    hid_services = dlsym(h, "IOHIDEventSystemClientCopyServices");
    hid_event = dlsym(h, "IOHIDServiceClientCopyEvent");
    hid_value = dlsym(h, "IOHIDEventGetFloatValue");
    hid_property = dlsym(h, "IOHIDServiceClientCopyProperty");
    if (!hid_create || !hid_match || !hid_services || !hid_event || !hid_value || !hid_property) return 0;
    hid_client = hid_create(kCFAllocatorDefault);
    if (!hid_client) return 0;

    int page = 0xff00, usage = 5; // Apple vendor page, temperature sensor
    CFNumberRef p = CFNumberCreate(NULL, kCFNumberIntType, &page);
    CFNumberRef u = CFNumberCreate(NULL, kCFNumberIntType, &usage);
    const void *keys[] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    const void *values[] = { p, u };
    CFDictionaryRef match = CFDictionaryCreate(NULL, keys, values, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    hid_match(hid_client, match);
    CFRelease(match); CFRelease(p); CFRelease(u);
    hid_list = hid_services(hid_client);
    return hid_list ? (int)CFArrayGetCount(hid_list) : 0;
}

void rs_hid_name(int index, char *out, int cap) {
    out[0] = 0;
    if (!hid_list || index >= CFArrayGetCount(hid_list)) return;
    CFTypeRef name = hid_property((HIDService)CFArrayGetValueAtIndex(hid_list, index), CFSTR("Product"));
    if (name && CFGetTypeID(name) == CFStringGetTypeID())
        CFStringGetCString(name, out, cap, kCFStringEncodingUTF8);
    if (name) CFRelease(name);
}

bool rs_hid_read(int index, double *out) {
    if (!hid_list || index >= CFArrayGetCount(hid_list)) return false;
    HIDEvent e = hid_event((HIDService)CFArrayGetValueAtIndex(hid_list, index), HID_EVENT_TEMPERATURE, 0, 0);
    if (!e) return false;
    *out = hid_value(e, HID_EVENT_TEMPERATURE << 16);
    CFRelease(e);
    return true;
}

// MARK: IOReport
typedef struct IOReportSubscription *Subscription;
static CFMutableDictionaryRef (*ior_channels)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
static void (*ior_merge)(CFMutableDictionaryRef, CFMutableDictionaryRef, CFTypeRef);
static Subscription (*ior_subscribe)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
static CFDictionaryRef (*ior_samples)(Subscription, CFMutableDictionaryRef, CFTypeRef);
static CFDictionaryRef (*ior_delta)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
static CFStringRef (*ior_group)(CFDictionaryRef);
static CFStringRef (*ior_name)(CFDictionaryRef);
static CFStringRef (*ior_unit)(CFDictionaryRef);
static int64_t (*ior_integer)(CFDictionaryRef, int32_t *);
static int (*ior_state_count)(CFDictionaryRef);
static CFStringRef (*ior_state_name)(CFDictionaryRef, int);
static int64_t (*ior_residency)(CFDictionaryRef, int);

static Subscription subscription;
static CFMutableDictionaryRef subscribed;
static CFDictionaryRef previous;
static uint64_t previous_time;

static bool is_energy_channel_used(CFStringRef name) {
    return CFEqual(name, CFSTR("GPU Energy")) || CFEqual(name, CFSTR("CPU Energy")) || CFEqual(name, CFSTR("ANE"));
}

/// The Energy Model group has about 200 channels; keep the three that are used so sampling stays cheap.
static CFMutableDictionaryRef energy_channels(void) {
    CFMutableDictionaryRef all = ior_channels(CFSTR("Energy Model"), NULL, 0, 0, 0);
    if (!all) return NULL;
    CFArrayRef list = CFDictionaryGetValue(all, CFSTR("IOReportChannels"));
    if (!list) return all;
    CFMutableArrayRef kept = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
        CFDictionaryRef channel = CFArrayGetValueAtIndex(list, i);
        CFStringRef name = ior_name(channel);
        if (name && is_energy_channel_used(name)) CFArrayAppendValue(kept, channel);
    }
    CFMutableDictionaryRef result = CFDictionaryCreateMutableCopy(NULL, 0, all);
    CFDictionarySetValue(result, CFSTR("IOReportChannels"), kept);
    CFRelease(kept);
    CFRelease(all);
    return result;
}

bool rs_ior_open(void) {
    if (subscription) return true;
    void *h = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY);
    if (!h) return false;
    ior_channels = dlsym(h, "IOReportCopyChannelsInGroup");
    ior_merge = dlsym(h, "IOReportMergeChannels");
    ior_subscribe = dlsym(h, "IOReportCreateSubscription");
    ior_samples = dlsym(h, "IOReportCreateSamples");
    ior_delta = dlsym(h, "IOReportCreateSamplesDelta");
    ior_group = dlsym(h, "IOReportChannelGetGroup");
    ior_name = dlsym(h, "IOReportChannelGetChannelName");
    ior_unit = dlsym(h, "IOReportChannelGetUnitLabel");
    ior_integer = dlsym(h, "IOReportSimpleGetIntegerValue");
    ior_state_count = dlsym(h, "IOReportStateGetCount");
    ior_state_name = dlsym(h, "IOReportStateGetNameForIndex");
    ior_residency = dlsym(h, "IOReportStateGetResidency");
    if (!ior_channels || !ior_merge || !ior_subscribe || !ior_samples || !ior_delta || !ior_group || !ior_name
        || !ior_unit || !ior_integer || !ior_state_count || !ior_state_name || !ior_residency) return false;

    CFMutableDictionaryRef wanted = ior_channels(CFSTR("CPU Stats"), CFSTR("CPU Core Performance States"), 0, 0, 0);
    CFMutableDictionaryRef others[] = {
        ior_channels(CFSTR("GPU Stats"), CFSTR("GPU Performance States"), 0, 0, 0),
        energy_channels(),
    };
    for (int i = 0; i < 2; i++) {
        if (!others[i]) continue;
        if (!wanted) { wanted = others[i]; continue; }
        ior_merge(wanted, others[i], NULL);
        CFRelease(others[i]);
    }
    if (!wanted) return false;
    subscription = ior_subscribe(NULL, wanted, &subscribed, 0, NULL);
    CFRelease(wanted);
    return subscription != NULL;
}

static double joules(CFDictionaryRef channel) {
    double v = (double)ior_integer(channel, NULL);
    CFStringRef unit = ior_unit(channel);
    char u[8] = {0};
    if (unit) CFStringGetCString(unit, u, sizeof u, kCFStringEncodingUTF8);
    if (!strncmp(u, "mJ", 2)) return v / 1e3;
    if (!strncmp(u, "uJ", 2)) return v / 1e6;
    if (!strncmp(u, "nJ", 2)) return v / 1e9;
    return 0;
}

bool rs_ior_sample(rs_report *out) {
    if (!subscription) return false;
    CFDictionaryRef now = ior_samples(subscription, subscribed, NULL);
    if (!now) return false;
    uint64_t t = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    CFDictionaryRef before = previous;
    uint64_t before_time = previous_time;
    previous = now;
    previous_time = t;
    if (!before) return false;
    CFDictionaryRef delta = ior_delta(before, now, NULL);
    CFRelease(before);
    if (!delta) return false;

    memset(out, 0, sizeof *out);
    out->seconds = (double)(t - before_time) / 1e9;
    CFArrayRef list = CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    CFIndex count = list ? CFArrayGetCount(list) : 0;
    for (CFIndex i = 0; i < count; i++) {
        CFDictionaryRef channel = CFArrayGetValueAtIndex(list, i);
        CFStringRef group = ior_group(channel), name = ior_name(channel);
        if (!group || !name) continue;
        if (CFEqual(group, CFSTR("Energy Model"))) {
            if (CFEqual(name, CFSTR("GPU Energy"))) out->gpu_joules += joules(channel);
            else if (CFEqual(name, CFSTR("CPU Energy"))) out->cpu_joules += joules(channel);
            else if (CFEqual(name, CFSTR("ANE"))) out->ane_joules += joules(channel);
            continue;
        }
        if (out->perf_count >= RS_MAX_PERF) continue;
        rs_perf *perf = &out->perf[out->perf_count];
        CFStringGetCString(name, perf->name, sizeof perf->name, kCFStringEncodingUTF8);
        if (!strcmp(perf->name, "GPUPH")) perf->kind = RS_PERF_GPU;
        else if (perf->name[0] == 'E') perf->kind = RS_PERF_E;
        else if (perf->name[0] == 'P') perf->kind = RS_PERF_P;
        else continue;
        int states = ior_state_count(channel);
        for (int s = 0; s < states; s++) {
            char label[16] = {0};
            CFStringRef state = ior_state_name(channel, s);
            if (state) CFStringGetCString(state, label, sizeof label, kCFStringEncodingUTF8);
            int64_t residency = ior_residency(channel, s);
            if (!strcmp(label, "IDLE") || !strcmp(label, "OFF") || !strcmp(label, "DOWN")) perf->idle += residency;
            else if (perf->state_count < RS_MAX_STATES) perf->active[perf->state_count++] = residency;
        }
        out->perf_count++;
    }
    CFRelease(delta);
    return out->seconds > 0;
}

const rs_perf *rs_report_perf(const rs_report *report, int index) { return &report->perf[index]; }
int64_t rs_perf_active(const rs_perf *perf, int state) { return perf->active[state]; }

// MARK: Thermal pressure (Darwin notification published by thermalmonitord)
int rs_thermal_pressure(void) {
    static int token = NOTIFY_TOKEN_INVALID;
    if (token == NOTIFY_TOKEN_INVALID
        && notify_register_check("com.apple.system.thermalpressurelevel", &token) != NOTIFY_STATUS_OK) {
        token = NOTIFY_TOKEN_INVALID;
        return -1;
    }
    uint64_t state = 0;
    return notify_get_state(token, &state) == NOTIFY_STATUS_OK ? (int)state : -1;
}
