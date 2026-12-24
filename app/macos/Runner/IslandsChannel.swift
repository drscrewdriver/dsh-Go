import Cocoa
import FlutterMacOS
import WebKit
import webview_flutter_wkwebview

// `dsh/islands`, after app/ios/Runner/IslandsChannel.swift: what webview_flutter doesn't do for a
// WKWebView.
//
// `pause` only stops the page's sound and video, as on iOS.

final class IslandsChannel {
  private let channel: FlutterMethodChannel
  private let plugins: any FlutterPluginRegistry

  /// A WKWebView holds its navigation delegate weakly.
  private var guards: [Int64: PageGuard] = [:]

  init(messenger: any FlutterBinaryMessenger, plugins: any FlutterPluginRegistry) {
    channel = FlutterMethodChannel(name: "dsh/islands", binaryMessenger: messenger)
    self.plugins = plugins
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      self.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let id = (args["id"] as? NSNumber)?.int64Value
    let view = id.flatMap { FWFWebViewFlutterWKWebViewExternalAPI.webView(forIdentifier: $0, withPluginRegistry: plugins) }
    switch call.method {
    case "device":
      result([
        "totalMem": Int(clamping: ProcessInfo.processInfo.physicalMemory),
        "lowRam": false,
        "webView": "WebKit (\(ProcessInfo.processInfo.operatingSystemVersionString))",
      ])
    case "attach":
      guard let id, let view else { return result(false) }
      Self.setDark(view, args["dark"] as? Bool == true)
      Self.setZoom(view, args["textZoom"] as? Int)
      guardPage(id, view)
      result(true)
    case "setDark":
      if let view { Self.setDark(view, args["dark"] as? Bool == true) }
      result(nil)
    case "setTextZoom":
      if let view { Self.setZoom(view, args["zoom"] as? Int) }
      result(nil)
    case "pause", "resume":
      view?.setAllMediaPlaybackSuspended(call.method == "pause", completionHandler: nil)
      result(nil)
    case "destroy":
      if let id, let view { destroy(id, view) }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// `prefers-color-scheme` goes by the view's own appearance.
  private static func setDark(_ view: WKWebView, _ dark: Bool) {
    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
  }

  /// The whole page: WebKit on macOS has no zoom for text alone that an app may set.
  private static func setZoom(_ view: WKWebView, _ percent: Int?) {
    guard let percent else { return }
    view.pageZoom = CGFloat(min(max(percent, 50), 300)) / 100
  }

  private func guardPage(_ id: Int64, _ view: WKWebView) {
    if let current = guards[id], view.navigationDelegate === current { return }
    let installed = PageGuard(inner: view.navigationDelegate) { [weak self] in
      self?.channel.invokeMethod("rendererGone", arguments: ["id": id, "crashed": false] as [String: Any])
    }
    guards[id] = installed
    view.navigationDelegate = installed
  }

  /// Dart keeps its controller until a garbage collection: the page stops now, not then.
  private func destroy(_ id: Int64, _ view: WKWebView) {
    guards[id] = nil
    view.navigationDelegate = nil
    view.stopLoading()
    view.loadHTMLString("", baseURL: nil)
    view.removeFromSuperview()
  }
}

/// webview_flutter's delegate with one thing added: the page's process ending reaches Dart as
/// `rendererGone` and not also as a load error.
private final class PageGuard: NSObject, WKNavigationDelegate {
  private let inner: (any WKNavigationDelegate)?
  private let onGone: () -> Void

  init(inner: (any WKNavigationDelegate)?, onGone: @escaping () -> Void) {
    self.inner = inner
    self.onGone = onGone
  }

  override func responds(to aSelector: Selector!) -> Bool {
    super.responds(to: aSelector) || inner?.responds(to: aSelector) == true
  }

  override func forwardingTarget(for aSelector: Selector!) -> Any? {
    inner
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    onGone()
  }
}
