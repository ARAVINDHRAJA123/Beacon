// Synthetic mouse for UI tests: mouse.swift drag x1 y1 x2 y2 | click x y | dclick x y   (global top-left coordinates)
import CoreGraphics
import Foundation
let a = CommandLine.arguments
func post(_ t: CGEventType, _ x: Double, _ y: Double, clicks: Int64 = 1) {
    let e = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: t, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)!
    e.setIntegerValueField(.mouseEventClickState, value: clicks)
    e.post(tap: .cghidEventTap)
}
let v = a.dropFirst(2).compactMap(Double.init)
switch a[1] {
case "drag":
    post(.mouseMoved, v[0], v[1]); usleep(150_000)
    post(.leftMouseDown, v[0], v[1]); usleep(120_000)
    for i in 1...20 { let t = Double(i) / 20; post(.leftMouseDragged, v[0] + (v[2] - v[0]) * t, v[1] + (v[3] - v[1]) * t); usleep(25_000) }
    usleep(100_000); post(.leftMouseUp, v[2], v[3])
case "click": post(.mouseMoved, v[0], v[1]); usleep(150_000); post(.leftMouseDown, v[0], v[1]); usleep(60_000); post(.leftMouseUp, v[0], v[1])
case "dclick":
    post(.mouseMoved, v[0], v[1]); usleep(150_000)
    post(.leftMouseDown, v[0], v[1]); post(.leftMouseUp, v[0], v[1]); usleep(80_000)
    post(.leftMouseDown, v[0], v[1], clicks: 2); post(.leftMouseUp, v[0], v[1], clicks: 2)
case "move": post(.mouseMoved, v[0], v[1])
default: break
}
