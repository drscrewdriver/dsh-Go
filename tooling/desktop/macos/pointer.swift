// pointer click X Y | double X Y | drag X Y X2 Y2: the mouse, for smoke.sh.
import CoreGraphics
import Foundation

let args = CommandLine.arguments, at = args.dropFirst(2).compactMap(Double.init)
let from = CGPoint(x: at[0], y: at[1])
func post(_ type: CGEventType, _ point: CGPoint, clicks: Int64 = 1) {
  let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)!
  event.setIntegerValueField(.mouseEventClickState, value: clicks)
  event.post(tap: .cghidEventTap)
  usleep(40_000)
}
post(.mouseMoved, from)
switch args[1] {
case "drag":
  let to = CGPoint(x: at[2], y: at[3])
  post(.leftMouseDown, from)
  for i in 1...20 {
    let t = Double(i) / 20
    post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
  }
  usleep(200_000)
  post(.leftMouseUp, to)
case "double":
  for n in 1...2 { post(.leftMouseDown, from, clicks: Int64(n)); post(.leftMouseUp, from, clicks: Int64(n)) }
default:
  post(.leftMouseDown, from)
  post(.leftMouseUp, from)
}
