// Beacon app: the floating panel (move, resize, modes, snapping, remembered frames), menu bar item, hotkeys, settings.
import AppKit
import Carbon
import Combine
import ServiceManagement
import SwiftUI

final class Panel: NSPanel {
    var minS = NSSize(width: 200, height: 40), maxS = NSSize(width: 4000, height: 4000)
    override var canBecomeKey: Bool { true }
}

var hotKeyHandlers: [UInt32: () -> Void] = [:]

func installHotKeys(_ keys: [(id: UInt32, code: Int, f: () -> Void)]) {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, ev, _ in
        var hk = EventHotKeyID()
        GetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
        DispatchQueue.main.async { hotKeyHandlers[hk.id]?() }
        return noErr
    }, 1, &spec, nil, nil)
    for k in keys {
        hotKeyHandlers[k.id] = k.f
        var ref: EventHotKeyRef? = nil
        RegisterEventHotKey(UInt32(k.code), UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x4243_4E31), id: k.id),
                            GetApplicationEventTarget(), 0, &ref)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let store = Store()
    let ui = UIState()
    var panel: Panel!
    var host: NSHostingView<RootView>!
    var item: NSStatusItem!
    var settings: NSWindow?
    var bag = Set<AnyCancellable>()
    var userHidden = UserDefaults.standard.bool(forKey: "hidden")
    var applyingFrame = false
    let d = UserDefaults.standard

    func applicationDidFinishLaunching(_ n: Notification) {
        d.register(defaults: ["opacity": 1.0, "onTop": true, "allSpaces": true, "clickThrough": false, "appearance": "auto",
                              "showThumbs": true, "showSystem": true, "notify": true, "notifySound": true, "textScale": 1.0,
                              "menuBarStyle": "full", "hideWhenIdle": false, "showInDock": true, "autoHeight": false])
        host = NSHostingView(rootView: RootView(store: store, ui: ui))
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 300),
                      styleMask: [.nonactivatingPanel, .borderless, .resizable], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        panel.isMovableByWindowBackground = false              // moving is done by the drag area (buttons keep working)
        panel.contentView = host
        panel.delegate = self
        panel.animationBehavior = .utilityWindow
        applyPrefs()
        applyMode(animated: false, initial: true)
        userHidden = false; d.set(false, forKey: "hidden")             // opening the app always shows the window
        panel.orderFrontRegardless()

        ui.onModeChange = { [weak self] in self?.applyMode(animated: true) }
        ui.onHide = { [weak self] in self?.setHidden(true) }
        ui.onSettings = { [weak self] in self?.openSettings() }
        ui.onFit = { [weak self] in self?.fitHeight(force: true) }
        ui.$contentHeight.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.fitHeight() }.store(in: &bag)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.applyPrefs() }.store(in: &bag)
        NotificationCenter.default.publisher(for: .beaconDragEnded).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.keepOnScreen(); self?.saveFrame() }.store(in: &bag)
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name((Bundle.main.bundleIdentifier ?? bundleID) + ".uitest"), object: nil, queue: .main) { [weak self] _ in
            if let s = self { runUITest(s) }
        }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.keepOnScreen() }.store(in: &bag)

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageLeading
        statusMenu.delegate = self
        item.button?.target = self; item.button?.action = #selector(statusClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        buildMainMenu()

        var lastBar = 0.0
        store.onChange = { [weak self] in
            guard let self = self else { return }
            let now = Date().timeIntervalSince1970
            if now - lastBar > 0.9 { lastBar = now; self.updateStatusItem() }
            self.autoShowHide()
        }
        store.start()
        updateStatusItem()

        installHotKeys([(1, kVK_ANSI_B, { [weak self] in self?.setHidden(self?.panel.isVisible ?? false) }),
                        (2, kVK_ANSI_N, { [weak self] in guard let s = self else { return }; s.ui.mode = s.ui.mode.next; s.applyMode(animated: true) }),
                        (3, kVK_ANSI_T, { [weak self] in guard let s = self else { return }; s.d.set(!s.d.bool(forKey: "clickThrough"), forKey: "clickThrough") })])
    }

    let statusMenu = NSMenu()
    var hint: NSPopover?

    /// A small note pointing at the menu-bar ring; goes away by itself (no dialog to dismiss).
    func showHint(_ text: String) {
        guard let b = item?.button else { return }
        hint?.close()
        let p = NSPopover(); p.behavior = .transient
        let label = NSTextField(wrappingLabelWithString: text); label.font = .systemFont(ofSize: 12)
        let vc = NSViewController(); let v = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 64))
        label.frame = v.bounds.insetBy(dx: 12, dy: 10); v.addSubview(label); vc.view = v
        p.contentViewController = vc; p.show(relativeTo: b.bounds, of: b, preferredEdge: .minY); hint = p
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak p] in p?.close() }
    }
    @objc func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true || e?.modifierFlags.contains(.option) == true {
            item.menu = statusMenu; item.button?.performClick(nil); item.menu = nil
        } else {
            setHidden(panel.isVisible && !userHidden ? true : false)
        }
    }

    func buildMainMenu() {
        let main = NSMenu(); let appItem = NSMenuItem(); main.addItem(appItem)
        let m = NSMenu()
        m.addItem(act("Show Beacon window") { [weak self] in self?.setHidden(false) })
        let st = act("Settings…") { [weak self] in self?.openSettings() }; st.keyEquivalent = ","
        m.addItem(st)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit Beacon", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = m; NSApp.mainMenu = main
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { setHidden(false); return false }

    // MARK: visibility

    func setHidden(_ h: Bool) {
        userHidden = h; d.set(h, forKey: "hidden")
        if h {
            panel.orderOut(nil)
            let n = d.integer(forKey: "hideHints")
            if n < 3 { d.set(n + 1, forKey: "hideHints"); showHint("Beacon keeps running here.\nClick this ring, the Dock icon, or press ⌃⌥B to bring the window back.") }
        } else { keepOnScreen(); panel.orderFrontRegardless() }
        store.windowVisible = panel.isVisible
    }

    func autoShowHide() {
        guard d.bool(forKey: "hideWhenIdle"), !userHidden else { return }
        if store.jobs.isEmpty && panel.isVisible { panel.orderOut(nil) }
        if !store.jobs.isEmpty && !panel.isVisible { panel.orderFrontRegardless() }
        store.windowVisible = panel.isVisible
    }

    // MARK: preferences

    var lastPrefs = ""
    func applyPrefs() {
        let key = ["opacity", "onTop", "allSpaces", "clickThrough", "appearance", "menuBarStyle", "showInDock", "textScale"].map { "\(d.object(forKey: $0) ?? "")" }.joined(separator: "|")
        if key == lastPrefs { return }
        lastPrefs = key
        NSApp.setActivationPolicy(d.bool(forKey: "showInDock") ? .regular : .accessory)
        if panel.minS.height != limits(ui.mode).min.height { applyMode(animated: false) }     // text size changed the slim bar's height
        panel.alphaValue = CGFloat(min(max(d.double(forKey: "opacity"), 0.3), 1))
        panel.level = d.bool(forKey: "onTop") ? .floating : .normal
        panel.collectionBehavior = d.bool(forKey: "allSpaces") ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.managed, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = d.bool(forKey: "clickThrough")
        switch d.string(forKey: "appearance") {
        case "dark": panel.appearance = NSAppearance(named: .darkAqua); settings?.appearance = panel.appearance
        case "light": panel.appearance = NSAppearance(named: .aqua); settings?.appearance = panel.appearance
        default: panel.appearance = nil; settings?.appearance = nil
        }
        updateStatusItem()
    }

    // MARK: frames per mode

    func limits(_ m: Mode) -> (min: NSSize, max: NSSize) {
        let vf = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        switch m {
        case .pill: let h = pillHeight; return (NSSize(width: 220, height: h), NSSize(width: min(1000, vf.width), height: h))
        case .card: return (NSSize(width: 280, height: 110), NSSize(width: min(1000, vf.width), height: vf.height))
        case .expanded: return (NSSize(width: 320, height: 180), NSSize(width: min(1400, vf.width), height: vf.height))
        }
    }

    var pillHeight: CGFloat { (40 * CGFloat(max(1, d.double(forKey: "textScale")))).rounded() }      // grows with the text size

    func defaultSize(_ m: Mode) -> NSSize { m == .pill ? NSSize(width: 340, height: pillHeight) : m == .card ? NSSize(width: 360, height: 300) : NSSize(width: 420, height: 560) }

    func applyMode(animated: Bool, initial: Bool = false) {
        let m = ui.mode
        let lim = limits(m)
        applyingFrame = true
        defer { applyingFrame = false }
        panel.minS = lim.min; panel.maxS = lim.max
        panel.contentMinSize = lim.min; panel.contentMaxSize = lim.max
        let vf = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var size = defaultSize(m)
        if let s = d.string(forKey: "size.\(m.rawValue)") { let r = NSSizeFromString(s); if r.width > 0 { size = r } }
        size.width = min(max(size.width, lim.min.width), lim.max.width)
        size.height = m == .pill ? pillHeight : min(max(size.height, lim.min.height), lim.max.height)
        var f: NSRect
        if initial, let s = d.string(forKey: "origin"), case let o = NSPointFromString(s), NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: -20, dy: -20).contains(NSPoint(x: o.x + 20, y: o.y - 20)) }) {
            f = NSRect(x: o.x, y: o.y - size.height, width: size.width, height: size.height)   // origin = saved top-left corner
        } else if initial {
            f = NSRect(x: vf.maxX - size.width - 16, y: vf.maxY - size.height - 16, width: size.width, height: size.height)
        } else {
            // keep the corner nearest the screen's edge where it is, so switching modes doesn't jump
            let cur = panel.frame
            let right = cur.midX > vf.midX, bottom = cur.midY < vf.midY
            f = NSRect(x: right ? cur.maxX - size.width : cur.minX, y: bottom ? cur.minY : cur.maxY - size.height, width: size.width, height: size.height)
        }
        panel.setFrame(clampToScreen(f), display: true, animate: animated && !initial)
        if m != .pill { fitHeight() }
    }

    func clampToScreen(_ f: NSRect) -> NSRect {
        let scr = NSScreen.screens.first(where: { $0.visibleFrame.intersects(f) }) ?? NSScreen.main
        guard let vf = scr?.visibleFrame else { return f }
        var r = f
        r.size.width = min(r.width, vf.width); r.size.height = min(r.height, vf.height)
        r.origin.x = min(max(r.minX, vf.minX), vf.maxX - r.width)
        r.origin.y = min(max(r.minY, vf.minY), vf.maxY - r.height)
        return r
    }

    func keepOnScreen() { applyingFrame = true; panel.setFrame(clampToScreen(panel.frame), display: true); applyingFrame = false }

    /// Grow or shrink to fit the content (unless the user set a height by hand). Anchored at whichever edge is nearer the screen edge.
    func fitHeight(force: Bool = false) {
        guard ui.mode != .pill, ui.autoHeight || force, ui.contentHeight > 0 else { return }
        let vf = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let lim = limits(ui.mode)
        let want = min(max(ceil(ui.contentHeight + 40), lim.min.height), vf.height - 24)
        var f = panel.frame
        guard abs(f.height - want) > 1 else { return }
        let bottom = f.midY < vf.midY && f.minY < vf.minY + 60
        if !bottom { f.origin.y = f.maxY - want }
        f.size.height = want
        applyingFrame = true
        panel.setFrame(clampToScreen(f), display: true, animate: false)
        applyingFrame = false
        saveFrame()
    }

    func saveFrame() {
        let f = panel.frame
        d.set(NSStringFromPoint(NSPoint(x: f.minX, y: f.maxY)), forKey: "origin")
        d.set(NSStringFromSize(f.size), forKey: "size.\(ui.mode.rawValue)")
    }

    func windowDidResize(_ n: Notification) { if !applyingFrame { saveFrame() } }

    // the window's own edges resize it too; a height set by hand turns auto-fit off
    var liveStart = NSRect.zero
    func windowWillStartLiveResize(_ n: Notification) { liveStart = panel.frame }
    func windowDidEndLiveResize(_ n: Notification) {
        if ui.mode != .pill && abs(panel.frame.height - liveStart.height) > 1 { ui.autoHeight = false }
        saveFrame()
    }

    func windowDidMove(_ n: Notification) { if !applyingFrame { saveFrame() } }

    // MARK: menu bar

    func ring(_ frac: Double?, color: NSColor) -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY), rad: CGFloat = 6
            let track = NSBezierPath(); track.appendArc(withCenter: c, radius: rad, startAngle: 0, endAngle: 360)
            track.lineWidth = 2; NSColor.labelColor.withAlphaComponent(0.25).setStroke(); track.stroke()
            if let f = frac {
                let p = NSBezierPath(); p.appendArc(withCenter: c, radius: rad, startAngle: 90, endAngle: 90 - 360 * CGFloat(max(f, 0.02)), clockwise: true)
                p.lineWidth = 2; p.lineCapStyle = .round; color.setStroke(); p.stroke()
            } else {
                let dot = NSBezierPath(ovalIn: NSRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)); color.setFill(); dot.fill()
            }
            return true
        }
        img.isTemplate = false
        return img
    }

    func updateStatusItem() {
        guard let b = item?.button else { return }
        let style = d.string(forKey: "menuBarStyle") ?? "full"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        if let j = store.primary {
            let col: NSColor = j.stalled ? .systemYellow : j.state == "paused" ? .systemOrange : .controlAccentColor
            b.image = ring(j.fraction, color: col)
            var t = ""
            if style != "icon" {
                t = j.percentText ?? ""
                if style == "full" {
                    if j.state == "paused" { t += t.isEmpty ? "paused" : " · paused" }
                    else if let e = j.eta { t += (t.isEmpty ? "" : " · ") + fmtDuration(e) }
                    if store.jobs.count > 1 { t += " +\(store.jobs.count - 1)" }
                }
            }
            b.attributedTitle = NSAttributedString(string: t.isEmpty ? "" : " " + t, attributes: [.font: font])
            b.toolTip = j.name + (j.etaText.map { " — \($0)" } ?? "")
        } else {
            b.image = ring(nil, color: .tertiaryLabelColor)
            b.attributedTitle = NSAttributedString(string: "", attributes: [.font: font])
            b.toolTip = "Beacon: nothing running"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if store.jobs.isEmpty { menu.addItem(NSMenuItem(title: "Nothing running", action: nil, keyEquivalent: "")) }
        for j in store.jobs.prefix(12) {
            let pct = j.fraction.map { "\(Int($0 * 100))%  " } ?? ""
            let it = NSMenuItem(title: "\(pct)\(j.name)" + (j.etaText.map { "  —  \($0)" } ?? (j.state == "paused" ? "  —  paused" : "")), action: nil, keyEquivalent: "")
            let sub = NSMenu()
            sub.addItem(act(store.pinned == j.id ? "Unpin" : "Pin to menu bar") { [weak self] in self?.store.setPinned(j.id) })
            if j.canPause { sub.addItem(act(j.state == "paused" ? "Resume" : "Pause") { [weak self] in self?.store.setPaused(j, j.state != "paused") }) }
            if j.canStop { sub.addItem(act("Stop…") { [weak self] in self?.confirmStop(j) }) }
            if let o = j.outDir ?? j.thumb { sub.addItem(act("Show in Finder") { NSWorkspace.shared.selectFile(o, inFileViewerRootedAtPath: "") }) }
            if let l = j.log { sub.addItem(act("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: l)) }) }
            it.submenu = sub
            menu.addItem(it)
        }
        if !store.queued.isEmpty { menu.addItem(NSMenuItem(title: "\(store.queued.count) queued", action: nil, keyEquivalent: "")) }
        menu.addItem(.separator())
        let show = act(panel.isVisible ? "Hide window" : "Show window") { [weak self] in self?.setHidden(self?.panel.isVisible ?? false) }
        show.keyEquivalent = "b"; show.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(show)
        let modes = NSMenuItem(title: "Layout", action: nil, keyEquivalent: ""); let ms = NSMenu()
        for m in Mode.allCases {
            let x = act(m.title) { [weak self] in self?.ui.mode = m; self?.applyMode(animated: true); self?.setHidden(false) }
            x.state = ui.mode == m ? .on : .off; ms.addItem(x)
        }
        modes.submenu = ms; menu.addItem(modes)
        let ct = act("Click-through") { [weak self] in guard let s = self else { return }; s.d.set(!s.d.bool(forKey: "clickThrough"), forKey: "clickThrough") }
        ct.state = d.bool(forKey: "clickThrough") ? .on : .off; ct.keyEquivalent = "t"; ct.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(ct)
        if !store.finished.isEmpty { menu.addItem(act("Clear finished (\(store.finished.count))") { [weak self] in self?.store.clearFinished() }) }
        menu.addItem(.separator())
        menu.addItem(act("Settings…") { [weak self] in self?.openSettings() })
        menu.addItem(act("Quit Beacon") { NSApp.terminate(nil) })
    }

    final class Act: NSObject { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f }; @objc func go() { f() } }
    var acts: [Act] = []
    func act(_ title: String, _ f: @escaping () -> Void) -> NSMenuItem {
        let a = Act(f); acts.append(a); if acts.count > 400 { acts.removeFirst(200) }
        let it = NSMenuItem(title: title, action: #selector(Act.go), keyEquivalent: ""); it.target = a
        return it
    }

    func confirmStop(_ j: JobVM) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = "Stop “\(j.name)”?"; a.informativeText = "Sends an interrupt, then terminates if it doesn't exit."
        a.addButton(withTitle: "Stop"); a.addButton(withTitle: "Cancel"); a.alertStyle = .warning
        if a.runModal() == .alertFirstButtonReturn { store.stop(j) }
    }

    // MARK: settings

    func openSettings() {
        if settings == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Beacon Settings"; w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView(store: store))
            w.center(); settings = w
        }
        applyPrefs()
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var store: Store
    @AppStorage("opacity") var opacity = 1.0
    @AppStorage("textScale") var textScale = 1.0
    @AppStorage("onTop") var onTop = true
    @AppStorage("allSpaces") var allSpaces = true
    @AppStorage("clickThrough") var clickThrough = false
    @AppStorage("appearance") var appearance = "auto"
    @AppStorage("showThumbs") var showThumbs = true
    @AppStorage("showSystem") var showSystem = true
    @AppStorage("notify") var notify = true
    @AppStorage("notifySound") var notifySound = true
    @AppStorage("menuBarStyle") var menuBarStyle = "full"
    @AppStorage("hideWhenIdle") var hideWhenIdle = false
    @AppStorage("showInDock") var showInDock = true
    @AppStorage("autoHeight") var autoHeight = false
    @State private var loginOn = SMAppService.mainApp.status == .enabled
    @State private var cliMsg = ""

    var body: some View {
        Form {
            Section("Window") {
                Picker("Appearance", selection: $appearance) { Text("Match system").tag("auto"); Text("Dark").tag("dark"); Text("Light").tag("light") }
                HStack { Text("Opacity"); Slider(value: $opacity, in: 0.4...1); Text("\(Int(opacity * 100))%").monospacedDigit().frame(width: 40) }
                HStack { Text("Text size"); Slider(value: $textScale, in: 0.85...1.35, step: 0.05); Text("\(Int(textScale * 100))%").monospacedDigit().frame(width: 40) }
                Toggle("Keep above other windows", isOn: $onTop)
                Toggle("Show on every desktop and over full-screen apps", isOn: $allSpaces)
                Toggle("Click-through (⌃⌥T toggles)", isOn: $clickThrough)
                Toggle("Grow and shrink to fit the content", isOn: $autoHeight)
                Toggle("Hide when nothing is running", isOn: $hideWhenIdle)
                Toggle("Show in the Dock", isOn: $showInDock)
            }
            Section("Content") {
                Toggle("Live preview of the latest output", isOn: $showThumbs)
                Toggle("System readings (CPU, GPU, memory, power)", isOn: $showSystem)
                Picker("Menu bar", selection: $menuBarStyle) { Text("Ring, % and time left").tag("full"); Text("Ring and %").tag("percent"); Text("Ring only").tag("icon") }
            }
            Section("Notifications") {
                Toggle("Notify when a job finishes, fails or stalls", isOn: $notify)
                Toggle("Play a sound", isOn: $notifySound).disabled(!notify)
            }
            Section("System") {
                Toggle("Open at login", isOn: $loginOn).onChange(of: loginOn) { _, on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { loginOn = SMAppService.mainApp.status == .enabled }
                }
                HStack {
                    Button("Install `beacon` command") { cliMsg = installCLI() }
                    Text(cliMsg.isEmpty ? (cliPath() ?? "not installed") : cliMsg).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack {
                    Button("Open data folder") { NSWorkspace.shared.open(Paths.root) }
                    Button("Edit plugins (config.json)") {
                        if !FileManager.default.fileExists(atPath: Paths.config.path) {
                            try? "{\n  \"probes\": []\n}\n".write(to: Paths.config, atomically: true, encoding: .utf8)
                        }
                        NSWorkspace.shared.open(Paths.config)
                    }
                }
                if !store.probeNames.isEmpty {
                    Text("Plugins: " + store.probeNames.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                }
                Text("Hotkeys: ⌃⌥B show/hide · ⌃⌥N cycle layout · ⌃⌥T click-through").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

func cliPath() -> String? {
    for d in ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin"] {
        let p = d + "/beacon"
        if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: p), dest.contains("Beacon") { return p }
    }
    return nil
}

func installCLI() -> String {
    let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let fm = FileManager.default
    for d in ["/opt/homebrew/bin", "/usr/local/bin"] where fm.isWritableFile(atPath: d) {
        let p = d + "/beacon"
        try? fm.removeItem(atPath: p)
        if (try? fm.createSymbolicLink(atPath: p, withDestinationPath: exe)) != nil { return "installed: \(p)" }
    }
    // no Homebrew: ~/.local/bin, added to the shell's PATH
    let dir = NSHomeDirectory() + "/.local/bin", p = dir + "/beacon"
    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try? fm.removeItem(atPath: p)
    guard (try? fm.createSymbolicLink(atPath: p, withDestinationPath: exe)) != nil else { return "couldn't create \(p)" }
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    if !path.split(separator: ":").contains(Substring(dir)) {
        let rc = NSHomeDirectory() + "/.zshrc"
        let line = "\nexport PATH=\"$HOME/.local/bin:$PATH\"   # added by Beacon\n"
        let cur = (try? String(contentsOfFile: rc, encoding: .utf8)) ?? ""
        if !cur.contains(".local/bin") {
            if let h = FileHandle(forWritingAtPath: rc) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
            else { try? line.write(toFile: rc, atomically: true, encoding: .utf8) }
            return "installed: \(p) (added ~/.local/bin to PATH in ~/.zshrc; open a new Terminal window)"
        }
    }
    return "installed: \(p)"
}
