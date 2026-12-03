#!/usr/bin/env python3
"""energy.py <pid> <out.csv> [interval s, 0.5] — 2d fast-core try: the process's CPU energy and core placement without
root (powermetrics needs sudo). Polls proc_pid_rusage(pid, RUSAGE_INFO_V6) until the pid ends (or it is killed); one row
per poll: wall s, cpu ns (user + system), P-core cpu ns, cycles, P-cycles, energy nJ, P-energy nJ.
bench_1439_read.py reads the rows nearest the input block's ends and the rest window's (energy mJ per s, P share)."""
import ctypes, ctypes.util, sys, time, os
FIELDS = ("user_time system_time pkg_idle_wkups interrupt_wkups pageins wired_size resident_size phys_footprint "
          "proc_start_abstime proc_exit_abstime child_user_time child_system_time child_pkg_idle_wkups "
          "child_interrupt_wkups child_pageins child_elapsed_abstime diskio_bytesread diskio_byteswritten "
          "cpu_time_qos_default cpu_time_qos_maintenance cpu_time_qos_background cpu_time_qos_utility "
          "cpu_time_qos_legacy cpu_time_qos_user_initiated cpu_time_qos_user_interactive billed_system_time "
          "serviced_system_time logical_writes lifetime_max_phys_footprint instructions cycles billed_energy "
          "serviced_energy interval_max_phys_footprint runnable_time flags user_ptime system_ptime pinstructions "
          "pcycles energy_nj penergy_nj secure_time_in_system secure_ptime_in_system neural_footprint "
          "lifetime_max_neural_footprint interval_max_neural_footprint conclave_footprint page_wait_time_mach "
          "page_cache_hits").split()
class RU(ctypes.Structure):
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(f, ctypes.c_uint64) for f in FIELDS] + [("reserved", ctypes.c_uint64 * 6)]
class TB(ctypes.Structure): _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]
libc = ctypes.CDLL(ctypes.util.find_library("c"))
tb = TB(); libc.mach_timebase_info(ctypes.byref(tb)); k = tb.numer / tb.denom   # rusage times are mach units
def read(pid):
    r = RU()
    return r if libc.proc_pid_rusage(int(pid), 6, ctypes.byref(r)) == 0 else None
if __name__ == "__main__":
    pid, out = sys.argv[1], sys.argv[2]; dt = float(sys.argv[3]) if len(sys.argv) > 3 else 0.5
    with open(out, "w") as f:
        f.write("wall_s,cpu_ns,pcpu_ns,cycles,pcycles,energy_nj,penergy_nj\n")
        while True:
            r = read(pid)
            if r is None: break
            f.write("%.3f,%d,%d,%d,%d,%d,%d\n" % (time.time(), (r.user_time + r.system_time) * k, (r.user_ptime + r.system_ptime) * k,
                                                 r.cycles, r.pcycles, r.energy_nj, r.penergy_nj)); f.flush()
            time.sleep(dt)
