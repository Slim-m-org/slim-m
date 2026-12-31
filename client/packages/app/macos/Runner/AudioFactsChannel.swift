// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import CoreAudio
import FlutterMacOS

/// Answers `slimm/audio_facts` `read` from Core Audio properties; it sets
/// nothing and opens no stream, so it needs no microphone permission.
///
/// The ids are the ones the call library's device list uses: the device UID,
/// plus a `default` entry for whatever the system default is.
enum AudioFactsChannel {
  static let name = "slimm/audio_facts"

  static func register(with messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: name, binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "read" else {
          result(FlutterMethodNotImplemented)
          return
        }
        DispatchQueue.global(qos: .utility).async {
          let reply = read()
          DispatchQueue.main.async { result(reply) }
        }
      }
  }

  private static func read() -> [String: Any] {
    let devices = list(
      AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices,
      of: AudioDeviceID.self)
    return [
      "inputs": entries(
        devices, scope: kAudioObjectPropertyScopeInput,
        defaultSelector: kAudioHardwarePropertyDefaultInputDevice),
      "outputs": entries(
        devices, scope: kAudioObjectPropertyScopeOutput,
        defaultSelector: kAudioHardwarePropertyDefaultOutputDevice),
    ]
  }

  private static func entries(
    _ devices: [AudioDeviceID], scope: AudioObjectPropertyScope,
    defaultSelector: AudioObjectPropertySelector
  ) -> [[String: Any]] {
    let defaultID = scalar(
      AudioObjectID(kAudioObjectSystemObject), defaultSelector, initial: AudioDeviceID(0))
    var found: [[String: Any]] = []
    for device in devices {
      let channels = channelCount(device, scope: scope)
      guard channels > 0, let uid = string(device, kAudioDevicePropertyDeviceUID),
        // The call engine's own private aggregate of the two defaults.
        !uid.hasPrefix("CADefaultDeviceAggregate")
      else { continue }
      var entry: [String: Any] = ["id": uid, "default": false, "channels": channels]
      if let name = string(device, kAudioObjectPropertyName) { entry["name"] = name }
      if let rate = scalar(device, kAudioDevicePropertyNominalSampleRate, initial: Float64(0)) {
        entry["rate"] = rate
      }
      if let transport = scalar(device, kAudioDevicePropertyTransportType, initial: UInt32(0)) {
        entry["transport"] = fourCharacters(transport)
      }
      found.append(entry)
      if device == defaultID {
        var standard = entry
        standard["id"] = "default"
        standard["default"] = true
        found.append(standard)
      }
    }
    return found
  }

  private static func address(
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> AudioObjectPropertyAddress {
    // 0 is the main element, whose constant was renamed in the macOS 12 SDK.
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: 0)
  }

  /// Nil when the property is missing or the device has just gone.
  private static func scalar<T>(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T
  ) -> T? {
    var property = address(selector)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutablePointer(to: &value) {
      AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0)
    }
    return status == noErr ? value : nil
  }

  private static func string(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector
  ) -> String? {
    let none: Unmanaged<CFString>? = nil
    guard let read = scalar(object, selector, initial: none), let reference = read else { return nil }
    return reference.takeRetainedValue() as String
  }

  private static func list<T: BinaryInteger>(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, of _: T.Type
  ) -> [T] {
    var property = address(selector)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size) == noErr, size > 0
    else { return [] }
    var values = [T](repeating: 0, count: Int(size) / MemoryLayout<T>.stride)
    let status = values.withUnsafeMutableBytes {
      AudioObjectGetPropertyData(object, &property, 0, nil, &size, $0.baseAddress!)
    }
    guard status == noErr else { return [] }
    return Array(values.prefix(Int(size) / MemoryLayout<T>.stride))
  }

  private static func channelCount(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
    var property = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size) == noErr, size > 0
    else { return 0 }
    let raw = UnsafeMutableRawPointer.allocate(
      byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, raw) == noErr
    else { return 0 }
    let buffers = UnsafeMutableAudioBufferListPointer(
      raw.assumingMemoryBound(to: AudioBufferList.self))
    return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
  }

  /// A transport type such as `usb ` or `blue` as its four characters.
  private static func fourCharacters(_ code: UInt32) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }
    return String(bytes: bytes, encoding: .ascii) ?? ""
  }
}
