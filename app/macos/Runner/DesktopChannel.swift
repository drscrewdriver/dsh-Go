import Cocoa
import FlutterMacOS
import ServiceManagement
import WebKit
import webview_flutter_wkwebview

// `dsh/desktop`, as app/windows/runner/flutter_window.cpp has it: what the window needs from the
// system and no plugin gives it. Dart's side is lib/desktop/runner_channel.dart.

final class DesktopChannel {
  private let channel: FlutterMethodChannel
  private let menu: DesktopMenu
  private let plugins: any FlutterPluginRegistry
  private weak var window: NSWindow?

  /// Files may be dropped: a conversation that takes attachments is in front.
  private var takesDrops = false
  private var hovering = false

  init(window: NSWindow, messenger: any FlutterBinaryMessenger, plugins: any FlutterPluginRegistry) {
    self.window = window
    self.plugins = plugins
    let channel = FlutterMethodChannel(name: "dsh/desktop", binaryMessenger: messenger)
    self.channel = channel
    menu = DesktopMenu { channel.invokeMethod("onMenu", arguments: $0) }
    window.registerForDraggedTypes([.fileURL])
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      self.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "openedAtLogin":
      guard let app = NSApp.delegate as? AppDelegate else { return result(false) }
      app.whenLaunched { result($0) }
    case "setAppearance":
      // The menus, alerts and buttons the system draws, in the app's own light or dark.
      NSApp.appearance = NSAppearance(named: args["dark"] as? Bool == true ? .darkAqua : .aqua)
      result(nil)
    case "setMenu":
      menu.show(call.arguments as? [[String: Any]] ?? [])
      result(nil)
    case "getAutoStart":
      result(SMAppService.mainApp.status == .enabled)
    case "setAutoStart":
      result(Self.setAutoStart(args["enabled"] as? Bool == true))
    case "hasClipboardAttachment":
      result(DesktopFiles.clipboardHasAttachment())
    case "readClipboardAttachment":
      DesktopFiles.readClipboard(maxImageBytes: args["maxImageBytes"] as? Int ?? .max) { result($0) }
    case "setDropEnabled":
      takesDrops = call.arguments as? Bool == true
      if !takesDrops { dragLeft() }
      result(true)
    case "titleDoubleClicked":
      titleDoubleClicked()
      result(nil)
    case "setWebViewBackground":
      setWebViewBackground(args)
      result(nil)
    case "replaceApp":
      replaceApp(with: args["path"] as? String ?? "", result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// False when macOS did not take it. A login item the person switched off in System Settings
  /// stays off until they switch it on there, so that page is opened.
  private static func setAutoStart(_ on: Bool) -> Bool {
    let item = SMAppService.mainApp
    do {
      if on {
        if item.status != .enabled && item.status != .requiresApproval { try item.register() }
        if item.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        return item.status == .enabled
      }
      if item.status != .notRegistered { try item.unregister() }
      return true
    } catch {
      NSLog("Login item: %@", error.localizedDescription)
      return false
    }
  }

  /// System Settings › Desktop & Dock › "Double-click a window's title bar to".
  private func titleDoubleClicked() {
    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
    case "None": break
    case "Minimize": window?.performMiniaturize(nil)
    default: window?.performZoom(nil)
    }
  }

  /// What shows behind a page: webview_flutter has no such setting on macOS.
  private func setWebViewBackground(_ args: [String: Any]) {
    guard let id = (args["id"] as? NSNumber)?.int64Value, let argb = (args["color"] as? NSNumber)?.uint32Value,
      let view = FWFWebViewFlutterWKWebViewExternalAPI.webView(forIdentifier: id, withPluginRegistry: plugins)
    else { return }
    // WebKit's own paint has no public switch here; a release without this one only stays white.
    if view.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
      view.setValue(false, forKey: "drawsBackground")
    }
    let part = { (shift: UInt32) in CGFloat((argb >> shift) & 0xFF) / 255 }
    let color = NSColor(srgbRed: part(16), green: part(8), blue: part(0), alpha: part(24))
    view.underPageBackgroundColor = color
    view.wantsLayer = true
    view.layer?.backgroundColor = color.cgColor
  }

  /// Puts a new version where this one is. The app goes on from the files it has open until it quits.
  private func replaceApp(with path: String, _ result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        _ = try FileManager.default.replaceItemAt(Bundle.main.bundleURL, withItemAt: URL(fileURLWithPath: path))
        DispatchQueue.main.async { result(true) }
      } catch {
        let failure = FlutterError(code: "replace_failed", message: error.localizedDescription, details: nil)
        DispatchQueue.main.async { result(failure) }
      }
    }
  }

  // MARK: Dragging

  func dragEntered(_ drag: any NSDraggingInfo) -> NSDragOperation {
    let files = DesktopFiles.paths(on: drag.draggingPasteboard)
    guard takesDrops, !files.isEmpty else { return [] }
    hovering = true
    channel.invokeMethod("onDropHover", arguments: ["active": true, "count": files.count])
    return .copy
  }

  func dragUpdated() -> NSDragOperation {
    hovering ? .copy : []
  }

  func dragLeft() {
    guard hovering else { return }
    hovering = false
    channel.invokeMethod("onDropHover", arguments: ["active": false, "count": 0])
  }

  func dropped(_ drag: any NSDraggingInfo) -> Bool {
    guard hovering else { return false }
    let files = DesktopFiles.paths(on: drag.draggingPasteboard)
    dragLeft()
    guard !files.isEmpty else { return false }
    channel.invokeMethod("onDropFiles", arguments: files)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    return true
  }
}
