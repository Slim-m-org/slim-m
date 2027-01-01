// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import AVFoundation
import Flutter

/// Answers `slimm/audio_facts` `read` from the shared audio session; it only
/// reads, so the session's category, mode and route stay as the call set them.
enum AudioFactsChannel {
  static let name = "slimm/audio_facts"

  struct Port {
    let id: String
    let name: String
    let type: String
    var channels: Int?
  }

  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "read" else {
      result(FlutterMethodNotImplemented)
      return
    }
    // The audio server can answer slowly while a route changes.
    DispatchQueue.global(qos: .utility).async {
      let reply = read()
      DispatchQueue.main.async { result(reply) }
    }
  }

  private static func read() -> [String: Any] {
    let session = AVAudioSession.sharedInstance()
    let route = session.currentRoute
    return [
      "inputs": entries(
        routed: route.inputs.map(port), listed: (session.availableInputs ?? []).map(port),
        rate: session.sampleRate, channels: session.inputNumberOfChannels),
      "outputs": entries(
        routed: route.outputs.map(port), listed: [],
        rate: session.sampleRate, channels: session.outputNumberOfChannels),
    ]
  }

  private static func port(_ description: AVAudioSessionPortDescription) -> Port {
    Port(
      id: description.uid, name: description.portName, type: description.portType.rawValue,
      channels: description.channels?.count)
  }

  /// Rate and channel count belong to the live route, so a port that is only
  /// offered reports neither.
  static func entries(routed: [Port], listed: [Port], rate: Double, channels: Int)
    -> [[String: Any]]
  {
    var found: [[String: Any]] = routed.map { port in
      var entry = base(port, inUse: true)
      if rate > 0 { entry["rate"] = rate }
      let count = port.channels ?? (routed.count == 1 ? channels : 0)
      if count > 0 { entry["channels"] = count }
      return entry
    }
    let inRoute = Set(routed.map(\.id))
    found += listed.filter { !inRoute.contains($0.id) }.map { base($0, inUse: false) }
    return found
  }

  private static func base(_ port: Port, inUse: Bool) -> [String: Any] {
    ["id": port.id, "name": port.name, "portType": port.type, "default": inUse]
  }
}
