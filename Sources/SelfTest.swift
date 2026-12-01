// `beacon selftest`: the parser against real output from common tools, the ETA engine, and formatting.
import Foundation

func selfTest() -> Int32 {
    var fails = 0, passes = 0
    func check(_ name: String, _ ok: Bool, _ got: Any = "") {
        if ok { passes += 1 } else { fails += 1; print("FAIL  \(name)  got: \(got)") }
    }
    func near(_ a: Double?, _ b: Double, _ tol: Double = 0.005) -> Bool { a.map { abs($0 - b) <= tol } ?? false }
    func parse(_ lines: [String], total: Double? = nil) -> ProgressParser { let p = ProgressParser(total: total); lines.forEach(p.feed); return p }

    // tqdm (with description, ETA, k-suffixes, nested bars)
    var p = parse(["Epoch 1:  45%|████▌     | 45/100 [00:10<00:12,  4.50it/s]"])
    check("tqdm frac", near(p.fraction, 0.45), p.fraction as Any); check("tqdm eta", near(p.etaSec, 12), p.etaSec as Any)
    check("tqdm stage", p.stage == "Epoch 1", p.stage as Any)
    p = parse([" 12%|█▏        | 1.20k/10.0k [00:01<00:09, 1.00kit/s]"])
    check("tqdm k", near(p.fraction, 0.12) && near(p.total, 10000), (p.fraction as Any, p.total as Any))
    p = parse(["Epochs:  20%|██        | 2/10 [01:00<04:00]", "batch:  50%|█████     | 500/1000 [00:05<00:05]", "Epochs:  30%|███       | 3/10 [01:30<03:30]"])
    check("tqdm follows the outer bar", near(p.fraction, 0.3), p.fraction as Any)

    // ffmpeg
    p = parse(["  Duration: 00:01:40.00, start: 0.000000, bitrate: 1000 kb/s",
               "frame=  250 fps= 50 q=28.0 size=    1024kB time=00:00:25.00 bitrate= 335.5kbits/s speed=5.0x"])
    check("ffmpeg", near(p.fraction, 0.25), p.fraction as Any)
    p = parse(["  Duration: 00:00:10.00, start: 0", "out_time_us=5000000"])
    check("ffmpeg -progress", near(p.fraction, 0.5), p.fraction as Any)

    // Blender animation with a declared total, and a single still
    p = parse(["TOTAL_FRAMES 240",
               "Fra:1 Mem:123.4M (Peak 200M) | Time:00:01.23 | Remaining:00:10.50 | Mem:50M, Peak:60M | Scene, ViewLayer | Sample 16/64",
               "Saved: '/tmp/out/f_0001.png'", "Saved: '/tmp/out/f_0001.png'", "Saved: '/tmp/out/f_0002.png'"])
    check("blender frames", p.done == 2 && p.total == 240, (p.done as Any, p.total as Any))
    check("blender thumb", p.thumb == "/tmp/out/f_0002.png", p.thumb as Any)
    p = parse(["Fra:1 Mem:12M | Time:00:05.00 | Remaining:00:10.50 | Mem:5M | Scene, ViewLayer | Sample 32/128"])
    check("blender still", near(p.fraction, 0.25) && near(p.etaSec, 10.5), (p.fraction as Any, p.etaSec as Any))
    p = parse(["TOTAL_FRAMES 100", "Saved: '/a/f_1.png'", "TOTAL_FRAMES 50", "Saved: '/b/f_1.png'"])
    check("second stage resets", p.done == 1 && p.total == 50 && p.stage == "stage 2", (p.done as Any, p.total as Any, p.stage as Any))

    p = parse(["TOTAL_FRAMES 360", "03:34.464  render           | Saved: '/x/pass/f_0040.png'", "03:39.328  render           | Saved: '/x/pass/f_0041.png'"])
    check("blender 5 log prefix", p.done == 2 && near(p.fraction, 2.0 / 360), (p.done as Any, p.fraction as Any))
    p = parse(["Fetching 4 files: 100%|██████████| 4/4 [00:00<00:00, 9.1it/s]", "  S1.0 _S1_0_r0t0.wav: 0.91 ok"])
    check("finished download bar doesn't stick at 100%", p.fraction == nil, p.fraction as Any)
    p = parse(["Fetching 4 files: 100%|██████████| 4/4 [00:00<00:00, 9.1it/s]", "GPU usage 85% | warming up"])
    check("finished bar resets even when next line has metric %", p.fraction == nil, p.fraction as Any)
    p = parse(["BEACON_PROGRESS 0.65", "BEACON_TOTAL 200"])
    check("BEACON_TOTAL after BEACON_PROGRESS keeps progress", near(p.fraction, 0.65) && p.total == 200, (p.fraction as Any, p.total as Any))

    // downloads
    p = parse(["  45 1024M   45  461M    0     0  12.3M      0  0:01:23  0:00:37  0:00:46 12.5M"])
    check("curl", near(p.fraction, 0.45) && near(p.etaSec, 46), (p.fraction as Any, p.etaSec as Any))
    p = parse(["   ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━ 45.2/100.0 MB 5.0 MB/s eta 0:00:11"])
    check("pip", near(p.fraction, 0.452) && near(p.etaSec, 11), (p.fraction as Any, p.etaSec as Any))
    p = parse(["pulling 6a0746a1ec1a:  45% ▕████████          ▏ 2.1 GB/4.7 GB   50 MB/s   52s"])
    check("ollama", near(p.fraction, 2.1 / 4.7) && near(p.etaSec, 52), (p.fraction as Any, p.etaSec as Any))
    p = parse(["Receiving objects:  45% (450/1000), 1.2 MiB | 2.4 MiB/s"])
    check("git", near(p.fraction, 0.45), p.fraction as Any)

    // counters and builds
    p = parse(["Step 30/120: loss 0.12"])
    check("step counter", near(p.fraction, 0.25) && p.unit == "steps", (p.fraction as Any, p.unit as Any))
    p = parse(["[3/10] Compiling foo.c"])
    check("bracket counter", near(p.fraction, 0.3), p.fraction as Any)
    p = parse(["    Building [=======>                 ] 120/300: serde"])
    check("cargo", near(p.fraction, 0.4), p.fraction as Any)
    p = parse(["processed 40/200 files"])
    check("n/m files", near(p.fraction, 0.2), p.fraction as Any)
    p = parse(["frame 30 of 120"], total: nil)
    check("frame n of m", near(p.fraction, 0.25), p.fraction as Any)

    // percentages, and what must NOT count as progress
    p = parse(["Downloading model... 67%"])
    check("bare percent", near(p.fraction, 0.67), p.fraction as Any)
    p = parse(["GPU usage 99%", "cpu: 45%", "loss 12%", "accuracy: 88.5%", "Memory 70% used"])
    check("metrics ignored", p.fraction == nil, p.fraction as Any)
    p = parse(["on 2026/10/24 the job began", "version 3/4 compat"])
    check("dates ignored", p.fraction == nil, p.fraction as Any)

    // explicit lines win and stick
    p = parse(["BEACON_PROGRESS 0.8", "10% done", "BEACON_STAGE encoding", "BEACON_MSG almost there"])
    check("explicit wins", near(p.fraction, 0.8) && p.stage == "encoding" && p.message == "almost there", (p.fraction as Any, p.stage as Any))
    p = parse(["BEACON_TOTAL 50", "BEACON_DONE 10"])
    check("explicit done/total", near(p.fraction, 0.2), p.fraction as Any)
    p = parse(["\u{1B}[32m 50%|█████     | 5/10 [00:01<00:01]\u{1B}[0m"])
    check("ansi stripped", near(p.fraction, 0.5), p.fraction as Any)
    p = parse(["working..."], total: 10)
    check("--total without output", p.fraction == nil || near(p.fraction, 0), p.fraction as Any)

    // from the ChatGPT / Gemini reviews
    p = parse(["Epoch 0:  96%|█████████▌| 96/100 [00:10<00:00]", "Epoch 1:   2%|▏         | 2/100 [00:00<00:10]"])
    check("next epoch takes over without a 100% line", near(p.fraction, 0.02) && p.stage == "Epoch 1", (p.fraction as Any, p.stage as Any))
    p = parse(["Training: 40%|████      | 40/100 [00:10<00:15]", "Evaluating: 50%|█████     | 5/10 [00:01<00:01]"])
    check("eval bar doesn't hijack training", near(p.fraction, 0.4) && (p.stage ?? "").hasPrefix("Evaluating"), (p.fraction as Any, p.stage as Any))
    p = parse(["100%|██████████| 20/20 [00:03<00:00]", "  5%|▌         | 1/20 [00:00<00:03]"])
    check("repeated bars count runs", (p.stage ?? "").contains("run 2"), p.stage as Any)
    p = parse(["Encoding: task 1 of 2, 45.23 % (120.5 fps, avg 118.2 fps, ETA 00h12m34s)"])
    check("handbrake", near(p.fraction, 0.226, 0.002) && near(p.etaSec, 754), (p.fraction as Any, p.etaSec as Any))
    p = parse(["120/500 [======>.......] - ETA: 42s - loss: 0.2341 - accuracy: 0.912"])
    check("keras", near(p.fraction, 0.24) && near(p.etaSec, 42), (p.fraction as Any, p.etaSec as Any))
    p = parse(["  1,234,567,890  45%  112.34MB/s    0:00:12 (xfr#5, ir-chk=1020/3450)"])
    check("rsync progress2", near(p.fraction, 0.45) && near(p.etaSec, 12), (p.fraction as Any, p.etaSec as Any))
    p = parse(["[download]  45.2% of   1.20GiB at   12.34MiB/s ETA 01:23"])
    check("yt-dlp", near(p.fraction, 0.452) && near(p.etaSec, 83), (p.fraction as Any, p.etaSec as Any))
    p = parse(["[#408b2a 24MiB/100MiB(24%) CN:1 DL:12MiB ETA:6s]"])
    check("aria2", near(p.fraction, 0.24) && near(p.etaSec, 6), (p.fraction as Any, p.etaSec as Any))
    p = parse(["a3ed95caeb02: Downloading [===>   ]  10MB/40MB", "b1c2d3e4f5a6: Downloading [=>     ]  5MB/60MB", "a3ed95caeb02: Pull complete"])
    check("docker layers add up", near(p.fraction, 45.0 / 100), p.fraction as Any)
    p = parse(["pulling 6a0746a1ec1a:  45% ▕████   ▏ 2.0 GB/4.0 GB", "pulling 12ab34cd56ef:  10% ▕        ▏ 0.1 GB/1.0 GB"])
    check("ollama layers add up", near(p.fraction, 2.1 / 5.0), p.fraction as Any)
    p = parse(["Compiling shaders (4,210/12,500)"])
    check("thousands separators", near(p.fraction, 4210.0 / 12500), p.fraction as Any)
    p = parse(["Downloading weights 99%", "\r", "loading model...", "Step 3/10: denoise"])
    check("a lower source takes over after a finished one", near(p.fraction, 0.3), p.fraction as Any)
    p = parse([" 50%|█████     | 5/10 [00:05<00:30]"])
    check("tool ETA stamped when reported", p.etaAt != nil && near(p.etaSec, 30), (p.etaAt as Any, p.etaSec as Any))

    // ETA engine: steady progress, a slowdown, a new stage
    var e = EtaEngine()
    for i in 0...50 { e.add(Double(i) / 100, at: Double(i) * 2) }           // 1 % per 2 s, now at 50 % after 100 s
    let est = e.estimate(now: 100)
    check("eta steady", near(est, 100, 3), est as Any)
    let later = e.estimate(now: 110)
    check("eta counts down between updates", (later ?? 999) < (est ?? 0), later as Any)
    var e2 = EtaEngine()
    for i in 0...20 { e2.add(Double(i) / 100, at: Double(i)) }              // fast start: 1 %/s
    for i in 1...30 { e2.add(0.20 + Double(i) / 1000, at: 20 + Double(i) * 10) }   // then 0.1 %/10 s
    var est2: Double? = nil
    for k in 0..<12 { est2 = e2.estimate(now: 320 + Double(k)) }
    check("eta follows a slowdown", (est2 ?? 0) > 3000, est2 as Any)
    var e3 = EtaEngine()
    e3.add(0.9, at: 0); e3.add(0.95, at: 10); e3.add(0.05, at: 20)
    check("eta resets on a new stage", e3.estimate(now: 20) == nil)

    var e4 = EtaEngine()
    for i in 0...20 { e4.add(Double(i) / 100, at: Double(i) * (i % 2 == 0 ? 1 : 5)) }   // uneven pace
    var e5 = EtaEngine()
    var t5 = 0.0
    for i in 1...20 { t5 += (i % 2 == 0 ? 2 : 8); e5.add(Double(i) / 100, at: t5) }
    check("uneven pace gives a range", e5.range(now: t5) != nil, e5.range(now: t5) as Any)
    var e6 = EtaEngine()
    for i in 0...20 { e6.add(Double(i) / 100, at: Double(i) * 3) }
    let before6 = e6.estimate(now: 60)
    e6.shift(by: 3600)
    check("sleep doesn't count", near(e6.estimate(now: 3660), before6 ?? -1, 1), (e6.estimate(now: 3660) as Any, before6 as Any))
    var e7 = EtaEngine()
    e7.add(0.25, at: 0); e7.add(0.5, at: 600); e7.add(0.75, at: 900)
    check("overdue unfinished work has no estimate (never 0 s left)", e7.estimate(now: 900 + 5000) == nil, e7.estimate(now: 5900) as Any)
    check("on-time estimate still counts down", (e7.estimate(now: 950) ?? 0) > 0, e7.estimate(now: 950) as Any)
    check("range text", fmtRange(1200, 2100) == "20–35 min", fmtRange(1200, 2100))

    // formatting
    check("fmt 59 s", fmtDuration(59) == "59 s"); check("fmt 61 min", fmtDuration(3660) == "1 h 1 min", fmtDuration(3660))
    check("fmt days", fmtDuration(90000) == "1 d 1 h", fmtDuration(90000))
    check("defaultName python", defaultName(["python3", "-u", "train.py", "--x"]) == "train.py", defaultName(["python3", "-u", "train.py"]))
    check("defaultName blender", defaultName(["/Applications/Blender.app/Contents/MacOS/Blender", "-b", "--python", "tools/v12_pass.py"]) == "Blender · v12_pass.py")

    print("\(passes) passed, \(fails) failed")
    return fails == 0 ? 0 : 1
}
