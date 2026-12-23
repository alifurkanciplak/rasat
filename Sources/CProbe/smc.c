#include "CProbe.h"
#include <IOKit/IOKitLib.h>
#include <stddef.h>
#include <string.h>

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved; uint16_t release; } version;
    struct { uint16_t version, length; uint32_t cpu, gpu, mem; } limits;
    struct { uint32_t size, type; uint8_t attributes; } info;
    uint8_t result, status, command;
    uint32_t index;
    uint8_t bytes[32];
} smc_message;

_Static_assert(sizeof(smc_message) == 80, "AppleSMC message layout");

enum { SMC_READ = 5, SMC_KEY_AT_INDEX = 8, SMC_KEY_INFO = 9 };
static io_connect_t connection;

static bool transact(smc_message *in, smc_message *out) {
    size_t size = sizeof(*out);
    return IOConnectCallStructMethod(connection, 2, in, sizeof(*in), out, &size) == KERN_SUCCESS
        && out->result == 0;
}

bool rs_smc_open(void) {
    if (connection) return true;
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSMC"), &it)) return false;
    io_service_t service;
    while ((service = IOIteratorNext(it))) {
        kern_return_t r = IOServiceOpen(service, mach_task_self(), 0, &connection);
        IOObjectRelease(service);
        if (r == KERN_SUCCESS) break;
        connection = 0;
    }
    IOObjectRelease(it);
    return connection != 0;
}

static uint32_t pack(const char *s) {
    return (uint32_t)(uint8_t)s[0] << 24 | (uint32_t)(uint8_t)s[1] << 16
        | (uint32_t)(uint8_t)s[2] << 8 | (uint32_t)(uint8_t)s[3];
}

static bool describe(uint32_t key, rs_smc_key *out) {
    smc_message in = {0}, reply = {0};
    in.key = key;
    in.command = SMC_KEY_INFO;
    if (!transact(&in, &reply) || reply.info.size == 0 || reply.info.size > 32) return false;
    *out = (rs_smc_key){ key, reply.info.type, reply.info.size };
    return true;
}

bool rs_smc_lookup(const char *name, rs_smc_key *out) {
    return connection && strlen(name) == 4 && describe(pack(name), out);
}

static uint32_t key_at(uint32_t index) {
    smc_message in = {0}, reply = {0};
    in.command = SMC_KEY_AT_INDEX;
    in.index = index;
    return transact(&in, &reply) ? reply.key : 0;
}

int rs_smc_list(char prefix, rs_smc_key *out, int max) {
    rs_smc_key count_key;
    double total = 0;
    if (!rs_smc_lookup("#KEY", &count_key) || !rs_smc_read(&count_key, &total)) return 0;
    uint32_t lo = 0, hi = (uint32_t)total, n = (uint32_t)total;
    while (lo < hi) {
        uint32_t mid = lo + (hi - lo) / 2;
        if ((key_at(mid) >> 24) < (uint8_t)prefix) lo = mid + 1; else hi = mid;
    }
    int found = 0;
    for (uint32_t i = lo; i < n && found < max; i++) {
        uint32_t key = key_at(i);
        if ((key >> 24) != (uint8_t)prefix) break;
        if (describe(key, &out[found])) found++;
    }
    return found;
}

bool rs_smc_read(const rs_smc_key *key, double *out) {
    smc_message in = {0}, reply = {0};
    in.key = key->key;
    in.info.size = key->size;
    in.command = SMC_READ;
    if (!connection || !transact(&in, &reply)) return false;
    const uint8_t *b = reply.bytes;
    if (key->type == pack("flt ") && key->size == 4) {
        float f;
        memcpy(&f, b, 4);
        *out = f;
    } else if (key->type == pack("ui8 ")) {
        *out = b[0];
    } else if (key->type == pack("ui16")) {
        *out = (b[0] << 8) | b[1];
    } else if (key->type == pack("ui32")) {
        *out = ((uint32_t)b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
    } else if (key->type == pack("sp78")) {
        *out = (int16_t)((b[0] << 8) | b[1]) / 256.0;
    } else if (key->type == pack("fpe2")) {
        *out = ((b[0] << 8) | b[1]) / 4.0;
    } else {
        return false;
    }
    return *out == *out;
}

void rs_smc_name(const rs_smc_key *key, char *out5) {
    for (int i = 0; i < 4; i++) out5[i] = (char)(key->key >> (24 - 8 * i));
    out5[4] = 0;
}
