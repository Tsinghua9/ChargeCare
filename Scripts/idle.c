// Query only the child started by measure.sh. CPU counters are in Mach ticks.
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static struct rusage_info_v6 read_usage(pid_t pid) {
    struct rusage_info_v6 sample = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&sample) != 0) {
        perror("proc_pid_rusage"); exit(1);
    }
    return sample;
}

int main(int argc, char *argv[]) {
    if (argc != 3) return 64;
    int pid = atoi(argv[1]), seconds = atoi(argv[2]);
    if (pid < 2 || seconds < 1) return 64;
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    double tick = (double)tb.numer / tb.denom / 1e9;
    const double mib = 1024.0 * 1024;
    struct rusage_info_v6 a = read_usage(pid);
    uint64_t start = mach_absolute_time();
    sleep(seconds);
    struct rusage_info_v6 b = read_usage(pid);
    double elapsed = (mach_absolute_time()-start)*tick;
    if (a.ri_proc_start_abstime != b.ri_proc_start_abstime) return 1;
    double cpu = (b.ri_user_time - a.ri_user_time + b.ri_system_time - a.ri_system_time)*tick;
    printf("%.2f s, CPU %.3f ms (%.5f%% of one core)\n", elapsed, cpu*1000, cpu/elapsed*100);
    printf("footprint %.2f -> %.2f MiB, lifetime peak %.2f MiB, RSS %.2f -> %.2f MiB\n",
           a.ri_phys_footprint/mib, b.ri_phys_footprint/mib, b.ri_lifetime_max_phys_footprint/mib,
           a.ri_resident_size/mib, b.ri_resident_size/mib);
    printf("interrupt wakeups %llu, package idle wakeups %llu, logical writes %llu bytes\n",
           b.ri_interrupt_wkups-a.ri_interrupt_wkups, b.ri_pkg_idle_wkups-a.ri_pkg_idle_wkups,
           b.ri_logical_writes-a.ri_logical_writes);
    if (b.ri_energy_nj > a.ri_energy_nj)
        printf("ri_energy_nj delta %llu (OS estimate for this process only)\n", b.ri_energy_nj-a.ri_energy_nj);
    else printf("No measurable ri_energy_nj increment\n");
}
