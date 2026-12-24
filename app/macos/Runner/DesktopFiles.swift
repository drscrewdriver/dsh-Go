import Cocoa
import FlutterMacOS

/// Files and pictures from the clipboard or a drag, as the composer's attachments take them.
enum DesktopFiles {
  static func paths(on board: NSPasteboard) -> [String] {
    let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    return (urls ?? []).map(\.path)
  }

  /// Text beside a picture (spreadsheet cells) pastes as text. U+FFFC is what an editor puts in the
  /// text for a picture it copied.
  private static func hasText(_ board: NSPasteboard) -> Bool {
    guard let text = board.string(forType: .string) else { return false }
    return text.contains { !$0.isWhitespace && $0 != "\u{FFFC}" }
  }

  static func clipboardHasAttachment(_ board: NSPasteboard = .general) -> Bool {
    if !paths(on: board).isEmpty { return true }
    return !hasText(board) && board.availableType(from: [.png, .tiff]) != nil
  }

  /// `{kind: files | image | image_too_large | none}`, on the main thread.
  static func readClipboard(
    _ board: NSPasteboard = .general, maxImageBytes: Int, _ answer: @escaping ([String: Any]) -> Void
  ) {
    let files = paths(on: board)
    if !files.isEmpty { return answer(["kind": "files", "paths": files]) }
    guard !hasText(board), let type = board.availableType(from: [.png, .tiff]), let data = board.data(forType: type)
    else { return answer(["kind": "none"]) }
    DispatchQueue.global(qos: .userInitiated).async {
      let png = type == .png ? data : NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:])
      DispatchQueue.main.async {
        guard let png, !png.isEmpty else { return answer(["kind": "none"]) }
        guard png.count <= maxImageBytes else { return answer(["kind": "image_too_large"]) }
        answer(["kind": "image", "mimeType": "image/png", "bytes": FlutterStandardTypedData(bytes: png)])
      }
    }
  }
}
