// AppleCLPC energy reports via IOReport.
//
// Report keys per SoC driver and the macOS 27 table indices come from the MIT-licensed
// macmon (https://github.com/vladkens/macmon) and macpow (https://github.com/k06a/macpow)
// projects. A report ID is (table index << 32) | key; indices move between macOS majors,
// so unknown OS versions are refused rather than guessed.
#include "clpc.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach_time.h>
#include <string.h>
#include <stdlib.h>
#include <sys/sysctl.h>

typedef struct IOReportSubscriptionRef *IOReportSubscriptionRef;
extern IOReportSubscriptionRef IOReportCreateSubscription(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef, int32_t);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef);

typedef struct { const char *bundle; uint32_t cpu, gpu, ane, ram, dcs, chip; } clpc_keys;

static const clpc_keys KEYS[] = {
    {"com.apple.driver.AppleT8103CLPCv3", 0x2cdd31f2, 0x21becf42, 0x0667fb81, 0xc0c20839, 0x31d3e1e7, 0xd6858d06},
    {"com.apple.driver.AppleT6000CLPCv3", 0x47479059, 0x4519bf1e, 0x9aaa17f8, 0xd6ca0cfb, 0x05cac729, 0x3c7af4b5},
    {"com.apple.driver.AppleT6002CLPC",   0xb501816b, 0x9e2c3e8b, 0x14d5a574, 0x76704b08, 0x2d7b7fb2, 0xe16c1380},
    {"com.apple.driver.AppleT8112CLPC",   0xb5435137, 0x638d9d52, 0xea089c36, 0x8b6e0faa, 0x9a6e145a, 0x824bcad4},
    {"com.apple.driver.AppleT6020CLPC",   0xe301cd75, 0x8f34cc7a, 0x7415fb0f, 0x26244bb6, 0x5f31a20f, 0x9877104c},
    {"com.apple.driver.AppleT6022CLPC",   0x76f5fd21, 0x90624499, 0x3c097307, 0xe8f2ddf9, 0xfa865a91, 0xef56ddf3},
    {"com.apple.driver.AppleT8122CLPC",   0x54b51c99, 0xce2dd9dc, 0x960afe2f, 0x0b9641d3, 0x0d802b66, 0x9709cb31},
    {"com.apple.driver.AppleT6030CLPC",   0xbe03a01a, 0x472d6c9c, 0xb8990c38, 0x23809c0f, 0xb5944c6a, 0xd9ac8450},
    {"com.apple.driver.AppleT6031CLPC",   0xd81e0084, 0x1085f98b, 0x313a3be1, 0x65ff699d, 0x10cb1f6a, 0xfc3fce99},
    {"com.apple.driver.AppleT6032CLPC",   0xf4a21308, 0x85e80513, 0x63dc8e25, 0x63dcaae5, 0x8cc13c13, 0xfaa8ecc3},
    {"com.apple.driver.AppleT8132CLPC",   0x4a854d94, 0x3b3e3b79, 0x1ff4a9ec, 0x9a44d225, 0xe34048d2, 0x6ab990d0},
    {"com.apple.driver.AppleT6041CLPC",   0x263cf1f0, 0x22e4cf59, 0x7849fb5c, 0xfe932624, 0x8fc8575c, 0xf70848a3},
    {"com.apple.driver.AppleT8140CLPC",   0x9bf54436, 0xef70589c, 0x569d941b, 0x035f5005, 0x53442391, 0x7f14616c},
    {"com.apple.driver.AppleT8142CLPC",   0x43708744, 0x6a010933, 0xbc5efdf0, 0xe13633aa, 0x2b8d7fec, 0xa65ab9a8},
    {"com.apple.driver.AppleT6050CLPC",   0xd3ab60bb, 0x27cd4ce5, 0x8c0f1c59, 0xf3c81737, 0x3d89affa, 0x958cfda5},
    {"com.apple.driver.AppleT6050dCLPC",  0x18b3010e, 0xedeca11a, 0x188bd883, 0xa33196f9, 0x0b3c717e, 0x9ee79a95},
    {"com.apple.driver.AppleT8152CLPC",   0x485d4bfc, 0x11784654, 0x9380c6bb, 0xe17c13bf, 0x4e80dc41, 0xf6ed063b},
};

// macOS 27.x report-table indices, in CLPC_* order.
static const uint32_t INDICES_27[CLPC_COUNT] = {16, 25, 24, 26, 27, 9};
static const char *NAMES[CLPC_COUNT] = {"CPU", "GPU", "ANE", "DRAM", "DCS", "Package"};

static IOReportSubscriptionRef sub = NULL;
static CFMutableDictionaryRef subbed = NULL;
static CFDictionaryRef last = NULL;
static uint64_t last_time = 0;

static CFNumberRef num(int64_t v) { return CFNumberCreate(NULL, kCFNumberSInt64Type, &v); }

static int os_major(void) {
    char buf[32] = {0};
    size_t len = sizeof(buf) - 1;
    if (sysctlbyname("kern.osproductversion", buf, &len, NULL, 0) != 0) return 0;
    return atoi(buf);
}

static void set(CFMutableDictionaryRef d, CFStringRef k, CFTypeRef v) {
    CFDictionarySetValue(d, k, v);
    CFRelease(v);
}

bool clpc_open(void) {
    if (sub) return true;
    if (os_major() != 27) return false;

    io_service_t entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleCLPC"));
    if (!entry) return false;
    uint64_t driver = 0;
    IORegistryEntryGetRegistryEntryID(entry, &driver);
    CFStringRef bundleRef = IORegistryEntryCreateCFProperty(entry, CFSTR("CFBundleIdentifier"), NULL, 0);
    IOObjectRelease(entry);
    if (!bundleRef) return false;
    char bundle[128] = {0};
    CFStringGetCString(bundleRef, bundle, sizeof(bundle), kCFStringEncodingUTF8);
    CFRelease(bundleRef);

    const clpc_keys *k = NULL;
    for (size_t i = 0; i < sizeof(KEYS) / sizeof(KEYS[0]); i++)
        if (!strcmp(KEYS[i].bundle, bundle)) { k = &KEYS[i]; break; }
    if (!k) return false;
    const uint32_t keys[CLPC_COUNT] = {k->cpu, k->gpu, k->ane, k->ram, k->dcs, k->chip};

    const int64_t unit_nJ = (3LL << 56) | (118LL << 32);
    const int64_t simple_type = 1 | (2 << 16) | (1LL << 32);
    CFMutableArrayRef channels = CFArrayCreateMutable(NULL, CLPC_COUNT, &kCFTypeArrayCallBacks);
    for (int i = 0; i < CLPC_COUNT; i++) {
        CFNumberRef id = num(((int64_t)INDICES_27[i] << 32) | keys[i]);
        CFNumberRef type = num(simple_type);
        CFStringRef name = CFStringCreateWithCString(NULL, NAMES[i], kCFStringEncodingUTF8);
        const void *lv[] = {id, type, name};
        CFArrayRef legend = CFArrayCreate(NULL, lv, 3, &kCFTypeArrayCallBacks);
        CFRelease(id); CFRelease(type); CFRelease(name);

        CFMutableDictionaryRef info = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        set(info, CFSTR("IOReportChannelUnit"), num(unit_nJ));

        CFMutableDictionaryRef ch = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        set(ch, CFSTR("DriverID"), num((int64_t)driver));
        CFDictionarySetValue(ch, CFSTR("DriverName"), CFSTR("AppleCLPC"));
        CFDictionarySetValue(ch, CFSTR("IOReportGroupName"), CFSTR("CLPC"));
        CFDictionarySetValue(ch, CFSTR("IOReportSubGroupName"), CFSTR("Energy Counters"));
        set(ch, CFSTR("IOReportChannelInfo"), info);
        set(ch, CFSTR("LegendChannel"), legend);
        CFArrayAppendValue(channels, ch);
        CFRelease(ch);
    }
    CFMutableDictionaryRef desired = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    set(desired, CFSTR("IOReportChannels"), channels);
    sub = IOReportCreateSubscription(NULL, desired, &subbed, 0, NULL);
    CFRelease(desired);
    return sub != NULL && subbed != NULL;
}

bool clpc_sample(double out[CLPC_COUNT]) {
    if (!sub) return false;
    CFDictionaryRef now = IOReportCreateSamples(sub, subbed, NULL);
    if (!now) return false;
    uint64_t t = mach_absolute_time();
    bool ok = false;

    if (last) {
        static mach_timebase_info_data_t tb;
        if (tb.denom == 0) mach_timebase_info(&tb);
        double seconds = (double)(t - last_time) * tb.numer / tb.denom / 1e9;
        CFDictionaryRef delta = IOReportCreateSamplesDelta(last, now, NULL);
        if (delta && seconds > 0.05) {
            CFArrayRef arr = CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
            for (int i = 0; i < CLPC_COUNT; i++) out[i] = 0;
            CFIndex n = arr ? CFArrayGetCount(arr) : 0;
            for (CFIndex i = 0; i < n; i++) {
                CFDictionaryRef c = CFArrayGetValueAtIndex(arr, i);
                CFStringRef nameRef = IOReportChannelGetChannelName(c);
                char name[32] = {0};
                if (nameRef) CFStringGetCString(nameRef, name, sizeof(name), kCFStringEncodingUTF8);
                for (int j = 0; j < CLPC_COUNT; j++) {
                    if (!strcmp(name, NAMES[j])) {
                        double w = (double)IOReportSimpleGetIntegerValue(c, 0) / 1e9 / seconds;
                        out[j] = w > 0 && w < 1000 ? w : 0;
                    }
                }
            }
            ok = n > 0;
        }
        if (delta) CFRelease(delta);
        CFRelease(last);
    }
    last = now;
    last_time = t;
    return ok;
}
