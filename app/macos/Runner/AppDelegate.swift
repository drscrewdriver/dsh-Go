import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  /// `keyAEQuitReason`: on a quit the system sends for logging out, restarting or shutting down.
  private static let quitReason = AEKeyword(0x7768_793F) // 'why?'

  private var openedAtLogin: Bool?
  private var waiting: [(Bool) -> Void] = []
  private var launch: NSObjectProtocol?

  override init() {
    super.init()
    launch = NotificationCenter.default.addObserver(
      forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: nil
    ) { [weak self] _ in
      // The event that opened the app is only there during this call.
      let event = NSAppleEventManager.shared().currentAppleEvent
      let reason = event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
      self?.settleLaunch(
        event?.eventID == AEEventID(kAEOpenApplication) && reason == OSType(keyAELaunchedAsLogInItem))
    }
  }

  /// Whether macOS opened the app as a login item; answers once launching is done.
  func whenLaunched(_ answer: @escaping (Bool) -> Void) {
    if let openedAtLogin { answer(openedAtLogin) } else { waiting.append(answer) }
  }

  private func settleLaunch(_ atLogin: Bool) {
    openedAtLogin = atLogin
    waiting.forEach { $0(atLogin) }
    waiting = []
  }

  // Closing hides the window (lib/desktop/window.dart): the app and its host go on.
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    true
  }

  // The Dock icon, or opening the app again.
  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    guard let window = mainFlutterWindow else { return true }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    return false
  }

  // Flutter answers "cancel" and quits a moment later, once Dart has agreed. Logging out, restarting
  // and shutting down take that for a refusal and stop, so they are let through at once.
  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: Self.quitReason) != nil {
      return .terminateNow
    }
    return super.applicationShouldTerminate(sender)
  }
}
