// What macos/Runner's Swift does with a pasteboard and the menu bar, on a real Mac without the app:
//   swiftc -F <folder of FlutterMacOS.framework> DesktopFiles.swift DesktopMenu.swift main.swift
// (native-test.sh does it; the file is compiled as main.swift).
import Cocoa
import FlutterMacOS

var failures = 0
func check(_ ok: Bool, _ what: String) {
  print(ok ? "ok  " : "FAIL", what)
  if !ok { failures += 1 }
}

func wait(_ until: () -> Bool) {
  let end = Date().addingTimeInterval(10)
  while !until(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
}

func read(_ board: NSPasteboard, limit: Int = 1 << 24) -> [String: Any] {
  var answer: [String: Any]?
  DesktopFiles.readClipboard(board, maxImageBytes: limit) { answer = $0 }
  wait { answer != nil }
  return answer ?? [:]
}

func picture() -> NSBitmapImageRep {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  for x in 0..<32 { rep.setColor(.systemTeal, atX: x, y: 3) }
  return rep
}

let board = NSPasteboard.withUniqueName()
defer { board.releaseGlobally() }

board.clearContents()
check(!DesktopFiles.clipboardHasAttachment(board) && read(board)["kind"] as? String == "none", "an empty clipboard has nothing")

board.clearContents()
board.setString("你好", forType: .string)
check(!DesktopFiles.clipboardHasAttachment(board) && read(board)["kind"] as? String == "none", "text pastes as text")

board.clearContents()
board.setData(picture().tiffRepresentation!, forType: .tiff)
let image = read(board), bytes = (image["bytes"] as? FlutterStandardTypedData)?.data ?? Data()
check(DesktopFiles.clipboardHasAttachment(board), "a picture is there")
check(image["kind"] as? String == "image" && bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]), "a TIFF comes as PNG")
check(NSBitmapImageRep(data: bytes)?.pixelsWide == 32, "at its own size")
check(read(board, limit: 8)["kind"] as? String == "image_too_large", "a picture over the limit says so")

board.setString("1\t2", forType: .string)
check(!DesktopFiles.clipboardHasAttachment(board) && read(board)["kind"] as? String == "none", "cells with a picture paste as text")
board.setString("\u{FFFC}\n", forType: .string)
check(read(board)["kind"] as? String == "image", "a placeholder is no text")

let file = FileManager.default.temporaryDirectory.appendingPathComponent("报告 1.txt")
try! Data("x".utf8).write(to: file)
board.clearContents()
board.writeObjects([file as NSURL, URL(string: "https://example.com")! as NSURL])
let files = read(board)
check(files["kind"] as? String == "files" && files["paths"] as? [String] == [file.path], "copied files come as paths, links do not")

let app = NSApplication.shared
var chosen: [String] = []
let menu = DesktopMenu { chosen.append($0) }
menu.show([
  ["title": "App", "items": [["title": "Settings…", "id": "settings", "key": ","], ["title": "Services", "role": "services"]]],
  ["title": "Edit", "items": [["title": "Redo", "selector": "redo:", "key": "z", "modifiers": ["shift"]], ["separator": true]]],
  ["title": "Window", "role": "window", "items": [["title": "Zoom", "selector": "performZoom:"]]],
])
let bar = app.mainMenu!
check(bar.items.map(\.title) == ["App", "Edit", "Window"], "the menus stand in order")
check(app.windowsMenu === bar.items[2].submenu && app.servicesMenu != nil, "the system fills its own")
bar.items[0].submenu!.performActionForItem(at: 0)
check(chosen == ["settings"], "a command goes back with its name")
let redo = bar.items[1].submenu!.items[0]
check(redo.keyEquivalentModifierMask == [.command, .shift] && redo.target == nil, "the system's go to whoever has the focus")
menu.show([])
check(app.mainMenu === bar, "nothing to show changes nothing")

exit(failures == 0 ? 0 : 1)
