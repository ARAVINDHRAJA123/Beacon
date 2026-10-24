# Beacon

A floating progress window for any long task on macOS: renders, AI generation, training, encodes, downloads, builds.

## Opening it
- Click **Beacon in the Dock**, click the **ring in the menu bar**, or press **⌃⌥B** (show/hide).
- Right-click the menu-bar ring for the menu: every job, pause/stop, layouts, settings.
- **⌃⌥N** cycles the layouts (slim bar → card → expanded); **⌃⌥T** toggles click-through.
- Move it by dragging the title row (or anywhere on the slim bar). Resize from any edge or the corner grip.
  Double-click the title for the slim bar; double-click the grip to fit the content.

## Tracking things
    beacon run -- <any command>            # progress read from its output (tqdm, ffmpeg, Blender, curl, pip, n/m, %)
    beacon run --frames-dir out/ --total 240 -- ./render.sh
    beacon watch --dir out/ --total 240    # a folder filling up, started elsewhere
    id=$(beacon start --name backup --total 100); beacon update $id --done 40; beacon finish $id
    beacon status [--json]                 # what the window shows
Programs can print `BEACON_PROGRESS 0.4`, `BEACON_TOTAL n`, `BEACON_DONE n`, `BEACON_STAGE …`, `BEACON_MSG …`,
`BEACON_THUMB path`, `BEACON_ETA seconds`. Plugins (any command printing JSON) go in
`~/Library/Application Support/Beacon/config.json` under `probes`.

## Build and test
    ./build.sh install      # build, install to ~/Applications, link /opt/homebrew/bin/beacon
    beacon selftest         # parser + time-left engine
    ./build.sh test         # UI checks in a separate test copy (never touches your window)
    Tests/functional.sh     # end-to-end with real commands
