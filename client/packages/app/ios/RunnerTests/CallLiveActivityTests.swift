// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import XCTest

@testable import Runner

private final class RecordingActivityHost: CallActivityHosting {
  var isAvailable = true
  var events: [String] = []
  var snapshots: [CallActivitySnapshot] = []

  func start(_ snapshot: CallActivitySnapshot) {
    events.append("start")
    snapshots.append(snapshot)
  }

  func update(_ snapshot: CallActivitySnapshot) {
    events.append("update")
    snapshots.append(snapshot)
  }

  func end() { events.append("end") }
}

final class CallLiveActivityTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_000)

  private func presentation(muted: Bool = false, title: String = "General") -> [String: Any] {
    ["title": title, "muted": muted, "startedAtMs": NSNumber(value: 900_000)]
  }

  func testTheSnapshotCarriesTheChannelTheMuteStateAndTheStart() {
    let snapshot = CallActivitySnapshot.from(presentation(muted: true), now: now)
    XCTAssertEqual(snapshot.title, "General")
    XCTAssertTrue(snapshot.muted)
    XCTAssertEqual(snapshot.startedAt, Date(timeIntervalSince1970: 900))
  }

  func testAMissingTitleAndStartFallBack() {
    let snapshot = CallActivitySnapshot.from(["title": ""], now: now)
    XCTAssertEqual(snapshot.title, "Voice call")
    XCTAssertEqual(snapshot.startedAt, now)
  }

  func testTheFirstPresentationStartsAndALaterOneUpdates() {
    let host = RecordingActivityHost()
    let activity = CallLiveActivity(host: host, now: { self.now })
    activity.present(presentation())
    activity.present(presentation(muted: true))
    XCTAssertEqual(host.events, ["start", "update"])
    XCTAssertEqual(host.snapshots.last?.muted, true)
  }

  func testARepeatedPresentationIsNotSentTwice() {
    let host = RecordingActivityHost()
    let activity = CallLiveActivity(host: host, now: { self.now })
    activity.present(presentation())
    activity.present(presentation())
    XCTAssertEqual(host.events, ["start"])
  }

  func testEndingEndsOnceAndAllowsAnotherCall() {
    let host = RecordingActivityHost()
    let activity = CallLiveActivity(host: host, now: { self.now })
    activity.end()
    activity.present(presentation())
    activity.end()
    activity.end()
    activity.present(presentation())
    XCTAssertEqual(host.events, ["start", "end", "start"])
  }

  func testNothingIsStartedWhereActivitiesAreOff() {
    let host = RecordingActivityHost()
    host.isAvailable = false
    let activity = CallLiveActivity(host: host, now: { self.now })
    activity.present(presentation())
    activity.end()
    XCTAssertEqual(host.events, [])
  }

  func testAButtonPressReachesTheCallControlsInDartsWords() {
    let activity = CallLiveActivity(host: RecordingActivityHost(), now: { self.now })
    let pressed = expectation(description: "control")
    pressed.expectedFulfillmentCount = 2
    var seen: [String] = []
    activity.onControl = {
      seen.append($0)
      pressed.fulfill()
    }
    CallActivityActionRelay.shared.send(.toggleMute)
    CallActivityActionRelay.shared.send(.leave)
    wait(for: [pressed], timeout: 2)
    XCTAssertEqual(seen, ["toggleMute", "leave"])
  }
}
