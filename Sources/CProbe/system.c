#include "CProbe.h"
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOKitLib.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/vnode.h>
#include <unistd.h>

// MARK: CPU
int rs_cpu_ticks(rs_ticks *out, int max) {
    natural_t cpus = 0;
    processor_info_array_t info;
    mach_msg_type_number_t count;
    host_t host = mach_host_self();
    kern_return_t r = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpus, &info, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (r != KERN_SUCCESS) return 0;
    processor_cpu_load_info_t load = (processor_cpu_load_info_t)info;
    int n = (int)cpus < max ? (int)cpus : max;
    for (int i = 0; i < n; i++) {
        out[i] = (rs_ticks){ load[i].cpu_ticks[CPU_STATE_USER], load[i].cpu_ticks[CPU_STATE_SYSTEM],
                             load[i].cpu_ticks[CPU_STATE_IDLE], load[i].cpu_ticks[CPU_STATE_NICE] };
    }
    vm_deallocate(mach_task_self(), (vm_address_t)info, count * sizeof(integer_t));
    return n;
}

// MARK: Memory
static int32_t sysctl_int(const char *name, int32_t fallback) {
    int32_t v = 0;
    size_t size = sizeof v;
    return sysctlbyname(name, &v, &size, NULL, 0) == 0 ? v : fallback;
}

bool rs_memory_read(rs_memory *out) {
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    host_t host = mach_host_self();
    kern_return_t r = host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (r != KERN_SUCCESS) return false;
    struct xsw_usage swap = {0};
    size_t size = sizeof swap;
    sysctlbyname("vm.swapusage", &swap, &size, NULL, 0);
    *out = (rs_memory){
        .page_size = vm_kernel_page_size,
        .free = vm.free_count, .active = vm.active_count, .inactive = vm.inactive_count,
        .speculative = vm.speculative_count, .wired = vm.wire_count, .purgeable = vm.purgeable_count,
        .internal_pages = vm.internal_page_count, .external_pages = vm.external_page_count,
        .compressor = vm.compressor_page_count, .compressed_logical = vm.total_uncompressed_pages_in_compressor,
        .swapins = vm.swapins, .swapouts = vm.swapouts,
        .compressions = vm.compressions, .decompressions = vm.decompressions,
        .swap_total = swap.xsu_total, .swap_used = swap.xsu_used,
        .pressure_level = sysctl_int("kern.memorystatus_vm_pressure_level", 0),
        .free_percent = sysctl_int("kern.memorystatus_level", -1),
    };
    return true;
}

// MARK: Processes
int rs_proc_list(rs_proc *out, int max) {
    int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0) return 0;
    size += size / 8;
    struct kinfo_proc *list = malloc(size);
    if (!list || sysctl(mib, 3, list, &size, NULL, 0) != 0) { free(list); return 0; }
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    int total = (int)(size / sizeof *list), n = 0;
    for (int i = 0; i < total && n < max; i++) {
        const struct kinfo_proc *k = &list[i];
        if (k->kp_proc.p_pid <= 0) continue;
        rs_proc *p = &out[n++];
        memset(p, 0, sizeof *p);
        p->pid = k->kp_proc.p_pid;
        p->ppid = k->kp_eproc.e_ppid;
        p->uid = k->kp_eproc.e_ucred.cr_uid;
        p->status = k->kp_proc.p_stat;
        p->start_sec = k->kp_proc.p_starttime.tv_sec;
        p->start_usec = k->kp_proc.p_starttime.tv_usec;
        if (proc_name(p->pid, p->comm, sizeof p->comm) <= 0)
            strlcpy(p->comm, k->kp_proc.p_comm, sizeof p->comm);
        struct rusage_info_v6 ru;
        if (proc_pid_rusage(p->pid, RUSAGE_INFO_V6, (rusage_info_t *)&ru) == 0) {
            p->accessible = true;
            p->cpu_ns = (ru.ri_user_time + ru.ri_system_time) * tb.numer / tb.denom;
            p->footprint = ru.ri_phys_footprint;
            p->resident = ru.ri_resident_size;
            p->energy_nj = ru.ri_energy_nj;
            p->disk_read = ru.ri_diskio_bytesread;
            p->disk_written = ru.ri_diskio_byteswritten;
            struct proc_taskinfo ti;
            if (proc_pidinfo(p->pid, PROC_PIDTASKINFO, 0, &ti, sizeof ti) == sizeof ti) {
                p->threads = ti.pti_threadnum;
                p->running_threads = ti.pti_numrunning;
            }
        }
    }
    free(list);
    return n;
}

int rs_proc_path(int32_t pid, char *out, int cap) {
    int n = proc_pidpath(pid, out, (uint32_t)cap);
    if (n <= 0) out[0] = 0;
    return n;
}

const char *rs_proc_comm(const rs_proc *proc) { return proc->comm; }

// MARK: Network
int rs_net_list(rs_netif *out, int max) {
    int mib[] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
    size_t size = 0;
    if (sysctl(mib, 6, NULL, &size, NULL, 0) != 0) return 0;
    char *buffer = malloc(size);
    if (!buffer || sysctl(mib, 6, buffer, &size, NULL, 0) != 0) { free(buffer); return 0; }
    int n = 0;
    for (char *p = buffer; p < buffer + size && n < max;) {
        struct if_msghdr *header = (struct if_msghdr *)p;
        if (header->ifm_msglen == 0) break;
        if (header->ifm_type == RTM_IFINFO2) {
            struct if_msghdr2 *m = (struct if_msghdr2 *)p;
            rs_netif *o = &out[n];
            memset(o, 0, sizeof *o);
            if (if_indextoname(m->ifm_index, o->name)) {
                o->type = m->ifm_data.ifi_type;
                o->flags = (uint32_t)m->ifm_flags;
                o->mtu = m->ifm_data.ifi_mtu;
                o->in_bytes = m->ifm_data.ifi_ibytes;
                o->out_bytes = m->ifm_data.ifi_obytes;
                o->in_packets = m->ifm_data.ifi_ipackets;
                o->out_packets = m->ifm_data.ifi_opackets;
                o->in_errors = m->ifm_data.ifi_ierrors;
                o->out_errors = m->ifm_data.ifi_oerrors;
                n++;
            }
        }
        p += header->ifm_msglen;
    }
    free(buffer);
    return n;
}

const char *rs_netif_name(const rs_netif *netif) { return netif->name; }

// MARK: NVMe SMART
#define SMART_CLIENT CFUUIDGetConstantUUIDWithBytes(NULL, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, \
    0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
#define SMART_INTERFACE CFUUIDGetConstantUUIDWithBytes(NULL, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, \
    0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)

typedef struct {
    IUNKNOWN_C_GUTS;
    UInt16 version, revision;
    IOReturn (*read_data)(void *interface, void *data);
} smart_interface;

static uint64_t le64(const uint8_t *p) { uint64_t v; memcpy(&v, p, 8); return v; }

bool rs_smart_read(rs_smart *out) {
    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOEmbeddedNVMeBlockDevice"), &it)) return false;
    bool ok = false;
    io_service_t service;
    while (!ok && (service = IOIteratorNext(it))) {
        IOCFPlugInInterface **plugin = NULL;
        SInt32 score = 0;
        if (IOCreatePlugInInterfaceForService(service, SMART_CLIENT, kIOCFPlugInInterfaceID, &plugin, &score) == 0 && plugin) {
            smart_interface **smart = NULL;
            (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(SMART_INTERFACE), (LPVOID *)&smart);
            uint8_t b[512] = {0};
            if (smart && (*smart)->read_data(smart, b) == kIOReturnSuccess) {
                *out = (rs_smart){
                    .critical_warning = b[0], .temperature = (b[1] | b[2] << 8) - 273.15,
                    .spare = b[3], .spare_threshold = b[4], .percent_used = b[5],
                    // NVMe data units are thousands of 512-byte blocks.
                    .bytes_read = (double)le64(b + 32) * 512000, .bytes_written = (double)le64(b + 48) * 512000,
                    .power_cycles = le64(b + 112), .power_on_hours = le64(b + 128),
                    .unsafe_shutdowns = le64(b + 144), .media_errors = le64(b + 160),
                };
                ok = true;
            }
            if (smart) (*smart)->Release(smart);
            IODestroyPlugInInterface(plugin);
        }
        IOObjectRelease(service);
    }
    IOObjectRelease(it);
    return ok;
}

// MARK: Directory enumeration
#define TAKE(type, var) type var; memcpy(&var, p, sizeof var); p += sizeof var

int rs_dir_scan(const char *path, void *buffer, size_t capacity, void *context,
                void (*visit)(void *context, const rs_entry *entry)) {
    int fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return errno;
    struct attrlist wanted = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID
            | ATTR_CMN_OBJTYPE | ATTR_CMN_FLAGS | ATTR_CMN_FILEID,
        .dirattr = ATTR_DIR_MOUNTSTATUS,
        .fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE,
        .forkattr = ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_CLONEID | ATTR_CMNEXT_EXT_FLAGS,
    };
    int failure = 0;
    for (;;) {
        int count = getattrlistbulk(fd, &wanted, buffer, capacity, FSOPT_ATTR_CMN_EXTENDED);
        if (count == 0) break;
        if (count < 0) { if (errno == EINTR) continue; failure = errno; break; }
        const char *record = buffer;
        for (int i = 0; i < count; i++) {
            // Attributes are packed in bit order; absent ones take no space, so follow the returned masks.
            const char *p = record;
            TAKE(uint32_t, length);
            TAKE(attribute_set_t, got);
            rs_entry e = { .private_size = -1, .link_count = 1 };
            uint32_t error = 0;
            if (got.commonattr & ATTR_CMN_ERROR) { memcpy(&error, p, 4); p += 4; }
            if (got.commonattr & ATTR_CMN_NAME) {
                attrreference_t ref;
                memcpy(&ref, p, sizeof ref);
                e.name = p + ref.attr_dataoffset;
                p += sizeof ref;
            }
            if (got.commonattr & ATTR_CMN_DEVID) { memcpy(&e.device, p, 4); p += 4; }
            if (got.commonattr & ATTR_CMN_OBJTYPE) { memcpy(&e.type, p, 4); p += 4; }
            if (got.commonattr & ATTR_CMN_FLAGS) { memcpy(&e.bsd_flags, p, 4); p += 4; }
            if (got.commonattr & ATTR_CMN_FILEID) { memcpy(&e.file_id, p, 8); p += 8; }
            if (got.dirattr & ATTR_DIR_MOUNTSTATUS) {
                uint32_t status;
                memcpy(&status, p, 4); p += 4;
                e.mount_point = (status & DIR_MNTSTATUS_MNTPOINT) != 0;
            }
            if (got.fileattr & ATTR_FILE_LINKCOUNT) { memcpy(&e.link_count, p, 4); p += 4; }
            if (got.fileattr & ATTR_FILE_TOTALSIZE) { memcpy(&e.logical, p, 8); p += 8; }
            if (got.fileattr & ATTR_FILE_ALLOCSIZE) { memcpy(&e.allocated, p, 8); p += 8; }
            if (got.forkattr & ATTR_CMNEXT_PRIVATESIZE) { memcpy(&e.private_size, p, 8); p += 8; }
            if (got.forkattr & ATTR_CMNEXT_CLONEID) { memcpy(&e.clone_id, p, 8); p += 8; }
            if (got.forkattr & ATTR_CMNEXT_EXT_FLAGS) { memcpy(&e.ext_flags, p, 8); p += 8; }
            if (error == 0 && e.name) visit(context, &e);
            record += length;
        }
    }
    close(fd);
    return failure;
}

void rs_disable_materialization(void) {
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                   IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
}
