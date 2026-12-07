#include "smc.h"
#include <IOKit/IOKitLib.h>
#include <string.h>

typedef struct { char major, minor, build, reserved; UInt16 release; } smc_vers_t;
typedef struct { UInt16 version, length; UInt32 cpu, gpu, mem; } smc_plimit_t;
typedef struct { UInt32 dataSize; UInt32 dataType; char attributes; } smc_keyinfo_t;
typedef struct {
    UInt32 key;
    smc_vers_t vers;
    smc_plimit_t plimit;
    smc_keyinfo_t info;
    char result, status, data8;
    UInt32 data32;
    unsigned char bytes[32];
} smc_data_t;

enum { kSMCUserClientCall = 2, kSMCReadBytes = 5, kSMCReadKeyInfo = 9 };

static io_connect_t conn = 0;

/// Tiny cache so each key's type/size lookup happens only once.
#define CACHE_SIZE 16
static struct { UInt32 key; smc_keyinfo_t info; bool valid; } cache[CACHE_SIZE];
static int cache_count = 0;

static UInt32 fourcc(const char k[4]) {
    return ((UInt32)k[0] << 24) | ((UInt32)k[1] << 16) | ((UInt32)k[2] << 8) | (UInt32)k[3];
}

static bool call(smc_data_t *in, smc_data_t *out) {
    size_t outSize = sizeof(smc_data_t);
    return IOConnectCallStructMethod(conn, kSMCUserClientCall, in, sizeof(smc_data_t), out, &outSize) == kIOReturnSuccess
        && out->result == 0;
}

bool smc_open(void) {
    if (conn) return true;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return false;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) { conn = 0; return false; }
    return true;
}

void smc_close(void) {
    if (conn) { IOServiceClose(conn); conn = 0; }
}

static bool key_info(UInt32 key, smc_keyinfo_t *info) {
    for (int i = 0; i < cache_count; i++) {
        if (cache[i].key == key) { *info = cache[i].info; return cache[i].valid; }
    }
    smc_data_t in = {0}, out = {0};
    in.key = key;
    in.data8 = kSMCReadKeyInfo;
    bool ok = call(&in, &out);
    if (cache_count < CACHE_SIZE) {
        cache[cache_count].key = key;
        cache[cache_count].info = out.info;
        cache[cache_count].valid = ok;
        cache_count++;
    }
    *info = out.info;
    return ok;
}

bool smc_read(const char k[4], double *value) {
    if (!conn) return false;
    UInt32 key = fourcc(k);
    smc_keyinfo_t info;
    if (!key_info(key, &info) || info.dataSize == 0 || info.dataSize > 32) return false;

    smc_data_t in = {0}, out = {0};
    in.key = key;
    in.info.dataSize = info.dataSize;
    in.data8 = kSMCReadBytes;
    if (!call(&in, &out)) return false;

    const unsigned char *b = out.bytes;
    char type[5] = { (char)(info.dataType >> 24), (char)(info.dataType >> 16), (char)(info.dataType >> 8), (char)info.dataType, 0 };
    if (!strcmp(type, "flt ") && info.dataSize == 4) { float f; memcpy(&f, b, 4); *value = f; }
    else if (!strcmp(type, "ui8 ") || !strcmp(type, "flag")) *value = b[0];
    else if (!strcmp(type, "si8 ")) *value = (signed char)b[0];
    else if (!strcmp(type, "ui16")) *value = (UInt16)((b[0] << 8) | b[1]);
    else if (!strcmp(type, "si16")) *value = (SInt16)((b[0] << 8) | b[1]);
    else if (!strcmp(type, "ui32")) *value = (UInt32)(((UInt32)b[0] << 24) | ((UInt32)b[1] << 16) | ((UInt32)b[2] << 8) | b[3]);
    else if (!strcmp(type, "si32")) *value = (SInt32)(((UInt32)b[0] << 24) | ((UInt32)b[1] << 16) | ((UInt32)b[2] << 8) | b[3]);
    else return false;
    return true;
}
