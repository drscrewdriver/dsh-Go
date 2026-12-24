import AVFoundation
import FlutterMacOS

/// `dsh/feel` on a Mac: the sounds (the contract is lib/feel/feel.dart's). A trackpad has nothing
/// that plays the phone's haptics, so `probe` says there are none and the app skips them.
final class DesktopSounds {
  private let channel: FlutterMethodChannel
  private var players: [String: AVAudioPlayer] = [:]

  init(messenger: any FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dsh/feel", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      self.handle(call, result)
    }
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "probe":
      result(["haptics": false, "sounds": true])
    case "load":
      for (name, path) in call.arguments as? [String: String] ?? [:] where players[name] == nil {
        do {
          let player = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
          player.prepareToPlay()
          players[name] = player
        } catch {
          return result(FlutterError(code: "load_failed", message: error.localizedDescription, details: name))
        }
      }
      result(nil)
    case "play":
      if let name = call.arguments as? String, let player = players[name] {
        player.currentTime = 0
        player.play()
      }
      result(nil)
    case "stop":
      if let name = call.arguments as? String { players[name]?.stop() }
      result(nil)
    case "stopPending":
      players.values.forEach { $0.stop() }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
