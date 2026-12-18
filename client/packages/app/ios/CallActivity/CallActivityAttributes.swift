// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import Foundation

#if canImport(ActivityKit)
  import ActivityKit

  /// The Live Activity's data, shared by the app that drives it and the widget extension that draws it.
  ///
  /// The clock is a timer-style `Text` over `startedAt`, so it ticks on the lock screen without any
  /// update; a mute or title change pushes new state. The title lives in the state, not the fixed
  /// attributes, so it can change after the activity starts.
  @available(iOS 16.2, *)
  struct CallActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
      var title: String
      var muted: Bool
      var startedAt: Date
    }
  }
#endif

/// A button on the Live Activity, in the words Dart's `CallControl` uses.
enum CallActivityAction: String {
  case toggleMute
  case leave
}

/// Carries a Live Activity button press from its App Intent to the app's call controls.
///
/// A `LiveActivityIntent` runs in the app's process, so the handler the app sets is the one called.
final class CallActivityActionRelay {
  static let shared = CallActivityActionRelay()

  var handler: ((CallActivityAction) -> Void)?

  func send(_ action: CallActivityAction) {
    DispatchQueue.main.async { [handler] in handler?(action) }
  }
}
