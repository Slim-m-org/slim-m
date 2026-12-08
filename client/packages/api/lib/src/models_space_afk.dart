// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

/// The space's AFK timeout, `GET`/`PATCH /space/afk`.
class SpaceAfk {
  const SpaceAfk({
    this.timeoutMinutes = 0,
    this.action = 'disconnect',
    this.channelId,
  });

  factory SpaceAfk.fromJson(Map<String, dynamic> json) => SpaceAfk(
        timeoutMinutes: json['timeout_minutes'] as int? ?? 0,
        action: json['action'] as String? ?? 'disconnect',
        channelId: json['channel_id'] as String?,
      );

  /// Minutes in a call without speaking before the action; 0 is off.
  final int timeoutMinutes;

  /// `disconnect` or `move`.
  final String action;

  /// The voice channel a move goes to, or null for none.
  final String? channelId;

  Map<String, dynamic> toJson() => {
        'timeout_minutes': timeoutMinutes,
        'action': action,
        'channel_id': channelId,
      };

  SpaceAfk copyWith({
    int? timeoutMinutes,
    String? action,
    String? channelId,
    bool clearChannel = false,
  }) =>
      SpaceAfk(
        timeoutMinutes: timeoutMinutes ?? this.timeoutMinutes,
        action: action ?? this.action,
        channelId: clearChannel ? null : channelId ?? this.channelId,
      );

  @override
  bool operator ==(Object other) =>
      other is SpaceAfk &&
      other.timeoutMinutes == timeoutMinutes &&
      other.action == action &&
      other.channelId == channelId;

  @override
  int get hashCode => Object.hash(timeoutMinutes, action, channelId);
}
