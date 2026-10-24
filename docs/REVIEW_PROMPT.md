# Prompt: product and engineering review of "Beacon" (paste everything below into ChatGPT or Gemini)

Attach these if you can: a screenshot of the card layout and one of the slim bar, `README.md`, and the files in `Sources/`
(Core.swift, CLI.swift, Store.swift, UI.swift, AppMain.swift, System.swift).

---

You are reviewing an early macOS app as four people at once:

- a senior product designer who has shipped Mac utilities, such as menu bar apps and floating HUDs;
- a senior macOS engineer (AppKit, SwiftUI, Swift concurrency, notarization);
- an indie-app business person, for pricing and distribution;
- a power user who runs long jobs every day (3D renders, AI image, video and audio generation, ML training, video encodes, big downloads and builds).

Be blunt and specific. I want problems and better ideas, not praise. Where you're not sure about a macOS API or behavior,
say so instead of guessing.

## What the product is

**Beacon** is a floating, always-on-top progress window for any long-running task on a Mac. It answers three questions at a
glance from anywhere: "how far along is it, how long is left, and is it still healthy?"

It began as a status panel for my own render and AI pipeline on an M-series MacBook with 24 GB of memory. That pipeline runs Blender
renders, ray tracers, TTS and music models and ffmpeg in a GPU queue. Now I want it to be a standalone app anyone can use.

### How work gets into it (sources)
1. **`beacon run -- <any command>`**, a command-line wrapper.
   - It runs the command in a pseudo-terminal, so tools still draw their progress bars.
   - It echoes the output unchanged and saves a log.
   - It parses progress from the output, from most to least specific:
     - explicit `BEACON_PROGRESS/TOTAL/DONE/STAGE/MSG/THUMB/ETA` lines and `TOTAL_FRAMES n`;
     - Blender (`Saved: '…'` lines, `Sample a/b`, `Remaining:`);
     - ffmpeg (`Duration:` plus `time=`);
     - tqdm bars, which give done/total, ETA and stage;
     - curl's meter, pip/rich byte bars, Ollama-style `2.1 GB/4.7 GB 52s`, and cargo-style `] 120/300`;
     - keyword counters such as "step 30/120", "frame 3 of 10" and `[3/10]`;
     - finally a bare percentage, with a guard against metric lines like "GPU 99%", "loss 12%" or "accuracy 88%".
   - It passes the exit code through and forwards ^C and SIGTERM to the whole process group.
   - It records each job as done, failed, cancelled or lost, and sets `$BEACON_JOB` for nested scripts.
2. **`beacon watch --dir D --total N`** counts files appearing in a folder (a render started elsewhere). The newest image becomes a live preview.
3. **Automatic output-folder detection.** For a wrapped command that writes frames silently, Beacon finds folders named on the command line
   and counts the files written there since the job started.
4. **A script API.** `beacon start --name X --total N` → id, then `beacon update id --done n --msg …`, then `beacon finish id [--failed]`.
   Any program can also write a JSON job file to `~/Library/Application Support/Beacon/jobs/`.
5. **Plugins ("probes").** Any command that prints JSON (jobs, queued items, paused state) is polled on an interval and can
   have pause and resume commands. My render pipeline is connected this way.
6. **`beacon status --json`.** The app writes a merged live snapshot, so bots and scripts can read it. I send updates to Telegram.

### Time left
- Beacon blends a recent-window rate (85 %, once it's well sampled) with the whole-run rate.
- The estimate is smoothed and counts down between updates.
- It resets when progress drops, which means a new stage.
- When a task reports its own ETA, that ETA wins.
- A job is flagged "stalled" if progress hasn't moved for max(10 min, 10 × the usual update interval).
- The time left is shown as both "22 min left" and "done 02:02".

### The window
- **Layouts:**
  - a slim one-line bar (name, bar, %, time left, "+2 more");
  - a card (main job with its live output thumbnail, bar, time left, counts, stage and chips, the next 3 jobs compact, system readings, up-next queue);
  - an expanded view (every job, a CPU/GPU five-minute graph, memory breakdown, the queue, and recent finished jobs with durations).
- **Moving and resizing:** drag the title row (native window drag). Resize from any edge or a corner grip. The size is remembered per
  layout and the position is remembered. Switching layouts keeps the nearest screen corner fixed. A window that ends up
  off-screen comes back. Auto-fit-to-content is off by default (it confused people).
- **Settings:**
  - light, dark or system appearance;
  - opacity;
  - text size;
  - always on top;
  - every Space and over full-screen apps;
  - click-through;
  - hide when idle;
  - show in Dock;
  - menu bar style (ring with % and time, ring with %, or ring only);
  - open at login;
  - notifications with sound;
  - install the CLI;
  - open the plugin config.
- **Menu bar:** a progress ring with % and time left. Left-click shows or hides the window; right-click opens the menu (every job with
  pause, stop, Finder and log; layouts; click-through; settings).
- **Hotkeys:** ⌃⌥B show/hide, ⌃⌥N cycle layout, ⌃⌥T click-through.
- **Per-job actions:** pause and resume (SIGSTOP/SIGCONT to the process group, or the plugin's own command), stop (interrupt, then
  terminate, then kill), show output in Finder, open log, open the latest output, copy the command, pin to the menu bar, dismiss.
- **Notifications:** on finish, fail, cancel, lost and stalled, plus an optional hook command with environment variables (I use it for Telegram).
- **System readings:** taken natively, without sudo: CPU, Apple GPU utilization, unified memory split (apps, wired, compressed,
  cache), swap, memory pressure, thermal state and battery. Warnings appear for being on battery, running hot, memory pressure and swap above 2 GB.

### Engineering facts
- A single Swift binary of about 2,000 lines, with no dependencies. It is both the app and the `beacon` CLI (decided by the
  name it was invoked as and its arguments).
- macOS 14 and later, Apple silicon. Built with `swiftc`, ad-hoc signed and not notarized.
- **Storage:** JSON files in `~/Library/Application Support/Beacon/` (jobs, logs, config, status).
- **Refresh:** the app polls every 1 s. It runs `ps` every 2 s for process trees and paused state, and reads IOKit for the GPU.
- **Footprint:** about 5 % of one core and about 100 MB of memory.
- **Tests:** parser and ETA self-tests (38), UI tests in an isolated test copy that drive the window with real AppKit events (22),
  and end-to-end tests with real commands (26).
- **Known limits:**
  - There is no per-process GPU % (macOS doesn't expose it without root).
  - Plugin jobs vanish rather than report success or failure.
  - Thumbnails come only from image files.
  - There is no Windows or Linux version.
  - The parser is regex-based English heuristics.
  - It isn't sandboxed (it spawns processes and signals them), so it can't go on the Mac App Store as-is.

## What I want from you

Number every point, and mark each one P0 (must fix before strangers use it), P1 (big win) or P2 (nice).

1. **First-five-minutes audit.** Walk through a new user's first five minutes, from download to the first tracked job. Where will
   they get confused or give up? What onboarding, empty states and defaults should change? Note that early testers asked
   "where do I open it?" and found a self-resizing window confusing.
2. **Interaction and visual design critique** of the three layouts, from the screenshots.
   - Information hierarchy, what to cut, density, and readability over bright or dark backgrounds.
   - Motion, and color for states (running, paused, stalled, failed, done).
   - Accessibility: VoiceOver, contrast, reduced motion and Dynamic Type.
   - Name the specific existing apps whose patterns I should borrow, and say exactly what to borrow:
     - iStat Menus, Stats, Raycast, CleanShot X, Bartender, Dato and One Thing;
     - Live Activities and Dynamic Island on iOS;
     - Xcode's activity view, Docker Desktop, Transmission and Downie.
3. **Which "Notch / Dynamic Island" ideas apply.** Should Beacon live around the MacBook notch, like NotchNook, Alcove or
   boring.notch? What are the pros and cons for a progress tool?
4. **Progress-detection robustness.**
   - Which common tools would my parsing miss or misread? Think about these:
     - Docker pull with layers; rsync `--info=progress2`; HandBrakeCLI; yt-dlp; aria2;
     - PyTorch Lightning, Keras and Hugging Face Trainer; Stable Diffusion WebUI and ComfyUI; Ollama and LM Studio;
     - Xcode `xcodebuild`, npm/pnpm, Homebrew, Gradle, Unreal and DaVinci Resolve renders.
   - Design a plugin or "recipe" system so the community can add parsers without recompiling. Weigh a declarative YAML or JSON
     of regexes, JavaScriptCore, and Lua.
   - How should multi-stage jobs (download, then load, then generate, then encode) show overall progress and time left?
5. **ETA quality.** Critique my estimator. Propose better methods for:
   - nonlinear jobs, such as diffusion steps that speed up, renders with heavy frames, and downloads with bursts;
   - showing uncertainty honestly ("about 20–35 min");
   - learning from past runs of the same command, so a known job has an accurate ETA from second one.
6. **Integrations that would make this indispensable.** Rank them by value divided by effort. Consider:
   - Shortcuts and App Intents; widgets (desktop and Notification Center); a Live Activity on the iPhone, or an iPhone companion app via
     iCloud or a push relay; Apple Watch;
   - Slack, Telegram, ntfy and Pushover; a webhook API;
   - a local HTTP or WebSocket server; a Raycast extension; a VS Code extension;
   - a Blender add-on, a ComfyUI node, a Python package (`import beacon; beacon.progress(...)`), and a tqdm callback;
   - ffmpeg presets; GitHub Actions or remote SSH jobs (track a job running on another machine or server); render farms.
7. **Remote and multi-machine.** How should Beacon show jobs from my other Mac, a Linux GPU server or a cloud VM? Compare an agent
   with an outbound connection, SSH tailing, and a tiny relay. Address security and privacy.
8. **macOS engineering review** (read the attached code if provided).
   - Correctness risks in the pseudo-terminal wrapper (job control, SIGTTIN/SIGTTOU, window resize, child process groups, zombies),
     signal forwarding, file-based IPC races, and polling versus FSEvents, kqueue or XPC.
   - Energy impact and the battery-life cost of polling every second.
   - SwiftUI performance pitfalls in an always-visible window.
   - Whether the CLI and app should be split, with the app as a login item and a privileged helper, or neither.
   - Sandboxing, Hardened Runtime and notarization paths. Mac App Store versus direct distribution: what breaks in each?
9. **Reliability and trust.**
   - What can make the numbers lie?
   - How should Beacon surface its own uncertainty ("progress unknown", "estimating") without looking broken?
   - What telemetry or diagnostics are acceptable for a privacy-respecting utility, and should they be opt-in?
10. **Positioning and naming.**
    - Who exactly is the first paying customer: 3D artists, AI hobbyists running local models, ML engineers, video editors or developers?
    - What is the one-line pitch?
    - Is "Beacon" a good name (check for conflicts)? Give 10 alternatives with available-sounding domains.
11. **Pricing and distribution.**
    - Free versus freemium versus a one-time price versus a subscription. Which features would be paid?
    - Setapp, Gumroad, Paddle or Lemon Squeezy, and the Mac App Store.
    - Licensing and trials; open-sourcing the CLI and parsers while keeping the app closed.
    - Price points that comparable Mac utilities charge.
12. **Launch plan.**
    - A 30-day plan: landing-page sections, a 30-second demo video storyboard, where to post (Product Hunt, r/macapps,
      r/blender, r/StableDiffusion, r/LocalLLaMA, Hacker News "Show HN", Mastodon), and which communities will care most.
    - What to have ready (docs, a Homebrew cask, an update mechanism such as Sparkle).
13. **A roadmap.** Version 1.0, which must ship to be credible; 1.1; and 2.0, with each item sized S, M or L.
14. **Ten bold ideas** nobody has asked for that could make this a must-have. Examples to beat:
    - "the ETA learns your machine";
    - "keep the Mac awake until the job finishes, then sleep";
    - "auto-pause heavy jobs on battery or when the lid is closed";
    - "a queue manager that runs the next job when the GPU frees up";
    - "a daily summary of what your machine did overnight".

## Output format
- Start with a 10-line executive summary: the top 5 problems and the top 5 opportunities.
- Then sections 1–14 with numbered, P0/P1/P2-tagged points.
- End with one table: | idea | who it's for | value (1–5) | effort (S/M/L) | priority |.
- Keep it concrete enough to turn straight into tickets. When you suggest a UI change, describe exactly what's on screen.
