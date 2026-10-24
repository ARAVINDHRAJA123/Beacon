// Beacon core: the job record every source writes, where state lives, the progress parser and the ETA engine.
import Foundation

enum Paths {
    static let root: URL = {
        let env = ProcessInfo.processInfo.environment["BEACON_HOME"]
        let u = env.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Beacon", isDirectory: true)
        for d in ["jobs", "logs"] { try? FileManager.default.createDirectory(at: u.appendingPathComponent(d), withIntermediateDirectories: true) }
        return u
    }()
    static var jobs: URL { root.appendingPathComponent("jobs", isDirectory: true) }
    static var logs: URL { root.appendingPathComponent("logs", isDirectory: true) }
    static var config: URL { root.appendingPathComponent("config.json") }
    static func job(_ id: String) -> URL { jobs.appendingPathComponent(id + ".json") }
}

/// One tracked task. Written as JSON in Paths.jobs by whoever owns the task (the `beacon` CLI wrapper, `beacon start/update`,
/// or the app itself for folder watches). Any program may write this file directly: it is the public integration format.
struct JobRecord: Codable, Equatable {
    var id: String
    var name: String
    var kind: String = "manual"          // run | watch | manual
    var state: String = "running"        // running | done | failed | cancelled | lost
    var pid: Int32? = nil                // the task's process (its process group for `run`)
    var wrapperPid: Int32? = nil
    var command: String? = nil
    var cwd: String? = nil
    var started: Double = Date().timeIntervalSince1970
    var updated: Double = Date().timeIntervalSince1970
    var ended: Double? = nil
    var exitCode: Int32? = nil
    var progress: Double? = nil          // 0...1, when known
    var done: Double? = nil
    var total: Double? = nil
    var unit: String? = nil
    var stage: String? = nil
    var message: String? = nil
    var etaSec: Double? = nil            // reported by the task itself (preferred over Beacon's estimate)
    var thumb: String? = nil
    var log: String? = nil
    var outDir: String? = nil
    var watchDir: String? = nil
    var watchExt: [String]? = nil

    var isActive: Bool { state == "running" }
    var fraction: Double? {
        if let p = progress { return min(max(p, 0), 1) }
        if let d = done, let t = total, t > 0 { return min(max(d / t, 0), 1) }
        return nil
    }

    static func load(_ url: URL) -> JobRecord? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(JobRecord.self, from: d)
    }
    func save() {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(self) { try? d.write(to: Paths.job(id), options: .atomic) }
    }
    static func newID(_ name: String) -> String {
        let slug = name.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(24)
        return "\(Int(Date().timeIntervalSince1970))-\(slug.isEmpty ? "job" : String(slug))-\(String(UInt32.random(in: 0...0xFFFF), radix: 16))"
    }
}

// MARK: - formatting

func fmtDuration(_ s: Double) -> String {
    let s = max(0, Int(s.rounded()))
    if s < 60 { return "\(s) s" }
    let m = s / 60
    if m < 60 { return "\(m) min" }
    let h = m / 60, mm = m % 60
    if h < 24 { return mm == 0 ? "\(h) h" : "\(h) h \(mm) min" }
    return "\(h / 24) d \(h % 24) h"
}

func fmtClock(_ t: Double) -> String {
    let f = DateFormatter()
    let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                               to: Calendar.current.startOfDay(for: Date(timeIntervalSince1970: t))).day ?? 0
    f.dateFormat = days == 0 ? "HH:mm" : (days == 1 ? "'tomorrow' HH:mm" : "EEE HH:mm")
    return f.string(from: Date(timeIntervalSince1970: t))
}

func fmtCount(_ v: Double) -> String {
    if v >= 1e9 { return String(format: "%.1fG", v / 1e9) }
    if v >= 1e6 { return String(format: "%.1fM", v / 1e6) }
    if v >= 1e4 { return String(format: "%.1fk", v / 1e3) }
    return v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
}

// MARK: - progress parser

/// Reads a task's terminal output line by line and works out how far along it is. Understands, from most to least specific:
/// explicit BEACON_* lines and TOTAL_FRAMES, Blender (Saved:/Sample/Remaining), ffmpeg (Duration + time=), tqdm bars,
/// curl's meter, "step 3/10"-style counters, and finally a bare percentage. A more specific source, once seen, wins.
final class ProgressParser {
    private(set) var frac: Double? = nil
    private(set) var done: Double? = nil
    private(set) var total: Double? = nil
    private(set) var unit: String? = nil
    private(set) var stage: String? = nil
    private(set) var message: String? = nil
    private(set) var etaSec: Double? = nil
    private(set) var thumb: String? = nil
    private(set) var outDir: String? = nil
    private(set) var changed = false

    private var level = 0                  // specificity of the source currently driving progress
    private var fixedTotal: Double? = nil  // --total or TOTAL_FRAMES
    private var saved = 0
    private var ffDuration: Double? = nil
    private var tqdmKey: String? = nil
    private var stageNo = 1
    private var lastSaved = ""

    init(total: Double? = nil, unit: String? = nil) {
        fixedTotal = total; self.total = total; self.unit = unit
        if total != nil { level = 4 }
    }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let ansi = rx("\u{1B}\\[[0-9;?]*[ -/]*[@-~]|\u{1B}\\][^\u{07}]*\u{07}|\u{1B}[()][A-Z0-9]")
    private static let bProgress = rx("^\\s*BEACON_PROGRESS\\s+([0-9.]+)")
    private static let bKV = rx("^\\s*BEACON_(TOTAL|DONE|STAGE|MSG|THUMB|ETA|UNIT)\\s+(.+?)\\s*$")
    private static let totalFrames = rx("\\bTOTAL_FRAMES\\s+(\\d+)")
    private static let blSaved = rx("(?:^|\\|\\s)Saved:\\s*'(.+?)'")
    private static let blSample = rx("\\bSample (\\d+)/(\\d+)")
    private static let blFra = rx("\\bFra:(\\d+)\\b")
    private static let blRemain = rx("Remaining:(\\d+):(\\d+(?:\\.\\d+)?)")
    private static let ffDur = rx("^\\s*Duration:\\s*(\\d+):(\\d+):(\\d+(?:\\.\\d+)?)")
    private static let ffTime = rx("\\btime=\\s*(\\d+):(\\d+):(\\d+(?:\\.\\d+)?)")
    private static let ffOutUs = rx("^out_time_us=(\\d+)")
    private static let tqdm = rx("^(.*?)\\s*(\\d{1,3})%\\|[^|]*\\|\\s*([0-9.]+[kMG]?)/([0-9.]+[kMG]?)(?:\\s*\\[[^<\\]]*<([0-9:?]+))?")
    private static let curl = rx("^\\s*(\\d{1,3})\\s+[0-9.]+[kMGT]?\\s+\\d{1,3}\\s+[0-9.]+[kMGT]?\\s+\\d+\\s+\\d+\\s+[0-9.]+[kMGT]?\\s+[0-9.]+[kMGT]?\\s+[0-9:-]+\\s+[0-9:-]+\\s+([0-9:-]+)")
    private static let bytes = rx("(?<![\\w.])([0-9.]+)\\s*([kKMGT]i?B|B)?\\s*/\\s*([0-9.]+)\\s*([kKMGT]i?B|B)\\b(?:.*?\\beta\\s+([0-9:]+)|.*?\\s((?:\\d+h)?(?:\\d+m)?\\d+s)\\s*$)?")
    private static let cargo = rx("\\]\\s+(\\d+)/(\\d+)\\b")
    private static let counter = rx("\\b(epochs?|steps?|frames?|batch(?:es)?|iter(?:ation)?s?|items?|files?|chunks?|parts?|tiles?|samples?|layers?|shards?|pages?|scenes?|shots?|takes?|lines?|tasks?|jobs?|images?|videos?|clips?|tracks?)\\b[^0-9\\n]{0,3}(\\d+)\\s*(?:/|of)\\s*(\\d+)\\b")
    private static let counterAfter = rx("\\b(\\d+)\\s*/\\s*(\\d+)\\s+(frames|steps|files|items|it|samples|tiles|images|epochs|chunks|pages)\\b")
    private static let bracket = rx("[\\[(]\\s*(\\d+)\\s*/\\s*(\\d+)\\s*[\\])]")
    private static let percent = rx("(?<![0-9.])(\\d{1,3}(?:\\.\\d+)?)\\s?%")
    private static let notProgress = rx("(cpu|gpu|mem|ram|vram|battery|loss|acc(?:uracy)?|util|load|swap|disk|temp|humidity|confidence|prob|discount|interest)\\W{0,3}[^%]{0,10}$")

    private func m(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let x = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<x.numberOfRanges).map { i in Range(x.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    private func num(_ s: String) -> Double? {
        guard let last = s.last else { return nil }
        let mul: Double = last == "k" ? 1e3 : last == "M" ? 1e6 : last == "G" ? 1e9 : 1
        return Double(mul == 1 ? s : String(s.dropLast())).map { $0 * mul }
    }

    private func hms(_ s: String) -> Double? {
        let p = s.split(separator: ":").compactMap { Double($0) }
        guard !p.isEmpty, !s.contains("?"), !s.contains("-") else { return nil }
        return p.reduce(0) { $0 * 60 + $1 }
    }

    private func bytesOf(_ v: String, _ u: String) -> Double? {
        guard let x = Double(v) else { return nil }
        let k = u.uppercased().replacingOccurrences(of: "I", with: "")
        let bin = u.contains("i")
        let base: Double = bin ? 1024 : 1000
        switch k { case "KB": return x * base; case "MB": return x * base * base; case "GB": return x * pow(base, 3); case "TB": return x * pow(base, 4); default: return x }
    }

    private func goDur(_ s: String) -> Double? {
        var t = 0.0, cur = ""
        for c in s { if c.isNumber || c == "." { cur.append(c) } else { let v = Double(cur) ?? 0; cur = ""
            switch c { case "h": t += v * 3600; case "m": t += v * 60; case "s": t += v; default: return nil } } }
        return t
    }

    /// Accept a progress reading from a source of the given specificity.
    private func set(_ lv: Int, frac f: Double? = nil, done d: Double? = nil, total t: Double? = nil, unit u: String? = nil) -> Bool {
        if lv < level { return false }
        level = lv
        if let f = f { frac = min(max(f, 0), 1); done = d; total = t ?? (fixedTotal ?? total) }
        else { done = d; total = t ?? fixedTotal ?? total; frac = nil }
        if let u = u { unit = u }
        changed = true
        return true
    }

    /// A bar that reached 100 % while the task keeps going (a model download before the real work) must not leave the job
    /// showing "100 %": the next line that isn't progress puts it back to "working, amount unknown".
    private func resetIfFinishedBar() {
        guard level < 4, let f = fraction, f >= 0.999 else { return }
        frac = nil; done = nil; total = fixedTotal; level = fixedTotal == nil ? 0 : 4; etaSec = nil; stage = nil; tqdmKey = nil; changed = true
    }

    func feed(_ raw: String) {
        let line = Self.ansi.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { return }

        if let g = m(Self.bProgress, line), let v = Double(g[1]) { _ = set(6, frac: v > 1 ? v / 100 : v); return }
        if let g = m(Self.bKV, line) {
            let v = g[2]
            switch g[1].uppercased() {
            case "TOTAL": fixedTotal = Double(v); total = fixedTotal; if level < 5 { level = 5 }
            case "DONE": _ = set(5, done: Double(v))
            case "STAGE": stage = v
            case "MSG": message = String(v.prefix(200))
            case "THUMB": thumb = v
            case "ETA": etaSec = Double(v)
            case "UNIT": unit = v
            default: break
            }
            changed = true; return
        }
        if let g = m(Self.totalFrames, line), let n = Double(g[1]) {
            if fixedTotal != nil, (done ?? 0) > 0 { stageNo += 1; stage = "stage \(stageNo)" }
            fixedTotal = n; total = n; saved = 0; done = 0; frac = nil; level = max(level, 4); unit = unit ?? "frames"; changed = true
            return
        }
        // Blender
        if let g = m(Self.blSaved, line) {
            let p = g[1]
            if p == lastSaved { return }
            lastSaved = p; saved += 1
            if [".png", ".jpg", ".jpeg", ".exr", ".tif", ".tiff", ".webp", ".bmp", ".hdr"].contains(where: { p.lowercased().hasSuffix($0) }) { thumb = p }
            outDir = (p as NSString).deletingLastPathComponent
            _ = set(4, done: Double(saved), unit: "frames")
            etaSec = nil
            return
        }
        if let g = m(Self.blSample, line), let a = Double(g[1]), let b = Double(g[2]), b > 0 {
            message = "sample \(g[1])/\(g[2])"
            if total == nil && level <= 3 { _ = set(3, frac: a / b, done: a, total: b, unit: "samples") }   // a single still: samples are the progress
            if let r = m(Self.blRemain, line), let mm = Double(r[1]), let ss = Double(r[2]), total == nil || unit == "samples" { etaSec = mm * 60 + ss }
            changed = true; return
        }
        if m(Self.blFra, line) != nil && level >= 4 { return }
        // ffmpeg
        if let g = m(Self.ffDur, line), ffDuration == nil, let h = Double(g[1]), let mi = Double(g[2]), let s = Double(g[3]) {
            ffDuration = h * 3600 + mi * 60 + s; return
        }
        if let g = m(Self.ffTime, line), let h = Double(g[1]), let mi = Double(g[2]), let s = Double(g[3]) {
            let t = h * 3600 + mi * 60 + s
            if let dur = ffDuration, dur > 0 { _ = set(3, frac: t / dur, done: t, total: dur, unit: "s") }
            message = line; changed = true; return
        }
        if let g = m(Self.ffOutUs, line), let us = Double(g[1]), let dur = ffDuration, dur > 0 { _ = set(3, frac: us / 1e6 / dur, done: us / 1e6, total: dur, unit: "s"); return }
        // tqdm: follow the first bar seen (the outer loop) until it completes
        if let g = m(Self.tqdm, line), let d = num(g[3]), let t = num(g[4]), t > 0 {
            let desc = g[1].trimmingCharacters(in: CharacterSet(charactersIn: ": ")).trimmingCharacters(in: .whitespaces)
            let key = desc + "|" + g[4]
            if tqdmKey == nil || tqdmKey == key || (frac ?? 0) >= 0.999 {
                tqdmKey = key
                if !desc.isEmpty { stage = String(desc.suffix(60)) }
                if set(3, frac: d / t, done: d, total: t, unit: "it") { etaSec = g.count > 5 ? hms(g[5]) : nil }
            }
            return
        }
        if let g = m(Self.curl, line), let p = Double(g[1]) {
            if set(3, frac: p / 100) { etaSec = hms(g[2]) }
            return
        }
        if let g = m(Self.bytes, line), let d = bytesOf(g[1], g[2].isEmpty ? g[4] : g[2]), let t = bytesOf(g[3], g[4]), t > 0, d <= t * 1.001 {
            if set(3, frac: d / t, done: d, total: t, unit: "B") {
                etaSec = g.count > 5 && !g[5].isEmpty ? hms(g[5]) : (g.count > 6 && !g[6].isEmpty ? goDur(g[6]) : nil)
            }
            return
        }
        if let g = m(Self.cargo, line), let d = Double(g[1]), let t = Double(g[2]), t > 0, d <= t {
            if set(2, frac: d / t, done: d, total: t) { etaSec = nil }
            message = String(line.prefix(200)); return
        }
        if let g = m(Self.counter, line), let d = Double(g[2]), let t = Double(g[3]), t > 0, d <= t {
            let u = g[1].lowercased()
            if set(2, frac: fixedTotal == nil ? d / t : nil, done: d, total: fixedTotal ?? t, unit: u.hasSuffix("s") ? u : u + "s") { etaSec = nil }
            message = String(line.prefix(200)); return
        }
        if let g = m(Self.counterAfter, line), let d = Double(g[1]), let t = Double(g[2]), t > 0, d <= t {
            if set(2, frac: d / t, done: d, total: t, unit: g[3]) { etaSec = nil }
            message = String(line.prefix(200)); return
        }
        if let g = m(Self.bracket, line), let d = Double(g[1]), let t = Double(g[2]), t > 1, d <= t {
            if set(2, frac: d / t, done: d, total: t) { etaSec = nil }
            message = String(line.prefix(200)); return
        }
        // a bare percentage, unless it is clearly a system or metric reading ("GPU 99%", "loss 12%")
        let ns = line as NSString
        let all = Self.percent.matches(in: line, range: NSRange(location: 0, length: ns.length))
        if let x = all.last, let v = Double(ns.substring(with: x.range(at: 1))), v <= 100 {
            let before = ns.substring(to: x.range.location)
            if Self.notProgress.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) == nil {
                if set(1, frac: v / 100) { etaSec = nil }
            }
        }
        else { resetIfFinishedBar() }
        message = String(line.prefix(200)); changed = true
    }

    func consumeChanged() -> Bool { defer { changed = false }; return changed }

    var fraction: Double? {
        if let f = frac { return f }
        if let d = done, let t = total, t > 0 { return min(d / t, 1) }
        return nil
    }
}

// MARK: - ETA engine

/// Time left from observed progress. A recent-window rate blended with the whole-run rate, so a slow first stage or a single
/// slow frame doesn't swing the estimate; the shown value is smoothed and counts down between updates. A drop in
/// progress (a new stage) restarts the estimate.
struct EtaEngine {
    private var samples: [(t: Double, p: Double)] = []
    private var shown: Double? = nil
    private var shownAt = 0.0
    private(set) var lastChange = 0.0

    mutating func add(_ p: Double, at t: Double) {
        if let last = samples.last {
            if p < last.p - 0.02 { samples.removeAll(); shown = nil }
            else if abs(p - last.p) < 1e-9 { return }
        }
        samples.append((t, p)); lastChange = t
        if samples.count > 600 { samples.removeFirst(samples.count - 600) }
    }

    /// Seconds left, or nil while there isn't enough evidence.
    mutating func estimate(now: Double) -> Double? {
        guard samples.count >= 2, let first = samples.first, let last = samples.last, last.p > first.p, last.t > first.t else { return nil }
        if last.p >= 1 { return 0 }
        let span = last.t - first.t
        let win = max(120, span * 0.3)
        let w0 = samples.first(where: { $0.t >= last.t - win }) ?? first
        let rAll = (last.p - first.p) / span
        var rate = rAll
        let inWin = samples.reduce(0) { $0 + ($1.t >= w0.t ? 1 : 0) }
        if last.t - w0.t > 20, last.p > w0.p {
            let wRecent = inWin >= 4 && last.t - w0.t >= 30 ? 0.85 : 0.5       // trust the recent pace once it's well sampled
            rate = wRecent * (last.p - w0.p) / (last.t - w0.t) + (1 - wRecent) * rAll
        }
        guard rate > 0 else { return nil }
        let raw = max(0, (1 - last.p) / rate - (now - last.t))
        if let s = shown {
            let decayed = max(0, s - (now - shownAt))
            let blended = decayed + 0.25 * (raw - decayed)
            shown = blended
        } else { shown = raw }
        shownAt = now
        return shown
    }

    var sampleCount: Int { samples.count }
    var meanInterval: Double {
        guard samples.count >= 2 else { return 0 }
        return (samples.last!.t - samples.first!.t) / Double(samples.count - 1)
    }
}
