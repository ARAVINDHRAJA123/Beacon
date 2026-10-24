# GPT-6 (Codex)
**Date:** 2026-10-25

Review of Beacon (macOS progress app)

## Executive summary

1. [P0 — problem] Progress can be reported as success when a plugin job disappears after a probe error or timeout.
2. [P0 — problem] The PTY wrapper tracks the direct child, so a command can appear finished while its child processes continue.
3. [P0 — problem] Ad-hoc signing and no notarized release will make first launch difficult for people downloading the app.
4. [P1 — problem] Beacon opens as an always-on-top window, but the first-run path does not teach users what to do or help them install the CLI.
5. [P1 — problem] One percentage and one ETA can look authoritative when Beacon is guessing, tracking only a stage, or counting incomplete files.
6. [P1 — opportunity] Focus first on Mac users who run Blender, ComfyUI, and video jobs locally; their need is clearer than “any long-running task.”
7. [P1 — opportunity] Make the job protocol reliable and public, then add community parsers as data files instead of executable plugins.
8. [P1 — opportunity] Treat the menu-bar ring as the quick glance and make the card show one job’s progress, stage, ETA confidence, and health.
9. [P1 — opportunity] Build a Python/tqdm integration and Blender or ComfyUI extensions before a phone app or render-farm support.
10. [P2 — opportunity] Local run history could improve estimates over time; remote status and phone alerts could become paid services with recurring costs.

## 1. First-five-minutes audit

1.1 [P0] **Ship a signed, notarized installer before public testing.** The current build script creates an ad-hoc signed app. A first-time user will hit Gatekeeper friction before they reach the empty state. Provide a notarized DMG or ZIP, a drag-to-Applications step, and a clear first-launch note. Apple’s notarization guidance calls for Developer ID signing and the Hardened Runtime. [Apple notarization guidance](https://developer.apple.com/documentation/security/resolving-common-notarization-issues)

1.2 [P1] **Keep the existing empty-state command, but add a guided first job.** The empty state already shows `beacon run -- <your command>`, which is a useful start. Add three visible choices: **Try a demo** (a harmless short task, clearly labeled), **Copy a terminal example**, and **Install the `beacon` command**. Put a short “Beacon is ready” note beside the menu-bar ring and say how to show the window again. The README explains where to open it, but many users will not read that first.

1.3 [P1] **Make the setup work without requiring users to know what a CLI is.** First-run copy should say: “To track a job started elsewhere, install the `beacon` command. To track a command you launch from Terminal, put `beacon run --` in front of it.” The Settings button currently exposes the CLI installer, but the user must discover Settings first.

1.4 [P1] **Keep auto-fit off by default.** The reported tester confusion is credible. Preserve the fixed window size during active work; provide an explicit “Fit content” action and explain how to resize. If optional auto-fit is enabled, show a one-time notice that the window may grow as jobs or details change.

1.5 [P1] **Offer a first useful default.** Start with the card, but keep system readings and thumbnails collapsed or off until the user asks for them. The current default card includes both, which competes with the main question: “How much longer, and is this still moving?”

## 2. Interaction and visual design critique

*No screenshots were attached, so these are source-based layout and interaction notes, not a pixel-level review.*

2.1 [P1] **Make the card’s main job the visual anchor.** Show the job name, progress, “about 22 min left,” and a health label first. Move counts, stage, latest log line, and system readings into quieter secondary rows. The current card can combine a large preview, progress, ETA, counts, stage, message, chips, and system meters; that is too much for its default 360 × 300 size.

2.2 [P1] **Increase the smallest type and respect macOS text settings.** The code uses many fixed sizes around 9–11 points. Add a compact/comfortable density setting and support Dynamic Type or the user’s system text-size preferences. Keep the current text-size slider as an override if needed.

2.3 [P1] **Make status readable without color.** Keep color, but pair it with labels and symbols: “Paused,” “Stalled,” “Failed,” and “Done.” The pill should show “Paused” or “Stalled” explicitly, not rely on a dot or bar color. Use distinct shapes or icons as well as blue, orange, yellow, green, and red.

2.4 [P1] **Improve contrast on arbitrary desktops.** The translucent HUD background can sit over bright, dark, busy, or changing content. Offer a more opaque surface option, check contrast for secondary labels and progress tracks, and test at reduced opacity. Avoid using low-contrast secondary text for essential state.

2.5 [P1] **Respect Reduce Motion.** The indeterminate bar animates at 30 frames per second, and determinate changes animate unconditionally. Stop or slow these when Reduce Motion is enabled; use a static “Working” treatment when the job’s progress is unknown. [Apple’s Reduce Motion guidance](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion)

2.6 [P1] **Make each job accessible as a single useful status.** The progress bar has an accessibility value, which is a good start. Also expose the job name, state, reported or estimated progress, ETA confidence, and available actions in a sensible VoiceOver order. Support keyboard navigation and ensure controls remain usable when click-through is off.

2.7 [P1] **Borrow patterns selectively.** Use iStat Menus and Stats for glanceable readings and optional modules; keep those readings secondary to the job list. Use Raycast’s searchable commands and extension discoverability. Borrow CleanShot X’s restrained, contextual controls and clear trial/purchase flow. Borrow Bartender’s compact menu-bar presence and predictable popovers. Use Dato’s clear menu-bar popover and One Thing’s focus on one primary item.

2.8 [P1] **Borrow activity patterns from task tools.** Xcode’s activity view is a good model for concurrent work and stage detail. Docker Desktop can inform clear running/paused/error states. Transmission and Downie are useful references for queue rows, per-job ETA, and simple pause/stop actions. From Live Activities and Dynamic Island, borrow progressive disclosure and glanceable status—not constant animation or a pile of controls.

## 3. Which “Notch / Dynamic Island” ideas apply?

3.1 [P2] **Treat a notch surface as an optional presentation, not Beacon’s home.** The notch is unavailable on many Macs and external displays, and it competes with menu-bar content. NotchNook and boring.notch show that users understand the pattern; Alcove has also been used for a notch utility, though the name now appears in other Mac-app contexts. [NotchNook](https://getnotchnook.com/), [boring.notch](https://theboring.name/)

3.2 [P1] **If built, show one pinned job only.** In the collapsed state, show a small ring, short job name, and “22m.” Expand on click or hover to show pause/resume and a tap-through to the full card. Do not show all jobs, system readings, logs, or thumbnails in the notch.

3.3 [P1] **Make it work on non-notched displays.** Offer a top-center pill that can be moved, or a menu-bar-only fallback. Let users disable it and use the same shortcuts as the floating window.

## 4. Progress-detection robustness

4.1 [P1] **Treat text parsing as an estimate with a source label.** The regex parser covers many useful formats, but it cannot know whether a percentage belongs to the whole job, a stage, or one nested progress bar. Display “Tool-reported,” “Beacon estimate,” or “Stage 2 of 4” alongside the number. Keep a per-job “Why this estimate?” detail with the matched line and parser name.

4.2 [P1] **Add focused recipes for the named command-line tools.**

- **Docker pull:** Track layers separately, then aggregate downloaded and extracted layers. A single `x/y` match can describe one layer, not the image pull.
- **rsync `--info=progress2`:** Parse the carriage-return progress line and transferred bytes; account for `ir-chk` becoming `to-chk`, where the file-list total is not known at first. [rsync manual](https://ftp.samba.org/pub/rsync/rsync.1)
- **HandBrakeCLI:** Parse encoding percentage, frame rate, and ETA, but model title scan and encode as separate stages.
- **yt-dlp:** Prefer its progress hooks or `--progress-template`; it exposes structured progress, speed, ETA, fragments, and post-processing states. [yt-dlp progress interface](https://github.com/yt-dlp/yt-dlp/blob/master/yt_dlp/YoutubeDL.py)
- **aria2:** Track each GID and aggregate by known byte total; do not let one download’s progress replace another’s.
- **PyTorch Lightning, Keras, Hugging Face Trainer:** Support callbacks or small library adapters. Nested epoch, batch, validation, and step bars make generic tqdm matching ambiguous.
- **Stable Diffusion WebUI, ComfyUI, Ollama, LM Studio:** Prefer their APIs, callbacks, or extension points. GUI-driven work may produce no useful terminal progress at all.
- **xcodebuild, npm/pnpm, Homebrew, Gradle, Unreal, DaVinci Resolve:** Provide a recipe only where the tool exposes a stable progress stream. Otherwise use an integration or output-folder watch, and say when the result is unknown.

4.3 [P0] **Fix the progress protocol example and specify one field per line.** The CLI usage text shows multiple `BEACON_*` fields on one line, but the parser only consumes one anchored field. Either change the example to one field per line or implement a real record format such as newline-delimited JSON. Publish field types, units, stage behavior, and versioning.

4.4 [P1] **Start with declarative JSON recipes.** Define command matching, input stream, regex captures, units, stage IDs, and explicit state transitions in JSON. Validate recipes and provide recorded-output fixtures. YAML is more pleasant to edit but needs a parser dependency. JavaScriptCore or Lua can handle complex logic, but executable recipes add timeout, resource-use, and trust concerns. Add an opt-in trusted script layer only if real integrations outgrow the declarative format.

4.5 [P1] **Represent multi-stage work explicitly.** Store a job’s stages and known weights. Show the current stage and stage count even when overall percentage is unavailable. Calculate an overall percentage only when weights are known; otherwise say “Stage 2 of 4 · overall progress unknown.” Do not stitch unrelated stages into a misleading single bar.

## 5. ETA quality

5.1 [P1] **Replace the single-rate estimate with job-specific estimators.** The current recent-window/whole-run blend is simple and useful for steady jobs, but it will miss heavy frames, changing model speed, and bursty downloads. Use robust per-frame durations for renders, step rates by stage for iterative jobs, and a rolling throughput window for downloads.

5.2 [P1] **Show an uncertainty range.** Display “about 20–35 min” when the rate has varied, and “estimating” when there are too few samples. Track recent rate variance or forecast intervals; widen the range after a stage change, a stall, or a large speed change. Call an estimate “high confidence” only after checking that past estimates were calibrated.

5.3 [P1] **Do not reset the whole-job estimate just because progress drops.** A drop may signal a new stage, a tool’s counter reset, or a parser switch. Keep stage-local history and total-job history separately. A new stage should update the forecast while preserving elapsed time and completed-stage estimates.

5.4 [P2] **Learn locally from previous runs.** Store duration summaries keyed by normalized command, tool/version, hardware, and meaningful settings such as output resolution or model. Keep this data on-device and make collection opt-in. Use it as a prior at job start, then blend with live measurements. Show “based on 5 similar runs”; never imply second-one accuracy from a single unrelated run.

## 6. Integrations that would make this indispensable

6.1 [P1] **Python package and tqdm callback — best value for effort.** One stable `beacon.progress()` API would serve Python scripts and common training loops. Include a tqdm adapter, a stage API, and a documented command-line fallback.

6.2 [P1] **ComfyUI node and Blender add-on — strong niche fit.** These give reliable stage and frame progress to the first customer group. Start with the one integration that local testers use most, then add the other.

6.3 [P1] **Notifications for Telegram, ntfy, Pushover, and webhooks — small effort.** The hook command already provides a base. Add ready-made templates, a dry run, retry behavior, and clear notes about what job details leave the Mac.

6.4 [P1] **Shortcuts and App Intents — useful for simple actions.** Add “Show Beacon,” “Start tracking a command,” and “Get job status.” Keep the first version focused on a few stable actions. [Apple App Intents](https://developer.apple.com/documentation/appintents)

6.5 [P1] **Raycast extension — good discovery and control.** Show running jobs, copy a CLI wrapper, open a log, and pause or resume a job. A VS Code extension is a later, similar path for developers.

6.6 [P2] **Desktop and Notification Center widgets — snapshot view only.** Show the primary job, stage, last update, and ETA range. WidgetKit uses timelines and reload policies, so do not promise one-second updates. [WidgetKit timeline guidance](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)

6.7 [P2] **Local HTTP or WebSocket API — wait until access control is defined.** Prefer a local Unix socket with per-user permissions for scripts. If exposing HTTP, require a random local token and bind to loopback only by default.

6.8 [P2] **Remote jobs and iPhone Live Activity — high user value, high effort.** Start with read-only remote status and completion alerts. Apple’s current Live Activity guidance describes surfaces on iPhone, Mac, and Apple Watch; updates for jobs running on a Mac still need a way to reach the user’s devices. [Apple Live Activities](https://developer.apple.com/design/human-interface-guidelines/live-activities)

6.9 [P2] **Apple Watch and render farms — later.** A Watch surface is a compact extension of an iPhone activity. Render-farm support needs durable job identity, stage schemas, and authenticated remote status first.

## 7. Remote and multi-machine

7.1 [P1] **Prototype SSH tailing for the first remote demo.** It is the fastest way to follow a Linux or Mac job, but it depends on network availability and SSH credentials. Show “connection lost” separately from “job stopped,” and do not mark a job complete just because the SSH session ended.

7.2 [P1] **For a product feature, use an outbound agent.** Each machine should send job updates over authenticated TLS to an optional relay. Identify the host in the job row, allow device revocation, and send only structured status by default. Do not accept arbitrary remote commands in the first version.

7.3 [P1] **Keep the relay narrow.** Use it for remote status and optional push notifications, not logs, thumbnails, or command output unless the user explicitly enables those. Redact command arguments and file paths by default, encrypt tokens in Keychain, and show a visible “remote sharing is on” state.

## 8. macOS engineering review

8.1 [P0] **Give the PTY child a real terminal session and foreground process group.** The current wrapper opens a PTY and puts the child in a process group, but does not establish a controlling terminal or hand terminal foreground ownership to it. Interactive CLIs and job control may behave differently from a real terminal. Test Ctrl-C, Ctrl-Z, resize, password prompts, and full-screen terminal programs; use a PTY/session setup designed for this, with a helper if necessary. [CLI.swift](</Users/aravindh/Beacon/Sources/CLI.swift:118>)

8.2 [P0] **Track process trees through completion.** Beacon waits for the direct child, then waits up to two seconds for the PTY reader. Grandchildren can outlive the direct child, keep the PTY open, and continue work after Beacon has marked the job done. Keep the job active until the tracked process group is gone, and define what happens to orphaned descendants on stop and wrapper exit. [CLI.swift](</Users/aravindh/Beacon/Sources/CLI.swift:210>)

8.3 [P1] **Be exact about terminal output.** A PTY changes terminal behavior, and logs contain terminal control sequences. Do not promise byte-identical output. Test CR-only progress updates, ANSI/OSC sequences, Unicode, redirected output, piped stdin, EOF, and large output.

8.4 [P0] **Treat probe disappearance as unknown until confirmed.** The store turns a missing probe job into “done.” A transient probe failure clears its output too, so a crash or timeout can generate a false success notification. Require an explicit terminal state or a retained tombstone; on probe failure show “status unavailable” and preserve the last known job state. [Store.swift](</Users/aravindh/Beacon/Sources/Store.swift:233>)

8.5 [P1] **Do not count partial files as finished output.** Folder watch counts every non-hidden entry, and its “newest” preview is selected by filename order rather than modification time. Ignore directories and temporary files, use modification time for previews, and wait for a file’s size or modification time to settle before counting it as complete. [Store.swift](</Users/aravindh/Beacon/Sources/Store.swift:364>)

8.6 [P1] **Validate job IDs and version the file protocol.** Atomic writes are a good start, but the CLI builds paths from the supplied ID. Reject path separators and traversal, version the JSON schema, and add a sequence number or owner so stale writers cannot overwrite newer state.

8.7 [P1] **Reduce idle polling before adding more background work.** The app runs `ps`, reads IOKit, scans job files, and updates its store on a fixed schedule. Apple recommends minimizing timers and responding to events where possible. Use file-system notifications for job changes, slower/backoff polling when idle, and skip expensive reads while the relevant view is hidden. Measure Activity Monitor energy impact on battery and while idle, hidden, and tracking multiple jobs. [Apple timer guidance](https://developer.apple.com/library/archive/documentation/Performance/Conceptual/power_efficiency_guidelines_osx/Timers.html)

8.8 [P1] **Avoid continuous redraw for unknown progress.** The indeterminate bar ticks at 30 frames per second. Several unknown-progress jobs can keep the UI active even though their data is unchanged. Use a static indicator or low-frequency pulse and honor Reduce Motion.

8.9 [P1] **Separate the CLI artifact from the app bundle, but keep the shared core.** Keep a shared protocol and parser library; package a standalone `beacon` executable alongside `Beacon.app`. Avoid a privileged helper: the stated features do not need root access. Consider a user-level LaunchAgent only if Beacon later needs durable monitoring after the UI exits. Apple provides `SMAppService` for login items and agents on modern macOS. [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)

8.10 [P1] **Make direct distribution the initial path.** The current design is not sandboxed and controls user processes, so do not plan on the Mac App Store for version 1.0. Ship a Developer ID-signed, notarized direct download and Homebrew Cask. Keep the CLI and parser protocol public if helpful; at minimum publish recipe examples, data handling, and a realistic support matrix.

## 9. Reliability and trust

9.1 [P0] **Separate reported data from inferred data.** Add `progress_source`, `confidence`, `last_progress_at`, and `last_seen_at` to job status. On-screen states should distinguish “Tool reports 52%,” “Beacon estimates 52%,” “Stage progress,” “Progress unknown,” and “No update for 12 min.”

9.2 [P1] **Do not label a task stalled on silence alone.** A quiet task may be compiling, loading a model, waiting on network, or doing one long frame. Say “No progress reported for 10 min” and show process liveness and recent output separately.

9.3 [P1] **Label system readings as estimates where appropriate.** The GPU reading comes from an IORegistry performance-statistics key, so treat it as best-effort and allow “Unavailable.” It is system-wide, not per-process. Do not present an unavailable value as 0%. [Apple GPU counter documentation](https://developer.apple.com/documentation/xcode/analyzing-apple-gpu-performance-using-counter-statistics)

9.4 [P1] **Keep diagnostics local and opt-in.** Default to no telemetry. Offer an export that previews exactly what it includes; exclude logs, command arguments, file paths, and thumbnails unless selected. Cap log size and expose retention controls.

## 10. Positioning and naming

10.1 [P1] **Choose local visual-compute creators as the first paying customer.** Focus on Blender, ComfyUI, and video/AI jobs on Apple silicon Macs. They have concrete progress signals and often run multiple long jobs. Developers and ML engineers can be later segments; remote clusters are a different product layer.

10.2 [P1] **Use one specific pitch.** “A quiet Mac progress panel that shows how long your renders, AI generations, encodes, and downloads have left—and tells you when they stop moving.”

10.3 [P1] **Rename before public launch, or do a proper clearance search first.** “Beacon” is already used by a Mac search utility and a native macOS network monitor. The name is crowded in software, which makes search and app discovery harder. This is not a trademark clearance: search live marks in the [USPTO database](https://tmsearch.uspto.gov/) and relevant markets before committing. [Beacon Mac search app](https://beaconmac.com/beacon/), [Beacon network monitor](https://github.com/lighthouse-computer/Beacon)

10.4 [P2] **Brainstorm these alternatives; domains are not verified:** Taskglow.app, Workpulse.app, Runhalo.app, Donebeam.app, Joblight.app, Taskscope.app, Longtask.app, Waitwell.app, Paceboard.app, Workradar.app.

## 11. Pricing and distribution

11.1 [P1] **Use a one-time price for local tracking.** Keep the CLI and basic local tracking free or offer a 14-day full trial, then charge around **$19–29 once** for the polished app, parser packs, history, and local learning. Do not put basic job visibility behind a subscription.

11.2 [P1] **Charge recurring only for recurring costs.** Remote relay, phone push, or multi-machine history could be a separate $2–4/month service. Keep local tracking functional if the subscription ends.

11.3 [P1] **Price against current Mac utility expectations.** iStat Menus lists $11.99 one time; CleanShot X lists $35 for one Mac with one year of updates and optional $19/year renewal. Raycast’s pricing changed in September 2026; its newer announcement says Pro is $10/month. These support a one-time local price with an optional service tier, not a $10/month local-only utility. [iStat Menus](https://istat-menus.com/), [CleanShot X](https://cleanshot.com/buy/), [Raycast pricing update](https://www.raycast.com/blog/changing-how-raycast-ai-is-priced)

11.4 [P1] **Use direct sales first, then consider Setapp.** Paddle or Lemon Squeezy can simplify checkout and taxes; Gumroad can validate demand but offers a less native Mac-app purchase experience. Consider Setapp when support and updates are stable; its current Mac membership starts at $14.99/month, so it changes the buyer’s comparison set. [Setapp pricing](https://setapp.com/pricing)

11.5 [P1] **Avoid the Mac App Store for 1.0.** The current process-control and filesystem model does not fit the sandboxed distribution path. Revisit only if Beacon is redesigned around user-granted folders and a separately supported integration model.

## 12. Launch plan

12.1 [P1] **Days 1–7: remove launch blockers.** Sign/notarize the app, fix probe false-success behavior and process-tree completion, write first-run onboarding, and test installation on a clean Mac.

12.2 [P1] **Days 8–14: make the product understandable.** Publish a one-page landing page with a 10-second demo, supported integrations, known limitations, privacy policy, pricing, and a “try it now” path. Write a quick start for Terminal, Blender, and ComfyUI.

12.3 [P1] **Days 15–20: produce the demo and beta materials.** In 30 seconds: show a render start; Beacon finds it; switch from card to slim bar; show stage and honest ETA range; show a “no progress reported” state; finish with the app download and CLI command. Capture both light and dark desktops.

12.4 [P1] **Days 21–25: launch where users already discuss these workflows.** Ask early users to share in r/blender, r/StableDiffusion, and r/LocalLLaMA. Use r/macapps for the Mac utility angle and Hacker News “Show HN” for the CLI and engineering story. Product Hunt and Mastodon can amplify the demo, but do not make them the main validation channels.

12.5 [P1] **Days 26–30: follow up on actual use.** Interview people who installed but never tracked a job. Fix setup failures and parser misses before expanding the feature list. Publish a Homebrew Cask and a signed update path such as Sparkle once releases are stable.

## 13. Roadmap

13.1 [P0] **Version 1.0 — credible local release:** signed/notarized installer (M); first-run demo and CLI install flow (M); accurate job lifecycle and explicit unknown states (L); fix process-tree and probe status errors (L); supported recipe set for Blender, ffmpeg, curl, tqdm, and explicit Beacon protocol (M); privacy and data-retention controls (S).

13.2 [P1] **Version 1.1 — integrations and polish:** JSON recipe loader with fixtures (M); Python package and tqdm callback (M); one of Blender add-on or ComfyUI node based on beta demand (M); ETA range and stage display (M); accessibility and reduced-motion work (M); update mechanism and Homebrew Cask (M).

13.3 [P2] **Version 2.0 — remote product:** outbound agent and optional relay (L); remote host list and revocation (L); phone alerts or Live Activity (L); learned local estimates (M); queue manager only after the job model and pause/resume guarantees are trustworthy (L).

## 14. Ten bold ideas

14.1 [P2] **“This Mac knows this render.”** A private local history predicts duration from previous runs with the same model, settings, and machine.

14.2 [P2] **“Sleep when it’s done.”** Hold a user-visible sleep assertion during a selected job, release it at completion, and then offer sleep. Never silently prevent sleep.

14.3 [P2] **“Your battery is the budget.”** Warn before starting a heavy job on battery and suggest lower-power behavior; require confirmation before pausing or stopping work.

14.4 [P2] **“Show me why it’s slow.”** Correlate progress silence with memory pressure, thermal state, disk space, and network throughput—clearly labeled as clues, not diagnoses.

14.5 [P2] **“Give every job a passport.”** Capture the tool version, model, output settings, host, and stage history so a future run can be compared without saving raw logs.

14.6 [P2] **“Resume where the tool left off.”** Offer app-specific checkpoint/resume actions for integrations that support them; avoid pretending Beacon can resume arbitrary processes.

14.7 [P2] **“Ask before the queue melts the Mac.”** Let users set a GPU or memory budget and ask before launching another heavy task.

14.8 [P2] **“The overnight report.”** Summarize completed, failed, and still-running work in the morning, with links to logs and outputs.

14.9 [P2] **“A progress recipe clinic.”** When parsing fails, let users submit a redacted sample and propose a parser recipe with a preview before enabling it.

14.10 [P2] **“One glance on every screen.”** Pin the primary job to the menu bar, an optional notch surface, and a phone Live Activity while keeping each view quiet and useful.

| idea | who it’s for | value (1–5) | effort (S/M/L) | priority |
|---|---|---:|:---:|:---:|
| Local “this Mac knows this render” estimates | Blender and AI creators | 5 | M | P2 |
| Sleep after a selected job finishes | Overnight job runners | 4 | M | P2 |
| Battery-aware job suggestions | MacBook power users | 4 | M | P2 |
| “Why it’s slow” health clues | Render and model users | 4 | L | P2 |
| Reusable job passports | Repeat production workflows | 4 | M | P2 |
| App-specific checkpoint resume | Model and render users | 5 | L | P2 |
| GPU/memory budget queue | Multi-job creators | 5 | L | P2 |
| Morning machine-work report | Overnight users | 3 | M | P2 |
| Redacted parser recipe clinic | Community contributors | 4 | M | P2 |
| Cross-screen pinned job status | Remote and mobile users | 4 | L | P2 |
