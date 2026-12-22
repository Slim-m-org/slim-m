// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import CallKit
import PushKit
import XCTest

@testable import Runner

/// A stand-in for CXProvider that records what it was told and lets a test
/// decide whether CallKit accepts the call.
private final class RecordingProvider: CallReporting {
  var reported: [(uuid: UUID, update: CXCallUpdate)] = []
  var ended: [(uuid: UUID, reason: CXCallEndedReason)] = []
  var reportError: Error?

  func reportNewIncomingCall(
    with uuid: UUID,
    update: CXCallUpdate,
    completion: @escaping (Error?) -> Void
  ) {
    reported.append((uuid, update))
    completion(reportError)
  }

  func reportCall(with uuid: UUID, endedAt _: Date?, reason: CXCallEndedReason) {
    ended.append((uuid, reason))
  }
}

/// Ring timers the test fires by hand, so no ring window waits on the main queue or the wall clock.
private final class ManualRingClock {
  private(set) var delays: [TimeInterval] = []
  private var timers: [DispatchWorkItem] = []

  func schedule(_ delay: TimeInterval, _ timer: DispatchWorkItem) {
    delays.append(delay)
    timers.append(timer)
  }

  /// What the ring window passing does: every timer nothing cancelled fires, once.
  func letTheRingWindowPass() {
    let due = timers
    timers.removeAll()
    for timer in due where !timer.isCancelled {
      timer.perform()
    }
  }
}

/// The CallKit synchronous-report invariant.
///
/// iOS terminates an app that takes a VoIP push and does not report a call
/// before the push handler returns, and repeat offences cost it VoIP push
/// entirely. So the assertion in every one of these is the same: a call was
/// reported, and it was reported before completion ran. The interesting part
/// is the inputs, which are all the ways a real push can be disappointing.
final class VoipCallHandlerTests: XCTestCase {
  private func handle(_ payload: [AnyHashable: Any], on provider: RecordingProvider) -> Bool {
    var completed = false
    var reportedBeforeCompletion = false
    let handler = VoipCallHandler(provider: provider, onMain: { $0() })
    handler.handle(payload: payload) {
      reportedBeforeCompletion = !provider.reported.isEmpty
      completed = true
    }
    XCTAssertTrue(completed, "the push handler must complete, not hang")
    return reportedBeforeCompletion
  }

  func testAWellFormedPushReportsBeforeCompleting() {
    let provider = RecordingProvider()
    let before = handle(["kind": "call", "payload": "sealed"], on: provider)
    XCTAssertTrue(before, "CallKit must be told before PushKit is released")
    XCTAssertEqual(provider.reported.count, 1)
    XCTAssertEqual(
      provider.reported.first?.update.localizedCallerName,
      VoipCallHandler.unknownCaller
    )
  }

  func testAnEmptyPayloadStillReportsACall() {
    // The one that kills apps. Parsing nothing useful out of a push is not a
    // reason to skip reporting; it is a reason to report an unknown caller.
    let provider = RecordingProvider()
    let before = handle([:], on: provider)
    XCTAssertTrue(before, "a payload we cannot read is still a push we must report")
    XCTAssertEqual(provider.reported.count, 1)
    XCTAssertEqual(
      provider.reported.first?.update.localizedCallerName,
      VoipCallHandler.unknownCaller
    )
  }

  func testGarbageFieldsStillReportACall() {
    let provider = RecordingProvider()
    let before = handle(
      ["call_id": 42, "caller": ["not", "a", "string"]],
      on: provider
    )
    XCTAssertTrue(before)
    XCTAssertEqual(provider.reported.count, 1)
    XCTAssertEqual(
      provider.reported.first?.update.localizedCallerName,
      VoipCallHandler.unknownCaller
    )
  }

  func testEveryPushIsItsOwnCall() {
    // The envelope is sealed, so no id in a payload can say two pushes are one call.
    let provider = RecordingProvider()
    _ = handle(["call_id": UUID().uuidString], on: provider)
    _ = handle(["call_id": UUID().uuidString], on: provider)
    XCTAssertEqual(provider.reported.count, 2)
    XCTAssertNotEqual(provider.reported[0].uuid, provider.reported[1].uuid)
  }

  func testACallKitRefusalEndsTheCallAndStillCompletes() {
    // CallKit can refuse (another call is up, Do Not Disturb). The push must
    // still complete, and the call must not be left on screen.
    let provider = RecordingProvider()
    provider.reportError = NSError(domain: "CXErrorDomain", code: 3)
    let before = handle(["caller": "Alice"], on: provider)
    XCTAssertTrue(before)
    XCTAssertEqual(provider.ended.count, 1, "a refused call must be ended, not left hanging")
    XCTAssertEqual(provider.ended.first?.reason, .failed)
  }

  func testARingShowsTheCallerNameTheSealGave() {
    let provider = RecordingProvider()
    let handler = VoipCallHandler(
      provider: provider, onMain: { $0() }, callerName: { _ in "Alice" })
    handler.handle(payload: ["payload": "x"]) {}
    XCTAssertEqual(provider.reported.first?.update.localizedCallerName, "Alice")
  }

  func testARingWithNoReadableNameFallsBackToTheGenericOne() {
    let provider = RecordingProvider()
    VoipCallHandler(provider: provider, onMain: { $0() }).handle(payload: [:]) {}
    XCTAssertEqual(provider.reported.first?.update.localizedCallerName, VoipCallHandler.unknownCaller)
  }

  func testNoNameIsReadWithoutAPayloadOrAKey() {
    XCTAssertNil(VoipCallHandler.callerName(in: [:], privateKey: [UInt8](repeating: 1, count: 32)))
    XCTAssertNil(VoipCallHandler.callerName(in: ["payload": "AAAA"], privateKey: nil))
    XCTAssertNil(
      VoipCallHandler.callerName(in: ["payload": "AAAA"], privateKey: [UInt8](repeating: 1, count: 32)),
      "ciphertext that is not a seal for this key reads as no name")
  }

  func testAVoipTypedPushGoesThroughTheReportingPath() {
    let provider = RecordingProvider()
    var completed = false
    var reportedBeforeCompletion = false
    VoipCallHandler(provider: provider, onMain: { $0() }).handlePush(of: .voIP, payload: [:]) {
      reportedBeforeCompletion = !provider.reported.isEmpty
      completed = true
    }
    XCTAssertTrue(completed)
    XCTAssertTrue(reportedBeforeCompletion, "the PushKit entry point must report before completing")
  }

  func testAnUnexpectedPushTypeStillCompletes() {
    let provider = RecordingProvider()
    var completed = false
    VoipCallHandler(provider: provider, onMain: { $0() }).handlePush(
      of: PKPushType(rawValue: "com.example.other"), payload: [:]
    ) { completed = true }
    XCTAssertTrue(completed, "PushKit must never be left waiting on a push")
  }

  func testAReportedCallTellsDartItIsRingingAfterTheReport() {
    let provider = RecordingProvider()
    let handler = VoipCallHandler(provider: provider, onMain: { $0() })
    var seen: [CallKitCallEvent] = []
    var reportedWhenTold = false
    handler.onEvent = { event in
      reportedWhenTold = !provider.reported.isEmpty
      seen.append(event)
    }
    handler.handle(payload: [:]) {}
    guard let id = provider.reported.first?.uuid else { return XCTFail("nothing was reported") }
    XCTAssertEqual(seen, [CallKitCallEvent.ringing(id)])
    XCTAssertTrue(reportedWhenTold, "Dart is told only once CallKit has the call")
  }

  func testARefusedCallIsNotAnnouncedAsRinging() {
    let provider = RecordingProvider()
    provider.reportError = NSError(domain: "CXErrorDomain", code: 3)
    let handler = VoipCallHandler(provider: provider, onMain: { $0() })
    var seen: [CallKitCallEvent] = []
    handler.onEvent = { seen.append($0) }
    handler.handle(payload: [:]) {}
    XCTAssertEqual(seen, [], "a call CallKit refused never rang")
  }

  func testAnswerAndEndAreForwardedToDart() {
    let handler = VoipCallHandler(provider: RecordingProvider(), onMain: { $0() })
    var seen: [CallKitCallEvent] = []
    handler.onEvent = { seen.append($0) }
    let id = UUID()
    handler.callAnswered(id)
    handler.callEnded(id)
    XCTAssertEqual(seen, [.answered(id), .ended(id)])
  }

  func testTheWireFormatMatchesWhatDartParses() {
    let id = UUID()
    XCTAssertEqual(CallKitCallEvent.answered(id).wire, ["event": "answered", "id": id.uuidString])
    XCTAssertEqual(CallKitCallEvent.ringing(id).wire["event"], "ringing")
    XCTAssertEqual(CallKitCallEvent.ended(id).wire["event"], "ended")
    XCTAssertEqual(CallKitCallEvent.unanswered(id).wire["event"], "unanswered")
  }

  func testEndingAnAnsweredCallReportsItOverWithoutAnEvent() {
    let provider = RecordingProvider()
    let handler = VoipCallHandler(provider: provider, onMain: { $0() })
    var seen: [CallKitCallEvent] = []
    handler.onEvent = { seen.append($0) }
    let id = UUID()
    handler.callAnswered(id)
    seen.removeAll()

    handler.endCall(id)

    XCTAssertEqual(provider.ended.first?.uuid, id)
    XCTAssertEqual(provider.ended.first?.reason, .remoteEnded)
    XCTAssertTrue(seen.isEmpty, "Dart asked for this end, so it needs no echo")
  }

  private func ring(
    _ handler: VoipCallHandler,
    provider: RecordingProvider
  ) -> UUID {
    handler.handle(payload: [:]) {}
    return provider.reported[provider.reported.count - 1].uuid
  }

  func testAnUnansweredRingEndsAfterTheTimeout() {
    let provider = RecordingProvider()
    let clock = ManualRingClock()
    let handler = VoipCallHandler(provider: provider, onMain: { $0() }, schedule: clock.schedule)
    var seen: [CallKitCallEvent] = []
    handler.onEvent = { seen.append($0) }

    let id = ring(handler, provider: provider)
    clock.letTheRingWindowPass()

    XCTAssertEqual(clock.delays, [VoipCallHandler.ringTimeout])
    XCTAssertEqual(provider.ended.map { $0.reason }, [.unanswered])
    XCTAssertEqual(seen, [.ringing(id), .unanswered(id)], "a timeout is not a decline")
  }

  func testADeclinedRingNeverTimesOutLater() {
    // A stale end could otherwise decline a newer ring Dart is holding.
    let provider = RecordingProvider()
    let clock = ManualRingClock()
    let handler = VoipCallHandler(provider: provider, onMain: { $0() }, schedule: clock.schedule)
    var seen: [CallKitCallEvent] = []
    handler.onEvent = { seen.append($0) }

    let id = ring(handler, provider: provider)
    handler.callEnded(id)
    clock.letTheRingWindowPass()

    XCTAssertEqual(seen, [.ringing(id), .ended(id)])
    XCTAssertTrue(provider.ended.isEmpty)
  }

  func testACallDartEndedNeverTimesOutLater() {
    let provider = RecordingProvider()
    let clock = ManualRingClock()
    let handler = VoipCallHandler(provider: provider, onMain: { $0() }, schedule: clock.schedule)
    var seen: [CallKitCallEvent] = []
    handler.onEvent = { seen.append($0) }

    let id = ring(handler, provider: provider)
    handler.endCall(id)
    clock.letTheRingWindowPass()

    XCTAssertEqual(seen, [.ringing(id)])
    XCTAssertEqual(provider.ended.map { $0.reason }, [.remoteEnded])
  }

  func testAnAnsweredRingOutlivesTheTimeout() {
    let provider = RecordingProvider()
    let clock = ManualRingClock()
    let handler = VoipCallHandler(provider: provider, onMain: { $0() }, schedule: clock.schedule)
    var seen: [CallKitCallEvent] = []
    handler.onEvent = { seen.append($0) }

    let id = ring(handler, provider: provider)
    handler.callAnswered(id)
    clock.letTheRingWindowPass()

    XCTAssertEqual(seen, [.ringing(id), .answered(id)])
    XCTAssertTrue(provider.ended.isEmpty)
  }

  func testAProviderResetEndsEveryRingingAndAnsweredCallForDart() {
    let provider = RecordingProvider()
    let clock = ManualRingClock()
    let handler = VoipCallHandler(provider: provider, onMain: { $0() }, schedule: clock.schedule)
    var seen: [CallKitCallEvent] = []
    handler.onEvent = { seen.append($0) }
    let ringing = ring(handler, provider: provider)
    let answered = ring(handler, provider: provider)
    handler.callAnswered(answered)
    seen.removeAll()

    handler.reset()
    clock.letTheRingWindowPass()

    XCTAssertTrue(seen.contains(.unanswered(ringing)), "nobody declined it")
    XCTAssertTrue(seen.contains(.ended(answered)))
    XCTAssertEqual(seen.count, 2, "the cancelled ring timers must not end them a second time")
    XCTAssertNil(handler.answeredCallId)
  }

  func testTheAnsweredCallIsAvailableToAdoptUntilItEnds() {
    let handler = VoipCallHandler(provider: RecordingProvider(), onMain: { $0() })
    let id = UUID()
    handler.callAnswered(id)
    XCTAssertEqual(handler.answeredCallId, id)

    handler.callEnded(id, notifyDart: false)

    XCTAssertNil(handler.answeredCallId)
  }

  func testTheReportCompletionIsHoppedToMainBeforeDartIsTold() {
    let provider = RecordingProvider()
    var hopped: [() -> Void] = []
    let handler = VoipCallHandler(provider: provider, onMain: { hopped.append($0) })
    var seen: [CallKitCallEvent] = []
    var completed = false
    handler.onEvent = { seen.append($0) }

    handler.handle(payload: [:]) { completed = true }

    XCTAssertTrue(seen.isEmpty)
    XCTAssertFalse(completed)
    hopped.forEach { $0() }
    XCTAssertEqual(seen.count, 1)
    XCTAssertTrue(completed)
  }
}
