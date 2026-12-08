// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import Foundation
import MediaPlayer

/// The system's now-playing card, as a seam a test drives instead of `MPNowPlayingInfoCenter`.
protocol NowPlayingInfoSetting: AnyObject {
  var nowPlayingInfo: [String: Any]? { get set }
}

extension MPNowPlayingInfoCenter: NowPlayingInfoSetting {}

/// The remote commands the lock screen, Control Center, AirPods and CarPlay send, as a seam for the same reason.
protocol RemoteCommandRegistering: AnyObject {
  /// Calls [handler] for every command the call answers to.
  func register(_ handler: @escaping (LockScreenCommand) -> Void)
  func removeAll()
}

enum LockScreenCommand: Equatable {
  case play
  case pause
  case togglePlayPause
  case stop
}

/// What iOS shows for a voice channel, which is plain app audio rather than a CallKit call.
///
/// A channel gets the media-style card instead of the phone-call screen: the channel name, a running
/// clock, and a play/pause button that is mute. Pause mutes and play unmutes, so a muted call reads
/// as paused. Stop leaves, which is the only way an iOS lock screen offers to hang up without a Live
/// Activity. Pure `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`; no session or CallKit state.
final class LockScreenCallControls {
  private let info: NowPlayingInfoSetting
  private let commands: RemoteCommandRegistering
  private let now: () -> Date
  private var muted = false
  private var shown = false

  /// A lock-screen button, in the words Dart's `CallControl` uses.
  var onControl: ((String) -> Void)?

  init(
    info: NowPlayingInfoSetting = MPNowPlayingInfoCenter.default(),
    commands: RemoteCommandRegistering = SystemRemoteCommands(),
    now: @escaping () -> Date = Date.init
  ) {
    self.info = info
    self.commands = commands
    self.now = now
  }

  /// Draws [presentation], the map Dart's `CallPresentation.toMap` sends.
  func present(_ presentation: [String: Any]) {
    muted = presentation["muted"] as? Bool ?? false
    info.nowPlayingInfo = Self.nowPlayingInfo(for: presentation, now: now())
    guard !shown else { return }
    shown = true
    commands.register { [weak self] command in self?.handle(command) }
  }

  /// The call is over; the card and the buttons go with it.
  func end() {
    guard shown else { return }
    shown = false
    muted = false
    info.nowPlayingInfo = nil
    commands.removeAll()
  }

  /// The card for a presentation; the clock counts from `startedAtMs` and stops while muted.
  static func nowPlayingInfo(for presentation: [String: Any], now: Date) -> [String: Any] {
    let title = (presentation["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Voice call"
    let muted = presentation["muted"] as? Bool ?? false
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title,
      MPMediaItemPropertyArtist: muted ? "slim-m - muted" : "slim-m",
      MPNowPlayingInfoPropertyPlaybackRate: muted ? 0.0 : 1.0,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
      MPNowPlayingInfoPropertyIsLiveStream: false,
    ]
    if let startedAtMs = presentation["startedAtMs"] as? NSNumber {
      let started = Date(timeIntervalSince1970: startedAtMs.doubleValue / 1000)
      info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, now.timeIntervalSince(started))
    }
    return info
  }

  private func handle(_ command: LockScreenCommand) {
    switch command {
    case .togglePlayPause: onControl?("toggleMute")
    case .pause: if !muted { onControl?("toggleMute") }
    case .play: if muted { onControl?("toggleMute") }
    case .stop: onControl?("leave")
    }
  }
}

/// The real `MPRemoteCommandCenter`; seeking and track skipping are switched off, since a call has neither.
final class SystemRemoteCommands: RemoteCommandRegistering {
  private var targets: [(MPRemoteCommand, Any)] = []

  func register(_ handler: @escaping (LockScreenCommand) -> Void) {
    let center = MPRemoteCommandCenter.shared()
    add(center.playCommand, .play, handler)
    add(center.pauseCommand, .pause, handler)
    add(center.togglePlayPauseCommand, .togglePlayPause, handler)
    add(center.stopCommand, .stop, handler)
    for off in [
      center.nextTrackCommand, center.previousTrackCommand, center.seekForwardCommand,
      center.seekBackwardCommand, center.skipForwardCommand, center.skipBackwardCommand,
    ] {
      off.isEnabled = false
    }
    center.changePlaybackPositionCommand.isEnabled = false
  }

  func removeAll() {
    for (command, target) in targets {
      command.removeTarget(target)
      command.isEnabled = false
    }
    targets = []
  }

  private func add(
    _ command: MPRemoteCommand, _ mapped: LockScreenCommand,
    _ handler: @escaping (LockScreenCommand) -> Void
  ) {
    command.isEnabled = true
    let target = command.addTarget { _ in
      handler(mapped)
      return .success
    }
    targets.append((command, target))
  }
}
