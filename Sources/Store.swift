// The app's view of all work: job files, folder watches, plugin probes, live process usage, ETA, notifications, actions.
import AppKit
import Foundation
import ImageIO
import UserNotifications

struct ProbeConfig: Codable, Equatable {
    var name: String
    var command: [String]
    var interval: Double? = nil
    var cwd: String? = nil
    var pause: [String]? = nil
    var resume: [String]? = nil
}

struct BeaconConfig: Codable, Equatable {
    var probes: [ProbeConfig]? = nil
    var notifyCommand: [String]? = nil       // run on finish/fail with BEACON_EVENT, BEACON_NAME, BEACON_STATE, BEACON_DURATION, BEACON_LOG
    var keepFinishedHours: Double? = nil     // forget finished jobs after this long (default 24)
    var staleHours: Double? = nil            // a `beacon start` job with no owner pid and no update this long is lost (default 6)
    var stallMinutes: Double? = nil          // flag a job whose progress hasn't moved for this long (default: adaptive)

    static func load() -> BeaconConfig {
        guard let d = try? Data(contentsOf: Paths.config) else { return BeaconConfig() }
        return (try? JSONDecoder().decode(BeaconConfig.self, from: d)) ?? BeaconConfig()
    }
}

struct JobVM: Identifiable, Equatable {
    static func == (a: JobVM, b: JobVM) -> Bool {
        a.id == b.id && a.name == b.name && a.state == b.state && a.stalled == b.stalled && a.fraction == b.fraction && a.done == b.done
            && a.total == b.total && a.unit == b.unit && a.stage == b.stage && a.message == b.message && a.tool == b.tool
            && a.eta.map { Int($0) } == b.eta.map { Int($0) } && a.etaRange.map { Int($0.0) } == b.etaRange.map { Int($0.0) }
            && a.etaRange.map { Int($0.1) } == b.etaRange.map { Int($0.1) } && a.thumb == b.thumb && a.ended == b.ended
            && a.cpu.map { Int($0) } == b.cpu.map { Int($0) } && a.ramGB.map { Int($0 * 10) } == b.ramGB.map { Int($0 * 10) }
            && a.exitCode == b.exitCode && a.canPause == b.canPause && a.canStop == b.canStop && a.outDir == b.outDir && a.log == b.log
    }
    var id: String
    var name: String
    var source: String                       // run | watch | manual | probe name
    var isProbe = false
    var state: String                        // running | paused | done | failed | cancelled | lost
    var stalled = false
    var fraction: Double? = nil
    var done: Double? = nil
    var total: Double? = nil
    var unit: String? = nil
    var stage: String? = nil
    var message: String? = nil
    var tool: String? = nil
    var eta: Double? = nil
    var etaRange: (Double, Double)? = nil
    var started: Double = 0
    var ended: Double? = nil
    var thumb: String? = nil
    var log: String? = nil
    var outDir: String? = nil
    var command: String? = nil
    var cwd: String? = nil
    var cpu: Double? = nil
    var ramGB: Double? = nil
    var exitCode: Int32? = nil
    var canPause = false
    var canStop = false

    var active: Bool { state == "running" || state == "paused" }
    var elapsed: Double { (ended ?? Date().timeIntervalSince1970) - started }
    var etaText: String? {
        guard state == "running", let e = eta else { return nil }
        if e < 1 { return "finishing" }
        if let r = etaRange, fmtDuration(r.0) != fmtDuration(r.1) { return "about \(fmtRange(r.0, r.1)) left" }
        return "\(fmtDuration(e)) left"
    }
    /// Percent to show: a running job never claims 100 % (a finished sub-step isn't the whole job).
    var percentText: String? { fraction.map { "\(Int(((state == "running" || state == "paused") ? min($0, 0.99) : $0) * 100))%" } }
    var countText: String? {
        guard let d = done else { return nil }
        if unit == "B" {
            let f = ByteCountFormatter(); f.countStyle = .file
            return f.string(fromByteCount: Int64(d)) + (total.map { " / " + f.string(fromByteCount: Int64($0)) } ?? "")
        }
        if unit == "s" { return fmtDuration(d) + (total.map { " / " + fmtDuration($0) } ?? "") }
        let u = unit.map { " \($0)" } ?? ""
        if let t = total { return "\(fmtCount(d)) / \(fmtCount(t))\(u)" }
        return "\(fmtCount(d))\(u)"
    }
}

/// Machine readings live apart from the jobs, so a CPU/GPU tick only redraws the meters, not every job card.
final class SysModel: ObservableObject {
    @Published var sys = SysStats()
    @Published var cpuHist: [Double] = []
    @Published var gpuHist: [Double] = []
}

final class Store: ObservableObject {
    let sysModel = SysModel()
    var windowVisible = true                    // set by the app: when hidden and idle, read the machine less often
    @Published var jobs: [JobVM] = []
    @Published var finished: [JobVM] = []
    @Published var queued: [(probe: String, name: String)] = []
    @Published var thumbs: [String: NSImage] = [:]
    @Published var probeErrors: [String: String] = [:]
    @Published var probePaused: [String: Bool] = [:]
    @Published var pinned: String? = UserDefaults.standard.string(forKey: "pinned")

    var onChange: (() -> Void)?

    private let q = DispatchQueue(label: "beacon.store")
    private let monitor = SystemMonitor()
    private var config = BeaconConfig.load()
    private var configMTime = Date.distantPast
    private var recs: [String: (rec: JobRecord, mtime: Date)] = [:]
    private var engines: [String: EtaEngine] = [:]
    private var lastState: [String: String] = [:]
    private var stallNotified = Set<String>()
    private var procs: [Int32: Proc] = [:]
    private var watchCounts: [String: (n: Int, newest: String?)] = [:]
    private var probeOut: [String: (jobs: [JobVM], queued: [String], at: Double)] = [:]
    private var probeBusy = Set<String>()
    private var probeStale = Set<String>()
    private var probeLastTry: [String: Double] = [:]
    private var probeFinished: [JobVM] = []
    private var thumbKey: [String: String] = [:]
    private var tickN = 0
    private var timer: DispatchSourceTimer?

    private var sleeps: [(from: Double, to: Double)] = []
    private var sleptAt: Double? = nil

    /// Seconds the machine was awake between two wall-clock times (nothing runs while it sleeps).
    func awake(from a: Double, to b: Double) -> Double {
        var t = b - a
        for s in sleeps where s.to > a && s.from < b { t -= min(b, s.to) - max(a, s.from) }
        return max(0, t)
    }

    func start() {
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            self?.q.async { self?.sleptAt = Date().timeIntervalSince1970 }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.q.async {
                guard let self = self, let a = self.sleptAt else { return }
                let b = Date().timeIntervalSince1970
                self.sleeps.append((a, b)); self.sleeps = Array(self.sleeps.suffix(50)); self.sleptAt = nil
                for k in self.engines.keys { self.engines[k]?.shift(by: b - a) }
            }
        }
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(150))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume(); timer = t
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func setPinned(_ id: String?) {
        pinned = (pinned == id) ? nil : id
        UserDefaults.standard.set(pinned, forKey: "pinned")
    }

    var primary: JobVM? {
        if let p = pinned, let j = jobs.first(where: { $0.id == p }) { return j }
        return jobs.first
    }

    // MARK: tick

    private var slowTicks: [(at: Double, ms: Int)] = []

    private func tick() {
        let t0 = ProcessInfo.processInfo.systemUptime
        defer {
            let ms = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
            if ms > 250 { slowTicks.append((Date().timeIntervalSince1970, ms)); slowTicks = Array(slowTicks.suffix(20)) }
        }
        tickN += 1
        let now = Date().timeIntervalSince1970
        if tickN % 5 == 1 { reloadConfig() }
        let busy = recs.values.contains { $0.rec.state == "running" } || !probeOut.isEmpty
        let every = busy ? 2 : (windowVisible ? 3 : 10)        // idle and hidden: barely wake up
        if tickN % every == 1 || procs.isEmpty {
            procs = monitor.processes()
            let s = monitor.read()
            let m = sysModel
            DispatchQueue.main.async {
                m.sys = s
                m.cpuHist = Array((m.cpuHist + [s.cpu]).suffix(150))
                m.gpuHist = Array((m.gpuHist + [Double(s.gpu ?? 0)]).suffix(150))
            }
        }
        scanJobFiles()
        runProbes(now)

        var vms: [JobVM] = []
        var done: [JobVM] = []
        for (id, entry) in recs {
            var r = entry.rec
            var vm = JobVM(id: id, name: r.name, source: r.kind, state: r.state)
            vm.started = r.started; vm.ended = r.ended; vm.log = r.log; vm.outDir = r.outDir; vm.command = r.command; vm.cwd = r.cwd
            vm.exitCode = r.exitCode; vm.unit = r.unit; vm.stage = r.stage; vm.message = r.message; vm.thumb = r.thumb
            vm.done = r.done; vm.total = r.total

            // folder watches: the app counts the files
            if let dir = r.watchDir, r.state == "running", tickN % 2 == 1 || watchCounts[id] == nil {
                // a relative folder means relative to where the job was started, never to the app's own folder
                let abs = dir.hasPrefix("/") ? dir : ((r.cwd ?? NSHomeDirectory()) as NSString).appendingPathComponent(dir)
                watchCounts[id] = countFiles((abs as NSString).standardizingPath, ext: r.watchExt)
            }
            if let wc = watchCounts[id], r.watchDir != nil {
                if r.kind == "watch" || r.fraction == nil {
                    vm.done = Double(wc.n); vm.total = r.total
                    if r.kind == "watch" { r.done = Double(wc.n) }
                }
                if vm.thumb == nil || r.kind == "watch" { vm.thumb = wc.newest ?? vm.thumb }
            }

            // a wrapped command that writes files into a folder named on its command line (renders, exports): count what
            // it has written since it started, so "TOTAL_FRAMES 780" with silent frame writes still shows progress and a preview
            if r.kind == "run", r.watchDir == nil, r.state == "running", (vm.done ?? 0) == 0 || vm.thumb == nil {
                if tickN % 3 == 1 || autoOut[id] == nil { autoOut[id] = detectOutput(r) }
                if let a = autoOut[id], a.n > 0 {
                    if (vm.done ?? 0) == 0, r.progress == nil, vm.total != nil { vm.done = Double(a.n); vm.outDir = a.dir }
                    if vm.thumb == nil { vm.thumb = a.newest }
                    vm.outDir = vm.outDir ?? a.dir
                }
            }

            // liveness: a task whose owner is gone is lost; a stopped process group is paused
            if r.state == "running" {
                switch r.kind {
                case "run":
                    if let w = r.wrapperPid, !pidAlive(w, startedBy: r.started) { r.state = "lost"; r.ended = now; r.message = "the beacon wrapper stopped unexpectedly"; r.save() }
                case "watch":
                    if let t = r.total, Double(watchCounts[id]?.n ?? 0) >= t { r.state = "done"; r.ended = now; r.done = t; r.save() }
                    else if let p = r.pid, !pidAlive(p, startedBy: r.started) {
                        let n = watchCounts[id]?.n ?? 0
                        r.state = "failed"; r.ended = now; r.message = "process ended at \(n) of \(fmtCount(r.total ?? 0)) files"; r.save()
                    }
                default:
                    if let p = r.pid, !pidAlive(p, startedBy: r.started) { r.state = "lost"; r.ended = now; r.message = "process \(p) ended without reporting"; r.save() }
                    else if r.pid == nil, now - r.updated > (config.staleHours ?? 6) * 3600 {
                        // nothing owns it and nothing has reported: a script that died or forgot `beacon finish`
                        r.state = "lost"; r.ended = now; r.message = "no update for \(Int(config.staleHours ?? 6)) h"; r.save()
                    }
                }
                recs[id]?.rec = r
                vm.state = r.state; vm.ended = r.ended; vm.message = r.message
            }
            if let pid = r.pid, vm.state == "running" {
                let tree = r.kind == "run" ? procs.values.filter { $0.pgid == pid } + processTree(procs, root: pid).filter { $0.pgid != pid }
                                           : processTree(procs, root: pid)
                if !tree.isEmpty {
                    vm.cpu = tree.reduce(0) { $0 + $1.cpu }            // % of one core, like Activity Monitor
                    vm.ramGB = tree.reduce(0) { $0 + $1.rss } / 1_073_741_824
                }
                if let main = procs[pid], main.stat.contains("T") { vm.state = "paused" }
                vm.canPause = true; vm.canStop = true
            }
            vm.fraction = r.fraction ?? ((vm.done != nil && (vm.total ?? 0) > 0) ? min(1, vm.done! / vm.total!) : nil)
            if vm.state == "done" && vm.fraction != nil { vm.fraction = 1 }

            // time left: the task's own estimate if it gives one, else ours
            if vm.state == "running" || vm.state == "paused" {
                var e = engines[id] ?? EtaEngine()
                if let f = vm.fraction { e.add(f, at: r.kind == "watch" ? now : max(r.updated, r.started)) }
                let ours = e.estimate(now: now)
                engines[id] = e
                if let own = r.etaSec { let at = r.etaAt ?? r.updated; vm.eta = max(0, own - awake(from: at, to: now)) }
                else { vm.eta = ours; vm.etaRange = e.range(now: now) }
                if vm.state == "paused" { vm.eta = nil }
                // a step-counted job reports milestones minutes apart: judge it on its last sign of life (any update,
                // stage or message included) and never on fewer than 3 readings
                let manual = r.kind != "watch" && r.pid == nil
                let alive = manual ? max(e.lastChange, r.updated) : e.lastChange
                let limit = (config.stallMinutes.map { $0 * 60 }) ?? max(manual ? 1800 : 600, e.meanInterval * 10)
                vm.stalled = vm.state == "running" && vm.fraction != nil && e.sampleCount >= (manual ? 3 : 2) && now - alive > limit
                vms.append(vm)
            } else {
                engines[id] = nil
                done.append(vm)
            }
        }

        // probes
        for (name, out) in probeOut {
            for var j in out.jobs {
                j.source = name
                var e = engines[j.id] ?? EtaEngine()
                if let f = j.fraction { e.add(f, at: now) }
                let ours = e.estimate(now: now); engines[j.id] = e
                if j.eta == nil { j.eta = ours }
                if probePaused[name] == true { j.state = "paused"; j.eta = nil }
                if probeStale.contains(name) { j.message = "status unavailable: last known state"; j.eta = nil }
                vms.append(j)
            }
        }
        let liveProbeIDs = Set(probeOut.values.flatMap { $0.jobs.map(\.id) })
        for (id, st) in lastState where id.hasPrefix("probe:") && !liveProbeIDs.contains(id) && (st == "running" || st == "paused") {
            if let last = lastProbeVM[id] {
                var f = last; f.state = "ended"; f.ended = now; f.eta = nil   // the plugin stopped listing it: we don't know how it went
                probeFinished.insert(f, at: 0); probeFinished = Array(probeFinished.prefix(20))
                notify(f, event: "finished")
            }
            lastState[id] = "done"; engines[id] = nil
        }
        for j in vms where j.isProbe { lastProbeVM[j.id] = j }

        // notifications on state changes
        for j in vms + done {
            let prev = lastState[j.id]
            if (prev == "running" || prev == "paused"), !j.active { notify(j, event: j.state) }
            if j.stalled && !stallNotified.contains(j.id) { stallNotified.insert(j.id); notify(j, event: "stalled") }
            if !j.stalled { stallNotified.remove(j.id) }
            lastState[j.id] = j.stalled ? "running" : j.state
        }

        // forget old finished jobs
        let keep = (config.keepFinishedHours ?? 24) * 3600
        for j in done where (j.ended ?? j.started) < now - keep {
            try? FileManager.default.removeItem(at: Paths.job(j.id))
            if let l = j.log, l.hasPrefix(Paths.logs.path) { try? FileManager.default.removeItem(atPath: l) }
            recs[j.id] = nil; autoOut[j.id] = nil; thumbKey[j.id] = nil; lastState[j.id] = nil; stallNotified.remove(j.id)
        }

        vms.sort { a, b in
            if (a.state == "running") != (b.state == "running") { return a.state == "running" }
            if (a.fraction != nil) != (b.fraction != nil) { return a.fraction != nil }
            return a.started < b.started
        }
        let fin = (done.filter { (($0.ended ?? 0) > now - keep) } + probeFinished).sorted { ($0.ended ?? 0) > ($1.ended ?? 0) }
        let queuedNow = probeOut.sorted { $0.key < $1.key }.flatMap { k, v in v.queued.map { (probe: k, name: $0) } }

        // thumbnails: decoded small, off the main thread, only when the file changed
        let activeIDs = Set(vms.map(\.id) + fin.map(\.id))
        var newThumbs: [String: NSImage] = [:]
        for j in vms where j.thumb != nil {
            let p = j.thumb!
            let key = p + "|" + String((try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
            if thumbKey[j.id] != key, let img = loadThumb(p, max: 760) { newThumbs[j.id] = img; thumbKey[j.id] = key }
        }
        for k in thumbKey.keys where !activeIDs.contains(k) { thumbKey[k] = nil }

        writeStatus(vms, fin, queuedNow, now)

        DispatchQueue.main.async {
            if self.jobs != vms { self.jobs = vms }
            if self.finished != fin { self.finished = Array(fin.prefix(30)) }
            if !(self.queued.map { $0.probe + $0.name } == queuedNow.map { $0.probe + $0.name }) { self.queued = queuedNow }
            if !newThumbs.isEmpty { self.thumbs.merge(newThumbs) { $1 } }
            for k in self.thumbs.keys where !activeIDs.contains(k) { self.thumbs[k] = nil }
            self.onChange?()
        }
    }

    private var lastProbeVM: [String: JobVM] = [:]
    private var lastStatus = Data()

    /// Paths.root/status.json: everything the window shows, for other tools (`beacon status`, scripts, bots).
    private func writeStatus(_ vms: [JobVM], _ fin: [JobVM], _ queued: [(probe: String, name: String)], _ now: Double) {
        func j(_ v: JobVM) -> [String: Any] {
            var d: [String: Any] = ["id": v.id, "name": v.name, "source": v.source, "state": v.stalled ? "stalled" : v.state, "started": v.started,
                                    "elapsed_sec": Int(v.elapsed)]
            if let f = v.fraction { d["progress"] = (f * 1000).rounded() / 1000 }
            if let e = v.eta { d["eta_sec"] = Int(e); d["finish_at"] = Int(now + e) }
            if let x = v.done { d["done"] = x }; if let x = v.total { d["total"] = x }; if let x = v.unit { d["unit"] = x }
            if let x = v.stage { d["stage"] = x }; if let x = v.message { d["message"] = x }; if let x = v.thumb { d["thumb"] = x }
            if let x = v.ended { d["ended"] = x }; if let x = v.exitCode { d["exit_code"] = x }
            if let x = v.cpu { d["cpu_pct"] = Int(x) }; if let x = v.ramGB { d["ram_gb"] = (x * 10).rounded() / 10 }
            return d
        }
        var o: [String: Any] = ["jobs": vms.map(j), "finished": fin.prefix(10).map(j), "queued": queued.map { ["source": $0.probe, "name": $0.name] }]
        let slow = slowTicks.filter { $0.at > now - 600 }
        if !slow.isEmpty { o["slow_ticks_ms"] = slow.map(\.ms) }            // self-diagnostics: refreshes that took > 250 ms
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), d != lastStatus else { return }
        lastStatus = d
        try? d.write(to: Paths.root.appendingPathComponent("status.json"), options: .atomic)
    }
    private var autoOut: [String: (dir: String, n: Int, newest: String?)] = [:]
    /// Output we count automatically: frames, images, video and audio (not logs, configs or checkpoints).
    static let mediaExt: Set<String> = ["png", "jpg", "jpeg", "exr", "tif", "tiff", "webp", "hdr", "bmp", "heic", "dpx", "gif",
                                        "mp4", "mov", "mkv", "webm", "wav", "flac", "mp3", "m4a", "aac", "ogg"]

    private func detectOutput(_ r: JobRecord) -> (dir: String, n: Int, newest: String?)? {
        guard let cmd = r.command else { return nil }
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var cands = Set<String>()
        for raw in cmd.split(whereSeparator: { $0 == " " || $0 == "=" }) {
            var t = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            if t.isEmpty || t.hasPrefix("-") { continue }
            t = (t as NSString).expandingTildeInPath
            if !t.hasPrefix("/"), let cwd = r.cwd { t = (cwd as NSString).appendingPathComponent(t) }
            t = (t as NSString).standardizingPath
            var isDir: ObjCBool = false
            for c in [t, (t as NSString).deletingLastPathComponent] where c != "/" && c != home && c != r.cwd && c.count > 1 {
                if fm.fileExists(atPath: c, isDirectory: &isDir), isDir.boolValue { cands.insert(c) }
            }
        }
        var best: (dir: String, n: Int, newest: String?)? = nil
        let since = r.started - 2
        for d in cands {
            guard let names = try? fm.contentsOfDirectory(atPath: d), names.count < 20000 else { continue }
            var n = 0; var newest: (String, Double)? = nil
            for f in names where !f.hasPrefix(".") {
                let p = (d as NSString).appendingPathComponent(f)
                guard Self.mediaExt.contains((f as NSString).pathExtension.lowercased()),
                      let at = try? fm.attributesOfItem(atPath: p), (at[.type] as? FileAttributeType) == .typeRegular,
                      let m = (at[.modificationDate] as? Date)?.timeIntervalSince1970, m >= since else { continue }
                n += 1
                let e = (f as NSString).pathExtension.lowercased()
                if ["png", "jpg", "jpeg", "webp", "tif", "tiff", "heic", "bmp"].contains(e), newest == nil || m > newest!.1 { newest = (p, m) }
            }
            if n > (best?.n ?? 0) { best = (d, n, newest?.0) }
        }
        return best
    }

    private func reloadConfig() {
        let m = (try? FileManager.default.attributesOfItem(atPath: Paths.config.path)[.modificationDate] as? Date) ?? .distantPast
        if m != configMTime { configMTime = m; config = BeaconConfig.load() }
    }

    private func scanJobFiles() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: Paths.jobs, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var seen = Set<String>()
        for u in urls where u.pathExtension == "json" {
            let id = u.deletingPathExtension().lastPathComponent
            seen.insert(id)
            let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if let have = recs[id], have.mtime == m { continue }
            if var r = JobRecord.load(u) { r.id = id; recs[id] = (r, m) }
        }
        for id in recs.keys where !seen.contains(id) { recs[id] = nil; engines[id] = nil; watchCounts[id] = nil; autoOut[id] = nil; thumbKey[id] = nil; lastState[id] = nil; stallNotified.remove(id) }
    }

    private func countFiles(_ dir: String, ext: [String]?) -> (n: Int, newest: String?) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return (0, nil) }
        let allowed = Set(ext ?? [])
        let images: Set<String> = ["png", "jpg", "jpeg", "exr", "tif", "tiff", "webp", "hdr", "bmp", "heic"]
        var n = 0, all = 0; var newest: String? = nil
        for f in names where !f.hasPrefix(".") {
            let e = (f as NSString).pathExtension.lowercased()
            if !allowed.isEmpty && !allowed.contains(e) { continue }
            all += 1
            // with no --ext, count media (frames, audio, video) so a results.json or log beside them isn't a unit of work
            if allowed.isEmpty && !Store.mediaExt.contains(e) { continue }
            n += 1
            if images.contains(e) && e != "exr" && e != "hdr", newest == nil || f.localizedStandardCompare(newest!) == .orderedDescending { newest = f }
        }
        if allowed.isEmpty && n == 0 { n = all }                     // a folder of other files: count them all
        return (n, newest.map { (dir as NSString).appendingPathComponent($0) })
    }

    // MARK: probes

    private func runProbes(_ now: Double) {
        for p in config.probes ?? [] {
            let iv = max(1, p.interval ?? 3)
            if probeBusy.contains(p.name) { continue }
            if let last = probeLastTry[p.name], now - last < (probeStale.contains(p.name) || probeErrors[p.name] != nil ? max(iv, 10) : iv) { continue }
            probeLastTry[p.name] = now
            probeBusy.insert(p.name)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let r = Self.execProbe(p)
                self?.q.async {
                    guard let self = self else { return }
                    self.probeBusy.remove(p.name)
                    switch r {
                    case .success(let out):
                        self.probeStale.remove(p.name)
                        self.probeOut[p.name] = (out.jobs, out.queued, Date().timeIntervalSince1970)
                        DispatchQueue.main.async { self.probeErrors[p.name] = nil; self.probePaused[p.name] = out.paused }
                    case .failure(let e):
                        // keep showing what we last knew (marked as unavailable), don't treat it as finished
                        if let old = self.probeOut[p.name] {
                            if Date().timeIntervalSince1970 - old.at > 300 { self.probeOut[p.name] = nil }
                            else { self.probeOut[p.name] = (old.jobs, old.queued, old.at); self.probeStale.insert(p.name) }
                        }
                        DispatchQueue.main.async { self.probeErrors[p.name] = e.msg }
                    }
                }
            }
        }
        let names = Set((config.probes ?? []).map(\.name))
        for k in probeOut.keys where !names.contains(k) { probeOut[k] = nil }
    }

    struct ProbeErr: Error { let msg: String }

    static func execProbe(_ p: ProbeConfig) -> Result<(jobs: [JobVM], queued: [String], paused: Bool), ProbeErr> {
        guard let exe = p.command.first else { return .failure(ProbeErr(msg: "empty command")) }
        let pr = Process()
        pr.executableURL = URL(fileURLWithPath: (exe as NSString).expandingTildeInPath)
        pr.arguments = Array(p.command.dropFirst()).map { ($0 as NSString).expandingTildeInPath }
        if let c = p.cwd { pr.currentDirectoryURL = URL(fileURLWithPath: (c as NSString).expandingTildeInPath) }
        let out = Pipe(); pr.standardOutput = out; pr.standardError = FileHandle.nullDevice
        do { try pr.run() } catch { return .failure(ProbeErr(msg: "can't run \(exe): \(error.localizedDescription)")) }
        let killer = DispatchWorkItem { if pr.isRunning { pr.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        pr.waitUntilExit(); killer.cancel()
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(ProbeErr(msg: "probe printed no JSON (exit \(pr.terminationStatus))"))
        }
        var jobs: [JobVM] = []
        for (i, d) in ((obj["jobs"] as? [[String: Any]]) ?? []).enumerated() {
            let n = { (k: String) -> Double? in (d[k] as? NSNumber)?.doubleValue }
            let s = { (k: String) -> String? in (d[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            let name = s("name") ?? s("task") ?? "job \(i + 1)"
            var vm = JobVM(id: "probe:\(p.name):\(name)", name: name, source: p.name, isProbe: true, state: s("state") ?? "running")
            vm.done = n("done") ?? n("frames"); vm.total = n("total") ?? n("frames_total")
            if let pr = n("progress") { vm.fraction = pr > 1 ? pr / 100 : pr }
            else if let d0 = vm.done, let t = vm.total, t > 0 { vm.fraction = min(1, d0 / t) }
            vm.unit = s("unit") ?? ((d["frames"] != nil) ? "frames" : nil)
            vm.eta = n("eta_sec") ?? n("eta_min").map { $0 * 60 }
            vm.stage = s("stage"); vm.message = s("message") ?? s("detail"); vm.tool = s("tool")
            vm.thumb = s("thumb"); vm.log = s("log"); vm.outDir = s("out_dir_path") ?? s("out_dir").flatMap { $0.hasPrefix("/") ? $0 : nil }
            vm.ramGB = n("ram_gb"); vm.cpu = n("cpu_pct")
            if let st = s("started") {
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
                vm.started = f.date(from: st)?.timeIntervalSince1970 ?? Double(st) ?? Date().timeIntervalSince1970
            } else if let st = n("started") { vm.started = st }
            else if let el = n("elapsed_min") { vm.started = Date().timeIntervalSince1970 - el * 60 }
            else { vm.started = Date().timeIntervalSince1970 }
            vm.canPause = p.pause != nil
            jobs.append(vm)
        }
        let queued = (obj["queued"] as? [Any] ?? []).compactMap { ($0 as? String) ?? (($0 as? [String: Any])?["name"] as? String) }
        return .success((jobs, queued, (obj["paused"] as? Bool) ?? false))
    }

    // MARK: actions

    private func runDetached(_ cmd: [String], cwd: String?) {
        guard let exe = cmd.first else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: (exe as NSString).expandingTildeInPath)
        p.arguments = Array(cmd.dropFirst())
        if let c = cwd { p.currentDirectoryURL = URL(fileURLWithPath: (c as NSString).expandingTildeInPath) }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { [weak self] _ in self?.q.async { self?.probeLastTry.removeAll() } }
        try? p.run()
    }

    private func signal(_ j: JobVM, _ sig: Int32) {
        q.async {
            guard let r = self.recs[j.id]?.rec, let pid = r.pid else { return }
            if r.kind == "run" { kill(-pid, sig) } else { kill(pid, sig) }
        }
    }

    func setPaused(_ j: JobVM, _ on: Bool) {
        if j.isProbe {
            guard let p = (config.probes ?? []).first(where: { $0.name == j.source }), let c = on ? p.pause : p.resume else { return }
            DispatchQueue.main.async { self.probePaused[p.name] = on }
            runDetached(c, cwd: p.cwd)
        } else {
            signal(j, on ? SIGSTOP : SIGCONT)
        }
    }

    func stop(_ j: JobVM) {
        signal(j, SIGCONT)
        q.async {                                       // through the wrapper, so it records "cancelled" (it forwards to the task)
            if let r = self.recs[j.id]?.rec, r.kind == "run", let w = r.wrapperPid, pidAlive(w) { kill(w, SIGINT) } else { self.signal(j, SIGINT) }
        }
        q.asyncAfter(deadline: .now() + 6) { if let p = self.recs[j.id]?.rec.pid, pidAlive(p) { self.signal(j, SIGTERM) } }
        q.asyncAfter(deadline: .now() + 15) { if let p = self.recs[j.id]?.rec.pid, pidAlive(p) { self.signal(j, SIGKILL) } }
    }

    func dismiss(_ j: JobVM) {
        q.async {
            if j.isProbe { self.probeFinished.removeAll { $0.id == j.id } }
            else if let r = self.recs[j.id]?.rec, r.state != "running" {
                try? FileManager.default.removeItem(at: Paths.job(j.id))
                if let l = r.log, l.hasPrefix(Paths.logs.path) { try? FileManager.default.removeItem(atPath: l) }
                self.recs[j.id] = nil
            }
        }
    }

    func clearFinished() { for j in finished { dismiss(j) } }

    func probePauseAvailable(_ name: String) -> Bool { (config.probes ?? []).first { $0.name == name }?.pause != nil }
    var probeNames: [String] { (config.probes ?? []).map(\.name) }

    // MARK: notifications

    private func notify(_ j: JobVM, event: String) {
        guard UserDefaults.standard.object(forKey: "notify") as? Bool ?? true else { return }
        let title: String, body: String
        switch event {
        case "done": title = "✓ \(j.name)"; body = "Finished in \(fmtDuration(j.elapsed))."
        case "finished": title = "\(j.name)"; body = "No longer running (reported by \(j.source))."
        case "failed": title = "✕ \(j.name) failed"; body = j.exitCode.map { "Exit code \($0) after \(fmtDuration(j.elapsed))." } ?? (j.message ?? "")
        case "cancelled": title = "\(j.name) stopped"; body = "Cancelled after \(fmtDuration(j.elapsed))."
        case "lost": title = "? \(j.name)"; body = j.message ?? "Lost track of this job."
        case "stalled": title = "⚠︎ \(j.name) looks stuck"; body = "No progress for a while" + (j.fraction.map { String(format: " (at %.0f%%)", $0 * 100) } ?? "") + "."
        default: return
        }
        let c = UNMutableNotificationContent(); c.title = title; c.body = body
        if UserDefaults.standard.object(forKey: "notifySound") as? Bool ?? true { c.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: j.id + event, content: c, trigger: nil)) { err in
            if err != nil {                                     // not allowed or no bundle: fall back to AppleScript
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", "display notification \(Self.asq(body)) with title \(Self.asq(title))"]
                try? p.run()
            }
        }
        if let cmd = config.notifyCommand, let exe = cmd.first {
            let p = Process(); p.executableURL = URL(fileURLWithPath: (exe as NSString).expandingTildeInPath); p.arguments = Array(cmd.dropFirst())
            var env = ProcessInfo.processInfo.environment
            env["BEACON_EVENT"] = event; env["BEACON_NAME"] = j.name; env["BEACON_STATE"] = j.state; env["BEACON_ID"] = j.id
            env["BEACON_DURATION"] = String(Int(j.elapsed)); env["BEACON_LOG"] = j.log ?? ""; env["BEACON_EXIT"] = j.exitCode.map(String.init) ?? ""
            p.environment = env; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run()
        }
    }

    private static func asq(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
}

func loadThumb(_ path: String, max px: Int) -> NSImage? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: px,
                                 kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
}
