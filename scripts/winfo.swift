// Prints Beacon's on-screen windows (x y w h, top-left origin) from the window server; no permissions needed.
import CoreGraphics
import Foundation
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerName as String] as? String) == "Beacon" {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    print(Int(b["X"] ?? 0), Int(b["Y"] ?? 0), Int(b["Width"] ?? 0), Int(b["Height"] ?? 0), w[kCGWindowLayer as String] ?? "", w[kCGWindowNumber as String] ?? "")
}
