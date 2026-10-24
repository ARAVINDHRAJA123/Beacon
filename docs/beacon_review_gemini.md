# Review of Beacon (macOS progress app)
**Model:** Gemini
**Date:** 2026-10-25

### 10-Line Executive Summary (Top 5 Problems & Top 5 Opportunities)

1. **[Problem — P0] Gatekeeper & CLI setup block strangers in minute one:** Ad-hoc signing (`codesign -s -` in `[build.sh](file:///Users/aravindh/Beacon/build.sh)`) triggers macOS Gatekeeper's "damaged/unverified app" block, and `installCLI()` in `[Sources/AppMain.swift](file:///Users/aravindh/Beacon/Sources/AppMain.swift)` fails on Macs without Homebrew when `/usr/local/bin` is root-owned.
2. **[Problem — P0] Idle battery drain from `/bin/ps` spawning:** `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` ticks at 1 Hz and spawns `/bin/ps -axo` every 2 seconds (43,200 process spawns/day) via `[Sources/System.swift](file:///Users/aravindh/Beacon/Sources/System.swift)` even when zero jobs are running and the floating panel is hidden.
3. **[Problem — P0] Parser level-latching and ASCII sorting bugs:** Once `[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` sees a higher-specificity line (`level`), lower-level stages are ignored if a bar finishes at `<99.9%`, HandBrakeCLI's `task 1 of 2` hijacks progress at 50%, and `countFiles()` in `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` picks the "newest" frame by ASCII (`"frame_9.png" > "frame_10.png"`), freezing thumbnails from frame 10 to 89.
4. **[Problem — P0] PTY job-control & raw-mode hazards:** `cmdRun()` in `[Sources/CLI.swift](file:///Users/aravindh/Beacon/Sources/CLI.swift)` leaves stdin (`fd 0`) in canonical/echo mode while forwarding to the PTY and puts the child in a background process group without `tcsetpgrp`, causing interactive prompts to echo passwords in cleartext or hang on `SIGTTIN`/`SIGTTOU`.
5. **[Problem — P1] Unnecessary SwiftUI invalidations & hover jitter:** Updating `@Published var sys` in `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` every 2 seconds re-renders every `JobView` even in Pill mode, and fading in `actions` on the `Flow` chip row in `[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` wraps chips to a new line and makes card height jump under the cursor.
6. **[Opportunity — P0] Zero-wrapper "Auto-Attach" watch list:** Let users track already-running `ffmpeg`, `Blender`, `python`, `ollama`, or `xcodebuild` processes without typing `beacon run --` first by reading child FDs (`proc_pidfdinfo`) and CWD frame output automatically.
7. **[Opportunity — P1] Declarative TOML/JSON parser recipes + open-source CLI:** Move hardcoded regexes out of `[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` into community-contributed recipes (`~/.config/beacon/recipes/*.json`) and open-source the CLI + Python/tqdm/ComfyUI SDKs to drive viral adoption.
8. **[Opportunity — P1] Command-fingerprint ETA memory:** Hash normalized `argv + total + unit` into a local SQLite/JSON run history so recurring renders, builds, and training runs display an instant, calibrated ETA and P25–P75 confidence range from second one.
9. **[Opportunity — P1] "Caffeinate & Thermal Guard" power automation:** Prevent idle sleep (`IOPMAssertionCreateWithName`) while active jobs run, auto-put the Mac to sleep when an overnight queue finishes, and auto-pause (`SIGSTOP`) heavy GPU jobs when unplugged or when `thermalState == .critical`.
10. **[Opportunity — P1] Outbound SSH tailing & iPhone Live Activities:** Stream remote Linux GPU box progress over standard `ssh` (zero remote root/daemon setup) and push local/remote job state to the iPhone Lock Screen & Dynamic Island.

### 1. First-Five-Minutes Audit

* **[P0] 1.1 Notarize the app and ship a `.dmg` + Homebrew Cask:** In `[build.sh](file:///Users/aravindh/Beacon/build.sh)`, `codesign --force --deep -s -` produces an ad-hoc signature. On macOS 14/15, any user downloading `Beacon.app` from a browser gets blocked by Gatekeeper (`"Beacon.app Not Opened — Apple could not verify..."`). Before sharing with strangers, sign with a Developer ID Application certificate, enable Hardened Runtime (`--options runtime`), notarize via `xcrun notarytool`, staple the ticket, and publish a Homebrew tap (`brew install --cask beacon`) so technical users bypass browser quarantine entirely.
* **[P0] 1.2 Fix the "Where do I open it?" launch state and remove the 3x modal alert:** In `[build.sh](file:///Users/aravindh/Beacon/build.sh)`, `Info.plist` sets `LSUIElement = true`, `[Sources/main.swift](file:///Users/aravindh/Beacon/Sources/main.swift)` sets `.accessory`, and `AppDelegate.applyPrefs()` in `[Sources/AppMain.swift](file:///Users/aravindh/Beacon/Sources/AppMain.swift)` flips activation policy to `.regular`. Worse, if a user clicks the `×` button (`setHidden(true)`), Beacon saves `hidden = true` to `UserDefaults` and triggers a blocking `NSAlert` (`"Beacon is still running"`) up to **three times** (`hideHints < 3`). If they quit and relaunch Beacon tomorrow, `userHidden` is still `true`, so launching Beacon appears to do nothing!
  * **Ticket / UI change:** Never persist `userHidden = true` across app launches; always show the window on explicit launch (`applicationDidFinishLaunching` when `BEACON_NO_LAUNCH` is absent). Delete the modal `NSAlert` in `setHidden(_:)` and replace it with a 1-time non-blocking popover anchored directly to the `NSStatusItem` button in the menu bar (`"Beacon lives here — click or press ⌃⌥B anytime"`).
* **[P0] 1.3 Fix `installCLI()` failing on non-Homebrew or root-owned `/usr/local/bin` Macs:** In `[Sources/AppMain.swift](file:///Users/aravindh/Beacon/Sources/AppMain.swift)` (lines 324–333), `installCLI()` checks `FileManager.default.isWritableFile(atPath: d)` across `["/opt/homebrew/bin", "/usr/local/bin", "~/.local/bin"]`. On Macs without Homebrew (e.g., 3D artists using Blender + standard Python/Conda), `/opt/homebrew/bin` doesn't exist, `/usr/local/bin` is owned by `root:wheel` (not user-writable without `sudo`), and `~/.local/bin` either doesn't exist or isn't in `~/.zshrc`. The user clicks "Install `beacon` command" and gets `"no writable bin folder on PATH; link ... yourself"`.
  * **Ticket / UI change:** In `installCLI()`, if `/opt/homebrew/bin` isn't writable, fall back to creating `~/.local/bin` (`withIntermediateDirectories: true`), symlinking `beacon` there, and automatically appending `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc` (with a confirmation checkbox), or prompt once for admin privileges via `NSAppleScript` (`do shell script "ln -sf ... /usr/local/bin/beacon" with administrator privileges`).
* **[P1] 1.4 Make the Empty State interactive with one-click CLI setup and a live Demo Job:** In `[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` (`empty`, lines 441–454), a new user sees a static card reading `Nothing running` and `beacon run -- <your command>`, while the `Install beacon command` button is hidden inside `Settings…`.
  * **Ticket / UI change:** In `RootView.empty`, check `cliPath() == nil`. If the CLI isn't installed, show a primary pill button right inside the card: **`[Install Terminal Command (beacon)]`**. Below `beacon run -- <your command>`, add a **`[Copy]`** icon button on the right edge of the code box and a secondary button **`[▶ Run 10s Demo Render]`** that spawns a built-in simulated 10-second multi-stage job (with sample procedural preview frames and ETA countdown) so the user experiences the card, thumbnail, and completion notification within 30 seconds of opening the app.
* **[P1] 1.5 Default `showSystem` to collapsed in Card mode on idle:** Showing `CPU`, `GPU`, and `MEMORY` bars at all times in the empty state makes Beacon look like an `[iStat Menus 7](https://bjango.com/mac/istatmenus/)` clone rather than a task tracker. Default `showSystem` in Card mode to appear *only when at least one job is active* (or as a single compact footer line `CPU 12% · GPU 4% · RAM 14/24 GB`), keeping full meters in Expanded mode.

### 2. Interaction and Visual Design Critique

*(Note: No screenshot files were present in the repository, so this visual and interaction audit is based on an exact line-by-line inspection of the layout geometry, colors, typography, and view hierarchy in `[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` and `[Sources/AppMain.swift](file:///Users/aravindh/Beacon/Sources/AppMain.swift)`.)*

* **[P0] 2.1 Eliminate hover-induced layout shifts in `JobView`:** In `[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` (lines 240–252), `actions` (`Pause`, `Stop`, `Finder`, `Log`, `Dismiss`) sits on the same `HStack` as `Flow(spacing: 5)` containing status/resource chips (`paused`, `tool`, `source`, `CPU 45%`, `4.2 GB`), and uses `.opacity(hover ? 1 : 0.0)`. Because `actions` still occupies layout width even at `opacity(0)`, up to `5 × 22pt = 110pt` of right-side space is permanently stolen from the chip row, forcing chips to wrap prematurely; worse, if `canPause`/`canStop` state changes, the card height jumps.
  * **Ticket / UI change:** Move `actions` out of the bottom chip `HStack` and into a floating pill overlay in the top-right corner of `JobView` (`.overlay(alignment: .topTrailing)`) with a `.regularMaterial` capsule background that fades in over the percentage badge on hover—or place `Pause`/`Stop` permanently inline next to the percentage so the user sees at a glance that jobs are controllable without hunting for hidden hover targets.
* **[P1] 2.2 De-clutter the Panel Header (`header` in `[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)`):** Lines 376–403 pack the header with: status dot, `BEACON · N RUNNING`, dynamic `play.circle`/`pause.circle` buttons for *every* configured probe (`ForEach(store.probeNames)`), `capsule` button, `rectangle.expand.vertical` button, `gearshape` button, and `xmark` button (6+ buttons in a 360pt header, leaving less than 150pt for `DragArea`).
  * **Ticket / UI change:**
    1. Replace the separate `capsule` and `rectangle.expand.vertical` buttons with a single cycling layout icon button (or 3-dot layout switcher) showing the next mode, or rely on double-clicking the header (`DragArea`) and `⌃⌥N`.
    2. Move per-probe pause buttons out of the global window header and onto the `UP NEXT · N QUEUED` section header (`[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` line 429) where the queue actually lives.
* **[P1] 2.3 Fix WCAG contrast failures in Light Mode (`Glass` + `accent` / `accent2`):** In `[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)`, `Glass` switches to `.popover` material in Light appearance (`line 125`), while `accent = Color(red: 0.30, green: 0.68, blue: 1.0)` (luminance ~0.41) and `accent2 = Color(red: 0.38, green: 0.92, blue: 0.72)` (luminance ~0.68) are used for 10–11pt text (`Text(e).foregroundStyle(accent)`, `Chip`, and `Meter` bars). Over a light wallpaper in `.popover` glass, mint-green (`accent2`) and sky-blue (`accent`) text drop below a **2.2:1** contrast ratio (WCAG AA requires 4.5:1 for small text).
  * **Ticket / UI change:** Define adaptive `NSColor` / `Color` pairs by appearance: keep `(0.30, 0.68, 1.0)` and `(0.38, 0.92, 0.72)` for `.darkAqua`, and darken to `(0.05, 0.42, 0.82)` and `(0.08, 0.58, 0.40)` in `.aqua`. Increase inner card fill from `Color.primary.opacity(0.045)` to `0.07` in light mode with a `0.5pt` `Color.primary.opacity(0.10)` border.
* **[P1] 2.4 Semantic state colors & motion discipline:** Currently in `stateColor(_:)` (`[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` line 34), `stalled` is `.yellow` and `paused` is `.orange`. On macOS light backgrounds, `.yellow` (`systemYellow`) is nearly illegible as text (`stateText(j)` in `JobView`). Furthermore, when a job is `stalled`, the progress bar turns static yellow, looking identical to a `paused` bar at a glance.
  * **Ticket / UI change:** Differentiate `paused` vs `stalled` by **pattern and iconography**, not just hue: give `paused` a desaturated slate/amber bar with a `⏸` badge, and give `stalled` an amber/orange bar with a slow 0.5 Hz pulse (when `accessibilityReduceMotion` is false) and a `⚠︎ Stalled (12m)` chip.
* **[P1] 2.5 Accessibility fixes (VoiceOver, Reduce Motion, Dynamic Type, Keyboard):**
  * **Reduce Motion:** In `Bar` (`[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` line 141), add `@Environment(\.accessibilityReduceMotion) var reduceMotion`. When `reduceMotion` is true, replace the 30 FPS indeterminate `TimelineView` shimmer with a static 40%-opacity dashed or solid capsule.
  * **Pill clipping at large text scales:** In `[Sources/AppMain.swift](file:///Users/aravindh/Beacon/Sources/AppMain.swift)` (`limits(.pill)`), height is locked to `40pt`. When `@AppStorage("textScale")` is `1.35`, the pill's font grows by 35% while the container stays 40pt, cramping the layout. Scale `defaultSize(.pill).height` and `limits(.pill)` by `CGFloat(d.double(forKey: "textScale"))`.
  * **VoiceOver & Keyboard:** Add `.accessibilityElement(children: .combine)` on `JobView` with explicit `.accessibilityAction(named: "Pause/Resume")` and `.accessibilityAction(named: "Stop")` so VoiceOver users can control jobs without hovering to reveal invisible buttons. Add `⌘,` to `buildMainMenu()` (`[Sources/AppMain.swift](file:///Users/aravindh/Beacon/Sources/AppMain.swift)` line 101) for `Settings…` (currently `keyEquivalent` is `""`!).
* **[P2] 2.6 Specific patterns to borrow from best-in-class Mac & iOS apps:**

| Existing App / System | Specific Pattern to Borrow | Exact Implementation in Beacon |
|---|---|---|
| **[iStat Menus 7](https://bjango.com/mac/istatmenus/)** & **[Stats](https://github.com/exelban/stats)** | Bi-level inline micro-bars & process attribution | In `Card` mode, replace the 3 tall vertical `Meter` stacks (`SystemView`) with a single 20pt horizontal bar: `CPU 34% [▁▂▄█] · GPU 92% [▁▆██] · RAM 18/24G`, saving 32pt of vertical height. |
| **[Raycast](https://www.raycast.com/)** | Keyboard action bar & inner rim lighting | Add a `0.5pt` top inner highlight (`LinearGradient` white `0.22` → `0.04`) inside `RootView` to match Raycast's crisp floating glass edge, and allow `⌘1`–`⌘4` when Beacon is key to pause/inspect the top 4 jobs. |
| **[CleanShot X](https://cleanshot.com/)** | Floating Quick Access Overlay thumbnail actions | Instead of requiring a double-click on the thumbnail (`JobView` line 213) to open the latest frame, show a translucent pill (`[Quick Look] [Finder]`) in the bottom-right corner of the thumbnail on hover, plus drag-out support so users can drag the latest rendered frame straight from Beacon into Slack or Discord. |
| **[Bartender](https://www.macbartender.com/)**, **[Dato](https://sindresorhus.com/dato)**, **[One Thing](https://sindresorhus.com/one-thing)** | Menu bar width budgeting & smart auto-hide | On notched MacBooks, menu bar space is scarce. Borrow One Thing's max-pixel width cap (`NSStatusItem` max 90pt) and Bartender's trigger rule: hide the menu bar text (`100% · 22m`) when idle, showing only the 16pt ring until a job starts. |
| **iOS Live Activities & Dynamic Island** | Edge-hugging ring + metric layout | In `Pill` mode (`[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` line 346), replace the static 7pt status dot + middle horizontal bar with a circular progress ring on the far left and monotonic countdown on the far right (`[◎ 64%]  Blender · scene.blend      14m left`), matching Dynamic Island's instant left/right periphery scan. |
| **Xcode Activity View** | Cross-fading single-line step ticker | In `JobView`, animate `j.message` changes with `.contentTransition(.numericText())` and `.transition(.push(from: .bottom))` constrained to 1 monospaced line so rapidly scrolling compiler/training logs look calm and readable. |
| **Docker Desktop, Transmission, [Downie](https://software.charliemonroe.net/downie/)** | Drag-and-drop intake & "Turtle / Low-Power" toggle | Borrow Downie's drop zone: dragging a folder onto the Beacon window or Dock icon opens a 1-click popover (`Watch folder — target files: [240] [Start]`). Borrow Transmission's "Turtle Mode" icon in the header to `renice +15` / throttle wrapped CPU jobs when you need to hop on a Zoom call. |

### 3. Which "Notch / Dynamic Island" Ideas Apply

* **[P1] 3.1 Don't build a Notch-only app — build a "Snap to Notch / Top Edge" anchor mode for the Pill:** Dedicated notch utilities like **[Alcove](https://favtray.com/compare/alcove)** ($14.99), **[NotchNook](https://getseam.app/blog/is-notchnook-free)** ($25 or $3/mo), **[Seam](https://getseam.app/blog/alcove-alternatives)** ($29), and **[Notchy](https://notchy.dev/best-mac-notch-apps/)** / `boring.notch` are crowded with media players, calendars, and file shelves, and **fail on external displays, Mac Studio, Mac mini, iMac, and MacBooks in clamshell mode** (where power users running 3D renders and ML jobs frequently work).
  * **Pros of a Notch mode for Beacon:** Zero screen real estate wasted on 14"/16" MacBook Pros; hovering the notch to expand from Pill (`340×32pt`) to Card (`360×300pt`) feels native and magical; completely avoids menu bar icon eviction behind the notch.
  * **Cons of a Notch-only design:** Invisible on external monitors unless duplicated; conflicts if the user already runs Alcove or Boring Notch; can't show a permanent live render thumbnail without covering the top of active app windows.
  * **Ticket / UI change:** Keep Beacon's free-floating `Panel` as the core architecture, and add a **"Dock to Top Center / Notch"** position preset in Settings (and magnetic snap when dragging the Pill within 16pt of the top-center of `NSScreen.main`). When docked to top-center on a notched display (`NSScreen.safeAreaInsets.top > 0` on macOS 12+):
    1. Render the Pill background as pure black (`Color.black`) with top corners square (`topLeadingRadius: 0, topTrailingRadius: 0, bottomLeadingRadius: 14, bottomTrailingRadius: 14`) flush against `screen.frame.maxY`, extending `90pt` to the left of the physical notch (showing the progress ring + `%`) and `90pt` to the right (showing `ETA`).
    2. When the cursor hovers inside that top-center region for `180ms`, spring-animate (`response: 0.32, dampingFraction: 0.82`) the window frame into the `Card` layout below the notch, and collapse back to the flanking notch wings `300ms` after mouse exit.

### 4. Progress-Detection Robustness

* **[P0] 4.1 Fix the `level` latching and `tqdmKey` lock bugs in `ProgressParser` (`[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)`):**
  1. **The `tqdmKey` multi-epoch freeze (`[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` lines 211–220):** `tqdmKey` is set to `desc + "|" + g[4]` (e.g., `"Epoch 0|100"`). It only switches to a new bar if `tqdmKey == key || (frac ?? 0) >= 0.999`. In **PyTorch Lightning** and standard `tqdm`, fast bars throttle terminal writes (`mininterval = 0.1s`) and often jump from `96%|...| 96/100` to tearing down or starting `Epoch 1:   2%|...| 2/100` without ever flushing a literal `100%|...| 100/100` line! Because `frac` stayed at `0.96 < 0.999` and `key` changed to `"Epoch 1|100"`, `ProgressParser` ignores `Epoch 1` through `Epoch N` forever.
  2. **The `level` specificity ratchet (`[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` lines 155–169):** If stage 1 of a script runs `curl` (`level = 3`) and finishes at `99%`, and stage 2 runs a build counter (`[12/300]`, `level = 2`), `set(2, ...)` returns `false` because `lv < level` and `resetIfFinishedBar()` only fires when `f >= 0.999`.
  * **Ticket:** Allow a lower-level parser or a new `tqdmKey` to take over whenever either (a) the previous source reached `>= 0.95` and a new counter starts at `<= 0.15`, or (b) more than `5 seconds` (or `25 lines`) have elapsed since the higher-level source last matched.
* **[P0] 4.2 Tool-by-tool audit of what `ProgressParser` currently misses or misreads:**

| Tool | Sample Real Output | What Current `ProgressParser` Does (`[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)`) | Exact Fix Needed |
|---|---|---|---|
| **HandBrakeCLI** | `Encoding: task 1 of 2, 45.23 % (120.5 fps, avg 118.2 fps, ETA 00h12m34s)` | **Misreads:** `Self.counter` (level 2) matches `task 1 of 2` (`50%`) *before* `Self.percent` (level 1, `45.23%`), locking the bar at 50% for the entire encode and dropping `ETA 00h12m34s`. | Add a dedicated `handbrake` regex at level 3 matching `task (\d+) of (\d+),\s*(\d+(?:\.\d+)?)\s*%.*?(?:ETA\s*(\d+h\d+m\d+s))?` and remove `tasks?` from `Self.counter`. |
| **Keras (`model.fit`)** | `120/500 [======>.......] - ETA: 42s - loss: 0.2341 - accuracy: 0.912` | **Misses completely:** `120/500 [===>` has no keyword before `120/500`, no unit after `500`, and `]` is after the bar, so `cargo`, `counter`, `counterAfter`, and `bracket` all fail; `notProgress` blocks nothing because there is no `%`. | Match `^\s*(\d+)/(\d+)\s+\[[=>.\s-]+\]\s*-\s*(?:ETA:\s*([0-9:hms]+))?` at level 3. |
| **Docker pull / buildx** | `a3ed95caeb02: Downloading [===>   ]  12.3MB/45.6MB` (interleaved across 8 layers) | **Thrashing:** Matches `Self.bytes` for each layer separately (`27%`, then `80%`, then `5%`), causing `EtaEngine` (`p < last.p - 0.02`) to wipe `samples` on every line. | Track `<hex_id>: Downloading x/y` in a `[String: (done: Double, total: Double)]` dictionary inside `ProgressParser` and sum `done / total` across all seen layer IDs. |
| **`rsync --info=progress2`** | `1,234,567,890  45%  112.34MB/s    0:00:12 (xfr#5, ir-chk=1020/3450)` | **Drops ETA & jumps:** `ir-chk=1020/3450` doesn't match `counter`, so it falls through to bare `Self.percent` (`45%`, level 1), throwing away rsync's `0:00:12` column. | Add `rsync` regex at level 3 matching `^\s*[\d,]+\s+(\d{1,3})%\s+[0-9.]+[kMGT]?B/s\s+(\d+:\d+:\d+)`. |
| **`yt-dlp`** | `[download]  45.2% of   1.20GiB at   12.34MiB/s ETA 01:23` | **Drops ETA & byte counts:** Uses `% of 1.20GiB` instead of `x/y GiB`, falling through to level 1 `percent` and losing `ETA 01:23`. | Add `ytdlp` regex at level 3: `\[download\]\s+(\d+(?:\.\d+)?)%\s+of\s+~?\s*([0-9.]+)([KMGT]i?B)(?:.*?ETA\s+([0-9:]+))?`. |
| **`aria2c`** | `[#408b2a 24MiB/100MiB(24%) CN:1 DL:12MiB ETA:6s]` | **Drops ETA:** `Self.bytes` expects `eta 00:06` or space-prefixed `6s$` at end of line, missing `ETA:6s]`. | Allow `ETA[:\s]+((?:\d+h)?(?:\d+m)?\d+s|[0-9:]+)` anywhere after the byte fraction in `Self.bytes`. |
| **Hugging Face `Trainer`** | Non-TTY / log lines: `{'loss': 0.412, 'grad_norm': 1.2, 'learning_rate': 2e-5, 'epoch': 1.45}` | **Misses:** When `Trainer` logs dict lines or runs multiple sub-bars (dataset map `tqdm` -> train `tqdm` -> eval `tqdm`), eval bar (`100%`) resets or hijacks outer epoch progress. | Ignore `tqdm` bars whose description starts with `Evaluating`, `Validation`, `Sanity Checking`, or `Map:`, or surface them as `stage` while preserving the outer training bar's `frac`. |
| **ComfyUI / SD WebUI** | `100%\|██████████\| 20/20 [00:03<00:00, 6.12it/s]` (repeats 10x for batch size 10) | **False 100% every 3s:** Each image in a batch of 10 runs a 20-step `tqdm` bar from 0→100%. | Detect repeated identical-total `tqdm` loops (`total == 20` seen `k` times) and display `stage: "run #k"` or combine with `[PromptServer] Prompt executed` / output folder file count. |
| **Ollama / LM Studio** | `pulling 6a0746a1ec1a... 100%` followed by `pulling 12ab34... 15%` | **Resets per layer:** Multi-layer pulls reset `0→100%` per blob digest, though the 95%-mass weight layer is the first one. | Key byte progress by digest prefix (`pulling ([0-9a-f]+):`) and aggregate total bytes across seen layers, just like Docker. |
| **Unreal / Gradle / `npm` / `xcodebuild`** | Unreal: `Compiling shaders (4,210/12,500)`; Gradle: `<===---> 45% EXECUTING [1m 12s]` | **Commas break regexes:** Every regex in `[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` uses `(\d+)`, which fails on comma-separated thousands (`4,210/12,500`). | Replace `(\d+)` in `counter`, `counterAfter`, and `bracket` with `(\d[\d,]*)` and strip commas in `num()`. |

* **[P1] 4.3 Community Parser Recipe System — Declarative JSON/TOML vs. JavaScriptCore vs. Lua:**
  * **Verdict:** Ship **Declarative JSON/YAML Recipes first (P1)**, with an optional **JavaScriptCore (`JSContext`) escape hatch (P2)**. Do **not** embed Lua (breaks your zero-dependency single-binary build and adds C bridging maintenance, whereas `JavaScriptCore.framework` is built into macOS with zero binary size increase and zero network/filesystem access by default).
  * **Recipe Schema (`~/Library/Application Support/Beacon/recipes/*.json`):**
    ```json
    {
      "name": "handbrake",
      "matchCommand": "(?i)HandBrakeCLI",
      "priority": 35,
      "rules": [
        {
          "pattern": "Encoding: task (\\d+) of (\\d+),\\s*([0-9.]+)\\s*%.*?(?:ETA\\s*(\\d+h\\d+m\\d+s))?",
          "progress": "$3 / 100",
          "stage": "Task $1/$2",
          "etaGoDuration": "$4"
        }
      ]
    }
    ```
  * Add `beacon parse --recipe myrecipe.json logfile.txt` to `[Sources/CLI.swift](file:///Users/aravindh/Beacon/Sources/CLI.swift)` so contributors can test and submit recipes via PR in 30 seconds.
* **[P1] 4.4 Multi-stage job representation (`download → load → generate → encode`):**
  * Currently, when progress drops (`p < last.p - 0.02`), `EtaEngine` wipes all samples and restarts `0–100%`, giving the user no sense of how many stages have completed or whether the job is on step 1 or step 4.
  * **Ticket / UI change:** In `ProgressParser`, whenever a stage reset occurs (either via `BEACON_STAGE`, `TOTAL_FRAMES`, a new `tqdmKey` after completion, or a progress drop from `>0.90` to `<0.10`), append the completed stage to a `completedStages: [String]` array on `JobRecord` and increment `stageIndex`. In `JobView`, render tiny segmented stage dots (`● ● ◉ ○ Stage 3: Encoding`) above the progress bar, and label the ETA as `12 min left (this stage)` whenever total stage count is unknown, so Beacon never pretends a stage's ETA is the whole command's ETA.

### 5. ETA Quality

* **[P0] 5.1 Fix two active bugs in `EtaEngine` and `Store.tick()` (`[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` & `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)`):**
  1. **1 Hz exponential decay bug (`[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` lines 294–298):** `Store.tick()` calls `e.estimate(now: now)` every **1.0 second** even when no new progress sample arrived (`samples` is unchanged). Inside `estimate(now:)`, `shown` is mutated on every call via `blended = decayed + 0.25 * (raw - decayed)`. Because it runs at 1 Hz instead of only when `add(_:at:)` receives a new sample, the 0.25 smoothing factor actually decays by $1 - 0.75^{10} = 94.4\%$ every 10 seconds, making the smoothing window nearly useless on tasks that update every 15–30 seconds!
     * **Fix:** Compute `smoothedRaw` *only inside `add(_:at:)`* when a new progress sample arrives, store `(smoothedRate, lastSampleTime, lastSampleProg)`, and make `estimate(now:)` a pure read function (`max(0, (1 - last.p) / smoothedRate - (now - last.t))`).
  2. **Tool-reported `etaSec` reset bug on non-progress log lines (`[Sources/CLI.swift](file:///Users/aravindh/Beacon/Sources/CLI.swift)` line 255 & `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` line 183):** When `tqdm` or `Blender` reports `etaSec = 120`, and then prints 10 lines of normal stdout text over the next 20 seconds, `ProgressParser.feed` sets `changed = true` (because `message` changed) while leaving `etaSec = 120`. `CLI.publish()` writes `r.updated = now` with the stale `r.etaSec = 120`, and `Store.tick()` calculates `vm.eta = max(0, own - (now - r.updated))` — resetting the countdown back to `120s` on every stdout line!
     * **Fix:** Track `etaUpdatedAt: Double` separately from `r.updated` in `ProgressParser` and `JobRecord` so `etaSec` counts down from the exact timestamp `etaSec` was parsed.
* **[P1] 5.2 Better estimator for nonlinear jobs (warmup, heavy middle frames, tail slowdown):**
  * Linear blending (`0.85 * recent + 0.15 * all` in `[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` line 289) fails in three common cases:
    1. **Model compilation / warmup:** First 1% takes 45 seconds (Metal shader compile / weight load), next 99% takes 50 seconds. For the first 30 seconds of step updates, `rAll` is dragged down by the 45-second warmup at `p = 0`.
       * **Fix:** Anchor `first` in `EtaEngine` at the **first sample where `p > 0`** (excluding the `t_start -> t_first_step` initialization latency from the per-step velocity calculation!). That single change fixes warmup bias across PyTorch, ComfyUI, and Blender (BVH build before sample 1).
    2. **3D animations with heavy middle frames:** Use an **Exponentially Weighted Moving Average (EWMA) of step durations ($\Delta t / \Delta p$)** alongside rolling variance ($\sigma^2$).
    3. **Bursty downloads:** Compute harmonic/EMA throughput over a 15-second sliding time bucket rather than point-to-point slopes.
* **[P1] 5.3 Honest uncertainty ranges ("about 20–35 min"):**
  * Compute the **P25 and P75 pace** across the last $N$ progress increments ($\Delta t_i / \Delta p_i$). When the Coefficient of Variation ($CV = \sigma / \mu$) of step pace exceeds `0.25` (or when `samples.count < 5` and remaining time $> 5\text{ min}$), display a range in `JobView`: **`18–28 min left`** instead of a false-precision **`22 min left · done 02:02`**, and hide the exact clock time (`done HH:mm`) until $CV < 0.25$.
* **[P1] 5.4 Historical Command Fingerprinting ("ETA from Second One"):**
  * Persist a compact ring buffer (`history.json`, capped at 500 entries) in `~/Library/Application Support/Beacon/`.
  * Normalize each completed job into a signature: ` executable + normalized_flags (stripping timestamps/temp paths) + cwd + total + unit`. Store `(medianDuration, stageCount, normalizedProgressCurve: [Double])` (a 10-bucket decile lookup table `[t_10%, t_20%, ..., t_100%]`).
  * Next time the user runs the same build, test suite, or render script:
    1. Immediately at `0%` (before any output is parsed!), show **`~14 min left (based on 4 past runs)`** in muted secondary text.
    2. As real progress `p` arrives, map `p` through the historical decile curve (Bayesian blend: $(1 - p) \times \text{prior} + p \times \text{liveEWMA}$) so nonlinear jobs (e.g., an Xcode build where the final 10% linking step takes 40% of wall time) predict accurately!

### 6. Integrations That Would Make This Indispensable (Ranked by Value ÷ Effort)

| Rank | Integration | Value (1–5) | Effort (S/M/L) | Why & How to Build It (P0/P1/P2) |
|---|---|---|---|---|
| **1** | **[P0] Shell Hook (`preexec`/`precmd` for zsh/bash/fish)** | 5 | **S** (1 day) | **Highest ROI:** Users forget to prefix commands with `beacon run --`. Add `eval "$(beacon init zsh)"` which uses `zsh-Hook` (`add-zsh-hook preexec` / `precmd`) to auto-register any foreground terminal command that runs longer than **15 seconds** (reading its PID, command line, and CWD automatically), and marks it `done`/`failed` with the exit code in `precmd`! |
| **2** | **[P1] Python package + `tqdm` drop-in (`beacon- monitor`)** | 5 | **S** (1 day) | Publish a 100-line zero-dependency PyPI package (`pip install beacon-mac`) that writes directly to `~/Library/Application Support/Beacon/jobs/<id>.json` and provides `from beacon import tqdm, track` plus a Hugging Face `TrainerCallback` and PyTorch Lightning `Callback`. |
| **3** | **[P1] Built-in Webhook / ntfy.sh / Telegram / Slack / Pushover UI** | 5 | **S** (1–2 days) | Right now `notifyCommand` requires editing `config.json` by hand. Add a 1-line **"Webhook / ntfy / Telegram URL"** field in `SettingsView` with a `[Test]` button. Supporting `https://ntfy.sh/<topic>` gives every user free iPhone/Watch push notifications in 10 seconds with zero backend! |
| **4** | **[P1] Blender Add-on (`beacon_blender.py`)** | 5 | **S** (1 day) | A 80-line single-file Blender add-on using `bpy.app.handlers.render_init`, `render_write`, `render_stats`, and `render_complete`. Tracks GUI renders launched inside Blender (not just CLI `-b` renders!) with exact frame/sample progress and viewport/render preview thumbnails written straight to `Paths.jobs`. |
| **5** | **[P1] ComfyUI Custom Node / WebSocket Watcher** | 4.5 | **S** (1–2 days) | ComfyUI already runs a local WebSocket at `ws://127.0.0.1:8188/ws` broadcasting `progress` (`value`, `max`), `executing` (node ID), and preview JPEGs. Beacon can auto-connect to `localhost:8188` as a built-in toggle in Settings—zero ComfyUI node installation required! |
| **6** | **[P1] macOS Shortcuts & `AppIntents`** | 4 | **S** (2 days) | Expose `StartJobIntent`, `UpdateJobIntent`, `FinishJobIntent`, and `GetActiveJobsIntent` via Swift `AppIntents` so users can track Compressor exports, Folder Actions, or trigger HomeKit lights when a render finishes. |
| **7** | **[P1] Remote SSH Job Wrapper (`beacon ssh host -- cmd`)** | 4.5 | **M** (3 days) | Wraps `ssh -t host "<cmd>"` locally via `cmdRun()` so remote Linux GPU training/renders get full progress parsing, ETA, and stall detection on the Mac with zero agent installation on the Linux box. |
| **8** | **[P2] Local HTTP/SSE Server (`127.0.0.1:42890`)** | 3.5 | **S** (1 day) | Let any local language, browser extension, or Stream Deck plugin `POST /jobs` or subscribe to `GET /events` (Server-Sent Events) without touching the filesystem. |
| **9** | **[P2] Raycast & VS Code Extensions** | 3.5 | **M** (3 days) | A Raycast command reading `status.json` to list/pause/kill jobs from `⌘Space`, and a VS Code task listener that pipes long `tasks.json` builds into Beacon. |
| **10** | **[P2] GitHub Actions Built-in Probe (`gh run list`)** | 3.5 | **S** (1 day) | Ship a pre-built toggle in Settings that polls `gh run list --status in_progress --json ...` for active repo workflows so CI deploys appear right alongside local builds. |
| **11** | **[P2] macOS Interactive Widgets (`WidgetKit`)** | 2.5 | **M** (4 days) | Low priority: WidgetKit limits background refresh budgets (~15 min unless driven by push/relevance) and Beacon is already a floating desktop HUD. |
| **12** | **[P2] iPhone Live Activity + Apple Watch Companion** | 4.5 | **L** (2 weeks) | High delight ("check my 4-hour Blender render on my iPhone Lock Screen while making coffee"), best built in v2.0 via APNs ActivityKit push relay or iCloud CloudKit. |

### 7. Remote and Multi-Machine Architecture

* **[P1] 7.1 Compare the three remote architectures:**

| Dimension | 1. SSH Tailing / Wrapper (`beacon ssh` / `ssh tail`) | 2. Outbound Agent (`beacon-agent` on Linux/Mac) | 3. Tiny Cloud Relay (for NAT / iPhone / Multi-site) |
|---|---|---|---|
| **Setup Friction** | **Zero remote install:** Uses existing `~/.ssh/config` and keys. Works on any Linux GPU box, RunPod, Lambda, or second Mac immediately. | **Low–Medium:** Requires installing a static Linux/macOS binary (`curl \| sh`) and configuring a target host/token. | **Lowest for mobile:** Scan a QR code or paste an API key; works across NATs and cellular networks. |
| **Resilience to Disconnects** | If the Mac sleeps or Wi-Fi drops, plain `ssh` dies unless paired with `tmux`/`nohup` + remote log tailing (`ssh host tail -n +1 -f /tmp/beacon.log`). | **High:** Job continues on the remote host; agent buffers state and reconnects when the Mac wakes. | **Highest:** Relay holds the latest 4 KB state snapshot; Mac and iPhone see live status even if the Mac was asleep. |
| **Preview Thumbnails** | Easy over existing SSH multiplexed socket (`ControlMaster`) via `scp` or inline base64 OSC escape codes. | Needs an HTTP/WebSocket endpoint or Tailscale/WireGuard tunnel. | Requires E2EE blob upload or stripping thumbnails to metadata-only. |
| **Security & Privacy** | **Best:** Reuses OpenSSH authentication, no open ports, no third-party servers. | Good over **Tailscale** or SSH reverse tunnel (`-R`); risky if exposing a raw port on LAN/WAN. | Requires End-to-End Encryption (X25519 + ChaCha20-Poly1305) so command lines/filenames aren't readable by your server. |

* **[P1] 7.2 Recommended two-step rollout:**
  1. **Ship `beacon ssh <host> -- <cmd>` + `beacon attach <host>` in v1.1 (Effort: S/M):**
     * `beacon ssh gpu-box -- python train.py` runs `ssh` inside your existing `cmdRun()` PTY wrapper, tagging `vm.source = "ssh:gpu-box"` (shown as a `@gpu-box` chip in `JobView`).
     * Support **inline base64 thumbnails over stdout** (`BEACON_THUMB_B64 <base64_webp>`) so remote jobs can send a 15 KB WebP preview frame directly through the SSH stdout stream without needing `scp` or shared folders!
     * For jobs started inside `tmux` on a remote server, provide a 50-line POSIX shell script (`beacon-remote.sh`) that writes `/tmp/beacon-status.json` on the server, and let Beacon poll `ssh -o ControlMaster=auto <host> cat /tmp/beacon-status.json` via your existing `ProbeConfig` system!

### 8. macOS Engineering Review (Code-Level Audit)

* **[P0] 8.1 Fix critical PTY, `termios`, and `SIGTTIN`/`SIGTTOU` bugs in `cmdRun()` (`[Sources/CLI.swift](file:///Users/aravindh/Beacon/Sources/CLI.swift)`):**
  1. **Host terminal (`fd 0`) left in canonical + echo mode (`[Sources/CLI.swift](file:///Users/aravindh/Beacon/Sources/CLI.swift)` lines 120–198):** When `interactive` is true (`isatty(0) != 0 && tcgetpgrp(0) == getpgrp()`), `cmdRun()` disables `ECHO` on the `slave` PTY (`t.c_lflag &= ~tcflag_t(ECHO)`) and spawns a thread reading `fd 0` (`read(0, &b, b.count)`) and writing to `master`. However, `fd 0` itself is still in canonical (`ICANON`) and `ECHO` mode! If the wrapped command prompts for a password (e.g., `sudo`, `ssh`, `ansible`) or reads single keystrokes (`ffmpeg` asking `[y/N]` or firing `q` to stop cleanly):
     * Passwords typed by the user are **echoed in cleartext** by the outer terminal (`fd 0`) even though the child turned off echo on `slave`!
     * Single-key commands (`q` in `ffmpeg`) aren't sent to `master` until the user presses Enter.
  2. **Disabling `ONLCR` on `slave` breaks TUI and `\r` progress bars (`[Sources/CLI.swift](file:///Users/aravindh/Beacon/Sources/CLI.swift)` line 127):** You set `t.c_oflag &= ~tcflag_t(ONLCR)` with the comment `// keep "\n" as is, so 'beacon run ... > file' is byte-identical`. When stdout (`fd 1`) is redirected to a file (`isatty(1) == 0`), you shouldn't be translating `\n` to `\r\n`, OR you should only disable `ONLCR` when `isatty(1) == 0`. And if you want `beacon run cmd > file` to be byte-identical, stderr (`fd 2`) and stdout (`fd 1`) are merged into `slave` (`posix_spawn_file_actions_adddup2(&fa, slave, 1)` and `2` on lines 138–139)! That means `beacon run -- cmd > out.json` **corrupts `out.json` with stderr progress bars**!
     * **Ticket:** Only attach `slave` (PTY) to **stderr (`fd 2`)** when `isatty(1) == 0` (stdout is piped/redirected to a file), leaving `fd 1` connected directly to the caller's pipe! Almost all CLI tools (`curl`, `tqdm`, `ffmpeg`, `cargo`) draw progress bars on `stderr` and write data to `stdout`. Separating `stdout` when `!isatty(1)` makes `beacon run -- ffmpeg ... -f matroska - | ffplay -` actually work without corrupting the stdout stream!
  3. **Missing controlling terminal & `SIGTTIN`/`SIGTTOU` stops (`[Sources/CLI.swift](file:///Users/aravindh/Beacon/Sources/CLI.swift)` lines 148–149):** `posix_spawnattr_setflags` sets `POSIX_SPAWN_SETPGROUP` (`pgid = pid`), putting the child in a new process group on the outer terminal session without calling `setsid()` + `ioctl(slave, TIOCSCTTY, 0)` on the `slave` PTY. Because `slave` is not the child's controlling terminal, any child opening `/dev/tty` (like `ssh`, `sudo`, `gpg`, or `less`) either hits the outer terminal from a background process group (triggering `SIGTTIN`/`SIGTTOU` and freezing in state `T`, which `Store.swift` line 172 misreports as `"paused"`) or fails to open `/dev/tty`.
     * **Ticket:** Use `forkpty(&master, nil, &t, &ws)` in a small C shim or helper (or pass `POSIX_SPAWN_SETSID` in `posix_spawnattr_setflags` on macOS so the child starts a new session and acquires `slave` as its controlling terminal).
* **[P0] 8.2 Fix the ASCII filename sorting bug in `countFiles()` (`[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` line 322):**
  * Look at `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` line 322 inside `countFiles(_:ext:)`:
    ```swift
    if images.contains(e) && e != "exr" && e != "hdr", newest == nil || f > newest! { newest = f }
    ```
  * Because `f > newest!` uses standard lexicographical ASCII string comparison instead of file modification date or natural numeric sort (`localizedStandardCompare`), if a render writes `frame_1.png`, `frame_2.png`, ..., `frame_9.png`, `frame_10.png`, `"frame_9.png" > "frame_10.png"` is `true`! The live thumbnail gets stuck on `frame_9.png` all the way from frame 10 through frame 89!
  * **Ticket:** Use `f.localizedStandardCompare(newest!) == .orderedDescending` (or check `.contentModificationDateKey` via `URL.resourceValues`) in `countFiles()`.
* **[P0] 8.3 Eliminate `/bin/ps` spawning and 1 Hz idle polling (`[Sources/System.swift](file:///Users/aravindh/Beacon/Sources/System.swift)` & `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)`):**
  * Spawning `/bin/ps -axo pid=,ppid=,pgid=,stat=,rss=,%cpu=,command=` via `Process()` every 2 seconds (`[Sources/System.swift](file:///Users/aravindh/Beacon/Sources/System.swift)` line 96) forks a subprocess, reads ~50 KB of text across a pipe, and parses 600 lines of text 30 times a minute—even when zero jobs are running and the window is hidden (`panel.isVisible == false`). This accounts for most of your 5% CPU footprint and causes significant battery drain (`wakeups_resource.diag`).
  * **Ticket:**
    1. Replace `/bin/ps` with native Darwin `<libproc.h>` calls (`proc_listallpids` + `proc_pidinfo(pid, PROC_PIDTBSDINFO, ...)` for `pbi_ppid`, `pbi_pgid`, `pbi_status` (`SIDL`/`SRUN`/`SSTOP`) and `proc_pidinfo(pid, PROC_PIDTASKINFO, ...)` for `pti_resident_size` and `pti_total_user + pti_total_system`). It runs in-process in `<0.2ms` with **zero subprocess spawns** and **zero allocations**.
    2. Make `Store.timer` adaptive:
       * When `jobs.isEmpty && !panel.isVisible`: **stop the 1s timer completely**! Watch `Paths.jobs` and `Paths.config` using `DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: q)` (`kqueue`). Idle CPU drops from **5% to 0.0%**.
       * When `panel.isVisible && jobs.isEmpty`: tick `SystemMonitor` every `3.0s` (or stop it if `showSystem == false`).
       * Only tick at `1.0s` when `!jobs.isEmpty`!
* **[P1] 8.4 Fix File-Based IPC Races between CLI (`publish`), `beacon update`, and App (`Store.tick`):**
  * Currently in `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` (lines 154–162), `Store.tick()` mutates `r.state` and calls `r.save()` directly on `Paths.job(id)`, while `cmdRun()` in `[Sources/CLI.swift](file:///Users/aravindh/Beacon/Sources/CLI.swift)` and nested `beacon update $BEACON_JOB` calls inside the script also overwrite `Paths.job(id)`. If a nested script runs `beacon update $BEACON_JOB --stage "post-processing"`, `cmdRun()`'s `publish()` timer overwrites `Paths.job(id)` 500ms later from its in-memory `recBox`, erasing the `beacon update` changes!
  * **Ticket:** In `cmdRun()`'s `publish()`, either check the `mtime` of `Paths.job(id)` before saving and merge external fields, or route `beacon update` when `$BEACON_JOB` is set to emit `BEACON_*` lines or write to a sidecar/pipe.
* **[P1] 8.5 Fix SwiftUI re-render storms in an always-visible window (`[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` & `[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)`):**
  * `Store` is a single `ObservableObject` holding `@Published var jobs`, `@Published var sys`, `@Published var cpuHist`, and `@Published var gpuHist`. Every 2 seconds, `sys`, `cpuHist`, and `gpuHist` mutate on the main thread (`[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` line 116). Because `RootView` and every `JobView` subscribe to `@ObservedObject var store: Store`, mutating `store.sys` forces SwiftUI to re-evaluate the `body` of `RootView` and **every `JobView`**—even in `.pill` mode or when `showSystem == false`!
  * Similarly, in `Bar` (`[Sources/UI.swift](file:///Users/aravindh/Beacon/Sources/UI.swift)` line 141), `TimelineView(.animation(minimumInterval: 1 / 30))` runs at 30 FPS continuously whenever any visible job has `fraction == nil`, even if `panel.isVisible == false`!
  * **Ticket:**
    1. Split `SystemMonitor` readings into a separate `final class SystemStore: ObservableObject` injected *only* into `SystemView` (and the idle GPU label in `pill`), so `JobView` only re-renders when `JobVM` actually changes.
    2. Pause `TimelineView` in `Bar` when `!panel.isVisible` or `!NSWorkspace.shared.frontmostApplication` / screen is asleep (`NSWorkspace.screensDidSleepNotification`).
* **[P1] 8.6 Single Binary vs. Split CLI + App (`main.swift`):**
  * Having a single 1.5 MB binary (`[Sources/main.swift](file:///Users/aravindh/Beacon/Sources/main.swift)`) symlinked to `/opt/homebrew/bin/beacon` is a great indie architecture, with **one caveat**: `import AppKit` at the top of `main.swift` forces the dynamic linker (`dyld`) to load `AppKit`, `SwiftUI`, `Carbon`, and `UserNotifications` on every CLI invocation (`beacon update`), adding ~18ms of startup overhead and potentially triggering WindowServer connections in headless SSH sessions onto the Mac.
  * **Verdict:** You do **not** need a privileged helper (`SMJobBless` / `SMAppService.daemon`) because all your metrics (`host_processor_info`, `IOAccelerator`, `host_statistics64`) work in user space without root. Keep the single binary for v1.0; if CLI latency in tight bash loops (`beacon update`) matters, compile a 200 KB `beacon-cli` binary from just `Core.swift + CLI.swift + SelfTest.swift` inside `Beacon.app/Contents/MacOS/beacon` and symlink that.
* **[P1] 8.7 Sandboxing, Hardened Runtime, Notarization, and Mac App Store vs. Direct:**
  * **Direct Distribution (Developer ID + Hardened Runtime + Notarization):** **Nothing breaks.** Hardened Runtime (`codesign --options runtime`) allows `openpty`, `posix_spawnp`, `kill(-pid, ...)`, `IOServiceGetMatchingServices("IOAccelerator")`, `/bin/ps` / `libproc`, and reading `~/Library/Application Support/Beacon/` with **zero special entitlements** needed.
  * **Mac App Store (App Sandbox required):** **Almost everything breaks.** Under `com.apple.security.app-sandbox`:
    * Sending signals (`kill(pid, SIGSTOP/SIGINT)`) to external processes fails with `EPERM`.
    * Inspecting other processes via `/bin/ps` or `proc_listallpids` is blocked or restricted.
    * Executing arbitrary user commands in `ProbeConfig` (`execProbe`) or `notifyCommand` is blocked outside the sandbox container.
    * Symlinking `/opt/homebrew/bin/beacon` is blocked without an explicit user file-open panel.
  * **Verdict:** Distribute **Direct-first** (website `.dmg` + Homebrew Cask + Setapp) using Developer ID + Notarization. Skip the Mac App Store for v1.0.

### 9. Reliability and Trust

* **[P0] 9.1 Five ways Beacon's numbers currently lie (and how to fix each):**
  1. **Multi-pass / sub-bar false 100%:** A job prints `100%` on a weight download (`level = 3`), then runs inference silently for 20 minutes. `resetIfFinishedBar()` (`[Sources/Core.swift](file:///Users/aravindh/Beacon/Sources/Core.swift)` line 166) only resets when the *next* non-progress line arrives. If the inference phase prints *nothing* until it finishes, Beacon stays frozen at **`100% · finishing`** for 20 minutes!
     * **Fix:** Never show `100%` while `state == "running"` unless `done == total` on a folder watch; cap displayed running progress at **`99%`** (`min(99, Int(f * 100))`) and show `99% · wrapping up…` if a sub-bar hit 1.0 while the process is still alive and consuming CPU/GPU.
  2. **`detectOutput()` counting unrelated files (`[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` lines 270–300):** If a user runs `beacon run --total 100 -- python train.py --data /Users/me/dataset`, `detectOutput()` scans every directory path mentioned on the command line (including `/Users/me/dataset` if another process modifies files there, or `.ckpt`/`.log` files written to the output folder) and counts **any regular file** (`(at[.type] as? FileAttributeType) == .typeRegular`) modified since `r.started - 2` as a "frame"! If `train.py` writes `config.yaml`, `events.out.tfevents`, and `model.pt`, Beacon reports `3 / 100 frames (3%)`.
     * **Fix:** In `detectOutput()`, only auto-count files whose extension matches media/frame types (`png`, `jpg`, `exr`, `webp`, `tif`, `mp4`, `mov`, `wav`) unless `--frames-dir` was explicitly passed.
  3. **PID reuse after reboot or long sleep:** If `Beacon.app` quits or the Mac reboots while a job file has `state == "running"` and `wrapperPid = 1420`, and on reboot another process happens to own PID 1420 (`pidAlive(1420) == true`), Beacon thinks the dead job is still running forever!
     * **Fix:** Record `bootTime` (`sysctl kern.boottime`) or process start time (`pbi_start_tvsec` from `proc_pidinfo`) in `JobRecord`. If the current PID's start time doesn't match `rec.started ± 10s`, mark the job `lost`.
  4. **CPU % normalization confusion (`[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` line 169):** `vm.cpu` divides `ps` `%cpu` by `activeProcessorCount` (so a single-threaded stuck Python loop on a 12-core Mac shows `CPU 8%`, making the user think the process is idle when 1 core is pegged at 100%).
     * **Fix:** Show `CPU 100% (1 core)` or keep `vm.cpu` normalized to 0–100% of machine capacity while adding a tooltip `1.0 of 12 cores busy`, and flag a job as **`Idle (0% CPU/GPU for 3m)`** if both `vm.cpu < 1%` and `sys.gpu < 2%` for 3 minutes.
  5. **System sleep skewing `EtaEngine`:** When a MacBook lid closes for 2 hours and wakes up, `Date().timeIntervalSince1970` jumps by `+7200s`. `EtaEngine` calculates `(last.p - first.p) / span` across the 2-hour sleep gap, collapsing the estimated rate by 10x and reporting **"14 hours left"** for a 10-minute job!
     * **Fix:** Observe `NSWorkspace.willSleepNotification` and `NSWorkspace.didWakeNotification` in `Store`, accumulate `sleepDuration`, and feed **active awake time (`now - totalSlept`)** into `EtaEngine` and `stallNotified`!
* **[P1] 9.2 Surface uncertainty without looking broken:**
  * Distinguish three visual states in `JobView`:
    * **`warming up…`** (first 15 seconds, `fraction == nil`, `cpu > 5%`): show a calm breathing dot + live CPU/RAM chips (`CPU 85% · 4.2 GB`) so the user sees the process is alive and loading weights.
    * **`working · 14m elapsed`** (`fraction == nil` after 15 seconds): replace the 30 FPS bouncing bar with a subtle activity pulse tied to actual CPU/GPU activity (`Running — no % reported by tool · CPU 92%`).
    * **`estimating… (2/5 samples)`** (`fraction != nil`, `samples.count < 2` or span `< 5s`): show the exact count (`Frame 1 / 240`) immediately while waiting for frame 2 to compute rate.
* **[P2] 9.3 Privacy-respecting diagnostics (100% local + user-initiated feedback):**
  * **Zero automatic network telemetry.** Power users running proprietary client 3D assets, unreleased codebases, or local LLMs hate background analytics in a process-monitoring utility, and "Zero network calls, 100% local" is a major marketing selling point on Hacker News and `r/macapps`.
  * Instead, add a **"Report Unrecognized Output…"** item on every job's right-click context menu. Clicking it opens a local preview sheet showing the last 30 lines of the job's log with file paths and usernames automatically scrubbed (`/Users/aravindh/...` → `/Users/USER/...`), and lets the user click **"Copy GitHub Issue"** or **"Test Parser"** (`beacon parse`).

### 10. Positioning and Naming

* **[P1] 10.1 First paying customer (Beachhead Persona):**
  * **Primary Beachhead:** **Mac-based AI & 3D Technical Creators ("Local GPU Power Users")** — people running Blender Cycles/EEVEE, ComfyUI, Ollama/LM Studio, mlx-lm, PyTorch/MPS training, `ffmpeg`, and DaVinci Resolve/HandBrake on Apple Silicon MacBook Pros and Mac Studios (24 GB–192 GB unified memory).
    * **Why they pay first:** Their jobs take 5 minutes to 12 hours (unlike 20-second `cargo` builds); their jobs compete for unified memory and trigger swap/thermal throttling on MacBooks; and they constantly switch between GUI apps (Blender, Resolve) and CLI/Python scripts (`ffmpeg`, `tqdm`, `ollama`).
  * **Secondary Persona:** Full-stack / mobile / ML developers running long `xcodebuild`, Docker builds, dataset preprocessing, and `rsync`/cloud backups.
* **[P1] 10.2 One-Line Pitch:**
  * **Headline:** *"Dynamic Island for every render, model, and long command on your Mac."*
  * **Sub-headline:** *"A tiny, always-on-top HUD that reads progress, ETA, live previews, and GPU/memory health from any terminal command or render folder—without changing your scripts."*
* **[P1] 10.3 Naming Conflict Audit for "Beacon" & 10 Alternatives:**
  * **Conflict check:** "Beacon" has **high collision noise** on macOS and the App Store:
    1. **[Window Beacon](https://apps.apple.com/us/app/window-beacon/id6758910644?mt=12)** (macOS menu bar utility on the Mac App Store).
    2. **[Battery Beacon](https://apps.apple.com/us/app/battery-beacon/id6773545790?mt=12)** (macOS menu bar utility on the Mac App Store).
    3. **[usage-beacon](https://opendmg.app/apps/usage-beacon/)** (native macOS menu bar utility).
    4. **[Your Beacon Simulator](https://apps.apple.com/us/app/your-beacon-simulator/id6785000798)**, **[Beacon Multi-Tool](https://apps.apple.com/us/app/beacon-multi-tool/id6753218074)**, and **[ScanBeacon](https://scanbeacon.apponic.com/mac/)** (iBeacon / BLE utilities on macOS).
    5. **[BEACN](https://www.beacn.com/en-us/pages/downloads)** (creator hardware & macOS audio app).
    6. Moreover, "beacon" in software usually implies Bluetooth iBeacons or telemetry pingers, whereas your CLI verb (`beacon run -- ...`) is typed 10 times a day—a shorter 3–5 character CLI alias (`bcn`) or a more evocative progress/HUD name will rank much better in Google and Homebrew.
  * **10 Concrete Name Alternatives (with CLI command & domain angles):**
    1. **Pacebar** (`pace run -- ...` · `pacebar.app` / `getpacebar.com`) — immediately communicates a progress bar + ETA pace estimator.
    2. **Sundial** (`sdial` / `sundial run -- ...` · `sundialmac.app`) — warm, physical timepiece metaphor for "when will this finish?".
    3. **Waymark** (`wmk` / `waymark run -- ...` · `waymark.sh` / `waymarkmac.com`) — a milestone marker on a long journey; keeps the navigational spirit of Beacon without the BLE collisions.
    4. **TallyHUD** (`tally run -- ...` · `tallyhud.com` / `tallyhud.app`) — clear, utilitarian ("counts frames, steps, and time in a floating HUD").
    5. **Outpost** (`outpost` / `opst` · `outposthud.com`) — great fit once you add remote SSH/GPU server monitoring.
    6. **Chronobar** (`chrono run -- ...` · `chronobar.app`) — highlights the time-left and ETA focus.
    7. **Watchglass** (`wglass` · `watchglass.dev` / `watchglass.app`) — evokes both inspecting a live reaction/render and macOS translucent glass.
    8. **RunwayHUD** (`runway` · `runwayhud.com`) — visceral metaphor for "how much time/memory runway is left".
    9. **Stint** (`stint run -- ...` · `stintmac.com` / `stint.sh`) — short, punchy 5-letter English word meaning "a fixed period of work" and effortless to type in a terminal (`stint run -- ...`).
    10. **Watchtower** (`wtower` · `watchtowermac.com`) — strong cousin to Beacon if you want to keep the lighthouse icon (`scripts/icon.swift`).
  * *(If you keep **Beacon**, brand the product pages and SEO title as **Beacon HUD for Mac** at `beaconhud.com` / `beaconhud.app`, and install a short CLI symlink alias `bcn` alongside `beacon`.)*

### 11. Pricing and Distribution

* **[P1] 11.1 Comparable Mac utility pricing benchmarks:**
  * **[Alcove](https://favtray.com/compare/alcove):** $14.99 one-time (up to 3 Macs), 72-hour free trial, 14-day refund.
  * **[iStat Menus 7](https://cindori.com/reviews/istat-menus-vs-sensei-which-monitor-wins):** $11.99 one-time (direct from Bjango / App Store) with a 14-day free trial.
  * **[Dato](https://notchy.dev/alternatives/dato/):** $16–$18 one-time (Mac App Store / direct), no subscription.
  * **[NotchNook](https://getseam.app/blog/is-notchnook-free):** $25 one-time or $3/month (with a 48-hour trial).
  * **[Seam](https://getseam.app/blog/alcove-alternatives):** $29 one-time, 48-hour free trial, no credit card.
  * **[Downie](https://software.charliemonroe.net/downie/)** & **CleanShot X:** $19.99–$29 one-time (with optional yearly update plans, plus Setapp inclusion).
* **[P1] 11.2 Recommended Model — Open-Source CLI + Freemium / $15 One-Time "Beacon Pro" App:**
  * **Do NOT charge a recurring subscription** for a local macOS menu-bar/HUD utility (unless you offer a hosted cloud/iPhone push relay later). `r/macapps` and Hacker News strongly reward $12–$19 one-time indie pricing and punish $3/mo subscriptions for local tools.
  * **Open-Source the CLI, Parsers, and SDKs (MIT License on GitHub):** Put `beacon` CLI (`Core.swift` + `CLI.swift`), the parser recipe repository, the Python `tqdm` callback, and the Blender add-on in a public GitHub repo. Developers trust CLI wrappers they can audit, and contributors will send you free regex PRs for tools you don't use.
  * **Keep the macOS App (`UI.swift`, `AppMain.swift`, `Store.swift`, `System.swift`) Closed-Source with a Generous Free Tier + $15 One-Time Pro Unlock (up to 3 Macs):**
    * **Free Tier (Forever):** Track 1 active job at a time, Pill + Card layouts, menu bar ring, built-in parsers, macOS notifications. (Includes a 14-day full-featured Pro trial with no credit card).
    * **Beacon Pro ($15 one-time, or $24 "Studio" with 5 Macs):**
      1. Unlimited concurrent jobs + Expanded layout + Queue view.
      2. Live image/video output thumbnail previews & Quick Look scrubbing.
      3. Historical ETA learning (command-fingerprint memory).
      4. Caffeinate / Auto-Sleep on finish / Thermal & Battery Auto-Pause rules.
      5. Custom webhook / Telegram / ntfy / Slack notifications + Custom Probes + Remote SSH tracking.
* **[P1] 11.3 Merchant of Record & Channels:**
  * **Direct Checkout:** Use **Lemon Squeezy** or **Polar.sh** (or **Paddle**). All three act as Merchant of Record (handling global EU/UK/India VAT and GST automatically) and provide straightforward license key activation APIs you can verify in 40 lines of Swift `URLSession` code.
  * **Setapp:** Apply to Setapp once v1.1 ships with Blender/ComfyUI/SSH support; Setapp users love polished floating utilities like Downie, CleanShot X, and Bartender.

### 12. 30-Day Launch Plan

* **[P0] 12.1 Pre-Launch Readiness Checklist (Days 1–14):**
  * [ ] Apple Developer ID signing + Notarization + `Sparkle 2` auto-updater integrated into `build.sh` (or a lightweight GitHub Releases `appcast.xml` checker).
  * [ ] Homebrew tap live (`brew install --cask aravindh/tap/beacon`) so HN/Reddit users can install in one command.
  * [ ] Fix P0 bugs from Sections 1, 4, 5, and 8 (especially `/bin/ps` -> `libproc`, ASCII sort in `countFiles`, `tqdmKey` epoch reset, and Empty State demo button).
  * [ ] Ship the 1-file Blender add-on and `eval "$(beacon init zsh)"` shell hook.
* **[P1] 12.2 High-Converting Landing Page Structure (Days 15–20):**
  1. **Hero Section (Above the fold):** Headline (*"Stop alt-tabbing to check your renders, trainings, and encodes"*), interactive layout toggle showing Pill → Card → Expanded floating over a real Blender + Terminal desktop, and two buttons: **`[Download for macOS 14+ (Free)]`** and **`brew install --cask beacon`** (click-to-copy).
  2. **The "Works With Your Existing Tools" Strip:** Animated ticker showing real terminal lines from `ffmpeg`, `Blender`, `PyTorch/tqdm`, `Ollama`, `curl`, `cargo`, and `rsync` transforming into a clean progress bar + `"14 min left · done 16:40"`.
  3. **Live Render Preview & Thermal Guard Showcase:** Side-by-side cards showing the live frame thumbnail updating and the `Swap 3.4 GB · Hot: slowing down` warning chip catching a unified-memory bottleneck before a job crashes.
  4. **Zero-Config Integration Tabs:** 4 scannable code tabs: `Shell Auto-Hook`, `beacon run`, `Blender / Folder Watch`, `Python / Bash API`.
  5. **Transparent Pricing & Privacy Footer:** `"100% Native Swift · 1.5 MB Binary · Zero Network Telemetry · Free or $15 Once"`.
* **[P1] 12.3 30-Second Demo Video Storyboard (Days 21–24):**
  * **0:00–0:04 (The Pain):** Split screen of 4 messy Terminal tabs, a minimized Blender window, and Activity Monitor. Caption: *"Running heavy jobs on a Mac? Stop hunting through terminals."*
  * **0:04–0:10 (The Magic):** User types `beacon run -- ffmpeg ...` and starts a Blender animation. The sleek translucent **Card** glides into the corner with a live rendered frame preview, exact `%`, and `"18 min left · done 14:20"`.
  * **0:10–0:16 (The Layouts):** User double-clicks the header → morphs smoothly into the 40pt **Pill** (`⌃⌥N`), then expands into **Expanded** view showing the 5-minute GPU/CPU sparkline, unified memory split, and 3 queued jobs.
  * **0:16–0:23 (Control & Safety):** Laptop unplugs → `"On battery · 78%"` warning chip appears; user clicks **Pause** right on the card (`SIGSTOP`), then clicks **Resume**.
  * **0:23–0:30 (Finish & Hook):** Job completes → native macOS notification + Telegram ping on iPhone (`✓ scene_v4.blend finished in 18m`). End card: **Beacon for macOS — Download Free / `brew install --cask beacon`**.
* **[P1] 12.4 Community Rollout Sequence (Days 25–30):**
  * **Day 25 (`r/macapps`):** Post as an indie showcase with the 30s native MP4 video (auto-playing in feed) and offer 25 free Pro license keys for detailed parser feedback. `r/macapps` converts highest for native Swift utilities.
  * **Day 26 (`r/LocalLLaMA` & `r/StableDiffusion`):** Angle the post around **Apple Silicon Unified Memory + Swap warnings + ComfyUI/Ollama/mlx tracking**.
  * **Day 27 (`r/blender`):** Post a 15-second clip showing the live frame thumbnail + sample counter + Telegram notification when a Cycles render finishes.
  * **Day 28 (Hacker News `Show HN`):** Title: *"Show HN: Beacon – A 1.5MB native macOS HUD that parses progress/ETA from any CLI or render"*. Lead the HN comment with the technical engineering details (PTY handling, zero dependencies, regex + EWMA estimator, open-source parser recipes).
  * **Day 30 (Product Hunt + Mastodon/X):** Bundle the community quotes and newly added parser recipes from Days 25–28.

### 13. Product Roadmap (v1.0, v1.1, v2.0)

* **Version 1.0 — "Credible Public Release" (Must Ship Before Strangers Use It):**
  * **[P0 / S]** Developer ID signing, Hardened Runtime, Notarization, `.dmg` & Homebrew Cask (`1.1`, `8.7`).
  * **[P0 / S]** Replace `/bin/ps` with `<libproc.h>` (`proc_pidinfo`) and sleep timer when idle (`8.3`).
  * **[P0 / S]** Fix `countFiles()` ASCII sort bug, `tqdmKey` multi-epoch freeze, HandBrake/Keras/Docker/comma regexes, and `EtaEngine` 1 Hz decay + `etaSec` reset bugs (`4.1`, `4.2`, `5.1`, `8.2`).
  * **[P0 / S]** Fix PTY raw/canonical stdin handling, separate `stdout` from `stderr` PTY when `!isatty(1)`, and account for macOS sleep/wake in `EtaEngine` (`8.1`, `9.1`).
  * **[P0 / S]** Interactive Empty State (1-click CLI install to `~/.local/bin`, copy button, 10s built-in Demo Job) and remove the 3x hide modal alert (`1.2`, `1.3`, `1.4`).
  * **[P1 / S]** Fix `JobView` hover layout jump, Light mode contrast, `⌘,` shortcut, and split `SystemStore` from `Store` (`2.1`, `2.3`, `2.5`, `8.5`).
* **Version 1.1 — "Zero-Friction & Power Automation":**
  * **[P1 / S]** `beacon init zsh/bash/fish` shell hook to auto-track any command running `>15s` without typing `beacon run` (`6.1`).
  * **[P1 / S]** Built-in Caffeinate ("Keep Mac awake while jobs run") + "Sleep Mac when queue finishes" toggle (`14.1`).
  * **[P1 / M]** Declarative JSON parser recipes (`~/Library/Application Support/Beacon/recipes/`) + open-source CLI/recipe repo (`4.3`).
  * **[P1 / M]** Historical command-fingerprint ETA database + P25–P75 uncertainty ranges (`5.3`, `5.4`).
  * **[P1 / S]** 1-file Blender Add-on, ComfyUI local WebSocket toggle (`localhost:8188`), and `pip install beacon-mac` (`6.2`, `6.4`, `6.5`).
  * **[P1 / M]** `beacon ssh <host> -- <cmd>` remote tracking with inline base64 preview thumbnails (`7.2`).
  * **[P1 / M]** Optional "Dock to Notch / Top Screen Edge" Pill mode (`3.1`).
* **Version 2.0 — "Everywhere & Autonomous":**
  * **[P1 / M]** Zero-wrapper "Auto-Attach" process scanner for already-running `ffmpeg`/`Blender`/`python` processes via `proc_pidfdinfo` (`14.2`).
  * **[P2 / M]** Built-in GPU Queue (`beacon enqueue -- <cmd>`) that holds jobs until GPU utilization `< 15%` and memory pressure is normal (`14.5`).
  * **[P2 / L]** iPhone Companion App with Lock Screen **Live Activities** & Dynamic Island via push relay (`6.12`, `7.1`).
  * **[P2 / M]** Flipbook Scrubber on live thumbnails + "Overnight Run Receipt" morning summary card (`14.3`, `14.6`).

### 14. Ten Bold Ideas Nobody Asked For (That Make Beacon a Must-Have)

1. **[P1] 14.1 "Attach to Running Process" (`beacon attach <pid>` & UI Suggestion Banner):** Half the time, a user realizes a command is going to take 2 hours *10 minutes after they already started it without `beacon run`*. Use `proc_pidinfo` and `proc_pidfdinfo(..., PROC_PIDFDVNODEPATHINFO)` to inspect open file descriptors of running `ffmpeg`, `blender`, `python`, or `curl` processes:
   * If `ffmpeg` has an open read FD on `input.mp4` (size $S$) and current file offset $O$ (`vip_vi.vi_stat` / `f_offset`), Beacon can calculate **exact progress ($O / S$) of an already-running unwrapped process**!
   * If `blender` or `python` is writing sequential files into an open directory FD, Beacon automatically offers a 1-click banner inside the HUD: **`[Detected Blender writing to /renders/shot04 — Track?] (Yes)`**.
2. **[P1] 14.2 Hover-to-Scrub Flipbook & Before/After Loupe on Render Thumbnails:** Instead of only showing the single newest image (`store.thumbs[j.id]`), keep the last 24 rendered frame thumbnails cached in memory (`~1.5 MB`). Moving the cursor horizontally across the thumbnail in `JobView` scrubs through the rendered frames like a video timeline (with a frame number badge `Frame 42 / 240`), letting 3D artists and AI video creators spot a broken animation or artifact at frame 38 and hit **Stop** hours early!
3. **[P1] 14.3 "Thermal & Swap Circuit Breaker" (Auto-Pause & Resume):** On a 24 GB MacBook, launching a second ComfyUI or Blender job while another job is in progress can push swap past 8 GB and thrash the SSD or cause an OOM crash. Let users enable a safety rule: *"Auto-pause (`SIGSTOP`) secondary jobs if Memory Pressure reaches Critical or Thermal State reaches Critical, and auto-resume (`SIGCONT`) when pressure drops back to Normal."*
4. **[P1] 14.4 "Zoom / Meeting Quiet Mode" (Auto-Throttle on Mic/Camera Active):** Nothing ruins a client call faster than fans spinning at 5,000 RPM and UI stutter from a background `ffmpeg` or ML job. Detect when the Mac's camera or microphone becomes active (`CMIOObjectAddPropertyListenerBlock` / `CoreAudio` `kAudioDevicePropertyDeviceIsRunningSomewhere`) and automatically pause or `setpriority(PRIO_PGGRP, pgid, PRIO_MAX)` background jobs until the call ends!
5. **[P1] 14.5 Zero-Daemon Local GPU Queue (`beacon queue -- <cmd>`):** Turning `beacon run` into `beacon queue` takes ~80 lines of code: if another `beacon` job is currently running (or if `sys.gpu > 25%` / `sys.pressure >= 2`), `beacon queue -- <cmd>` registers itself in `Paths.jobs` with `state = "queued"` and sleeps on a file lock (`flock` on `Paths.root/queue.lock`) until the active job finishes and unified memory frees up. Instant personal render farm manager in the terminal!
6. **[P2] 14.6 "Smart Error Autopsy" on Failed Jobs:** When a job exits non-zero (`state == "failed"`), don't just display `Exit code 1 after 42 min` (`[Sources/Store.swift](file:///Users/aravindh/Beacon/Sources/Store.swift)` line 403). Automatically scan the last 40 lines of `Paths.logs/<id>.log` for known fatal signatures (`CUDA/MPS out of memory`, `No space left on device`, `ModuleNotFoundError`, `Killed: 9`, `Connection reset by peer`) and surface a 1-line human badge right on the failed card: **`✕ Out of Memory (MPS) at 78% — [Open Log at Line 1,420]`**.
7. **[P2] 14.7 Disk Runway Alarm (Will Output Fill the Drive Before 100%?):** Beacon already knows how many frames/bytes have been written to `outDir` since `started` and how much progress (`fraction`) has elapsed. Divide `bytesWrittenSoFar / fraction` to project final output size, compare against `URLResourceKey.volumeAvailableCapacityForImportantUsageKey`, and warn at 15% progress: **`⚠︎ Needs ~48 GB to finish, only 19 GB free on Macintosh HD`**—saving overnight renders that would otherwise fail at 92%.
8. **[P2] 14.8 "Time-Machine Re-Run & Benchmark Diff" (`Copy & Compare`):** When a job finishes in `Recent` (`FinishedRow`), keep its `(duration, peakRAM, meanCPU, meanGPU)` stats. When the user re-runs the same command after tweaking a parameter (e.g., changing Blender tile size or PyTorch batch size), show a live delta badge on the card: **`⚡ 1.4× faster than last run (-1.2 GB RAM)`**.
9. **[P2] 14.9 Drag-Out Deliverable Shelf (CleanShot-Style Output Handoff):** When an `ffmpeg` encode or image generation finishes, keep a small `Output Ready` chip on the `FinishedRow` with a draggable file icon so the user can drag the finished `.mp4` or `.png` directly out of the Beacon floating window into Slack, Premiere, Final Cut, or a browser without ever opening Finder.
10. **[P2] 14.10 Energy & Apple Silicon Wattage Meter (`IOReport` Power Channels):** Alongside `CPU %` and `GPU %`, read Apple Silicon package power (`CPU W + GPU W + ANE W` via `IOReport` or `IOPMPowerSource` discharge rate `Amperage × Voltage`) to show **`28 W · ~1h 40m battery at this load`** right on the `On battery` warning chip, giving laptop users an exact answer to *"Will my battery survive until this render finishes?"*

### Master Prioritization Table

| idea | who it's for | value (1–5) | effort (S/M/L) | priority |
|---|---|---|---|---|
| **Developer ID signing, Notarization & Homebrew Cask (`1.1`, `8.7`)** | Every new user downloading Beacon | 5 | S | **P0** |
| **Replace `/bin/ps` with `<libproc.h>` & sleep timer when idle (`8.3`)** | All MacBook users (battery & CPU footprint) | 5 | S | **P0** |
| **Fix `countFiles()` ASCII sort, `tqdmKey` epoch freeze & parser regexes (`4.1`, `4.2`, `8.2`)** | Blender, PyTorch, Keras, HandBrake, Docker users | 5 | S | **P0** |
| **Fix `EtaEngine` 1 Hz decay, `etaSec` reset & sleep-time skew (`5.1`, `9.1`)** | Anyone relying on the ETA countdown | 5 | S | **P0** |
| **Fix PTY stdin raw/canonical mode & separate `stdout`/`stderr` pipes (`8.1`)** | CLI power users piping output or using interactive tools | 5 | S | **P0** |
| **Interactive Empty State (1-click CLI install, copy, 10s Demo Job) (`1.2`–`1.4`)** | First-time evaluators in minute one | 5 | S | **P0** |
| **Fix `JobView` hover layout jump, Light mode contrast & split `SystemStore` (`2.1`, `2.3`, `8.5`)** | All users (UI polish & lower WindowServer CPU) | 4.5 | S | **P1** |
| **Shell auto-hook (`beacon init zsh`) for commands running >15s (`6.1`)** | Developers & ML engineers who forget `beacon run` | 5 | S | **P1** |
| **Caffeinate while active + Auto-Sleep Mac when queue finishes (`13.2`)** | Overnight 3D render & AI training users | 5 | S | **P1** |
| **Historical command-fingerprint ETA + P25–P75 uncertainty range (`5.3`, `5.4`)** | Users running recurring builds, renders, and scripts | 4.5 | M | **P1** |
| **Declarative JSON parser recipes + open-source CLI/recipes repo (`4.3`, `11.2`)** | Community contributors & niche CLI tool users | 4.5 | M | **P1** |
| **1-file Blender Add-on, ComfyUI WebSocket toggle & Python `tqdm` pkg (`6.2`–`6.5`)** | 3D artists & local AI creators | 5 | S | **P1** |
| **Built-in Webhook / ntfy.sh / Telegram / Slack settings UI (`6.3`)** | Users stepping away from their desk | 4.5 | S | **P1** |
| **Remote SSH wrapper (`beacon ssh host -- cmd`) with B64 thumbs (`7.2`)** | ML engineers with Linux GPU boxes or 2nd Macs | 4.5 | M | **P1** |
| **Attach to already-running process via `proc_pidfdinfo` (`14.1`)** | Anyone who started a long job without `beacon run` | 5 | M | **P1** |
| **Hover-to-scrub flipbook on rendered frame thumbnails (`14.2`)** | Blender & AI video/animation creators | 4.5 | M | **P1** |
| **Optional "Dock to Notch / Top Screen Edge" Pill mode (`3.1`)** | 14"/16" MacBook Pro users | 4 | M | **P1** |
| **Thermal, Swap & Zoom/Mic Auto-Pause Circuit Breakers (`14.3`, `14.4`)** | 24 GB MacBook users multitasking under heavy load | 4.5 | M | **P1** |
| **Zero-daemon local GPU Queue (`beacon queue -- cmd`) (`14.5`)** | Solo creators chaining multiple renders/encodes | 4.5 | S | **P2** |
| **Disk Runway Alarm & Smart Error Autopsy (`14.6`, `14.7`)** | Overnight batch runners | 4 | S | **P2** |
| **Battery Survival Predictor (Wattage vs. Job ETA) (`14.10`)** | Laptop users working unplugged | 4 | S | **P2** |
| **iPhone Companion App with Lock Screen Live Activities (`6.12`)** | Power users monitoring multi-hour jobs on the go | 4.5 | L | **P2** |
