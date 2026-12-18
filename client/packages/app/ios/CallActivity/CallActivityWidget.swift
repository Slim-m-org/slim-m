// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import SwiftUI
import WidgetKit

#if canImport(ActivityKit)
  import ActivityKit

  @main
  struct CallActivityBundle: WidgetBundle {
    var body: some Widget {
      if #available(iOS 16.2, *) {
        CallActivityWidget()
      }
    }
  }

  @available(iOS 16.2, *)
  struct CallActivityWidget: Widget {
    var body: some WidgetConfiguration {
      ActivityConfiguration(for: CallActivityAttributes.self) { context in
        CallActivityLockScreen(name: context.attributes.channelName, state: context.state)
          .padding(16)
      } dynamicIsland: { context in
        DynamicIsland {
          DynamicIslandExpandedRegion(.leading) {
            Label(context.attributes.channelName, systemImage: "waveform").lineLimit(1)
          }
          DynamicIslandExpandedRegion(.trailing) {
            CallClock(startedAt: context.state.startedAt).frame(maxWidth: 64)
          }
          DynamicIslandExpandedRegion(.bottom) {
            CallActivityButtons(muted: context.state.muted)
          }
        } compactLeading: {
          Image(systemName: context.state.muted ? "mic.slash.fill" : "waveform")
        } compactTrailing: {
          CallClock(startedAt: context.state.startedAt).frame(maxWidth: 44)
        } minimal: {
          Image(systemName: context.state.muted ? "mic.slash.fill" : "waveform")
        }
      }
    }
  }

  /// A running clock that ticks on its own, which is why the activity needs no per-second updates.
  @available(iOS 16.2, *)
  struct CallClock: View {
    let startedAt: Date

    var body: some View {
      Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
    }
  }

  @available(iOS 16.2, *)
  struct CallActivityLockScreen: View {
    let name: String
    let state: CallActivityAttributes.ContentState

    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Image(systemName: state.muted ? "mic.slash.fill" : "waveform")
          Text(name).font(.headline).lineLimit(1)
          Spacer()
          CallClock(startedAt: state.startedAt).font(.headline)
        }
        CallActivityButtons(muted: state.muted)
      }
    }
  }

  /// The buttons are App Intents, which only exist from iOS 17; earlier systems show the call without them.
  @available(iOS 16.2, *)
  struct CallActivityButtons: View {
    let muted: Bool

    var body: some View {
      if #available(iOS 17.0, *) {
        HStack(spacing: 12) {
          Button(intent: ToggleMuteIntent()) {
            Label(muted ? "Unmute" : "Mute", systemImage: muted ? "mic.slash.fill" : "mic.fill")
              .frame(maxWidth: .infinity)
          }
          Button(intent: LeaveCallIntent()) {
            Label("Hang up", systemImage: "phone.down.fill").frame(maxWidth: .infinity)
          }
          .tint(.red)
        }
        .buttonStyle(.bordered)
      } else if muted {
        Text("Muted").font(.subheadline).foregroundStyle(.secondary)
      }
    }
  }
#endif
