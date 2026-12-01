// `beacon` command line: wrap any command and track it, watch a folder of output files, or report progress from scripts.
import Darwin
import Foundation
import ImageIO

let bundleID = "com.aravindh.beacon"

let usage = """
Beacon — floating progress for any long task.

  beacon run [options] -- <command> [args...]   run a command and track it (progress is read from its output)
      --name NAME        label shown in Beacon (default: the program or script name)
      --total N          known amount of work (with --unit), e.g. frames
      --unit UNIT        what is being counted (frames, files, steps...)
      --frames-dir DIR   count output files appearing in DIR as progress
      --quiet            don't echo the command's output here (it is still logged)
      --no-pty           plain pipes instead of a terminal (some tools hide progress without a terminal)
  beacon watch --dir DIR --total N [--name NAME] [--ext png,exr] [--pid PID]
                         track a folder filling with files (e.g. a render started elsewhere); ends at N files or when PID exits
  beacon start --name NAME [--total N] [--unit UNIT]     -> prints a job id (for shell scripts)
  beacon update ID [--progress 0.4] [--done N] [--total N] [--msg TEXT] [--stage TEXT] [--thumb PATH] [--eta SECONDS]
  beacon finish ID [--failed | --cancelled] [--msg TEXT]
  beacon status [--json] what the window shows right now (all sources, with time left)
  beacon list            show tracked job files
  beacon clear           forget finished jobs
  beacon open            show the Beacon window
  beacon parse LOGFILE   show what Beacon reads from a saved log
  beacon demo            a harmless 15-second job, to see how it looks
  beacon selftest        run the built-in checks

Inside a wrapped command, $BEACON_JOB is the job id. A program can also print lines like these (one per line):
  BEACON_PROGRESS 0.42        BEACON_TOTAL 240        BEACON_DONE 17         BEACON_UNIT frames
  BEACON_STAGE encoding       BEACON_MSG any text     BEACON_THUMB /path.png BEACON_ETA 600
or write a JSON job file into \(Paths.jobs.path) (see README).
"""

struct Args {
    var flags: [String: String] = [:]
    var bools: Set<String> = []
    var positional: [String] = []
    var rest: [String] = []
    init(_ a: [String], boolFlags: Set<String>) {
        var i = 0
        while i < a.count {
            let x = a[i]
            if x == "--" { rest = Array(a[(i + 1)...]); break }
            if x.hasPrefix("--") {
                let k = String(x.dropFirst(2))
                if let eq = k.firstIndex(of: "=") { flags[String(k[..<eq])] = String(k[k.index(after: eq)...]) }
                else if boolFlags.contains(k) { bools.insert(k) }
                else if i + 1 < a.count { flags[k] = a[i + 1]; i += 1 }
                else { bools.insert(k) }
            } else if flags.isEmpty && bools.isEmpty && rest.isEmpty && positional.isEmpty && !a[i].isEmpty {
                positional.append(x)
            } else { positional.append(x) }
            i += 1
        }
    }
}

func die(_ s: String) -> Never { fputs("beacon: \(s)\n", stderr); exit(2) }

func shellQuote(_ a: [String]) -> String {
    a.map { s in s.isEmpty || s.rangeOfCharacter(from: CharacterSet(charactersIn: " \t'\"$`\\!*?&|;<>()[]{}")) != nil
        ? "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" : s }.joined(separator: " ")
}

func defaultName(_ argv: [String]) -> String {
    guard let first = argv.first else { return "job" }
    let exe = (first as NSString).lastPathComponent
    let interpreters = ["python", "python3", "node", "bash", "sh", "zsh", "ruby", "perl", "uv", "deno", "bun", "swift", "Rscript", "julia"]
    if interpreters.contains(where: { exe == $0 || exe.hasPrefix($0 + ".") || (exe.hasPrefix("python") && $0 == "python") }) {
        if let i = argv.firstIndex(of: "-m"), i + 1 < argv.count { return argv[i + 1] }
        if let s = argv.dropFirst().first(where: { !$0.hasPrefix("-") }) { return (s as NSString).lastPathComponent }
    }
    if exe.lowercased() == "blender", let i = argv.firstIndex(of: "--python"), i + 1 < argv.count {
        return "Blender · " + (argv[i + 1] as NSString).lastPathComponent
    }
    if exe == "ffmpeg", let o = argv.last { return "ffmpeg → " + (o as NSString).lastPathComponent }
    return exe
}

func ensureAppRunning() {
    let env = ProcessInfo.processInfo.environment
    if env["BEACON_NO_LAUNCH"] != nil { return }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); p.arguments = ["-x", "Beacon"]
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit()
    if p.terminationStatus == 0 { return }
    let o = Process(); o.executableURL = URL(fileURLWithPath: "/usr/bin/open"); o.arguments = ["-g", "-b", bundleID]
    o.standardOutput = FileHandle.nullDevice; o.standardError = FileHandle.nullDevice
    try? o.run()
}

// MARK: - run

final class Locked<T> {
    private var v: T; private let l = NSLock()
    init(_ v: T) { self.v = v }
    func with<R>(_ f: (inout T) -> R) -> R { l.lock(); defer { l.unlock() }; return f(&v) }
}

func cmdRun(_ a: Args) -> Int32 {
    let argv = a.rest
    if argv.isEmpty { die("nothing to run. Usage: beacon run [--name NAME] -- <command> [args...]") }
    let name = a.flags["name"] ?? defaultName(argv)
    var rec = JobRecord(id: JobRecord.newID(name), name: name)
    rec.kind = "run"; rec.command = shellQuote(argv); rec.cwd = FileManager.default.currentDirectoryPath
    rec.wrapperPid = getpid(); rec.unit = a.flags["unit"]
    if let t = a.flags["total"] { guard let v = Double(t), v > 0 else { die("--total must be a positive number") }; rec.total = v }
    if let d = a.flags["frames-dir"] {
        rec.watchDir = absPath(d); rec.outDir = rec.watchDir
        if rec.unit == nil { rec.unit = "files" }
    }
    let quiet = a.bools.contains("quiet"), usePty = !a.bools.contains("no-pty")
    let logURL = Paths.logs.appendingPathComponent(rec.id + ".log")
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    rec.log = logURL.path
    let logFH = try? FileHandle(forWritingTo: logURL)

    // Output channel: a pseudo-terminal, so tools draw their progress bars as they would in a terminal. The task gets it as
    // its controlling terminal in a session of its own (password prompts, ^C/^Z, resizing and full-screen tools behave).
    // When our stdout is redirected (`beacon run -- cmd > out.json`), the task's stdout goes straight there, untouched;
    // only stderr (where tools draw progress) passes through Beacon.
    var master: Int32 = -1, slave: Int32 = -1
    let stdinTTY = isatty(0) != 0
    let interactive = stdinTTY && tcgetpgrp(0) == getpgrp()       // in the foreground: we may read the keyboard
    let stdoutDirect = isatty(1) == 0
    var savedTTY = termios()
    var outPipe: [Int32] = [-1, -1]                           // redirected stdout: a plain pipe we copy byte for byte (and read)
    if stdoutDirect { guard pipe(&outPipe) == 0 else { die("pipe failed") } }
    if usePty {
        var ws = winsize()
        if ioctl(1, TIOCGWINSZ, &ws) != 0 || ws.ws_col == 0 { if ioctl(2, TIOCGWINSZ, &ws) != 0 || ws.ws_col == 0 { ws = winsize(ws_row: 50, ws_col: 160, ws_xpixel: 0, ws_ypixel: 0) } }
        guard openpty(&master, &slave, nil, nil, &ws) == 0 else { die("openpty failed") }
        var t = termios(); tcgetattr(slave, &t)
        if !interactive { t.c_lflag &= ~tcflag_t(ECHO) }      // nobody is typing; with a keyboard, the task's own echo setting rules
        t.c_oflag &= ~tcflag_t(ONLCR)                         // keep "\n" as written
        tcsetattr(slave, TCSANOW, &t)
    } else {
        var fds: [Int32] = [0, 0]; guard pipe(&fds) == 0 else { die("pipe failed") }
        master = fds[0]; slave = fds[1]
    }

    var fa: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&fa)
    if usePty {
        posix_spawn_file_actions_adddup2(&fa, slave, 2)
        if interactive { posix_spawn_file_actions_adddup2(&fa, slave, 0) }
        else if stdinTTY { posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0) }   // in the background: never touch the keyboard
    } else {
        posix_spawn_file_actions_adddup2(&fa, slave, 2)
    }
    posix_spawn_file_actions_adddup2(&fa, stdoutDirect ? outPipe[1] : slave, 1)
    posix_spawn_file_actions_addclose(&fa, master)
    posix_spawn_file_actions_addclose(&fa, slave)
    if stdoutDirect { posix_spawn_file_actions_addclose(&fa, outPipe[0]); posix_spawn_file_actions_addclose(&fa, outPipe[1]) }
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    var def = sigset_t(); sigemptyset(&def)
    for s in [SIGINT, SIGTERM, SIGHUP, SIGPIPE, SIGQUIT, SIGWINCH, SIGTSTP, SIGTTIN, SIGTTOU] { sigaddset(&def, s) }
    posix_spawnattr_setsigdefault(&attr, &def)
    var none = sigset_t(); sigemptyset(&none); posix_spawnattr_setsigmask(&attr, &none)
    posix_spawnattr_setflags(&attr, Int16((usePty ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP) | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    if !usePty { posix_spawnattr_setpgroup(&attr, 0) }

    var env = ProcessInfo.processInfo.environment
    env["BEACON_JOB"] = rec.id
    env["PYTHONUNBUFFERED"] = env["PYTHONUNBUFFERED"] ?? "1"
    let cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    let cenv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { for p in cargs { free(p) }; for p in cenv { free(p) } }

    // our own signals are forwarded to the task's process group
    for s in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] { signal(s, SIG_IGN) }
    signal(SIGPIPE, SIG_IGN)

    var pid: pid_t = 0
    // with a terminal, start through our own `_exec` helper: in its new session it makes the terminal its controlling
    // terminal (TIOCSCTTY), then becomes the command. posix_spawn alone can't do that step.
    let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let hargs: [UnsafeMutablePointer<CChar>?] = usePty ? ([strdup(me), strdup("_exec")] + cargs) : cargs
    defer { if usePty { free(hargs[0]); free(hargs[1]) } }
    let rc = usePty ? posix_spawn(&pid, me, &fa, &attr, hargs, cenv) : posix_spawnp(&pid, argv[0], &fa, &attr, cargs, cenv)
    posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&attr)
    if rc != 0 {
        let why = String(cString: strerror(rc))
        fputs("beacon: cannot run \(argv[0]): \(why)\n", stderr)
        close(master); close(slave)
        if stdoutDirect { close(outPipe[0]); close(outPipe[1]) }
        try? logFH?.close()
        rec.state = "failed"; rec.exitCode = 127; rec.ended = Date().timeIntervalSince1970; rec.message = "could not start: \(why)"
        rec.save(); return 127
    }
    close(slave)
    if stdoutDirect { close(outPipe[1]) }
    rec.pid = pid
    rec.save()
    ensureAppRunning()

    // the keyboard goes to the task key by key (raw), so its prompts, hidden passwords and single-key commands work
    let rawKeyboard = usePty && interactive
    if rawKeyboard {
        tcgetattr(0, &savedTTY)
        var raw = savedTTY; cfmakeraw(&raw); raw.c_oflag |= tcflag_t(OPOST | ONLCR)   // keep our own output's line endings
        tcsetattr(0, TCSANOW, &raw)
    }
    func restoreKeyboard() { if rawKeyboard { var t = savedTTY; tcsetattr(0, TCSANOW, &t) } }

    let parser = Locked(ProgressParser(total: rec.total, unit: rec.unit))
    let sigq = DispatchQueue(label: "beacon.signals")
    var sources: [DispatchSourceSignal] = []
    var lastInt = 0.0
    let cancelAsked = Locked(false)
    for s in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
        let src = DispatchSource.makeSignalSource(signal: s, queue: sigq)
        src.setEventHandler {
            cancelAsked.with { $0 = true }
            let now = Date().timeIntervalSince1970
            if s == SIGINT && now - lastInt < 1.5 { kill(-pid, SIGKILL) } else { kill(-pid, s) }   // a second ^C quickly: force
            if s == SIGINT { lastInt = now }
        }
        src.resume(); sources.append(src)
    }
    if usePty {
        signal(SIGWINCH, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: sigq)
        src.setEventHandler { var ws = winsize(); if ioctl(1, TIOCGWINSZ, &ws) == 0 || ioctl(2, TIOCGWINSZ, &ws) == 0 { _ = ioctl(master, TIOCSWINSZ, &ws) } }
        src.resume(); sources.append(src)
    }

    if rawKeyboard {
        Thread.detachNewThread {
            var b = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = read(0, &b, b.count)
                if n <= 0 { break }
                _ = b.withUnsafeBytes { write(master, $0.baseAddress, n) }
            }
        }
    }

    // output → our terminal (stderr when stdout is redirected), the log, and the parser
    let echoFD: Int32 = stdoutDirect ? 2 : 1
    let readerDone = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        var b = [UInt8](repeating: 0, count: 65536)
        var pending = [UInt8]()
        while true {
            let n = read(master, &b, b.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            if !quiet { var off = 0; while off < n { let w = b.withUnsafeBytes { write(echoFD, $0.baseAddress! + off, n - off) }; if w <= 0 { break }; off += w } }
            logFH?.write(Data(b[0..<n]))
            for i in 0..<n {
                let c = b[i]
                if c == 10 || c == 13 {
                    if !pending.isEmpty { let s = String(decoding: pending, as: UTF8.self); parser.with { $0.feed(s) }; pending.removeAll(keepingCapacity: true) }
                } else {
                    pending.append(c)
                    if pending.count > 8192 { let s = String(decoding: pending, as: UTF8.self); parser.with { $0.feed(s) }; pending.removeAll(keepingCapacity: true) }
                }
            }
        }
        if !pending.isEmpty { let s = String(decoding: pending, as: UTF8.self); parser.with { $0.feed(s) } }
        readerDone.signal()
    }
    let outDone = DispatchSemaphore(value: 0)
    if stdoutDirect {
        Thread.detachNewThread {
            var b = [UInt8](repeating: 0, count: 65536)
            var pending = [UInt8]()
            while true {
                let n = read(outPipe[0], &b, b.count)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { break }
                var off = 0; while off < n { let w = b.withUnsafeBytes { write(1, $0.baseAddress! + off, n - off) }; if w <= 0 { break }; off += w }
                for i in 0..<n {
                    let c = b[i]
                    if c == 10 || c == 13 {
                        if !pending.isEmpty { let s = String(decoding: pending, as: UTF8.self); parser.with { $0.feed(s) }; pending.removeAll(keepingCapacity: true) }
                    } else if pending.count < 8192 { pending.append(c) }
                }
            }
            if !pending.isEmpty { let s = String(decoding: pending, as: UTF8.self); parser.with { $0.feed(s) } }
            outDone.signal()
        }
    } else { outDone.signal() }

    // `beacon update $BEACON_JOB …` from inside the task arrives as a patch file; it goes through the parser as BEACON_* lines,
    // so it can't be overwritten by our next publish
    let patchURL = Paths.jobs.appendingPathComponent(rec.id + ".patch")
    func applyPatch() {
        guard let d = try? Data(contentsOf: patchURL), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        try? FileManager.default.removeItem(at: patchURL)
        let keys = [("total", "TOTAL"), ("unit", "UNIT"), ("done", "DONE"), ("progress", "PROGRESS"), ("stage", "STAGE"), ("msg", "MSG"), ("thumb", "THUMB"), ("eta", "ETA")]
        parser.with { p in for (k, tag) in keys { if let v = o[k] { p.feed("BEACON_\(tag) \(v)") } } }
    }

    // publish what the parser knows, once a second, only when it changed
    let recBox = Locked(rec)
    func publish(final: Bool = false) {
        applyPatch()
        parser.with { p in
            let ch = p.consumeChanged()
            recBox.with { r in
                if ch || final {
                    r.progress = p.frac; r.done = p.done; r.total = p.total ?? r.total; r.unit = p.unit ?? r.unit
                    r.stage = p.stage; r.message = p.message; r.etaSec = p.etaSec; r.etaAt = p.etaAt
                    if let t = p.thumb { r.thumb = t }
                    if let o = p.outDir { r.outDir = o }
                    r.updated = Date().timeIntervalSince1970
                    if !final { r.save() }
                }
            }
        }
    }
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "beacon.publish"))
    timer.schedule(deadline: .now() + 0.5, repeating: 1.0)
    timer.setEventHandler { publish() }
    timer.resume()

    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    // the job isn't over while anything it started in its group is still running
    while kill(-pid, 0) == 0 { usleep(300_000) }
    _ = readerDone.wait(timeout: .now() + 2)
    _ = outDone.wait(timeout: .now() + 2)
    close(master)
    if stdoutDirect { close(outPipe[0]) }
    restoreKeyboard()
    timer.cancel()
    publish(final: true)
    try? logFH?.close()
    try? FileManager.default.removeItem(at: patchURL)

    let sig = status & 0x7f
    var code: Int32
    var state: String
    if sig == 0 {
        code = (status >> 8) & 0xff
        state = code == 0 ? "done" : ((cancelAsked.with { $0 } || code == 130 || code == 143) ? "cancelled" : "failed")
    } else { code = 128 + sig; state = [SIGINT, SIGTERM, SIGKILL, SIGHUP].contains(sig) ? "cancelled" : "failed" }
    recBox.with { r in
        r.state = state; r.exitCode = code; r.ended = Date().timeIntervalSince1970; r.updated = r.ended!
        if state == "done" { r.progress = 1; r.etaSec = nil }               // finished means complete, even after a reset bar
        if state == "done", let t = r.total, r.watchDir == nil { r.done = t }
        r.save()
    }
    return code
}

// MARK: - other commands

func cmdWatch(_ a: Args) -> Int32 {
    guard let dir = a.flags["dir"] else { die("watch needs --dir DIR") }
    guard let t = a.flags["total"].flatMap(Double.init), t > 0 else { die("watch needs --total N (how many files make it complete)") }
    let path = absPath(dir)
    let name = a.flags["name"] ?? (path as NSString).lastPathComponent
    var r = JobRecord(id: JobRecord.newID(name), name: name)
    r.kind = "watch"; r.watchDir = path; r.outDir = path; r.total = t; r.unit = a.flags["unit"] ?? "files"
    r.watchExt = a.flags["ext"].map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ".", with: "") } }
    if let p = a.flags["pid"] { guard let v = Int32(p) else { die("--pid must be a number") }; r.pid = v }
    r.save(); ensureAppRunning()
    print(r.id)
    return 0
}

func cmdStart(_ a: Args) -> Int32 {
    let name = a.flags["name"] ?? a.positional.first ?? "task"
    var r = JobRecord(id: JobRecord.newID(name), name: name)
    r.kind = "manual"; r.total = a.flags["total"].flatMap(Double.init); r.unit = a.flags["unit"]
    if let p = a.flags["pid"].flatMap(Int32.init) { r.pid = p }
    r.save(); ensureAppRunning()
    print(r.id)
    return 0
}

func loadOrDie(_ id: String?) -> JobRecord {
    guard let id = id else { die("which job? pass the id printed by `beacon start`") }
    guard let r = JobRecord.load(Paths.job(id)) else { die("no job \(id)") }
    return r
}

func cmdUpdate(_ a: Args) -> Int32 {
    var r = loadOrDie(a.positional.first ?? ProcessInfo.processInfo.environment["BEACON_JOB"])
    if r.kind == "run", r.state == "running", let w = r.wrapperPid, pidAlive(w) {
        // the wrapper owns this job's file: hand it the change instead of racing it
        var o: [String: Any] = [:]
        for k in ["progress", "total", "done", "stage", "msg", "thumb", "eta", "unit"] { if let v = a.flags[k] { o[k] = k == "thumb" ? (v as NSString).expandingTildeInPath : v } }
        let u = Paths.jobs.appendingPathComponent(r.id + ".patch")
        var merged = ((try? Data(contentsOf: u)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        merged.merge(o) { $1 }
        if let d = try? JSONSerialization.data(withJSONObject: merged) { try? d.write(to: u, options: .atomic) }
        return 0
    }
    if let v = a.flags["progress"] { guard let d = Double(v) else { die("--progress must be a number") }; r.progress = d > 1 ? d / 100 : d }
    if let v = a.flags["done"] { r.done = Double(v); if a.flags["progress"] == nil { r.progress = nil } }
    if let v = a.flags["total"] { r.total = Double(v) }
    if let v = a.flags["unit"] { r.unit = v }
    if let v = a.flags["msg"] { r.message = v }
    if let v = a.flags["stage"] { r.stage = v }
    if let v = a.flags["thumb"] { r.thumb = (v as NSString).expandingTildeInPath }
    if let v = a.flags["eta"] { r.etaSec = Double(v) }
    r.updated = Date().timeIntervalSince1970
    r.save()
    return 0
}

func cmdFinish(_ a: Args) -> Int32 {
    var r = loadOrDie(a.positional.first ?? ProcessInfo.processInfo.environment["BEACON_JOB"])
    r.state = a.bools.contains("failed") ? "failed" : a.bools.contains("cancelled") ? "cancelled" : "done"
    if let v = a.flags["msg"] { r.message = v }
    r.ended = Date().timeIntervalSince1970; r.updated = r.ended!
    if r.state == "done" && r.fraction != nil { r.progress = 1 }
    r.save()
    return 0
}

func allJobs() -> [JobRecord] {
    let fs = (try? FileManager.default.contentsOfDirectory(at: Paths.jobs, includingPropertiesForKeys: nil)) ?? []
    return fs.filter { $0.pathExtension == "json" }.compactMap(JobRecord.load).sorted { $0.started > $1.started }
}

func cmdList() -> Int32 {
    let js = allJobs()
    if js.isEmpty { print("no jobs"); return 0 }
    for j in js {
        let p = j.fraction.map { String(format: "%5.1f%%", $0 * 100) } ?? "   –  "
        print("\(j.state.padding(toLength: 9, withPad: " ", startingAt: 0)) \(p)  \(j.name)  [\(j.id)]")
    }
    return 0
}

func cmdClear() -> Int32 {
    var n = 0
    for j in allJobs() where !j.isActive {
        try? FileManager.default.removeItem(at: Paths.job(j.id))
        if let l = j.log, l.hasPrefix(Paths.logs.path) { try? FileManager.default.removeItem(atPath: l) }
        n += 1
    }
    print("cleared \(n)")
    return 0
}

func cliMain(_ args: [String]) -> Int32 {
    guard let cmd = args.first else { print(usage); return 0 }
    let rest = Array(args.dropFirst())
    switch cmd {
    case "run": return cmdRun(Args(rest, boolFlags: ["quiet", "no-pty"]))
    case "watch": return cmdWatch(Args(rest, boolFlags: []))
    case "start": return cmdStart(Args(rest, boolFlags: []))
    case "update": return cmdUpdate(Args(rest, boolFlags: []))
    case "finish": return cmdFinish(Args(rest, boolFlags: ["failed", "cancelled"]))
    case "list", "ls": return cmdList()
    case "status":                                           // the window's live view (needs the app running)
        guard let d = try? Data(contentsOf: Paths.root.appendingPathComponent("status.json")) else { die("no status yet: is Beacon running?") }
        if rest.contains("--json") { FileHandle.standardOutput.write(d); print(""); return 0 }
        let o = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        let js = o["jobs"] as? [[String: Any]] ?? []
        if js.isEmpty { print("nothing running") }
        for j in js {
            let p = (j["progress"] as? Double).map { String(format: "%5.1f%%", $0 * 100) } ?? "   …  "
            let e = (j["eta_sec"] as? Double).map { " · " + fmtDuration($0) + " left" } ?? ""
            print("\(p)  \(j["name"] as? String ?? "")  [\(j["state"] as? String ?? "")\(e)]")
        }
        return 0
    case "clear": return cmdClear()
    case "open": BEACON_FORCE_SHOW = true; ensureAppRunning()
        let o = Process(); o.executableURL = URL(fileURLWithPath: "/usr/bin/open"); o.arguments = ["-b", bundleID]; try? o.run(); o.waitUntilExit(); return 0
    case "selftest": return selfTest()
    case "demo":                                             // a harmless 15-second "render" to see Beacon work
        let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
        return cmdRun(Args(["--quiet", "--name", "Demo render (15 s)", "--", me, "_demo"], boolFlags: ["quiet"]))
    case "_demo": return demoRender()
    case "_exec":                                            // internal: see runExecHelper
        return runExecHelper(rest)
    case "uitest":                                          // drive the running window and report (see UITest.swift)
        let out = Paths.root.appendingPathComponent("uitest.json")
        try? FileManager.default.removeItem(at: out)
        DistributedNotificationCenter.default().postNotificationName(Notification.Name((ProcessInfo.processInfo.environment["BEACON_BUNDLE"] ?? bundleID) + ".uitest"), object: nil, userInfo: nil, deliverImmediately: true)
        for _ in 0..<120 {
            usleep(500_000)
            if let d = try? Data(contentsOf: out), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                var fails = 0
                for r in o["results"] as? [[String: Any]] ?? [] {
                    let ok = r["ok"] as? Bool ?? false; if !ok { fails += 1 }
                    print((ok ? "PASS  " : "FAIL  ") + (r["name"] as? String ?? "") + ((r["detail"] as? String).map { $0.isEmpty ? "" : "  (\($0))" } ?? ""))
                }
                print(fails == 0 ? "all UI checks passed" : "\(fails) UI checks failed")
                return fails == 0 ? 0 : 1
            }
        }
        die("the Beacon window didn't answer (is it running?)")
    case "parse":                                            // what Beacon would read from a saved log (debugging aid)
        guard let f = rest.first, let d = FileManager.default.contents(atPath: f) else { die("parse needs a log file") }
        let p = ProgressParser()
        for l in String(decoding: d, as: UTF8.self).split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" }) { p.feed(String(l)) }
        print("progress \(p.fraction.map { String(format: "%.1f%%", $0 * 100) } ?? "unknown")  done \(p.done.map(fmtCount) ?? "-") / \(p.total.map(fmtCount) ?? "-") \(p.unit ?? "")  stage \(p.stage ?? "-")  eta \(p.etaSec.map(fmtDuration) ?? "-")")
        print("message \(p.message ?? "-")")
        return 0
    case "help", "-h", "--help": print(usage); return 0
    default: fputs("beacon: unknown command '\(cmd)'\n\n\(usage)\n", stderr); return 2
    }
}

var BEACON_FORCE_SHOW = false

/// Draws 60 small frames into a temporary folder, the way a renderer would, printing Blender-style lines.
func demoRender() -> Int32 {
    let dir = NSTemporaryDirectory() + "beacon-demo-\(getpid())"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    print("TOTAL_FRAMES 60")
    for i in 1...60 {
        let w = 480, h = 270
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 1 }
        let t = Double(i) / 60
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(red: 0.04, green: 0.06, blue: 0.16, alpha: 1),
                           CGColor(red: 0.10 + 0.3 * t, green: 0.20, blue: 0.45, alpha: 1)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: h), options: [])
        ctx.setFillColor(CGColor(red: 0.45, green: 0.95, blue: 0.75, alpha: 1))
        let x = 40 + (Double(w) - 120) * t
        ctx.fillEllipse(in: CGRect(x: x, y: 95 + 40 * sin(t * 6.28), width: 60, height: 60))
        let path = "\(dir)/frame_\(String(format: "%04d", i)).png"
        if let img = ctx.makeImage(), let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
        }
        print("Fra:\(i) | Sample 64/64"); print("Saved: '\(path)'"); fflush(stdout)
        usleep(250_000)
    }
    print("Demo finished: \(dir)")
    return 0
}

/// The first process in a wrapped command's new session, like a minimal shell: it makes the terminal the session's
/// controlling terminal, starts the command in its own process group (so Pause/Stop reach both), and stays until every
/// process in that group has finished, so the command's background children aren't hung up when it exits.
func runExecHelper(_ argv: [String]) -> Int32 {
    guard !argv.isEmpty else { return 127 }
    _ = ioctl(2, TIOCSCTTY, 0)
    _ = tcsetpgrp(2, getpgrp())
    for s in [SIGINT, SIGQUIT, SIGTSTP, SIGHUP, SIGTERM, SIGTTIN, SIGTTOU] { signal(s, SIG_IGN) }   // the command handles these
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    var def = sigset_t(); sigemptyset(&def)
    for s in [SIGINT, SIGQUIT, SIGTSTP, SIGHUP, SIGTERM, SIGTTIN, SIGTTOU, SIGPIPE, SIGWINCH] { sigaddset(&def, s) }
    posix_spawnattr_setsigdefault(&attr, &def)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF))
    let a: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    defer { for p in a { free(p) } }
    var pid: pid_t = 0
    let rc = posix_spawnp(&pid, argv[0], nil, &attr, a, environ)
    posix_spawnattr_destroy(&attr)
    if rc != 0 { fputs("beacon: cannot run \(argv[0]): \(String(cString: strerror(rc)))\n", stderr); return 127 }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    // stay until the rest of the group (its background children) is done
    var buf = [Int32](repeating: 0, count: 256)
    while true {
        let n = Int(proc_listpgrppids(getpgrp(), &buf, Int32(buf.count * MemoryLayout<Int32>.size)))
        if buf.prefix(max(0, n)).filter({ $0 > 0 && $0 != getpid() && kill($0, 0) == 0 }).isEmpty { break }
        while waitpid(-1, nil, WNOHANG) > 0 {}              // reap any that were ours
        usleep(300_000)
    }
    let sig = status & 0x7f
    if sig != 0 { signal(sig, SIG_DFL); kill(getpid(), sig) }           // die the same way the command did
    return (status >> 8) & 0xff
}


/// A path as given on the command line, made absolute against the current folder (a relative --frames-dir or --dir
/// otherwise meant "relative to wherever the app happens to run", and the job sat at 0 %).
func absPath(_ p: String) -> String {
    let t = (p as NSString).expandingTildeInPath
    let full = t.hasPrefix("/") ? t : (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent(t)
    return (full as NSString).standardizingPath
}
