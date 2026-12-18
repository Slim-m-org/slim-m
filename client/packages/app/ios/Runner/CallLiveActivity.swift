// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import Foundation

#if canImport(ActivityKit)
  import ActivityKit
#endif

/// What the Live Activity shows; the pure half of `CallLiveActivity`, so a test needs no ActivityKit.
struct CallActivitySnapshot: Equatable {
  var title: String
  var muted: Bool
  var startedAt: Date

  /// The snapshot for a presentation map Dart's `CallPresentation.toMap` sends.
  static func from(_ presentation: [String: Any], now: Date) -> CallActivitySnapshot {
    let title = (presentation["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Voice call"
    let started = (presentation["startedAtMs"] as? NSNumber).map {
      Date(timeIntervalSince1970: $0.doubleValue / 1000)
    }
    return CallActivitySnapshot(
      title: title, muted: presentation["muted"] as? Bool ?? false, startedAt: started ?? now)
  }
}

/// The system side of a Live Activity, as a seam a test drives instead of ActivityKit.
protocol CallActivityHosting: AnyObject {
  var isAvailable: Bool { get }
  func start(_ snapshot: CallActivitySnapshot)
  func update(_ snapshot: CallActivitySnapshot)
  func end()
}

/// A Live Activity for the live voice-channel call: channel name, a running clock, Mute and Hang up.
///
/// Follows the same presentation Dart already sends the lock-screen card, so it starts when the call
/// connects, updates on a mute change and ends with the call. A system that does not support
/// activities, or a user who turned them off, leaves everything else exactly as it was.
final class CallLiveActivity {
  private let host: CallActivityHosting
  private var last: CallActivitySnapshot?
  private let now: () -> Date

  /// A button on the activity, in the words Dart's `CallControl` uses.
  var onControl: ((String) -> Void)? {
    didSet { CallActivityActionRelay.shared.handler = { [weak self] in self?.onControl?($0.rawValue) } }
  }

  init(host: CallActivityHosting = SystemCallActivityHost(), now: @escaping () -> Date = Date.init) {
    self.host = host
    self.now = now
  }

  func present(_ presentation: [String: Any]) {
    guard host.isAvailable else { return }
    let snapshot = CallActivitySnapshot.from(presentation, now: now())
    guard snapshot != last else { return }
    let first = last == nil
    last = snapshot
    if first { host.start(snapshot) } else { host.update(snapshot) }
  }

  func end() {
    guard last != nil else { return }
    last = nil
    host.end()
  }
}

/// ActivityKit itself; a no-op below iOS 16.2, where there is no such thing.
final class SystemCallActivityHost: CallActivityHosting {
  #if canImport(ActivityKit)
    private var activity: Any?
  #endif

  var isAvailable: Bool {
    #if canImport(ActivityKit)
      if #available(iOS 16.2, *) { return ActivityAuthorizationInfo().areActivitiesEnabled }
    #endif
    return false
  }

  func start(_ snapshot: CallActivitySnapshot) {
    #if canImport(ActivityKit)
      guard #available(iOS 16.2, *) else { return }
      endAll()
      do {
        activity = try Activity.request(
          attributes: CallActivityAttributes(channelName: snapshot.title),
          content: ActivityContent(state: Self.state(snapshot), staleDate: nil))
      } catch {
        activity = nil
      }
    #endif
  }

  func update(_ snapshot: CallActivitySnapshot) {
    #if canImport(ActivityKit)
      guard #available(iOS 16.2, *), let current = activity as? Activity<CallActivityAttributes> else { return }
      Task { await current.update(ActivityContent(state: Self.state(snapshot), staleDate: nil)) }
    #endif
  }

  func end() {
    #if canImport(ActivityKit)
      endAll()
    #endif
  }

  #if canImport(ActivityKit)
    @available(iOS 16.2, *)
    private static func state(_ snapshot: CallActivitySnapshot) -> CallActivityAttributes.ContentState {
      .init(muted: snapshot.muted, startedAt: snapshot.startedAt)
    }

    /// Also clears an activity a killed run left behind, which would otherwise outlive its call.
    private func endAll() {
      guard #available(iOS 16.2, *) else { return }
      activity = nil
      for stale in Activity<CallActivityAttributes>.activities {
        Task { await stale.end(nil, dismissalPolicy: .immediate) }
      }
    }
  #endif
}
