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

struct Proc { let pid: Int32, ppid: Int32, pgid: Int32, stat: String, rss: Double, cpu: Double, command: String }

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

    /// One `ps` call: every process with its group, run state (T = stopped), memory and CPU.
    func processes() -> [Int32: Proc] {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,ppid=,pgid=,stat=,rss=,%cpu=,command="]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        var out: [Int32: Proc] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true)
            guard f.count == 7, let pid = Int32(f[0]), let pp = Int32(f[1]), let pg = Int32(f[2]) else { continue }
            out[pid] = Proc(pid: pid, ppid: pp, pgid: pg, stat: String(f[3]), rss: (Double(f[4]) ?? 0) * 1024, cpu: Double(f[5]) ?? 0, command: String(f[6]))
        }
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

func pidAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
