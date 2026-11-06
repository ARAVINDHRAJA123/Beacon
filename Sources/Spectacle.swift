// Beacon's visual layer: Liquid Glass surface, progress rings, step segments, activity rings, a living aura.
// Rule: anything that moves continuously is a Core Animation layer animation (the render server runs it, the app
// does no work per frame). SwiftUI only animates when a value actually changes.
import AppKit
import SwiftUI

/// Debug switch for profiling: BEACON_NOFX=aura,sheen,breathe,orbit,glass turns those effects off.
let noFX = Set((ProcessInfo.processInfo.environment["BEACON_NOFX"] ?? "").split(separator: ",").map(String.init))

// MARK: - palette (Apple system colours, tuned for glass)

func ns(_ r: Double, _ g: Double, _ b: Double) -> NSColor { NSColor(red: r, green: g, blue: b, alpha: 1) }
let runA = adaptive(ns(0.04, 0.52, 1.0), ns(0.0, 0.44, 0.96))      // systemBlue
let runB = adaptive(ns(0.39, 0.82, 1.0), ns(0.12, 0.66, 0.92))     // systemCyan
let okA = adaptive(ns(0.19, 0.82, 0.35), ns(0.12, 0.64, 0.26))
let okB = adaptive(ns(0.55, 0.95, 0.55), ns(0.30, 0.78, 0.40))
let warnA = adaptive(ns(1.0, 0.62, 0.04), ns(0.86, 0.45, 0.0))
let failA = adaptive(ns(1.0, 0.27, 0.23), ns(0.86, 0.16, 0.13))
let moveRing = (ns(0.98, 0.07, 0.31), ns(1.0, 0.35, 0.55))          // CPU
let exerRing = (ns(0.57, 0.91, 0.16), ns(0.75, 1.0, 0.35))          // GPU
let standRing = (ns(0.12, 0.92, 0.94), ns(0.45, 1.0, 0.98))         // memory

/// Two colours for a job's state: the gradient its ring, bar and aura use.
func stateGradient(_ j: JobVM?) -> (Color, Color) {
    guard let j = j else { return (.secondary, .secondary) }
    if j.stalled { return (amber, warnA) }
    switch j.state {
    case "running": return (runA, runB)
    case "paused": return (warnA, amber)
    case "done": return (okA, okB)
    case "failed", "lost": return (failA, Color(nsColor: ns(1.0, 0.45, 0.4)))
    default: return (.secondary, .secondary)
    }
}

// MARK: - Core Animation primitives

/// A layer-backed view whose layers are rebuilt only on layout or colour change.
class LayerView: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = false }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }         // decoration never steals clicks or drags
}

/// Indeterminate progress: a comet arc orbiting the ring.
struct OrbitArc: NSViewRepresentable {
    let color: Color; let line: CGFloat
    final class V: LayerView {
        let arc = CAShapeLayer(), glow = CAShapeLayer(), holder = CALayer()
        var tint = NSColor.systemBlue { didSet { paint() } }
        var line: CGFloat = 4
        override init(frame: NSRect) {
            super.init(frame: frame)
            for l in [glow, arc] { l.fillColor = nil; l.lineCap = .round; l.strokeStart = 0; l.strokeEnd = 0.26; holder.addSublayer(l) }
            layer?.addSublayer(holder)
        }
        required init?(coder: NSCoder) { fatalError() }
        func paint() { arc.strokeColor = tint.cgColor; glow.strokeColor = tint.withAlphaComponent(0.35).cgColor }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            holder.frame = bounds
            let r = min(bounds.width, bounds.height) / 2 - line / 2 - 1
            let p = CGPath(ellipseIn: CGRect(x: bounds.midX - r, y: bounds.midY - r, width: 2 * r, height: 2 * r), transform: nil)
            arc.path = p; glow.path = p; arc.frame = bounds; glow.frame = bounds
            arc.lineWidth = line; glow.lineWidth = line * 2.6
            CATransaction.commit()
            holder.removeAnimation(forKey: "spin")
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = 0; a.toValue = -2 * Double.pi; a.duration = 1.4; a.repeatCount = .infinity
            holder.add(a, forKey: "spin")
            paint()
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.line = line; v.tint = NSColor(color); return v }
    func updateNSView(_ v: V, context: Context) { v.line = line; v.tint = NSColor(color) }
}

/// A soft opacity pulse ("this one is live").
struct Breathe: NSViewRepresentable {
    let color: Color; var period: Double = 2.2; var round = true
    final class V: LayerView {
        let dot = CALayer(), halo = CALayer()
        var period = 2.2, round = true
        var tint = NSColor.systemGreen { didSet { dot.backgroundColor = tint.cgColor; halo.backgroundColor = tint.withAlphaComponent(0.45).cgColor } }
        override init(frame: NSRect) { super.init(frame: frame); layer?.addSublayer(halo); layer?.addSublayer(dot) }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            dot.frame = bounds; halo.frame = bounds.insetBy(dx: -bounds.width * 0.6, dy: -bounds.height * 0.6)
            dot.cornerRadius = round ? bounds.height / 2 : bounds.height / 2
            halo.cornerRadius = halo.bounds.height / 2
            CATransaction.commit()
            halo.removeAllAnimations()
            let s = CABasicAnimation(keyPath: "transform.scale"); s.fromValue = 0.4; s.toValue = 1.0
            let o = CABasicAnimation(keyPath: "opacity"); o.fromValue = 0.9; o.toValue = 0.0
            let g = CAAnimationGroup(); g.animations = [s, o]; g.duration = period; g.repeatCount = .infinity
            g.timingFunction = CAMediaTimingFunction(name: .easeOut)
            halo.add(g, forKey: "pulse")
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.period = period; v.round = round; v.tint = NSColor(color); if noFX.contains("breathe") { v.isHidden = true }; return v }
    func updateNSView(_ v: V, context: Context) { v.tint = NSColor(color) }
}

/// A band of light sweeping along a bar (the fill looks polished, not flat).
struct Sheen: NSViewRepresentable {
    var period: Double = 2.8
    final class V: LayerView {
        let g = CAGradientLayer(); var period = 2.8
        override init(frame: NSRect) {
            super.init(frame: frame)
            layer?.masksToBounds = true
            g.startPoint = CGPoint(x: 0, y: 0.5); g.endPoint = CGPoint(x: 1, y: 0.5)
            g.colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.withAlphaComponent(0.55).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
            layer?.addSublayer(g)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            let w = bounds.width, h = bounds.height, band = max(40, w * 0.28)
            layer?.cornerRadius = h / 2
            CATransaction.begin(); CATransaction.setDisableActions(true)
            g.frame = CGRect(x: -band, y: 0, width: band, height: h)
            CATransaction.commit()
            g.removeAnimation(forKey: "sweep")
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = -band / 2; a.toValue = w + band / 2
            a.duration = period; a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.25, 1)
            let pause = CAAnimationGroup(); pause.animations = [a]; pause.duration = period + 1.6; pause.repeatCount = .infinity
            g.add(pause, forKey: "sweep")
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.period = period; if noFX.contains("sheen") { v.isHidden = true }; return v }
    func updateNSView(_ v: V, context: Context) {}
}

/// The living aura behind the glass: two soft colour fields drifting slowly, tinted by what's running.
struct Aura: NSViewRepresentable {
    let a: Color; let b: Color
    final class V: LayerView {
        let f1 = CAGradientLayer(), f2 = CAGradientLayer()
        var c1 = NSColor.systemBlue, c2 = NSColor.systemTeal
        override init(frame: NSRect) {
            super.init(frame: frame)
            layer?.masksToBounds = true
            for f in [f1, f2] { f.type = .radial; f.startPoint = CGPoint(x: 0.5, y: 0.5); f.endPoint = CGPoint(x: 1, y: 1); layer?.addSublayer(f) }
        }
        required init?(coder: NSCoder) { fatalError() }
        func paint() {
            CATransaction.begin(); CATransaction.setAnimationDuration(1.2)
            f1.colors = [c1.withAlphaComponent(0.55).cgColor, c1.withAlphaComponent(0).cgColor]
            f2.colors = [c2.withAlphaComponent(0.45).cgColor, c2.withAlphaComponent(0).cgColor]
            CATransaction.commit()
        }
        override func layout() {
            super.layout()
            let w = bounds.width, h = bounds.height, s = max(w, h) * 1.1
            CATransaction.begin(); CATransaction.setDisableActions(true)
            f1.bounds = CGRect(x: 0, y: 0, width: s, height: s); f2.bounds = f1.bounds
            f1.position = CGPoint(x: w * 0.15, y: h * 0.1); f2.position = CGPoint(x: w * 0.9, y: h * 0.75)
            CATransaction.commit()
            paint()
            for (f, from, to, d) in [(f1, CGPoint(x: w * 0.1, y: h * 0.05), CGPoint(x: w * 0.55, y: h * 0.35), 23.0),
                                     (f2, CGPoint(x: w * 0.95, y: h * 0.85), CGPoint(x: w * 0.45, y: h * 0.55), 29.0)] {
                f.removeAllAnimations()
                let a = CABasicAnimation(keyPath: "position"); a.fromValue = from; a.toValue = to
                a.duration = d; a.autoreverses = true; a.repeatCount = .infinity
                a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                f.add(a, forKey: "drift")
            }
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.c1 = NSColor(a); v.c2 = NSColor(b); return v }
    func updateNSView(_ v: V, context: Context) {
        let n1 = NSColor(a), n2 = NSColor(b)
        if n1 != v.c1 || n2 != v.c2 { v.c1 = n1; v.c2 = n2; v.paint() }
    }
}

// MARK: - SwiftUI components

/// The hero ring: track, gradient arc with a glowing head, percent rolling inside.
struct Ring: View {
    let frac: Double?
    let colors: (Color, Color)
    var line: CGFloat = 7
    var showLabel = true
    var labelSize: CGFloat = 17
    @ViewBuilder var body: some View {
        if noFX.contains("ring") { Circle().stroke(Color.gray, lineWidth: line) } else { ringBody }
    }
    var ringBody: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: line)
            if let f = frac {
                let ff = max(0.004, min(f, 1))
                Circle().trim(from: 0, to: ff)
                    .stroke(AngularGradient(gradient: Gradient(colors: [colors.0.opacity(0.7), colors.0, colors.1]), center: .center,
                                            startAngle: .degrees(0), endAngle: .degrees(360 * ff)),
                            style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: colors.1.opacity(0.55), radius: line * 0.8)
                    .animation(.spring(response: 1.0, dampingFraction: 0.86), value: ff)
                if showLabel {
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text("\(Int((min(f, 0.999)) * 100))").font(.system(size: labelSize, weight: .semibold, design: .rounded)).monospacedDigit()
                            .contentTransition(.numericText(value: f)).animation(.snappy, value: Int(f * 100))
                        Text("%").font(.system(size: labelSize * 0.5, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                    }
                }
            } else {
                OrbitArc(color: colors.0, line: line)
            }
        }
        .accessibilityElement().accessibilityLabel("progress")
        .accessibilityValue(frac.map { "\(Int($0 * 100)) percent" } ?? "in progress")
    }
}

/// Discrete steps (a build of 8 stages): one capsule each, the current one breathing.
struct Steps: View {
    let done: Int; let total: Int; let colors: (Color, Color); var live = true
    @ViewBuilder var body: some View {
        if noFX.contains("steps") { Capsule().fill(Color.gray).frame(height: 6) } else { stepsBody }
    }
    var stepsBody: some View {
        HStack(spacing: 3) {
            ForEach(0..<total, id: \.self) { i in
                ZStack {
                    Capsule().fill(Color.primary.opacity(0.09))
                    if i < done {
                        Capsule().fill(LinearGradient(colors: [colors.0, colors.1], startPoint: .leading, endPoint: .trailing))
                            .shadow(color: colors.1.opacity(0.45), radius: 3)
                            .transition(.scale(scale: 0.2, anchor: .leading).combined(with: .opacity))
                    } else if i == done && live {
                        Breathe(color: colors.0.opacity(0.75), period: 1.8, round: false).clipShape(Capsule())
                    }
                }
            }
        }
        .frame(height: 6)
        .animation(.spring(response: 0.6, dampingFraction: 0.8), value: done)
        .accessibilityElement().accessibilityLabel("step \(min(done + 1, total)) of \(total)")
    }
}

/// Three concentric rings, outside in: CPU, GPU, memory. Core Animation layers: a reading that changes every second
/// eases to its new value on the render server (a SwiftUI gradient arc re-drew on the CPU every frame: 40 % CPU).
struct ActivityRings: View {
    let cpu: Double; let gpu: Double?; let mem: Double
    var size: CGFloat = 54
    var body: some View {
        RingsLayer(values: [cpu, gpu ?? 0, mem]).frame(width: size, height: size)
            .accessibilityElement().accessibilityLabel("CPU \(Int(cpu * 100)) percent, GPU \(Int((gpu ?? 0) * 100)) percent, memory \(Int(mem * 100)) percent")
    }
}

struct RingsLayer: NSViewRepresentable {
    let values: [Double]
    final class V: LayerView {
        var tracks: [CAShapeLayer] = [], arcs: [CAShapeLayer] = [], grads: [CAGradientLayer] = []
        var values: [Double] = [0, 0, 0]
        let colors = [moveRing, exerRing, standRing]
        override init(frame: NSRect) {
            super.init(frame: frame)
            for c in colors {
                let t = CAShapeLayer(); t.fillColor = nil; t.strokeColor = c.0.withAlphaComponent(0.2).cgColor
                let a = CAShapeLayer(); a.fillColor = nil; a.strokeColor = NSColor.black.cgColor; a.lineCap = .round; a.strokeEnd = 0
                let g = CAGradientLayer(); g.type = .conic; g.startPoint = CGPoint(x: 0.5, y: 0.5); g.endPoint = CGPoint(x: 0.5, y: 0)
                g.colors = [c.0.cgColor, c.1.cgColor, c.1.cgColor]; g.locations = [0, 0.75, 1]; g.mask = a
                layer?.addSublayer(t); layer?.addSublayer(g)
                tracks.append(t); arcs.append(a); grads.append(g)
            }
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let s = min(bounds.width, bounds.height), line = s * 0.12
            for i in 0..<3 {
                let r = s / 2 - line / 2 - CGFloat(i) * line * 1.2
                // start at 12 o'clock, clockwise (the view is flipped)
                let p = CGMutablePath(); p.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: r, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
                for l in [tracks[i], arcs[i]] { l.path = p; l.lineWidth = line; l.frame = bounds }
                grads[i].frame = bounds
                arcs[i].strokeEnd = CGFloat(max(0.002, min(values[i], 1)))
            }
            CATransaction.commit()
        }
        func set(_ v: [Double]) {
            guard v.count == 3 else { return }
            CATransaction.begin(); CATransaction.setAnimationDuration(0.8)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1))
            for i in 0..<3 where abs(v[i] - values[i]) > 0.004 { arcs[i].strokeEnd = CGFloat(max(0.002, min(v[i], 1))) }
            CATransaction.commit()
            values = v
        }
    }
    func makeNSView(context: Context) -> V { let v = V(); v.values = values; return v }
    func updateNSView(_ v: V, context: Context) { v.set(values) }
}

/// The surface: Liquid Glass on macOS 26+, vibrancy before that, with the aura glowing through.
struct Surface: ViewModifier {
    let radius: CGFloat; let tint: (Color, Color); let aura: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .background { if aura && !noFX.contains("aura") { Aura(a: tint.0, b: tint.1).opacity(0.9).clipShape(shape) } }
                .modifier(GlassOrNot(shape: shape))
        } else {
            content
                .background { ZStack { Glass(); if aura { Aura(a: tint.0, b: tint.1).opacity(0.35) } }.clipShape(shape) }
                .clipShape(shape)
                .overlay(shape.stroke(Color.primary.opacity(0.14), lineWidth: 0.6))
        }
    }
}

@available(macOS 26.0, *)
struct GlassOrNot<S: Shape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        if noFX.contains("glass") { content.background(Glass().clipShape(shape)) } else { content.glassEffect(.regular, in: shape) }
    }
}
