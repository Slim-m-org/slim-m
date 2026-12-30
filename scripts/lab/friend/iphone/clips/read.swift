// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import AVFoundation

/// Opens each file the way the app's soundboard does on an iPhone, and tells how long and how loud it is.
for path in CommandLine.arguments.dropFirst() {
  let url = URL(fileURLWithPath: path)
  do {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480_000) else {
      print("\(url.lastPathComponent): no room for it")
      continue
    }
    try file.read(into: buffer)
    var peak: Float = 0
    if let samples = buffer.floatChannelData {
      for n in 0..<Int(buffer.frameLength) { peak = max(peak, abs(samples[0][n])) }
    }
    print("\(url.lastPathComponent): \(Double(buffer.frameLength) / format.sampleRate) s, loudest \(peak)")
  } catch {
    print("\(url.lastPathComponent): cannot be read, \(error)")
  }
}
