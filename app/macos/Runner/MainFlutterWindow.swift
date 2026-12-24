import Cocoa
import FlutterMacOS
import window_manager

class MainFlutterWindow: NSWindow {
  /// The title bar the app draws (lib/desktop/ui/desktop_title_bar.dart): the system's buttons
  /// stand in the middle of it.
  private static let barHeight: CGFloat = 40
  private static let buttonsLeft: CGFloat = 14

  private var desktop: DesktopChannel?
  private var sounds: DesktopSounds?
  private var islands: IslandsChannel?
  private var buttonStep: CGFloat?

  override func awakeFromNib() {
    let controller = FlutterViewController()
    let frame = self.frame
    contentViewController = controller
    setFrame(frame, display: true)

    RegisterGeneratedPlugins(registry: controller)
    let messenger = controller.engine.binaryMessenger
    desktop = DesktopChannel(window: self, messenger: messenger, plugins: controller)
    sounds = DesktopSounds(messenger: messenger)
    islands = IslandsChannel(messenger: messenger, plugins: controller)
    followButtons()

    super.awakeFromNib()
  }

  // Shown by lib/desktop/window.dart once it has its size and place, or not at all after a login.
  override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
    super.order(place, relativeTo: otherWin)
    hiddenWindowAtLaunch()
  }

  // MARK: The system's buttons

  private var buttons: [NSButton] {
    [.closeButton, .miniaturizeButton, .zoomButton].compactMap { standardWindowButton($0) }
  }

  /// AppKit lays the title bar out again on a resize, a change of appearance or leaving full screen.
  private func followButtons() {
    guard let bar = buttons.first?.superview?.superview else { return }
    for view in [bar] + buttons as [NSView] {
      view.postsFrameChangedNotifications = true
      NotificationCenter.default.addObserver(
        self, selector: #selector(placeButtons), name: NSView.frameDidChangeNotification, object: view)
    }
    for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(placeButtons), name: name, object: self)
    }
    placeButtons()
  }

  @objc private func placeButtons() {
    let buttons = self.buttons
    guard !styleMask.contains(.fullScreen), buttons.count == 3, let bar = buttons[0].superview?.superview else { return }
    let step = buttonStep ?? buttons[1].frame.minX - buttons[0].frame.minX
    buttonStep = step
    var room = bar.frame
    room.size.height = Self.barHeight
    room.origin.y = frame.height - Self.barHeight
    if bar.frame != room { bar.frame = room }
    for (i, button) in buttons.enumerated() {
      let origin = NSPoint(
        x: Self.buttonsLeft + CGFloat(i) * step, y: ((Self.barHeight - button.frame.height) / 2).rounded())
      if button.frame.origin != origin { button.setFrameOrigin(origin) }
    }
  }
}

// MARK: Files dragged in

extension MainFlutterWindow: NSDraggingDestination {
  func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    desktop?.dragEntered(sender) ?? []
  }

  func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    desktop?.dragUpdated() ?? []
  }

  func draggingExited(_ sender: (any NSDraggingInfo)?) {
    desktop?.dragLeft()
  }

  func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    desktop?.dropped(sender) ?? false
  }
}
