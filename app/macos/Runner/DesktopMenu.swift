import Cocoa

/// The menu bar, as lib/desktop/macos_menu.dart describes it in the app's language: a list of menus,
/// `{title, role?, items}`. An item has a `selector` (AppKit's own command, for whoever has the
/// focus), an `id` (sent back to Dart) or a `role` (a menu the system fills).
final class DesktopMenu: NSObject {
  private let chosen: (String) -> Void

  init(chosen: @escaping (String) -> Void) {
    self.chosen = chosen
  }

  func show(_ menus: [[String: Any]]) {
    guard !menus.isEmpty else { return }
    let bar = NSMenu()
    for entry in menus {
      let menu = NSMenu(title: entry["title"] as? String ?? "")
      for item in entry["items"] as? [[String: Any]] ?? [] { menu.addItem(self.item(item)) }
      bar.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
      if entry["role"] as? String == "window" { NSApp.windowsMenu = menu }
      if entry["role"] as? String == "help" { NSApp.helpMenu = menu }
    }
    NSApp.mainMenu = bar
  }

  private func item(_ entry: [String: Any]) -> NSMenuItem {
    if entry["separator"] as? Bool == true { return .separator() }
    let title = entry["title"] as? String ?? "", key = entry["key"] as? String ?? ""
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: key)
    if !key.isEmpty {
      var modifiers: NSEvent.ModifierFlags = .command
      let more = entry["modifiers"] as? [String] ?? []
      if more.contains("shift") { modifiers.insert(.shift) }
      if more.contains("option") { modifiers.insert(.option) }
      if more.contains("control") { modifiers.insert(.control) }
      item.keyEquivalentModifierMask = modifiers
    }
    if let selector = entry["selector"] as? String {
      item.action = NSSelectorFromString(selector)
    } else if let id = entry["id"] as? String {
      item.action = #selector(choose)
      item.target = self
      item.representedObject = id
    } else if entry["role"] as? String == "services" {
      let services = NSMenu(title: title)
      item.submenu = services
      NSApp.servicesMenu = services
    }
    return item
  }

  @objc private func choose(_ sender: NSMenuItem) {
    if let id = sender.representedObject as? String { chosen(id) }
  }
}
