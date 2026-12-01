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
    var etaAt: Double? = nil             // when etaSec was reported (it counts down from then, not from the last log line)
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

/// "20–35 min", "1–2 h", "50 min – 1 h 10 min"
func fmtRange(_ a: Double, _ b: Double) -> String {
    let lo = Int(a.rounded()), hi = Int(b.rounded())
    if hi < 3600 && lo >= 60 { return "\(lo / 60)–\(hi / 60) min" }
    if lo >= 3600 && hi < 86400 && lo % 3600 < 300 && hi % 3600 < 300 { return "\(lo / 3600)–\(hi / 3600) h" }
    return "\(fmtDuration(a)) – \(fmtDuration(b))"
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
/// explicit BEACON_* lines and TOTAL_FRAMES; Blender; ffmpeg; HandBrake; Docker/Ollama layered pulls; yt-dlp, aria2, rsync,
/// curl, pip/rich byte bars; tqdm and Keras bars; build counters ("[3/10]", "] 120/300", "step 3 of 10"); a bare percentage.
/// A more specific source wins, but it can be taken over when it has finished or gone quiet (a new stage, the next epoch).
final class ProgressParser {
    private(set) var frac: Double? = nil
    private(set) var done: Double? = nil
    private(set) var total: Double? = nil
    private(set) var unit: String? = nil
    private(set) var stage: String? = nil
    private(set) var message: String? = nil
    private(set) var etaSec: Double? = nil { didSet { etaAt = etaSec == nil ? nil : Date().timeIntervalSince1970 } }
    private(set) var etaAt: Double? = nil
    private(set) var thumb: String? = nil
    private(set) var outDir: String? = nil
    private(set) var changed = false

    private var level = 0                  // specificity of the source currently driving progress
    private var levelLine = 0              // line number when that source last moved
    private var lineNo = 0
    private var fixedTotal: Double? = nil  // --total or TOTAL_FRAMES
    private var saved = 0
    private var ffDuration: Double? = nil
    private var tqdmKey: String? = nil
    private var tqdmLine = 0
    private var tqdmRuns = 1
    private var lastTqdmDone = 0.0
    private var stageNo = 1
    private var lastSaved = ""
    private var layers: [String: (done: Double, total: Double)] = [:]   // docker / ollama pulls, by layer id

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
    private static let handbrake = rx("task (\\d+) of (\\d+),\\s*([0-9.]+)\\s*%(?:.*?ETA\\s*(\\d+)h(\\d+)m(\\d+)s)?")
    private static let layerPull = rx("^([0-9a-f]{12}):\\s+(Downloading|Extracting)\\s+\\[[^\\]]*\\]\\s+([0-9.]+)\\s*([kKMGT]?B)/([0-9.]+)\\s*([kKMGT]?B)")
    private static let layerDone = rx("^([0-9a-f]{12}):\\s+(Pull complete|Download complete|Already exists)")
    private static let ollama = rx("pulling ([0-9a-f]{6,})[^0-9]*?(?:\\d+%.*?)?([0-9.]+)\\s*([kKMGT]i?B)\\s*/\\s*([0-9.]+)\\s*([kKMGT]i?B)(?:.*?\\s((?:\\d+h)?(?:\\d+m)?\\d+s)\\s*$)?")
    private static let ytdlp = rx("\\[download\\]\\s+([0-9.]+)%\\s+of\\s+~?\\s*([0-9.]+)\\s*([kKMGT]i?B)(?:.*?ETA\\s+([0-9:]+))?")
    private static let aria2 = rx("\\[#\\w+\\s+([0-9.]+)([kKMGT]i?B)/([0-9.]+)([kKMGT]i?B)\\((\\d+)%\\).*?ETA:((?:\\d+h)?(?:\\d+m)?\\d+s)")
    private static let rsync = rx("^\\s*[\\d,]+\\s+(\\d{1,3})%\\s+[0-9.]+[kMGT]?B/s\\s+(\\d+:\\d+:\\d+)")
    private static let keras = rx("^\\s*(\\d[\\d,]*)/(\\d[\\d,]*)\\s+\\[[=>.\\s]*\\]\\s*-\\s*(?:ETA:\\s*([0-9:hms]+))?")
    private static let tqdm = rx("^(.*?)\\s*(\\d{1,3})%\\|[^|]*\\|\\s*([0-9.]+[kMG]?)/([0-9.]+[kMG]?)(?:\\s*\\[[^<\\]]*<([0-9:?]+))?")
    private static let tqdmSide = rx("^(eval|evaluating|evaluation|validation|validating|sanity checking|map|test|testing|predicting)\\b")
    private static let curl = rx("^\\s*(\\d{1,3})\\s+[0-9.]+[kMGT]?\\s+\\d{1,3}\\s+[0-9.]+[kMGT]?\\s+\\d+\\s+\\d+\\s+[0-9.]+[kMGT]?\\s+[0-9.]+[kMGT]?\\s+[0-9:-]+\\s+[0-9:-]+\\s+([0-9:-]+)")
    private static let bytes = rx("(?<![\\w.])([0-9.]+)\\s*([kKMGT]i?B|B)?\\s*/\\s*([0-9.]+)\\s*([kKMGT]i?B|B)\\b(?:.*?\\beta[\\s:]+([0-9:]+)|.*?\\s((?:\\d+h)?(?:\\d+m)?\\d+s)\\s*\\]?\\s*$)?")
    private static let cargo = rx("\\]\\s+(\\d[\\d,]*)/(\\d[\\d,]*)\\b")
    private static let counter = rx("\\b(epochs?|steps?|frames?|batch(?:es)?|iter(?:ation)?s?|items?|files?|chunks?|parts?|tiles?|samples?|layers?|shards?|pages?|scenes?|shots?|takes?|lines?|images?|videos?|clips?|tracks?|shaders?)\\b[^0-9\\n]{0,3}(\\d[\\d,]*)\\s*(?:/|of)\\s*(\\d[\\d,]*)\\b")
    private static let counterAfter = rx("\\b(\\d[\\d,]*)\\s*/\\s*(\\d[\\d,]*)\\s+(frames|steps|files|items|it|samples|tiles|images|epochs|chunks|pages)\\b")
    private static let bracket = rx("[\\[(]\\s*(\\d[\\d,]*)\\s*/\\s*(\\d[\\d,]*)\\s*[\\])]")
    private static let percent = rx("(?<![0-9.])(\\d{1,3}(?:\\.\\d+)?)\\s?%")
    private static let notProgress = rx("(cpu|gpu|mem|ram|vram|battery|loss|acc(?:uracy)?|util|load|swap|disk|temp|humidity|confidence|prob|discount|interest)\\W{0,3}[^%]{0,10}$")

    private func m(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let x = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<x.numberOfRanges).map { i in Range(x.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    /// "12,500" -> 12500
    private func dn(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: "")) }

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
        let base: Double = u.contains("i") ? 1024 : 1000
        switch k { case "KB": return x * base; case "MB": return x * base * base; case "GB": return x * pow(base, 3); case "TB": return x * pow(base, 4); default: return x }
    }

    private func goDur(_ s: String) -> Double? {
        var t = 0.0, cur = ""
        for c in s { if c.isNumber || c == "." { cur.append(c) } else { let v = Double(cur) ?? 0; cur = ""
            switch c { case "h": t += v * 3600; case "m": t += v * 60; case "s": t += v; default: return nil } } }
        if !cur.isEmpty, let v = Double(cur) { t += v }
        return t
    }

    /// Accept a progress reading from a source of the given specificity. A less specific source may take over when the
    /// current one has finished (≥ 95 %) and the new one is starting, or when the current one has been silent for 40 lines.
    private func set(_ lv: Int, frac f: Double? = nil, done d: Double? = nil, total t: Double? = nil, unit u: String? = nil) -> Bool {
        if lv < level {
            let cur = fraction ?? 0
            let new = f ?? ((d != nil && (t ?? fixedTotal ?? 0) > 0) ? d! / (t ?? fixedTotal!) : 1)
            let takeover = (cur >= 0.95 && new <= 0.2) || (lineNo - levelLine > 40 && level < 4)
            if !takeover { return false }
        }
        level = lv; levelLine = lineNo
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

    private func layerProgress() {
        let d = layers.values.reduce(0) { $0 + $1.done }, t = layers.values.reduce(0) { $0 + $1.total }
        if t > 0 { _ = set(3, frac: d / t, done: d, total: t, unit: "B"); stage = "\(layers.count) layer\(layers.count == 1 ? "" : "s")" }
    }

    func feed(_ raw: String) {
        let line = Self.ansi.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { return }
        lineNo += 1

        if let g = m(Self.bProgress, line), let v = Double(g[1]) { _ = set(6, frac: v > 1 ? v / 100 : v); return }
        if let g = m(Self.bKV, line) {
            let v = g[2]
            switch g[1].uppercased() {
            case "TOTAL": fixedTotal = dn(v); total = fixedTotal; if level < 5 { level = 5; frac = nil } else if done != nil { frac = nil }
            case "DONE": _ = set(5, done: dn(v))
            case "STAGE": stage = v
            case "MSG": message = String(v.prefix(200))
            case "THUMB": thumb = (v as NSString).expandingTildeInPath
            case "ETA": etaSec = Double(v)
            case "UNIT": unit = v
            default: break
            }
            changed = true; return
        }
        if let g = m(Self.totalFrames, line), let n = Double(g[1]) {
            if fixedTotal != nil, (done ?? 0) > 0 { stageNo += 1; stage = "stage \(stageNo)" }
            fixedTotal = n; total = n; saved = 0; done = 0; frac = nil; level = max(level, 4); levelLine = lineNo; unit = unit ?? "frames"; changed = true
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
        // HandBrake: "task 1 of 2, 45.23 %" is the encode's own percentage, not 1/2
        if let g = m(Self.handbrake, line), let k = Double(g[1]), let n = Double(g[2]), let pc = Double(g[3]), n > 0 {
            if set(3, frac: ((k - 1) + pc / 100) / n) {
                stage = n > 1 ? "pass \(Int(k)) of \(Int(n))" : nil
                if let h = Double(g[4]), let mi = Double(g[5]), let s = Double(g[6]) { etaSec = h * 3600 + mi * 60 + s }
            }
            return
        }
        // layered pulls (docker, ollama): every layer counts toward one bar
        if let g = m(Self.layerPull, line), let d = bytesOf(g[3], g[4]), let t = bytesOf(g[5], g[6]), t > 0 {
            if g[2].lowercased() == "downloading" { layers[g[1]] = (d, t) } else if var l = layers[g[1]] { l.done = l.total; layers[g[1]] = l }
            layerProgress(); return
        }
        if let g = m(Self.layerDone, line) { if var l = layers[g[1]] { l.done = l.total; layers[g[1]] = l; layerProgress() }; return }
        if let g = m(Self.ollama, line), let d = bytesOf(g[2], g[3]), let t = bytesOf(g[4], g[5]), t > 0 {
            layers[g[1]] = (min(d, t), t); layerProgress()
            if g.count > 6, !g[6].isEmpty { etaSec = goDur(g[6]) }
            return
        }
        if let g = m(Self.ytdlp, line), let pc = Double(g[1]), let t = bytesOf(g[2], g[3]) {
            if set(3, frac: pc / 100, done: t * pc / 100, total: t, unit: "B") { etaSec = g[4].isEmpty ? nil : hms(g[4]) }
            return
        }
        if let g = m(Self.aria2, line), let d = bytesOf(g[1], g[2]), let t = bytesOf(g[3], g[4]), t > 0 {
            if set(3, frac: d / t, done: d, total: t, unit: "B") { etaSec = goDur(g[6]) }
            return
        }
        if let g = m(Self.rsync, line), let pc = Double(g[1]) {
            if set(3, frac: pc / 100) { etaSec = hms(g[2]) }
            return
        }
        if let g = m(Self.keras, line), let d = dn(g[1]), let t = dn(g[2]), t > 0, d <= t {
            if set(3, frac: d / t, done: d, total: t, unit: "steps") { etaSec = g[3].isEmpty ? nil : (g[3].contains(":") ? hms(g[3]) : goDur(g[3])) }
            return
        }
        // tqdm: follow the main bar; side bars (eval, validation, map) only set the stage; the next epoch's bar takes over
        if let g = m(Self.tqdm, line), let d = num(g[3]), let t = num(g[4]), t > 0 {
            let desc = g[1].trimmingCharacters(in: CharacterSet(charactersIn: ": ")).trimmingCharacters(in: .whitespaces)
            if m(Self.tqdmSide, desc) != nil && tqdmKey != nil {
                stage = "\(desc) \(g[2])%"; changed = true; return
            }
            let key = desc + "|" + g[4]
            let silent = lineNo - tqdmLine > 40
            let finishing = (frac ?? 0) >= 0.95 && d / t <= 0.2
            if tqdmKey == nil || tqdmKey == key || finishing || silent || (frac ?? 0) >= 0.999 {
                if tqdmKey == key && d < lastTqdmDone && d / t <= 0.2 { tqdmRuns += 1 }      // same bar again: a batch of runs
                tqdmKey = key; tqdmLine = lineNo; lastTqdmDone = d
                let base = desc.isEmpty ? nil : String(desc.suffix(60))
                stage = tqdmRuns > 1 ? [base, "run \(tqdmRuns)"].compactMap { $0 }.joined(separator: " · ") : base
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
        if let g = m(Self.cargo, line), let d = dn(g[1]), let t = dn(g[2]), t > 0, d <= t {
            if set(2, frac: d / t, done: d, total: t) { etaSec = nil }
            message = String(line.prefix(200)); return
        }
        if let g = m(Self.counter, line), let d = dn(g[2]), let t = dn(g[3]), t > 0, d <= t {
            let u = g[1].lowercased()
            if set(2, frac: fixedTotal == nil ? d / t : nil, done: d, total: fixedTotal ?? t, unit: u.hasSuffix("s") ? u : u + "s") { etaSec = nil }
            message = String(line.prefix(200)); return
        }
        if let g = m(Self.counterAfter, line), let d = dn(g[1]), let t = dn(g[2]), t > 0, d <= t {
            if set(2, frac: d / t, done: d, total: t, unit: g[3]) { etaSec = nil }
            message = String(line.prefix(200)); return
        }
        if let g = m(Self.bracket, line), let d = dn(g[1]), let t = dn(g[2]), t > 1, d <= t {
            if set(2, frac: d / t, done: d, total: t) { etaSec = nil }
            message = String(line.prefix(200)); return
        }
        // a bare percentage, unless it is clearly a system or metric reading ("GPU 99%", "loss 12%")
        let ns = line as NSString
        let all = Self.percent.matches(in: line, range: NSRange(location: 0, length: ns.length))
        var matchedPct = false
        if let x = all.last, let v = Double(ns.substring(with: x.range(at: 1))), v <= 100 {
            let before = ns.substring(to: x.range.location)
            if Self.notProgress.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)) == nil {
                matchedPct = true
                if set(1, frac: v / 100) { etaSec = nil }
            }
        }
        if !matchedPct { resetIfFinishedBar() }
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

/// Time left from observed progress. Each new reading gives a pace (seconds per unit of progress): a recent-window pace
/// blended with the whole-run pace. The estimate is smoothed once per reading (not per screen refresh) and counts down
/// between readings. The spread of recent paces gives an honest range ("20–35 min") when the work is uneven.
/// A drop in progress (a new stage) restarts it; time asleep can be cut out with `shift(by:)`.
struct EtaEngine {
    private var samples: [(t: Double, p: Double)] = []
    private var smoothed: Double? = nil       // seconds left as of the last reading
    private(set) var lastChange = 0.0
    private(set) var low: Double? = nil, high: Double? = nil

    mutating func add(_ p: Double, at t: Double) {
        if let last = samples.last {
            if p < last.p - 0.02 { samples.removeAll(); smoothed = nil; low = nil; high = nil }
            else if abs(p - last.p) < 1e-9 { return }
        }
        samples.append((t, p)); lastChange = t
        if samples.count > 600 { samples.removeFirst(samples.count - 600) }
        update()
    }

    private mutating func update() {
        guard samples.count >= 2, let first = samples.first, let last = samples.last, last.p > first.p, last.t > first.t else { return }
        if last.p >= 1 { smoothed = 0; low = 0; high = 0; return }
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
        guard rate > 0 else { return }
        let raw = (1 - last.p) / rate
        if let s = smoothed, samples.count >= 3 {
            let prevT = samples[samples.count - 2].t
            let decayed = max(0, s - (last.t - prevT))
            smoothed = decayed + 0.35 * (raw - decayed)
        } else { smoothed = raw }
        // spread: the middle half of recent per-step paces
        let recent = samples.suffix(21)
        var paces: [Double] = []
        for (a, b) in zip(recent, recent.dropFirst()) where b.p > a.p { paces.append((b.t - a.t) / (b.p - a.p)) }
        if paces.count >= 5 {
            paces.sort()
            let q1 = paces[paces.count / 4], q3 = paces[(paces.count * 3) / 4]
            low = (1 - last.p) * q1; high = (1 - last.p) * q3
        } else { low = nil; high = nil }
    }

    /// Seconds left now, or nil while there isn't enough evidence.
    func estimate(now: Double) -> Double? {
        guard let s = smoothed, let last = samples.last else { return nil }
        if last.p < 1 && now - last.t > s { return nil }     // overdue: no honest estimate (never "0 s left" on unfinished work)
        return max(0, s - (now - last.t))
    }

    /// (low, high) seconds left now, when recent progress has been uneven enough to say so.
    func range(now: Double) -> (Double, Double)? {
        guard let lo = low, let hi = high, let last = samples.last, let mid = estimate(now: now), mid > 0 else { return nil }
        let el = now - last.t
        let a = max(0, min(lo, mid) - el), b = max(hi, mid) - el
        return (b - a) / max(mid, 1) > 0.35 ? (a, b) : nil
    }

    /// The machine slept for `d` seconds: nothing ran, so the clock shouldn't count it.
    mutating func shift(by d: Double) {
        samples = samples.map { ($0.t + d, $0.p) }
        lastChange += d
    }

    var sampleCount: Int { samples.count }
    var meanInterval: Double {
        guard samples.count >= 2 else { return 0 }
        return (samples.last!.t - samples.first!.t) / Double(samples.count - 1)
    }
}
