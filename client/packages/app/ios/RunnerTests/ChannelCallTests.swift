// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import AVFoundation
import CallKit
import MediaPlayer
import XCTest

@testable import Runner

private final class Controller: CallRequesting {
  var started: [CXStartCallAction] = []
  var ended: [CXEndCallAction] = []
  var muted: [CXSetMutedCallAction] = []

  func requestStart(_ action: CXStartCallAction, completion: @escaping (Error?) -> Void) {
    started.append(action)
    completion(nil)
  }

  func requestEnd(_ action: CXEndCallAction, completion: @escaping (Error?) -> Void) {
    ended.append(action)
    completion(nil)
  }

  func requestMute(_ action: CXSetMutedCallAction, completion: @escaping (Error?) -> Void) {
    muted.append(action)
    completion(nil)
  }
}

private final class Provider: OutgoingCallReporting {
  var connected = 0
  var ended = 0

  func reportOutgoingCall(with _: UUID, startedConnectingAt _: Date?) {}
  func reportOutgoingCall(with _: UUID, connectedAt _: Date?) { connected += 1 }
  func reportCall(with _: UUID, endedAt _: Date?, reason _: CXCallEndedReason) { ended += 1 }
  func reportCall(with _: UUID, updated _: CXCallUpdate) {}
}

private final class Gate: CallAudioGating {
  var manual: [Bool] = []
  var enabled: [Bool] = []

  func setManualAudio(_ on: Bool) { manual.append(on) }
  func setAudioEnabled(_ on: Bool) { enabled.append(on) }
  func sessionActivated(_: AVAudioSession) {}
  func sessionDeactivated(_: AVAudioSession) {}
}

/// Only a DM call is a CallKit call; a voice channel is plain app audio.
final class ChannelCallTests: XCTestCase {
  private func make() -> (OutgoingCallLifecycle, Controller, Provider, Gate) {
    let controller = Controller()
    let provider = Provider()
    let gate = Gate()
    let lifecycle = OutgoingCallLifecycle(controller: controller, provider: provider, onMain: { $0() })
    lifecycle.audio = CallAudioHandOff(gate: gate, schedule: { _, _ in })
    return (lifecycle, controller, provider, gate)
  }

  func testAChannelJoinAsksCallKitForNothing() {
    let (lifecycle, controller, _, gate) = make()
    let id = UUID()

    lifecycle.callStarted(id: id, displayName: "Voice call", direct: false)

    XCTAssertTrue(controller.started.isEmpty)
    XCTAssertNil(lifecycle.activeCallId)
    XCTAssertEqual(lifecycle.plainCallId, id)
    XCTAssertTrue(gate.manual.isEmpty, "WebRTC keeps its own audio session")
  }

  func testAChannelCallIsNotConnectedMutedOrEndedThroughCallKit() {
    let (lifecycle, controller, provider, _) = make()
    let id = UUID()
    lifecycle.callStarted(id: id, displayName: "Voice call", direct: false)

    lifecycle.callConnected(callId: id)
    lifecycle.muteChanged(true)
    lifecycle.callEnded(callId: id)

    XCTAssertEqual(provider.connected, 0)
    XCTAssertTrue(controller.muted.isEmpty)
    XCTAssertTrue(controller.ended.isEmpty)
    XCTAssertNil(lifecycle.plainCallId)
  }

  func testADMCallStillStartsAsACallKitCall() {
    let (lifecycle, controller, _, gate) = make()
    let id = UUID()

    lifecycle.callStarted(id: id, displayName: "Voice call", direct: true)

    XCTAssertEqual(controller.started.first?.callUUID, id)
    XCTAssertEqual(lifecycle.activeCallId, id)
    XCTAssertEqual(gate.manual, [true])
    XCTAssertNil(lifecycle.plainCallId)
  }

  func testMovingFromADMCallToAChannelEndsTheCallKitCall() {
    let (lifecycle, controller, _, _) = make()
    let dm = UUID()
    let channel = UUID()
    lifecycle.callStarted(id: dm, displayName: "Voice call", direct: true)

    lifecycle.callStarted(id: channel, displayName: "Voice call", direct: false)

    XCTAssertEqual(controller.ended.first?.callUUID, dm)
    XCTAssertNil(lifecycle.activeCallId)
    XCTAssertEqual(lifecycle.plainCallId, channel)
  }

  func testMovingFromAChannelToADMCallStartsTheCallKitCall() {
    let (lifecycle, controller, _, _) = make()
    let channel = UUID()
    let dm = UUID()
    lifecycle.callStarted(id: channel, displayName: "Voice call", direct: false)

    lifecycle.callStarted(id: dm, displayName: "Voice call", direct: true)

    XCTAssertEqual(controller.started.first?.callUUID, dm)
    XCTAssertNil(lifecycle.plainCallId)
  }

  func testAStaleEndForAnotherChannelLeavesTheCurrentOne() {
    let (lifecycle, _, _, _) = make()
    let current = UUID()
    lifecycle.callStarted(id: current, displayName: "Voice call", direct: false)

    lifecycle.callEnded(callId: UUID())

    XCTAssertEqual(lifecycle.plainCallId, current)
  }
}

private final class NowPlaying: NowPlayingInfoSetting {
  var nowPlayingInfo: [String: Any]?
}

private final class Commands: RemoteCommandRegistering {
  var handler: ((LockScreenCommand) -> Void)?
  var removed = 0

  func register(_ handler: @escaping (LockScreenCommand) -> Void) { self.handler = handler }

  func removeAll() {
    handler = nil
    removed += 1
  }
}

/// A voice channel's lock-screen card and its buttons.
final class LockScreenCallControlsTests: XCTestCase {
  private let started = Date(timeIntervalSince1970: 1000)

  private func make() -> (LockScreenCallControls, NowPlaying, Commands, () -> [String]) {
    let info = NowPlaying()
    let commands = Commands()
    let controls = LockScreenCallControls(
      info: info, commands: commands, now: { Date(timeIntervalSince1970: 1065) })
    var heard: [String] = []
    controls.onControl = { heard.append($0) }
    return (controls, info, commands, { heard })
  }

  private func presentation(muted: Bool = false) -> [String: Any] {
    ["title": "General", "startedAtMs": 1_000_000, "muted": muted]
  }

  func testTheCardNamesTheChannelAndCountsFromTheStart() {
    let (controls, info, _, _) = make()

    controls.present(presentation())

    XCTAssertEqual(info.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "General")
    XCTAssertEqual(info.nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 65)
    XCTAssertEqual(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1)
  }

  func testAMutedCallReadsAsPaused() {
    let (controls, info, _, _) = make()

    controls.present(presentation(muted: true))

    XCTAssertEqual(info.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
  }

  func testAnEmptyTitleFallsBackToAPlainName() {
    let (controls, info, _, _) = make()

    controls.present(["title": "", "muted": false])

    XCTAssertEqual(info.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Voice call")
  }

  func testPauseMutesAndPlayUnmutes() {
    let (controls, _, commands, heard) = make()
    controls.present(presentation())

    commands.handler?(.pause)
    controls.present(presentation(muted: true))
    commands.handler?(.pause)
    commands.handler?(.play)
    controls.present(presentation())
    commands.handler?(.play)

    XCTAssertEqual(heard(), ["toggleMute", "toggleMute"], "a repeat of the state already in force is ignored")
  }

  func testToggleAndStopReachDart() {
    let (controls, _, commands, heard) = make()
    controls.present(presentation())

    commands.handler?(.togglePlayPause)
    commands.handler?(.stop)

    XCTAssertEqual(heard(), ["toggleMute", "leave"])
  }

  func testEndingClearsTheCardAndTheButtonsOnce() {
    let (controls, info, commands, _) = make()
    controls.present(presentation())

    controls.end()
    controls.end()

    XCTAssertNil(info.nowPlayingInfo)
    XCTAssertEqual(commands.removed, 1)
  }

  func testARepeatPresentationRegistersTheButtonsOnce() {
    let (controls, _, commands, heard) = make()
    controls.present(presentation())
    let first = commands.handler != nil

    controls.present(presentation(muted: true))
    commands.handler?(.play)

    XCTAssertTrue(first)
    XCTAssertEqual(heard(), ["toggleMute"])
  }
}
