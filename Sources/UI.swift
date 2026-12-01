// Beacon's floating window: pill, card and expanded layouts, all movable and resizable, in light or dark glass.
import AppKit
import SwiftUI

enum Mode: String, CaseIterable { case pill, card, expanded
    var next: Mode { self == .pill ? .card : self == .card ? .expanded : .pill }
    var title: String { self == .pill ? "Pill" : self == .card ? "Card" : "Expanded" }
}

final class UIState: ObservableObject {
    @Published var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .card {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    @Published var contentHeight: CGFloat = 0
    @Published var autoHeight: Bool = UserDefaults.standard.object(forKey: "autoHeight") as? Bool ?? false {
        didSet { UserDefaults.standard.set(autoHeight, forKey: "autoHeight") }
    }
    init() {
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            let v = UserDefaults.standard.bool(forKey: "autoHeight")
            if self?.autoHeight != v { self?.autoHeight = v; if v { self?.onFit?() } }
        }
    }
    var onModeChange: (() -> Void)?
    var onHide: (() -> Void)?
    var onSettings: (() -> Void)?
    var onFit: (() -> Void)?
}

/// Where the pointer is on screen (AppKit coordinates) for this event — independent of the window, which may be moving.
func screenPoint(_ e: NSEvent) -> NSPoint {
    if let c = e.cgEvent?.location, let h = NSScreen.screens.first?.frame.height { return NSPoint(x: c.x, y: h - c.y) }
    return e.window?.convertPoint(toScreen: e.locationInWindow) ?? NSEvent.mouseLocation
}

/// The live pointer position on screen. (Tests stand in for the pointer through `pointerOverride`.)
var pointerOverride: NSPoint? = nil
func pointerNow() -> NSPoint { pointerOverride ?? NSEvent.mouseLocation }

func dbg(_ s: String) {
    guard ProcessInfo.processInfo.environment["BEACON_DEBUG"] != nil else { return }
    let u = Paths.root.appendingPathComponent("debug.log")
    if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write((s + "\n").data(using: .utf8)!); try? h.close() }
    else { try? (s + "\n").write(to: u, atomically: false, encoding: .utf8) }
}

// MARK: - style

func adaptive(_ dark: NSColor, _ light: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
}
let accent = adaptive(NSColor(red: 0.30, green: 0.68, blue: 1.0, alpha: 1), NSColor(red: 0.05, green: 0.42, blue: 0.82, alpha: 1))
let accent2 = adaptive(NSColor(red: 0.38, green: 0.92, blue: 0.72, alpha: 1), NSColor(red: 0.08, green: 0.58, blue: 0.40, alpha: 1))
let amber = adaptive(NSColor(red: 1.0, green: 0.78, blue: 0.25, alpha: 1), NSColor(red: 0.72, green: 0.45, blue: 0.0, alpha: 1))

func stateColor(_ j: JobVM) -> Color {
    if j.stalled { return amber }
    switch j.state {
    case "running": return accent
    case "paused": return .orange
    case "done": return .green
    case "failed", "lost": return .red
    case "ended": return .secondary
    default: return .secondary
    }
}

func stateText(_ j: JobVM) -> String {
    if j.stalled { return "no progress for a while" }
    switch j.state { case "lost": return "lost track"; case "ended": return "no longer listed"; default: return j.state }
}

/// A shape for every state, so it reads without color.
func stateIcon(_ j: JobVM) -> String {
    if j.stalled { return "exclamationmark.triangle.fill" }
    switch j.state {
    case "paused": return "pause.circle.fill"
    case "done": return "checkmark.circle.fill"
    case "failed": return "xmark.octagon.fill"
    case "cancelled": return "stop.circle.fill"
    case "lost": return "questionmark.circle.fill"
    case "ended": return "circle.dashed"
    default: return "circle.fill"
    }
}

struct Scaled: ViewModifier {
    @AppStorage("textScale") var scale = 1.0
    let size: CGFloat; let weight: Font.Weight; let design: Font.Design
    func body(content: Content) -> some View { content.font(.system(size: size * scale, weight: weight, design: design)) }
}
extension View {
    func fs(_ size: CGFloat, _ w: Font.Weight = .regular, _ d: Font.Design = .rounded) -> some View { modifier(Scaled(size: size, weight: w, design: d)) }
}

struct Caps: View {
    let t: String
    var body: some View { Text(t).fs(9.5, .semibold).tracking(0.7).foregroundStyle(.secondary) }
}

// MARK: - AppKit helpers: drag to move, grips to resize, glass

/// The drag handle: hands the drag to the window server (performDrag), which moves the window smoothly with the pointer.
/// It sits on top of the header's title area (and the pill's body), where there are no buttons. Double-click switches layout.
final class DragNSView: NSView {
    var onDouble: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { onDouble?(); return }
        window?.performDrag(with: e)
        NotificationCenter.default.post(name: .beaconDragEnded, object: window)
    }
}

struct DragArea: NSViewRepresentable {
    var onDouble: (() -> Void)? = nil
    func makeNSView(context: Context) -> DragNSView { let v = DragNSView(); v.onDouble = onDouble; return v }
    func updateNSView(_ v: DragNSView, context: Context) { v.onDouble = onDouble }
}

extension Notification.Name { static let beaconDragEnded = Notification.Name("beaconDragEnded") }

final class GripNSView: NSView {
    var left = false
    var horizontalOnly = false
    var onResize: ((Bool) -> Void)?          // true when the height was changed by hand
    var onDouble: (() -> Void)?
    private var start = NSRect.zero, startMouse = NSPoint.zero
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: horizontalOnly ? .resizeLeftRight : .crosshair) }
    override func mouseDown(with e: NSEvent) {
        dbg("grip down clicks \(e.clickCount) horiz \(horizontalOnly) left \(left)")
        if e.clickCount == 2 { onDouble?(); return }
        guard let w = window else { return }
        start = w.frame; startMouse = screenPoint(e)
    }
    override func mouseDragged(with e: NSEvent) {
        guard let w = window else { return }
        let m = screenPoint(e)
        dbg("grip drag \(m) start \(startMouse) horiz \(horizontalOnly) left \(left)")
        let dx = m.x - startMouse.x, dy = m.y - startMouse.y
        let minS = (w as? Panel)?.minS ?? w.minSize, maxS = (w as? Panel)?.maxS ?? w.maxSize
        var f = start
        let nw = min(max(start.width + (left ? -dx : dx), minS.width), maxS.width)
        if left { f.origin.x = start.maxX - nw }
        f.size.width = nw
        if !horizontalOnly {
            let nh = min(max(start.height - dy, minS.height), maxS.height)
            f.origin.y = start.maxY - nh; f.size.height = nh
        }
        w.setFrame(f, display: true)
        onResize?(!horizontalOnly)
    }
}

struct Grip: NSViewRepresentable {
    var left = false
    var horizontalOnly = false
    var onResize: (Bool) -> Void
    var onDouble: () -> Void
    func makeNSView(context: Context) -> GripNSView { let v = GripNSView(); update(v); return v }
    func updateNSView(_ v: GripNSView, context: Context) { update(v) }
    private func update(_ v: GripNSView) { v.left = left; v.horizontalOnly = horizontalOnly; v.onResize = onResize; v.onDouble = onDouble; v.window?.invalidateCursorRects(for: v) }
}

struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active; return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = v.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .hudWindow : .popover
    }
}

// MARK: - small views

struct Bar: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let frac: Double?
    var color: Color = accent
    var height: CGFloat = 6
    var color2: Color? = nil
    var sheen = false
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                if let f = frac {
                    let fill = Capsule().fill(LinearGradient(colors: [color, color2 ?? (color == accent ? accent2 : color.opacity(0.75))], startPoint: .leading, endPoint: .trailing))
                    ZStack {
                        fill.shadow(color: (color2 ?? color).opacity(0.5), radius: height * 0.9)
                        if !reduceMotion && sheen { Sheen().clipShape(Capsule()).opacity(0.7) }
                    }
                        .frame(width: max(height, g.size.width * f))
                        .animation(.spring(response: 0.9, dampingFraction: 0.85), value: f)
                } else if reduceMotion {
                    Capsule().fill(color.opacity(0.35)).frame(width: g.size.width * 0.35)
                } else {
                    Shimmer(color: color, width: g.size.width)

                }
            }
        }
        .frame(height: height)
        .accessibilityElement().accessibilityLabel("progress")
        .accessibilityValue(frac.map { "\(Int($0 * 100)) percent" } ?? "in progress")
    }
}

/// Lays children out left to right, wrapping to a new line when the row is full.
struct Flow: Layout {
    var spacing: CGFloat = 5
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { y += row + spacing; x = 0; row = 0 }
            x += s.width + spacing; row = max(row, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxW), height: y + row)
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = b.minX, y = b.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > b.minX && x + s.width > b.maxX { y += row + spacing; x = b.minX; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; row = max(row, s.height)
        }
    }
}

/// "Working, amount unknown": a soft highlight sliding along the bar. A Core Animation layer animation: the system's
/// render server moves it, so the app does no work per frame (a SwiftUI-driven version was the app's largest CPU cost).
struct Shimmer: NSViewRepresentable {
    let color: Color; let width: CGFloat
    final class V: NSView {
        let g = CAGradientLayer()
        var tint: NSColor = .controlAccentColor { didSet { setColors() } }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            g.startPoint = CGPoint(x: 0, y: 0.5); g.endPoint = CGPoint(x: 1, y: 0.5)
            layer?.addSublayer(g)
            setColors()
        }
        required init?(coder: NSCoder) { fatalError() }
        func setColors() { g.colors = [tint.withAlphaComponent(0).cgColor, tint.withAlphaComponent(0.85).cgColor, tint.withAlphaComponent(0).cgColor] }
        override func layout() {
            super.layout()
            let w = bounds.width, h = bounds.height
            layer?.cornerRadius = h / 2
            CATransaction.begin(); CATransaction.setDisableActions(true)
            g.frame = CGRect(x: -w * 0.35, y: 0, width: w * 0.35, height: h); g.cornerRadius = h / 2
            CATransaction.commit()
            g.removeAnimation(forKey: "slide")
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = -w * 0.175; a.toValue = w + w * 0.175
            a.duration = 1.6; a.repeatCount = .infinity
            g.add(a, forKey: "slide")
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.tint = NSColor(color); return v }
    func updateNSView(_ v: V, context: Context) { v.tint = NSColor(color) }
}

struct Chip: View {
    let text: String; let color: Color
    var icon: String? = nil
    var body: some View {
        HStack(spacing: 3) {
            if let i = icon { Image(systemName: i).font(.system(size: 8.5, weight: .bold)) }
            Text(text).fs(10, .medium).lineLimit(1)
        }
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.15)))
            .overlay(Capsule().stroke(color.opacity(0.30), lineWidth: 0.5))
            .foregroundStyle(color)
    }
}

struct IconButton: View {
    let symbol: String; let help: String
    var tint: Color = .secondary
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 20)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hover ? 0.12 : 0.0)))
                .foregroundStyle(tint)
        }
        .buttonStyle(.plain).help(help).onHover { hover = $0 }
        .accessibilityLabel(help)
    }
}

struct Spark: View {
    let series: [(values: [Double], color: Color)]
    var body: some View {
        GeometryReader { g in
            ZStack {
                ForEach(Array(series.enumerated()), id: \.offset) { _, s in
                    let pts = Array(s.values.suffix(150))
                    let n = max(pts.count - 1, 1)
                    Path { p in
                        for (i, v) in pts.enumerated() {
                            let pt = CGPoint(x: g.size.width * CGFloat(i) / CGFloat(n), y: g.size.height * (1 - CGFloat(min(max(v, 0), 100)) / 100))
                            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                        }
                    }.stroke(s.color, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
                }
            }
        }
    }
}

struct Meter: View {
    let title: String; let value: String; let frac: Double; let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Caps(t: title)
            Text(value).fs(12, .semibold).monospacedDigit().lineLimit(1)
            Bar(frac: min(max(frac, 0), 1), color: tint, height: 4)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - one job

struct JobView: View {
    @ObservedObject var store: Store
    let j: JobVM
    var showThumb: Bool
    var dense = false
    @State private var hover = false
    @State private var confirmStop = false

    var body: some View {
        let corner: CGFloat = dense ? 12 : 16
        let fillOpacity = hover ? 0.075 : (dense ? 0.035 : 0.05)
        let strokeOpacity = dense ? 0.05 : 0.09
        let a11yText = "\(j.name), \(stateText(j))" + (j.percentText.map { ", \($0)" } ?? "") + (j.etaText.map { ", \($0)" } ?? "")
        cardBase(corner: corner, fillOpacity: fillOpacity, strokeOpacity: strokeOpacity)
            .overlay(alignment: .topTrailing) {                 // controls float over the card on hover: nothing reflows
                if hover && !dense {
                    actions.padding(3).background(.regularMaterial, in: Capsule()).padding(8).transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: hover)
            .onHover { hover = $0 }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(a11yText)
            .accessibilityAction(named: j.state == "paused" ? "Resume" : "Pause") { if j.canPause { store.setPaused(j, j.state != "paused") } }
            .accessibilityAction(named: "Stop") { if j.canStop { confirmStop = true } }
            .contextMenu { menu }
            .alert("Stop “\(j.name)”?", isPresented: $confirmStop) {
                Button("Stop", role: .destructive) { store.stop(j) }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Sends an interrupt, then terminates if it doesn't exit.") }
    }

    @ViewBuilder
    private func cardBase(corner: CGFloat, fillOpacity: Double, strokeOpacity: Double) -> some View {
        Group { if dense { row } else { hero } }
            .padding(dense ? 9 : 12)
            .background(RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color.primary.opacity(fillOpacity)))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).stroke(Color.white.opacity(strokeOpacity), lineWidth: 0.6))
    }

    var steps: Int? {
        guard let t = j.total, let d = j.done, t >= 2, t <= 24, t == t.rounded(), j.fraction != nil else { return nil }
        let u = (j.unit ?? "").lowercased()
        return (u.hasPrefix("step") || u.hasPrefix("stage") || u.isEmpty || t <= 12) && d <= t ? Int(t) : nil
    }

    var hero: some View {
        let c = stateGradient(j)
        return VStack(alignment: .leading, spacing: 11) {
            if showThumb, let img = store.thumbs[j.id], j.thumb != nil {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.14), lineWidth: 0.6))
                    .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                    .id(j.thumb).transition(.opacity)
                    .onTapGesture(count: 2) { if let t = j.thumb { NSWorkspace.shared.open(URL(fileURLWithPath: t)) } }
                    .help("Double-click to open the latest output")
            }
            HStack(alignment: .center, spacing: 13) {
                Ring(frac: j.fraction, colors: c, line: 6.5, labelSize: 17).frame(width: 66, height: 66)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        if store.pinned == j.id { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(c.0) }
                        Text(j.name).fs(14, .semibold, .default).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    if let st = j.stage, !st.isEmpty { Text(st).fs(11.5, .medium, .default).foregroundStyle(c.0).lineLimit(1) }
                    timeLine(c)
                }
                Spacer(minLength: 0)
            }
            if let n = steps, let d = j.done {
                Steps(done: Int(d), total: n, colors: c, live: j.state == "running")
            } else if j.fraction != nil {
                Bar(frac: j.fraction, color: c.0, height: 5, color2: c.1, sheen: j.state == "running")
            }
            let detail = [j.countText, j.message].compactMap { $0 }.filter { !$0.isEmpty }
            if !detail.isEmpty {
                Text(detail.joined(separator: "  ·  ")).fs(10.5, .regular, .monospaced).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            }
            let chips = (j.state != "running" || j.stalled) || j.tool != nil || j.isProbe || (j.active && (j.cpu != nil || (j.ramGB ?? 0) >= 0.05))
            if chips {
                Flow(spacing: 5) {
                    if j.state != "running" || j.stalled { Chip(text: stateText(j), color: stateColor(j), icon: stateIcon(j)) }
                    if let t = j.tool { Chip(text: t, color: c.0) }
                    if j.isProbe { Chip(text: j.source, color: .secondary) }
                    if let cp = j.cpu, j.active { Chip(text: String(format: "CPU %.0f%%", cp), color: .secondary) }
                    if let r = j.ramGB, j.active, r >= 0.05 { Chip(text: String(format: "%.1f GB", r), color: .secondary) }
                }
            }
        }
    }

    @ViewBuilder func timeLine(_ c: (Color, Color)) -> some View {
        HStack(spacing: 5) {
            if let e = j.etaText {
                Text(e).fs(12, .semibold).foregroundStyle(.primary)
                if let eta = j.eta, eta > 90 { Text("done \(fmtClock(Date().timeIntervalSince1970 + eta))").fs(11).foregroundStyle(.secondary) }
            } else if j.state == "running", j.fraction != nil {
                Text("estimating…").fs(11.5).foregroundStyle(.secondary)
            } else if !j.active {
                Text("\(stateText(j)) · took \(fmtDuration(j.elapsed))").fs(11.5, .medium).foregroundStyle(stateColor(j))
            } else {
                Text(fmtDuration(j.elapsed)).fs(11.5, .medium).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    var row: some View {
        let c = stateGradient(j)
        return HStack(spacing: 9) {
            Ring(frac: j.fraction, colors: c, line: 3.2, showLabel: false).frame(width: 20, height: 20)
            Text(j.name).fs(12, .medium, .default).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if let e = j.eta, j.state == "running" { Text(fmtDuration(e)).fs(11).monospacedDigit().foregroundStyle(.secondary) }
            if let pt = j.percentText { Text(pt).fs(12, .semibold).monospacedDigit().contentTransition(.numericText()) }
        }
    }

    @ViewBuilder var actions: some View {
        HStack(spacing: 1) {
            if j.active && j.canPause {
                IconButton(symbol: j.state == "paused" ? "play.fill" : "pause.fill", help: j.state == "paused" ? "Resume" : "Pause",
                           tint: j.state == "paused" ? .green : .orange) { store.setPaused(j, j.state != "paused") }
            }
            if j.active && j.canStop { IconButton(symbol: "stop.fill", help: "Stop…", tint: .red) { confirmStop = true } }
            if revealPath != nil { IconButton(symbol: "folder", help: "Show output in Finder") { reveal() } }
            if j.log != nil { IconButton(symbol: "doc.text", help: "Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: j.log!)) } }
            if !j.active { IconButton(symbol: "xmark", help: "Dismiss") { store.dismiss(j) } }
        }
    }

    var revealPath: String? { j.outDir ?? j.thumb ?? j.log }
    func reveal() {
        guard let p = revealPath else { return }
        if j.thumb != nil, j.outDir == nil { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
        else { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: p) }
    }

    @ViewBuilder var menu: some View {
        if j.active {
            Button(store.pinned == j.id ? "Unpin" : "Pin to menu bar") { store.setPinned(j.id) }
            if j.canPause { Button(j.state == "paused" ? "Resume" : "Pause") { store.setPaused(j, j.state != "paused") } }
            if j.canStop { Button("Stop…") { confirmStop = true } }
            Divider()
        }
        if revealPath != nil { Button("Show in Finder") { reveal() } }
        if let l = j.log { Button("Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: l)) } }
        if let t = j.thumb { Button("Open latest output") { NSWorkspace.shared.open(URL(fileURLWithPath: t)) } }
        if let c = j.command {
            Button("Copy command") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) }
        }
        if !j.active { Divider(); Button("Dismiss") { store.dismiss(j) } }
    }
}

// MARK: - system strip

struct SystemView: View {
    @ObservedObject var m: SysModel
    var detailed: Bool
    var body: some View {
        let s = m.sys
        VStack(alignment: .leading, spacing: 7) {
            warnings
            HStack(spacing: 14) {
                ActivityRings(cpu: s.cpu / 100, gpu: s.gpu.map { Double($0) / 100 }, mem: s.memUsed / max(s.memTotal, 1), size: detailed ? 62 : 50)
                VStack(alignment: .leading, spacing: 4) {
                    reading("CPU", String(format: "%.0f%%", s.cpu), moveRing.0)
                    reading("GPU", s.gpu.map { "\($0)%" } ?? "–", exerRing.0)
                    reading("Memory", String(format: "%.1f of %.0f GB", s.memUsed, s.memTotal), s.pressure >= 2 ? NSColor.systemOrange : standRing.0)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.035)))
            if detailed {
                HStack { Caps(t: "LAST 5 MIN"); Spacer()
                    HStack(spacing: 8) { legend("CPU", Color(nsColor: moveRing.0)); legend("GPU", Color(nsColor: exerRing.0)) } }
                Spark(series: [(m.cpuHist, Color(nsColor: moveRing.0)), (m.gpuHist, Color(nsColor: exerRing.0))])
                    .frame(height: 34).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                memoryBar
            }
        }
    }
    func reading(_ t: String, _ v: String, _ c: NSColor) -> some View {
        HStack(spacing: 6) {
            Text(t.uppercased()).fs(9, .bold).tracking(0.6).foregroundStyle(Color(nsColor: c)).frame(width: 52, alignment: .leading)
            Text(v).fs(12, .semibold).monospacedDigit().contentTransition(.numericText())
        }
    }
    func legend(_ t: String, _ c: Color) -> some View { HStack(spacing: 3) { Circle().fill(c).frame(width: 5, height: 5); Text(t).fs(9).foregroundStyle(.secondary) } }

    @ViewBuilder var warnings: some View {
        let s = m.sys
        let w: [(String, Color)] = [
            s.onBattery ? ("On battery" + (s.batteryPct.map { " · \($0)%" } ?? ""), .orange) : nil,
            s.thermal == .serious ? ("Hot: slowing down", .orange) : nil,
            s.thermal == .critical ? ("Overheating", .red) : nil,
            s.pressure >= 4 ? ("Memory critical", .red) : s.pressure >= 2 ? ("Memory pressure", .orange) : nil,
            s.swapUsed > 2 ? (String(format: "Swap %.1f GB", s.swapUsed), .orange) : nil,
        ].compactMap { $0 }
        if !w.isEmpty {
            HStack(spacing: 5) { ForEach(w, id: \.0) { Chip(text: $0.0, color: $0.1) } }
        }
    }

    var memoryBar: some View {
        let s = m.sys
        let parts: [(String, Double, Color)] = [("apps", s.memApp, Color(nsColor: standRing.0)), ("wired", s.memWired, Color(nsColor: standRing.1).opacity(0.7)),
                                               ("compressed", s.memCompressed, warnA), ("cache", s.memCached, Color.primary.opacity(0.22))]
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(parts, id: \.0) { p in Rectangle().fill(p.2).frame(width: max(0, g.size.width * p.1 / max(s.memTotal, 1))) }
                    Spacer(minLength: 0)
                }.background(Color.primary.opacity(0.08)).clipShape(Capsule())
            }.frame(height: 6)
            Text(parts.map { String(format: "%@ %.1f", $0.0, $0.1) }.joined(separator: " · ") + (s.swapUsed > 0.05 ? String(format: " · swap %.1f", s.swapUsed) : "") + " GB")
                .fs(9, .regular, .monospaced).foregroundStyle(.secondary)
        }
    }
}

// MARK: - the window content

struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct RootView: View {
    @ObservedObject var store: Store
    @ObservedObject var ui: UIState
    @AppStorage("showThumbs") var showThumbs = true
    @AppStorage("showSystem") var showSystem = true

    var body: some View {
        Group {
            if ui.mode == .pill { pill } else { panel }
        }
        .modifier(Surface(radius: ui.mode == .pill ? 22 : 24, tint: stateGradient(store.primary), aura: store.primary?.active == true))
    }

    // pill: one line for the main job
    var pill: some View {
        let j = store.primary
        return HStack(spacing: 9) {
            if let j = j {
                Ring(frac: j.fraction, colors: stateGradient(j), line: 3.4, showLabel: false).frame(width: 20, height: 20)
                Text(j.name).fs(12, .semibold, .default).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                Bar(frac: j.fraction, color: stateGradient(j).0, height: 4, color2: stateGradient(j).1, sheen: j.state == "running").frame(minWidth: 40)
                if let pt = j.percentText { Text(pt).fs(12.5, .bold).monospacedDigit().contentTransition(.numericText()) }
                if j.stalled { Label("stalled", systemImage: "exclamationmark.triangle.fill").fs(11, .medium).foregroundStyle(amber).lineLimit(1).fixedSize() }
                else if let e = j.eta, j.state == "running" { Text(fmtDuration(e)).fs(11, .medium).foregroundStyle(accent).lineLimit(1).fixedSize() }
                else if j.state == "paused" { Label("paused", systemImage: "pause.fill").fs(11, .medium).foregroundStyle(.orange).lineLimit(1).fixedSize() }
                if store.jobs.count > 1 { Text("+\(store.jobs.count - 1)").fs(10.5, .bold).foregroundStyle(.secondary).help("\(store.jobs.count - 1) more running") }
            } else {
                Circle().fill(Color.secondary.opacity(0.6)).frame(width: 7, height: 7)
                Text(idleText).fs(12, .medium).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                PillGPU(m: store.sysModel)
            }
            IconButton(symbol: "chevron.down", help: "Expand") { ui.mode = .card; ui.onModeChange?() }
                .background(Color.clear)
            Grip(horizontalOnly: true, onResize: { _ in }, onDouble: {}).frame(width: 8, height: 22)
        }
        .padding(.leading, 12).padding(.trailing, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .leading) {
            DragArea(onDouble: { ui.mode = .card; ui.onModeChange?() })
                .padding(.trailing, 44)                       // leave the expand button and the resize edge free
                .help("Drag to move · double-click to expand")
        }
    }

    var idleText: String {
        if let e = store.probeErrors.first { return "\(e.key): \(e.value)" }
        return store.queued.isEmpty ? "Nothing running" : "Idle · \(store.queued.count) queued"
    }

    var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
            ZStack {
                if store.jobs.isEmpty { Circle().fill(Color.secondary.opacity(0.6)) }
                else { Breathe(color: store.jobs.contains { $0.stalled } ? amber : okA) }
            }.frame(width: 7, height: 7)
            Text("Beacon").fs(12.5, .bold, .default)
            if !store.jobs.isEmpty { Text("\(store.jobs.count) running").fs(11, .medium, .default).foregroundStyle(.secondary).contentTransition(.numericText()) }
            Spacer()
            }
            .overlay(DragArea(onDouble: { ui.mode = .pill; ui.onModeChange?() }).help("Drag to move · double-click for the slim bar"))
            ForEach(store.probeNames, id: \.self) { n in
                if store.probePauseAvailable(n) {
                    let paused = store.probePaused[n] ?? false
                    IconButton(symbol: paused ? "play.circle.fill" : "pause.circle", help: paused ? "Resume \(n)" : "Pause \(n) (nothing is lost)",
                               tint: paused ? .green : .orange) {
                        if let j = store.jobs.first(where: { $0.source == n }) { store.setPaused(j, !paused) }
                        else { store.setPaused(JobVM(id: "probe:\(n):", name: n, source: n, isProbe: true, state: "running"), !paused) }
                    }
                }
            }
            IconButton(symbol: "capsule", help: "Pill (⌃⌥N cycles)") { ui.mode = .pill; ui.onModeChange?() }
            IconButton(symbol: ui.mode == .expanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical",
                       help: ui.mode == .expanded ? "Card" : "Expand") { ui.mode = ui.mode == .expanded ? .card : .expanded; ui.onModeChange?() }
            IconButton(symbol: "gearshape", help: "Settings") { ui.onSettings?() }
            IconButton(symbol: "xmark", help: "Hide (⌃⌥B shows it again)") { ui.onHide?() }
        }
    }

    var panel: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            ScrollView(.vertical, showsIndicators: !ui.autoHeight) {
                content.padding(.horizontal, 12).padding(.bottom, 14)
                    .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
            }
            .onPreferenceChange(HeightKey.self) { h in if abs(ui.contentHeight - h) > 0.5 { ui.contentHeight = h } }
        }
        .overlay(alignment: .bottomTrailing) {
            Grip(onResize: { manual in if manual { ui.autoHeight = false } }, onDouble: { ui.onFit?() })
                .frame(width: 16, height: 16).help("Drag to resize · double-click to fit the content")
                .overlay(Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 7, weight: .bold)).foregroundStyle(.tertiary).allowsHitTesting(false))
        }
        .overlay(alignment: .bottomLeading) {
            Grip(left: true, onResize: { manual in if manual { ui.autoHeight = false } }, onDouble: { ui.onFit?() })
                .frame(width: 12, height: 12)
        }
    }

    @ViewBuilder var content: some View {
        let expanded = ui.mode == .expanded
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(store.probeErrors.keys.sorted()), id: \.self) { k in
                Label("\(k): \(store.probeErrors[k] ?? "")", systemImage: "exclamationmark.triangle.fill").fs(10.5).foregroundStyle(.orange).lineLimit(2)
            }
            if store.jobs.isEmpty {
                empty
            } else {
                let shown = expanded ? store.jobs : Array(store.jobs.prefix(1))
                ForEach(shown) { j in
                    JobView(store: store, j: j, showThumb: showThumbs && (j.id == shown.first?.id || expanded), dense: false)
                }
                if !expanded && store.jobs.count > 1 {
                    ForEach(store.jobs.dropFirst().prefix(3)) { j in JobView(store: store, j: j, showThumb: false, dense: true) }
                    if store.jobs.count > 4 { Text("+ \(store.jobs.count - 4) more · expand to see all").fs(10.5).foregroundStyle(.secondary) }
                }
            }
            if showSystem && (expanded || !store.jobs.isEmpty) { SystemView(m: store.sysModel, detailed: expanded) }
            if !store.queued.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Caps(t: "UP NEXT · \(store.queued.count) QUEUED")
                    ForEach(Array(store.queued.prefix(expanded ? 30 : 3).enumerated()), id: \.offset) { i, q in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(i + 1)").fs(9.5, .bold, .monospaced).foregroundStyle(accent).frame(width: 14, alignment: .trailing)
                            Text(q.name).fs(10.5).foregroundStyle(i == 0 ? .primary : .secondary).lineLimit(expanded ? 2 : 1)
                        }
                    }
                }
            }
            if expanded && !store.finished.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack { Caps(t: "RECENT"); Spacer(); Button("Clear") { store.clearFinished() }.buttonStyle(.plain).fs(10).foregroundStyle(accent) }
                    ForEach(store.finished.prefix(12)) { j in FinishedRow(store: store, j: j) }
                }
            }
        }
    }

    var empty: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(store.queued.isEmpty ? "Nothing running" : "Idle").fs(16, .semibold).foregroundStyle(.secondary)
            if let f = store.finished.first {
                Text("Last: \(f.name) · \(stateText(f)) \(fmtDuration(Date().timeIntervalSince1970 - (f.ended ?? f.started))) ago").fs(11).foregroundStyle(.secondary).lineLimit(2)
            }
            if store.probeNames.isEmpty && store.finished.count < 3 { Onboarding() }
        }
    }
}

/// First-run help inside the empty window: try a demo, install the command, copy an example.
struct Onboarding: View {
    @State private var cliMsg = cliPath()
    @State private var copied = false
    let example = "beacon run -- <your command>"
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { runDemo() } label: { Label("Try a 15-second demo", systemImage: "play.circle.fill").fs(12, .semibold) }
                .buttonStyle(.borderedProminent).controlSize(.small)
            Text("Track any command by putting beacon run -- in front of it:").fs(11).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(example).fs(11, .medium, .monospaced).textSelection(.enabled).lineLimit(1)
                Spacer(minLength: 4)
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString("beacon run -- ", forType: .string); copied = true }
                    label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11)) }.buttonStyle(.plain).help("Copy")
            }
            .padding(7).background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            if cliMsg == nil {
                Button { cliMsg = installCLI() } label: { Label("Install the beacon command", systemImage: "terminal").fs(11.5, .medium) }
                    .controlSize(.small)
            } else if let m = cliMsg, !m.hasPrefix("/") {
                Text(m).fs(10).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text("Renders started elsewhere: beacon watch --dir <folder> --total <files>").fs(10).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }
    func runDemo() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        p.arguments = ["demo"]; p.environment = ProcessInfo.processInfo.environment.merging(["BEACON_NO_LAUNCH": "1"]) { $1 }
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        try? p.run()
    }
}

struct PillGPU: View {
    @ObservedObject var m: SysModel
    var body: some View { if let g = m.sys.gpu { Text("GPU \(g)%").fs(11, .medium).monospacedDigit().foregroundStyle(.secondary) } }
}

struct FinishedRow: View {
    @ObservedObject var store: Store
    let j: JobVM
    @State private var hover = false
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: stateIcon(j))
                .font(.system(size: 11)).foregroundStyle(stateColor(j))
            Text(j.name).fs(11).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Text(fmtDuration(j.elapsed)).fs(10, .regular, .monospaced).foregroundStyle(.secondary)
            if let e = j.ended { Text(fmtClock(e)).fs(10, .regular, .monospaced).foregroundStyle(.tertiary) }
            if hover {
                if let l = j.log { IconButton(symbol: "doc.text", help: "Open log") { NSWorkspace.shared.open(URL(fileURLWithPath: l)) } }
                IconButton(symbol: "xmark", help: "Dismiss") { store.dismiss(j) }
            }
        }
        .frame(minHeight: 20)
        .onHover { hover = $0 }
        .help(j.message ?? j.command ?? j.name)
    }
}
