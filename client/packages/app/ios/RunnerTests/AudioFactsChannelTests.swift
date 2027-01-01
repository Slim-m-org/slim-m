// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import XCTest

@testable import Runner

final class AudioFactsChannelTests: XCTestCase {
  private let headset = AudioFactsChannel.Port(id: "bt", name: "Buds", type: "BluetoothHFP")
  private let builtIn = AudioFactsChannel.Port(id: "mic", name: "Mic", type: "MicrophoneBuiltIn")

  func testOnlyTheRoutedPortCarriesTheSessionRate() {
    let entries = AudioFactsChannel.entries(
      routed: [headset], listed: [builtIn, headset], rate: 16000, channels: 1)

    XCTAssertEqual(entries.compactMap { $0["id"] as? String }, ["bt", "mic"])
    XCTAssertEqual(entries[0]["default"] as? Bool, true)
    XCTAssertEqual(entries[0]["rate"] as? Double, 16000)
    XCTAssertEqual(entries[0]["channels"] as? Int, 1)
    XCTAssertEqual(entries[1]["default"] as? Bool, false)
    XCTAssertNil(entries[1]["rate"])
    XCTAssertNil(entries[1]["channels"])
  }

  func testAnInactiveSessionReportsNoNumbers() {
    let entries = AudioFactsChannel.entries(routed: [builtIn], listed: [], rate: 0, channels: 0)

    XCTAssertNil(entries[0]["rate"])
    XCTAssertNil(entries[0]["channels"])
  }
}
