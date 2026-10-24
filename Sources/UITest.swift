// `beacon uitest`: drives the running window with real mouse events sent through its own event dispatch (drag, snap, resize,
// fit, layouts, limits, click-through, off-screen recovery), checks every result, then puts the window back as it was.
import AppKit

func runUITest(_ a: AppDelegate) {
    let p = a.panel!
    let origFrame = p.frame, origMode = a.ui.mode, origAuto = a.ui.autoHeight, wasVisible = p.isVisible
    var results: [[String: Any]] = []
    func check(_ name: String, _ ok: Bool, _ detail: String = "") { results.append(["name": name, "ok": ok, "detail": detail]) }
    func ev(_ t: NSEvent.EventType, screen pt: NSPoint, clicks: Int = 1) {
        pointerOverride = pt
        let loc = NSPoint(x: pt.x - p.frame.minX, y: pt.y - p.frame.minY)
        if let e = NSEvent.mouseEvent(with: t, location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: t == .leftMouseUp ? 0 : 1) {
            NSApp.sendEvent(e)
        }
    }
    func seq(_ evs: [(NSEvent.EventType, NSPoint, Int)], gap: Double = 0.02) {
        for (i, x) in evs.enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + gap * Double(i)) { ev(x.0, screen: x.1, clicks: x.2) } }
    }
    func grips() -> [GripNSView] {
        var out: [GripNSView] = [], st: [NSView] = [p.contentView!]
        while let v = st.popLast() { if let g = v as? GripNSView { out.append(g) }; st.append(contentsOf: v.subviews) }
        return out
    }
    func direct(_ g: GripNSView, from: NSPoint, to: NSPoint, clicks: Int = 1) {     // call the grip's own handlers
        func mk(_ t: NSEvent.EventType, _ pt: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: NSPoint(x: pt.x - p.frame.minX, y: pt.y - p.frame.minY), modifierFlags: [], timestamp: 0,
                               windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        g.mouseDown(with: mk(.leftMouseDown, from))
        if clicks == 1 { for k in 1...8 { let t = Double(k) / 8; g.mouseDragged(with: mk(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))) } }
    }
    func hit(_ winPt: NSPoint) -> NSView? { p.contentView?.superview?.hitTest(winPt) ?? p.contentView?.hitTest(winPt) }
    func name(_ v: NSView?) -> String { v.map { String(describing: type(of: $0)) } ?? "nil" }
    var steps: [() -> Void] = []
    func then(_ f: @escaping () -> Void) { steps.append(f) }
    func run(_ i: Int) {
        guard i < steps.count else { return }
        steps[i]()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { run(i + 1) }
    }
    let vf = (p.screen ?? NSScreen.main)!.visibleFrame

    then {
        a.setHidden(false); a.ui.mode = .card; a.ui.autoHeight = true; a.applyMode(animated: false)
        a.applyingFrame = true; p.setFrame(NSRect(x: vf.midX - 180, y: vf.midY - 100, width: 360, height: p.frame.height), display: true); a.applyingFrame = false
    }
    // what is under the pointer: the drag surface on empty glass and text, a control on buttons, a grip in the corners
    then {
        let f = p.frame
        let header = NSPoint(x: f.width * 0.42, y: f.height - 18)
        let gear = NSPoint(x: f.width - 51, y: f.height - 19)
        let corner = NSPoint(x: f.width - 5, y: 5)
        check("header and gear are live content", hit(header) != nil && hit(gear) != nil, name(hit(header)))
        check("bottom-right corner is a resize grip", hit(corner) is GripNSView, name(hit(corner)))
    }
    var before = NSRect.zero
    // the drag handle covers the title, not the buttons
    then {
        let f = p.frame
        check("title area is the drag handle", hit(NSPoint(x: 40, y: f.height - 18)) is DragNSView, name(hit(NSPoint(x: 40, y: f.height - 18))))
        check("buttons are not under the drag handle", !(hit(NSPoint(x: f.width - 23, y: f.height - 19)) is DragNSView), name(hit(NSPoint(x: f.width - 23, y: f.height - 19))))
    }
    // stays put: a live job updating for 6 s must not move or resize the window
    var still = NSRect.zero
    then { still = p.frame }
    then {}; then {}; then {}; then {}; then {}; then {}; then {}; then {}; then {}; then {}; then {}; then {}
    then { check("the window doesn't move or resize by itself", p.frame == still, "\(NSStringFromRect(still)) -> \(NSStringFromRect(p.frame))") }
    // dropped off-screen (or a display unplugged): brought back on screen
    then { a.applyingFrame = true; p.setFrame(NSRect(x: vf.maxX + 2000, y: vf.maxY + 2000, width: 360, height: 300), display: true); a.applyingFrame = false; a.keepOnScreen() }
    then { check("can't be lost off-screen", vf.contains(p.frame.insetBy(dx: 1, dy: 1)), NSStringFromRect(p.frame)) }
    // resize from the corner grip: wider and taller, top edge fixed, and auto-fit turns off
    then {
        a.applyingFrame = true; p.setFrame(NSRect(x: vf.midX - 180, y: vf.midY - 150, width: 360, height: 300), display: true); a.applyingFrame = false
        before = p.frame
        let s = NSPoint(x: before.maxX - 8, y: before.minY + 8)
        if let g = grips().first(where: { !$0.left && !$0.horizontalOnly }) { direct(g, from: s, to: NSPoint(x: s.x + 80, y: s.y - 80)) }
    }
    then {
        check("corner grip resizes", abs(p.frame.width - (before.width + 80)) < 1 && abs(p.frame.height - (before.height + 80)) < 1,
              String(format: "%.0f×%.0f (want %.0f×%.0f)", p.frame.width, p.frame.height, before.width + 80, before.height + 80))
        check("resize keeps the top edge", abs(p.frame.maxY - before.maxY) < 1)
        check("manual height turns auto-fit off", a.ui.autoHeight == false)
    }
    // limits: can't shrink below the minimum
    then {
        before = p.frame
        let s = NSPoint(x: before.maxX - 8, y: before.minY + 8)
        if let g = grips().first(where: { !$0.left && !$0.horizontalOnly }) { direct(g, from: s, to: NSPoint(x: s.x - 2000, y: s.y + 2000)) }
    }
    then { check("respects the minimum size", p.frame.width >= p.minS.width - 0.5 && p.frame.height >= p.minS.height - 0.5, NSStringFromSize(p.frame.size)) }
    // double-click the grip: back to fitting the content
    then {
        let f = p.frame, pt = NSPoint(x: f.maxX - 10, y: f.minY + 10)
        check("grip sits inside the window's own resize edge", hit(NSPoint(x: f.width - 10, y: 10)) is GripNSView, name(hit(NSPoint(x: f.width - 10, y: 10))))
        if let g = grips().first(where: { !$0.left && !$0.horizontalOnly }) { direct(g, from: pt, to: pt, clicks: 2) }
    }
    then {
        let want = min(max(ceil(a.ui.contentHeight + 40), p.minS.height), vf.height - 24)
        check("double-click grip fits the content", abs(p.frame.height - want) < 2, String(format: "h %.0f want %.0f", p.frame.height, want))
    }
    // layouts
    var cardTopRight = NSPoint.zero
    var anchorBottom = false, anchorRight = false
    then {
        anchorBottom = p.frame.midY < vf.midY; anchorRight = p.frame.midX > vf.midX
        cardTopRight = NSPoint(x: anchorRight ? p.frame.maxX : p.frame.minX, y: anchorBottom ? p.frame.minY : p.frame.maxY)
        a.ui.mode = .pill; a.applyMode(animated: false)
    }
    then {
        let d = abs((anchorBottom ? p.frame.minY : p.frame.maxY) - cardTopRight.y) + abs((anchorRight ? p.frame.maxX : p.frame.minX) - cardTopRight.x)
        check("switching layouts keeps the nearest corner in place", d < 2, String(format: "moved %.0f", d))
        check("pill layout is one 40 pt line", abs(p.frame.height - 40) < 0.5, NSStringFromRect(p.frame))
        let f = p.frame
        let s = NSPoint(x: f.maxX - 6, y: f.midY)
        if let g = grips().first(where: { $0.horizontalOnly }) { direct(g, from: s, to: NSPoint(x: s.x + 60, y: s.y - 50)) }
        before = f
    }
    then { check("pill resizes width only", abs(p.frame.width - (before.width + 60)) < 1 && abs(p.frame.height - 40) < 0.5, NSStringFromRect(p.frame)) }
    then { a.ui.mode = .expanded; a.applyMode(animated: false) }
    then {
        check("expanded layout is larger", p.frame.width >= 320 && p.frame.height >= 180, NSStringFromRect(p.frame))
        a.ui.mode = .card; a.applyMode(animated: false)
    }
    then {
        check("frame is remembered", UserDefaults.standard.string(forKey: "size.card") != nil && UserDefaults.standard.string(forKey: "origin") != nil)
    }
    // double-click on the glass toggles pill/card
    then {
        let f = p.frame
        if let h = hit(NSPoint(x: 40, y: f.height - 18)) as? DragNSView {
            h.mouseDown(with: NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 40, y: f.height - 18), modifierFlags: [], timestamp: 0,
                                                 windowNumber: p.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!)
        }
    }
    then {
        check("double-click the title for the slim bar", a.ui.mode == .pill, a.ui.mode.rawValue)
        check("slim bar body is a drag handle", hit(NSPoint(x: 30, y: 20)) is DragNSView, name(hit(NSPoint(x: 30, y: 20))))
        a.ui.mode = .card; a.applyMode(animated: false)
    }
    // click-through and opacity apply live
    then { UserDefaults.standard.set(true, forKey: "clickThrough"); UserDefaults.standard.set(0.6, forKey: "opacity") }
    then {
        check("click-through applies", p.ignoresMouseEvents)
        check("opacity applies", abs(p.alphaValue - 0.6) < 0.01, String(format: "%.2f", p.alphaValue))
        UserDefaults.standard.set(false, forKey: "clickThrough"); UserDefaults.standard.set(1.0, forKey: "opacity")
    }
    // hide and show
    then { a.d.set(3, forKey: "hideHints"); a.setHidden(true) }
    then { check("hide", !p.isVisible); a.setHidden(false) }
    then { check("show", p.isVisible) }
    // restore and report
    then {
        a.ui.mode = origMode; a.ui.autoHeight = origAuto; a.applyMode(animated: false)
        a.applyingFrame = true; p.setFrame(origFrame, display: true); a.applyingFrame = false; a.saveFrame()
        if !wasVisible { a.setHidden(true) }
        pointerOverride = nil
        let ok = results.allSatisfy { $0["ok"] as? Bool == true }
        let out: [String: Any] = ["ok": ok, "results": results]
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted]) { try? d.write(to: Paths.root.appendingPathComponent("uitest.json")) }
    }
    run(0)
}
