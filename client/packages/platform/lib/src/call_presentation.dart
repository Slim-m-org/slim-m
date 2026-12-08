// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the lock screen and the notification shade show for the live call,
/// and the buttons they send back.
///
/// Only a ringing DM call is a system call (CallKit, Telecom); a voice channel
/// is plain app audio and gets media-style controls instead. This file holds
/// the one rule for which is which, so both platforms read the same answer.
library;

/// Whether a call is reported to CallKit or Telecom. Only a DM call is.
bool isSystemCall({required bool direct}) => direct;

/// Whether the app shows its own lock-screen controls for a call.
///
/// A DM call on iOS already has the CallKit call screen; everything else
/// (every Android call, every voice channel) needs them from the app.
bool presentsCallControls({required bool isIOS, required bool direct}) =>
    !(isIOS && isSystemCall(direct: direct));

/// A button on the lock screen or in the notification shade.
enum CallControl {
  toggleMute,
  toggleSpeaker,
  leave;

  /// The native side's word for it, null for one this build does not know.
  static CallControl? fromWire(Object? name) {
    for (final control in values) {
      if (control.name == name) return control;
    }
    return null;
  }
}

/// The call as the native side draws it. Equal values draw the same thing, so
/// a repeat is not sent twice.
class CallPresentation {
  const CallPresentation({
    required this.title,
    required this.startedAt,
    required this.muted,
    required this.speakerOn,
    required this.canSpeaker,
    required this.canLeave,
  });

  /// The channel or the person, as the user knows it.
  final String title;

  /// When the call connected, which the native clock counts from.
  final DateTime? startedAt;
  final bool muted;
  final bool speakerOn;

  /// Whether the speaker button is offered at all; an output picker replaces it.
  final bool canSpeaker;
  final bool canLeave;

  Map<String, Object?> toMap() => {
        'title': title,
        'startedAtMs': startedAt?.millisecondsSinceEpoch,
        'muted': muted,
        'speakerOn': speakerOn,
        'canSpeaker': canSpeaker,
        'canLeave': canLeave,
      };

  @override
  bool operator ==(Object other) =>
      other is CallPresentation &&
      other.title == title &&
      other.startedAt == startedAt &&
      other.muted == muted &&
      other.speakerOn == speakerOn &&
      other.canSpeaker == canSpeaker &&
      other.canLeave == canLeave;

  @override
  int get hashCode =>
      Object.hash(title, startedAt, muted, speakerOn, canSpeaker, canLeave);
}
