import CoreGraphics
import Foundation
// drag x y dx seconds : presses the mouse there and pulls it sideways, 60 steps a second, there and back
let a = CommandLine.arguments.dropFirst().compactMap { Double($0) }
let src = CGEventSource(stateID: .hidSystemState)
func post(_ t: CGEventType, _ x: Double) { CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: CGPoint(x: x, y: a[1]), mouseButton: .left)?.post(tap: .cghidEventTap) }
post(.mouseMoved, a[0]); usleep(400_000); post(.leftMouseDown, a[0]); usleep(100_000)
let n = Int(a[3] * 60)
for (f, t) in [(0.0, 1.0), (1.0, 0.0)] { for i in 1...n { post(.leftMouseDragged, a[0] + a[2] * (f + (t - f) * Double(i) / Double(n))); usleep(16_600) }; usleep(300_000) }
post(.leftMouseUp, a[0]); usleep(300_000)
