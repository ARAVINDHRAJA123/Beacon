# ChatGPT + Gemini review — what was done (2026-10-25)

Every claim below was checked against the code before acting. Tests: `beacon selftest` (54), `./build.sh test` (UI, isolated copy), `Tests/functional.sh` (34, real commands, incl. flaky-plugin and password-prompt checks).

## Fixed
| Finding (source) | Fix |
|---|---|
| Plugin job vanishing / probe error reported as success (GPT 8.4) | failure keeps last known state ("status unavailable"); unlisted jobs become **ended**, never "done" |
| Children outliving the command marked done early (GPT 8.2) | wrapper + exec helper wait for the whole process group |
| No controlling terminal; passwords echoed; ^C/^Z (GPT 8.1, Gemini 8.1) | `_exec` helper: new session, TIOCSCTTY, command in foreground group; raw keyboard when interactive (password test: not echoed) |
| `beacon run -- cmd > file` mixed stderr into the file (Gemini 8.1) | redirected stdout goes through a plain pipe, copied byte for byte and still parsed |
| `beacon update $BEACON_JOB` overwritten by the wrapper (Gemini 8.4) | delivered as a patch the wrapper applies |
| tqdm stuck after epoch 0 without a 100% line; level latching (Gemini 4.1) | takeover when the old source finished (≥95%) or went silent; eval/validation bars only set the stage; repeated bars count runs |
| HandBrake, Keras, rsync, yt-dlp, aria2, Docker/Ollama layers, comma numbers (Gemini 4.2) | dedicated parsers + tests |
| ETA smoothing applied every second; tool ETA reset by log lines; sleep inflating ETA (Gemini 5.1, 9.1) | smoothing per reading; ETA counts from when it was printed, minus time asleep; sleep shifts the estimator |
| False precision (both) | "about 20–35 min" range when recent pace is uneven |
| Running job showing 100% (Gemini 9.1) | capped at 99% until it actually finishes |
| Newest frame chosen by text order (Gemini 8.2) | natural order (`f_10` after `f_9`) |
| Auto-output counted logs/configs (Gemini 9.1) | media files only |
| PID reuse (Gemini 9.1) | process start time checked |
| `ps` spawned every 2 s; idle polling (Gemini 8.3) | libproc in-process (0.4 ms); slower when idle/hidden; 1% CPU idle |
| 30 fps SwiftUI animation (both) | Core Animation layer animation (CPU 10% → 4% with a job showing "working"); static bar with Reduce Motion |
| Meters redrawing every card (Gemini 8.5) | separate model for system readings |
| Hide persisted → launch shows nothing; 3× modal alert (Gemini 1.2) | launching always shows; hint is a self-dismissing note at the menu-bar ring |
| CLI install fails without Homebrew (Gemini 1.3) | falls back to ~/.local/bin and adds it to PATH in ~/.zshrc |
| No guided first job (both) | empty state: 15-second demo, copy button, install button |
| Hover buttons reflowing chips (Gemini 2.1) | controls float over the card |
| Light-mode contrast; color-only states; VoiceOver (both) | adaptive colors, an icon per state, combined accessibility label + Pause/Stop actions |
| Pill clipped at large text (Gemini 2.5) | pill height scales with text size |
| ⌘, missing; one-line protocol example (Gemini 2.5, GPT 4.3) | added; usage shows one BEACON_* field per line |
| CPU % divided by core count (Gemini 9.1) | % of one core, like Activity Monitor |

## Not done yet (needs a decision or is a feature)
- **Developer ID signing + notarization** (both, P0 for strangers): needs an Apple Developer account ($99/yr). Your call.
- **Name**: "Beacon" is crowded (both). Candidates: Pacebar, Stint, Waymark, Sundial, TallyHUD. Your call.
- v1.1 features, in suggested order: shell hook (`beacon init zsh`, auto-track commands > 15 s) · keep-awake while jobs run + sleep when the queue finishes · notification URL field (ntfy/Telegram/webhook) with Test button · Python package / tqdm callback · Blender add-on · ComfyUI WebSocket watcher · JSON parser recipes · ETA learned from past runs · failure autopsy (OOM, disk full) · disk-runway warning · notch/top-centre dock for the pill · attach to an already-running process · `beacon ssh host -- cmd`.
