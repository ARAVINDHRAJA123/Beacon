# Prompt: hand-off of the Beacon project to Gemini (paste everything below)

---

You are taking over **Beacon**, a native macOS app that I use every day. It is in `~/Beacon`, a local git repo with no remote.
Work like a careful senior macOS engineer: make it better, but never leave it worse than you found it. Read this whole
brief before you touch anything.

## 1. What Beacon is
Beacon is a floating, always-on-top progress window for any long task on a Mac (renders, AI generation, encodes, downloads,
training, builds). It answers three questions at a glance: how far along a task is, how long is left, and whether it's healthy.

It is one Swift binary of about 2,500 lines, with no dependencies, targeting macOS 14+ on Apple silicon. The same binary is
the app and the `beacon` command-line tool.

Sources (read all of them first):
- `Sources/Core.swift`: `JobRecord` (the public JSON job format), `ProgressParser` (reads progress from terminal output),
  `EtaEngine` (time left, with a range and a sleep shift).
- `Sources/CLI.swift`: `beacon run`, which wraps a command and has these parts:
  - a pty plus the `_exec` helper. The helper runs the command in a new session, claims the terminal with TIOCSCTTY, and
    waits for the command's whole process group to finish.
  - raw keyboard input when interactive, so password prompts stay hidden;
  - redirected stdout copied byte for byte;
  - patch files, so `beacon update` calls from inside a wrapped job aren't lost.

  It also holds the other commands: `watch`, `start`, `update`, `finish`, `status`, `list`, `clear`, `demo`, `parse`,
  `selftest` and `uitest`.
- `Sources/Store.swift`: the app's view of all work. It merges job files, folder watches, plugin probes (from `config.json`),
  libproc process usage, ETA, sleep and wake, notifications, actions and `status.json`. `SysModel` holds the machine readings
  separately from the jobs.
- `Sources/System.swift`: CPU, GPU (IOKit), memory, swap, pressure, thermal and power readings, and the libproc process
  table, all without sudo.
- `Sources/UI.swift`: the SwiftUI views. Three layouts (pill, card, expanded), the drag handle (`performDrag` on the title
  row), resize grips, job cards, system meters, onboarding, and the Core Animation shimmer.
- `Sources/AppMain.swift`:
  - the panel: frames saved per layout, nearest-corner anchoring, keeping it on screen, no automatic moving or resizing;
  - the menu bar: left-click toggles the window, right-click opens the menu;
  - hotkeys: ⌃⌥B show/hide, ⌃⌥N cycle layout, ⌃⌥T click-through;
  - Settings, the Dock icon and CLI install.
- `Sources/SelfTest.swift`, `Sources/UITest.swift`, `Tests/functional.sh`: the tests (section 4).
- `README.md`, `docs/REVIEW_STATUS.md`: what has been done and what's still open. `docs/beacon_review_*.md`: earlier
  ChatGPT and Gemini reviews.

Live data is in `~/Library/Application Support/Beacon/`: `config.json`, `jobs/`, `logs/` and `status.json`. My render
pipeline is connected through a probe in `config.json` ("Starlight pipeline").

## 2. Hard rules (breaking any of these is a failure)
1. **Never touch `~/Backups/`.** It holds a protected snapshot I use to roll back. Don't read, move, unlock or edit it.
2. **Work on a branch.** Run `git checkout -b gemini-work` first. Make small commits, one per change, with clear messages.
   Never rewrite history, never force anything, and never delete the `pre-gemini-*` tag.
3. **Never test on my live window.** UI tests run only through `./build.sh test`, which uses a separate copy with its own
   settings. Don't send mouse or keyboard events to my screen. Don't move, resize or hide my Beacon window.
4. **Keep my pipeline working.** Don't change or remove the "Starlight pipeline" probe in `config.json`. Don't kill
   or pause my render jobs. Don't run GPU-heavy tests while my GPU queue is busy.
5. **Reinstall rarely.** `./build.sh install` restarts my window. Only run it after all tests pass, and say each time that
   you did.
6. **No paid services, no telemetry, no network calls** unless a feature I asked for needs one (for example, a notification URL I typed in).
7. **Never make the window move, resize, hide or close by itself.** Testers called the old auto-fit, auto-snap and
   modal alerts "buggy". Only the user moves or resizes the window.
8. **Never claim something works without running it.** Report test output exactly, including failures.

## 3. What to work on, in this order
Before starting each item, state the plan in two or three lines. After each item, run the audit in section 4.

**A. Audit what exists.** Read every source file. Look for crashes, races (file IPC, threads, `Locked`), leaks, wrong
states, UI glitches and energy waste. Fix real bugs with a test that reproduces each one. Don't make cosmetic rewrites.

**B. v1.1 features** (from `docs/REVIEW_STATUS.md`):
1. **Shell hook.** `beacon init zsh|bash|fish` prints a snippet. Every foreground command that runs longer than 15 seconds
   then shows up in Beacon automatically, and is marked done or failed with its exit code. It must not slow the prompt
   (< 5 ms), and commands shorter than 15 seconds must never show.
2. **Keep awake, then sleep.** Hold a visible IOPMAssertion while jobs run (as a Settings option). Optionally put the Mac to
   sleep when everything is finished, with a 60-second cancellable countdown notice. It must never stop sleep without
   telling me.
3. **Phone notifications.** Add a Settings field for an ntfy topic URL, a Telegram bot token and chat id, and a generic
   webhook, plus a **Test** button. Show exactly what gets sent. Store secrets in the Keychain, not in `config.json`.
4. **Python package.** A zero-dependency `beacon` package with `beacon.progress(...)`, a `beacon.tqdm` drop-in, and
   Hugging Face and Lightning callbacks. It writes the public job format, or sends `BEACON_*` lines when running under
   `beacon run`.
5. **Blender add-on.** A single file using the render_init, render_write and render_complete handlers. It must work for
   renders started in the Blender UI, with a frame preview.
6. **ComfyUI.** An optional Settings toggle that listens to `ws://127.0.0.1:8188/ws` for progress and preview images.
7. **JSON parser recipes.** Recipes live in `~/Library/Application Support/Beacon/recipes/*.json`. Add
   `beacon parse --recipe file.json log.txt`, validation, and fixtures. Built-in parsers must keep passing.
8. **Failure autopsy.** When a job fails, scan the last 40 lines of its log for out-of-memory (MPS/CUDA), disk full,
   missing modules, `Killed: 9`, and network resets. Show the cause as a one-line badge.
9. **Disk runway.** Project the final output size from what has been written so far. Warn early if the disk will run out.
10. **ETA learned from past runs.** Keep a local history, keyed by the normalized command and size, and use it as a prior
    so known jobs get a range from the start. Show "based on N runs". The history must stay on this Mac.

**C. Polish:**
- an optional "dock the pill to the top centre / notch" position (off by default; must work on external displays);
- `beacon attach <pid>` for a job started without `beacon run`.

**Out of scope until I decide:** renaming the app, signing and notarization (they need my Apple account), pricing, a
website, and remote or SSH tracking.

## 4. Audit after every change (all must pass; paste the results)
1. `./build.sh` builds with **no warnings**. Check with `swiftc ... 2>&1 | grep warning`.
2. `build/Beacon.app/Contents/MacOS/Beacon selftest` reports all passing. Add a test for every parser or ETA change,
   using real tool output.
3. `./build.sh test` (UI checks in the isolated copy) reports all passing. Add UI checks for new UI. The "window doesn't move or
   resize by itself" check must stay.
4. `Tests/functional.sh` reports all passing. It runs real commands against the installed app, so install first when the
   change needs it. Add end-to-end tests for new CLI behavior.
5. **Replay real logs.** Run `for f in ~/faceless-yt-pipeline/temp/gpu_logs/*.log; do beacon parse $f; done` and check that
   no log that parsed before parses worse now. Compare against a saved run from before your changes.
6. **Performance.** Beacon's own CPU over 60 seconds, measured with the `ps -o time` delta, must be ≤ 2% with nothing
   running and ≤ 5% while tracking, and resident memory must be ≤ 80 MB. Report the numbers. Profile with `sample` if they get worse.
7. **Stability.** With jobs updating, the window frame must not change for 30 seconds. `scripts/winfo` prints the frame.
8. **Visual check.** Take a screenshot of the card, pill and expanded layouts with `screencapture -l <window id>` in light and
   dark mode. Look at them yourself: nothing clipped, nothing overlapping, text readable.
9. `git diff --stat` reviewed, and the commit message says what changed and why.

## 5. When you finish (or stop), report
- each change: what, why, which files, which tests cover it;
- the full output of the four test suites and the performance numbers;
- anything you found but didn't fix, ranked P0/P1/P2;
- the exact commands to undo your work:
  `git checkout master && git branch -D gemini-work` and `./build.sh install`, or the backup's `restore.sh`.
