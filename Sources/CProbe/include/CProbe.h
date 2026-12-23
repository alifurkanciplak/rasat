// CProbe: the only place in Rasat that touches Mach, SMC, HID, IOReport and
// other C-level interfaces. Every call is read-only and works without root.
//
// Threading: the SMC, HID and IOReport functions keep process-wide handles and
// must be called from one execution context at a time (Rasat's Sampler actor).
// Everything else is stateless.
#ifndef CPROBE_H
#define CPROBE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

// MARK: SMC (undocumented AppleSMC user client, read commands only)
typedef struct {
    uint32_t key;
    uint32_t type;
    uint32_t size;
} rs_smc_key;

bool rs_smc_open(void);
/// Lists the keys that start with `prefix`. SMC keys are sorted, so this binary-searches the range.
int rs_smc_list(char prefix, rs_smc_key *out, int max);
bool rs_smc_lookup(const char *name, rs_smc_key *out);
bool rs_smc_read(const rs_smc_key *key, double *out);
void rs_smc_name(const rs_smc_key *key, char *out5);

// MARK: HID temperature services (undocumented IOHIDEventSystemClient SPI)
int rs_hid_open(void);
void rs_hid_name(int index, char *out, int cap);
bool rs_hid_read(int index, double *out);

// MARK: IOReport (undocumented libIOReport, resolved at runtime)
enum { RS_PERF_E = 0, RS_PERF_P = 1, RS_PERF_GPU = 2 };
enum { RS_MAX_STATES = 40, RS_MAX_PERF = 40 };

typedef struct {
    char name[16];
    int32_t kind;
    int32_t state_count;
    int64_t idle;
    int64_t active[RS_MAX_STATES];
} rs_perf;

typedef struct {
    double seconds;
    int32_t perf_count;
    double gpu_joules;
    double cpu_joules;
    double ane_joules;
    rs_perf perf[RS_MAX_PERF];
} rs_report;

bool rs_ior_open(void);
/// Fills `out` with the difference since the previous call. Returns false on the first call.
bool rs_ior_sample(rs_report *out);
const rs_perf *rs_report_perf(const rs_report *report, int index);
int64_t rs_perf_active(const rs_perf *perf, int state);

// MARK: CPU and memory
typedef struct {
    uint32_t user, system, idle, nice;
} rs_ticks;
int rs_cpu_ticks(rs_ticks *out, int max);

typedef struct {
    uint64_t page_size;
    uint64_t free, active, inactive, speculative, wired, purgeable;
    uint64_t internal_pages, external_pages;
    uint64_t compressor, compressed_logical;
    uint64_t swapins, swapouts, compressions, decompressions;
    uint64_t swap_total, swap_used;
    int32_t pressure_level;   // 1 normal, 2 warning, 4 critical
    int32_t free_percent;     // kern.memorystatus_level
} rs_memory;
bool rs_memory_read(rs_memory *out);

/// -1 when unavailable, otherwise 0 nominal ... 4 sleeping
int rs_thermal_pressure(void);

// MARK: Processes
typedef struct {
    int32_t pid, ppid;
    uint32_t uid;
    int32_t threads, running_threads;
    int32_t status;           // p_stat
    int64_t start_sec;
    int64_t start_usec;
    uint64_t cpu_ns;
    uint64_t footprint, resident;
    uint64_t energy_nj;
    uint64_t disk_read, disk_written;
    bool accessible;          // false: the kernel denied details (another user's process)
    char comm[33];
} rs_proc;
int rs_proc_list(rs_proc *out, int max);
int rs_proc_path(int32_t pid, char *out, int cap);
const char *rs_proc_comm(const rs_proc *proc);

// MARK: Network
typedef struct {
    char name[17];
    int32_t type;
    uint32_t flags;
    uint32_t mtu;
    uint64_t in_bytes, out_bytes, in_packets, out_packets, in_errors, out_errors;
} rs_netif;
int rs_net_list(rs_netif *out, int max);
const char *rs_netif_name(const rs_netif *netif);

// MARK: NVMe SMART (IOKit CFPlugIn)
typedef struct {
    uint8_t critical_warning;
    double temperature;
    uint8_t spare, spare_threshold, percent_used;
    double bytes_written, bytes_read;
    uint64_t power_on_hours, power_cycles, unsafe_shutdowns, media_errors;
} rs_smart;
bool rs_smart_read(rs_smart *out);

// MARK: Directory enumeration (getattrlistbulk)
enum { RS_ENTRY_FILE = 1, RS_ENTRY_DIR = 2, RS_ENTRY_LINK = 5 };
typedef struct {
    const char *name;
    int32_t type;
    uint32_t bsd_flags;
    uint32_t link_count;
    int32_t device;
    uint64_t file_id;
    int64_t logical, allocated;
    int64_t private_size;     // -1 when the file system does not report it
    uint64_t clone_id;
    uint64_t ext_flags;       // EF_MAY_SHARE_BLOCKS = 1
    bool mount_point;
} rs_entry;

/// Calls `visit` for every entry. Returns 0 or errno. `buffer` must be 8-byte aligned.
int rs_dir_scan(const char *path, void *buffer, size_t capacity,
                void *_Nullable context,
                void (*visit)(void *_Nullable context, const rs_entry *entry));
/// Keeps the calling thread from downloading cloud-only files while it scans.
void rs_disable_materialization(void);

#pragma clang assume_nonnull end
#endif
