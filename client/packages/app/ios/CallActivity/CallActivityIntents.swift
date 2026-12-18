// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import Foundation

#if canImport(AppIntents)
  import AppIntents

  @available(iOS 17.0, *)
  struct ToggleMuteIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Mute"

    func perform() async throws -> some IntentResult {
      CallActivityActionRelay.shared.send(.toggleMute)
      return .result()
    }
  }

  @available(iOS 17.0, *)
  struct LeaveCallIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Hang up"

    func perform() async throws -> some IntentResult {
      CallActivityActionRelay.shared.send(.leave)
      return .result()
    }
  }
#endif
