// Machine readings without helpers or sudo: CPU, Apple GPU, unified memory, swap, pressure, thermals, power, processes.
import Darwin
import Foundation
import IOKit
import IOKit.ps

struct SysStats {
    var cpu: Double = 0                 // 0...100, all cores
    var gpu: Int? = nil                 // 0...100, whole GPU
    var memTotal: Double = 0            // GB
    var memUsed: Double = 0
    var memApp = 0.0, memWired = 0.0, memCompressed = 0.0, memCached = 0.0
    var swapUsed: Double = 0
    var pressure = 1                    // 1 normal, 2 warning, 4 critical
    var thermal: ProcessInfo.ThermalState = .nominal
    var onBattery = false
    var batteryPct: Int? = nil
}

struct Proc { let pid: Int32, ppid: Int32, pgid: Int32, stat: String, rss: Double, cpu: Double, start: Double }

final class SystemMonitor {
    private var prevTicks: [UInt32]? = nil

    func cpuLoad() -> Double {
        var n: natural_t = 0
        var info: processor_info_array_t? = nil
        var cnt: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &cnt) == KERN_SUCCESS, let info = info else { return 0 }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(cnt) * MemoryLayout<integer_t>.stride)) }
        let ticks = (0..<Int(cnt)).map { UInt32(bitPattern: info[$0]) }
        defer { prevTicks = ticks }
        guard let prev = prevTicks, prev.count == ticks.count else { return 0 }
        var busy: UInt64 = 0, all: UInt64 = 0
        let st = Int(CPU_STATE_MAX)
        for c in 0..<Int(n) {
            for s in 0..<st {
                let d = UInt64(ticks[c * st + s] &- prev[c * st + s])
                all += d
                if s != Int(CPU_STATE_IDLE) { busy += d }
            }
        }
        return all == 0 ? 0 : Double(busy) / Double(all) * 100
    }

    func gpuUtil() -> Int? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        var best: Int? = nil
        while true {
            let e = IOIteratorNext(it)
            if e == 0 { break }
            var props: Unmanaged<CFMutableDictionary>? = nil
            if IORegistryEntryCreateCFProperties(e, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let d = props?.takeRetainedValue() as? [String: Any],
               let ps = d["PerformanceStatistics"] as? [String: Any],
               let u = (ps["Device Utilization %"] as? NSNumber)?.intValue {
                best = max(best ?? 0, u)
            }
            IOObjectRelease(e)
        }
        return best
    }

    func sysctlInt(_ name: String) -> Int? {
        var v: Int32 = 0; var sz = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &sz, nil, 0) == 0 ? Int(v) : nil
    }

    func read() -> SysStats {
        var s = SysStats()
        s.cpu = cpuLoad()
        s.gpu = gpuUtil()
        let gb = 1024.0 * 1024 * 1024
        s.memTotal = Double(ProcessInfo.processInfo.physicalMemory) / gb
        var vm = vm_statistics64()
        var c = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &vm) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &c) }
        }
        if ok == KERN_SUCCESS {
            let pg = Double(vm_kernel_page_size)
            s.memApp = Double(Int64(vm.internal_page_count) - Int64(vm.purgeable_count)) * pg / gb
            s.memWired = Double(vm.wire_count) * pg / gb
            s.memCompressed = Double(vm.compressor_page_count) * pg / gb
            s.memCached = Double(vm.external_page_count) * pg / gb
            s.memUsed = s.memApp + s.memWired + s.memCompressed
        }
        var sw = xsw_usage(); var sz = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &sz, nil, 0) == 0 { s.swapUsed = Double(sw.xsu_used) / gb }
        s.pressure = sysctlInt("kern.memorystatus_vm_pressure_level") ?? 1
        s.thermal = ProcessInfo.processInfo.thermalState
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            s.onBattery = (IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?) == kIOPSBatteryPowerValue
            if let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
                for src in list {
                    if let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
                       let cur = d[kIOPSCurrentCapacityKey] as? Int, let mx = d[kIOPSMaxCapacityKey] as? Int, mx > 0 {
                        s.batteryPct = cur * 100 / mx
                    }
                }
            }
        }
        return s
    }

    private var prevCPU: [Int32: (t: UInt64, at: Double)] = [:]
    private let ticksToNs: Double = { var i = mach_timebase_info_data_t(); mach_timebase_info(&i); return Double(i.numer) / Double(i.denom) }()

    /// Every process with its group, run state (T = stopped), memory and CPU (% of one core, like Activity Monitor),
    /// read in-process through libproc (no `ps` subprocess).
    func processes() -> [Int32: Proc] {
        let cap = Int(proc_listallpids(nil, 0)) + 128
        var pids = [Int32](repeating: 0, count: cap)
        let n = Int(proc_listallpids(&pids, Int32(cap * MemoryLayout<Int32>.size)))
        let now = ProcessInfo.processInfo.systemUptime
        let bsz = Int32(MemoryLayout<proc_bsdinfo>.size), tsz = Int32(MemoryLayout<proc_taskinfo>.size)
        var out: [Int32: Proc] = [:], prev: [Int32: (t: UInt64, at: Double)] = [:]
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var b = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, bsz) == bsz else { continue }
            var rss = 0.0, cpu = 0.0
            var t = proc_taskinfo()
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &t, tsz) == tsz {
                rss = Double(t.pti_resident_size)
                let tot = t.pti_total_user + t.pti_total_system
                if let p = prevCPU[pid], tot >= p.t, now > p.at { cpu = Double(tot - p.t) * ticksToNs / 1e9 / (now - p.at) * 100 }
                prev[pid] = (tot, now)
            }
            out[pid] = Proc(pid: pid, ppid: Int32(b.pbi_ppid), pgid: Int32(b.pbi_pgid), stat: b.pbi_status == UInt32(SSTOP) ? "T" : "R",
                            rss: rss, cpu: cpu, start: Double(b.pbi_start_tvsec) + Double(b.pbi_start_tvusec) / 1e6)
        }
        prevCPU = prev
        return out
    }
}

/// All processes descending from `root` (including it).
func processTree(_ procs: [Int32: Proc], root: Int32) -> [Proc] {
    var kids: [Int32: [Int32]] = [:]
    for p in procs.values { kids[p.ppid, default: []].append(p.pid) }
    var out: [Proc] = [], stack = [root], seen = Set<Int32>()
    while let x = stack.popLast() {
        if !seen.insert(x).inserted { continue }
        if let p = procs[x] { out.append(p) }
        stack.append(contentsOf: kids[x] ?? [])
    }
    return out
}

func procStart(_ pid: Int32) -> Double? {
    var b = proc_bsdinfo(); let sz = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, sz) == sz ? Double(b.pbi_start_tvsec) + Double(b.pbi_start_tvusec) / 1e6 : nil
}

/// Is this process still the one we were tracking? A pid can be reused (after a reboot, or much later): a process that
/// started after the job did is someone else.
func pidAlive(_ pid: Int32, startedBy t: Double? = nil) -> Bool {
    guard kill(pid, 0) == 0 || errno == EPERM else { return false }
    if let t = t, let s = procStart(pid), s > t + 5 { return false }
    return true
}
