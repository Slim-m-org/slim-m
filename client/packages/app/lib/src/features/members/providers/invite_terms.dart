// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who an invite link lets in and for how long, and what to say about the link that came back.
library;

import 'package:slimm_api/api.dart' as api;

import '../../../format.dart';

const _day = Duration(days: 1);
const _week = Duration(days: 7);

/// How many people a link lets in; null is everybody.
typedef InviteReach = int?;

/// Null works for as long as nobody revokes it.
typedef InviteLength = Duration?;

/// What the invite sheet offers, and what it starts on.
///
/// The server gives a member without CREATE_INVITE up to ten people and seven
/// days, and one person for a day when nothing is said.
class InviteChoices {
  const InviteChoices.permitted()
    : reaches = const [null, 10, 1],
      lengths = const [_day, _week, Duration(days: 30), null],
      startReach = null,
      startLength = _week,
      serverStampsDay = false;

  const InviteChoices.member()
    : reaches = const [1, 5, 10],
      lengths = const [_day, _week],
      startReach = 1,
      startLength = _day,
      serverStampsDay = true;

  final List<InviteReach> reaches;
  final List<InviteLength> lengths;
  final InviteReach startReach;
  final InviteLength startLength;

  /// Whether a day is left to the server's clock, and a week kept short of its limit, so a skewed device clock cannot get either refused.
  final bool serverStampsDay;

  /// The end to ask for, in epoch milliseconds; null leaves it to the server.
  int? expiresAt(InviteLength length, DateTime now) {
    if (length == null || (serverStampsDay && length == _day)) return null;
    final slack = serverStampsDay ? const Duration(minutes: 10) : Duration.zero;
    return now.add(length - slack).millisecondsSinceEpoch;
  }
}

String reachLabel(InviteReach reach) => switch (reach) {
  null => 'Everybody',
  1 => '1 person',
  final count => '$count people',
};

String lengthLabel(InviteLength length) => switch (length?.inDays) {
  null => 'Always',
  1 => '1 day',
  final days => '$days days',
};

/// Whether a link the server handed back again is what was asked for.
///
/// Older servers reuse a link whatever time it has left, and one already used
/// by some lets in fewer than the choice says.
bool invitesAsAsked(api.Invite invite, InviteLength length, DateTime now) {
  if (invite.maxUses != null && invite.uses > 0) return false;
  final end = invite.expiresAt;
  if (length == null || end == null) return length == null && end == null;
  final left = DateTime.fromMillisecondsSinceEpoch(end).difference(now);
  return left >= length ~/ 2 && left <= length + const Duration(hours: 1);
}

/// "Works for one person, until tomorrow." [dateLabel] writes a day further off.
String inviteSummary(
  api.Invite invite, {
  required DateTime now,
  required bool use24Hour,
  required String Function(DateTime day) dateLabel,
}) {
  final who = switch (invite.maxUses) {
    null => 'everybody',
    1 => 'one person',
    final count => '$count people',
  };
  final expiresAt = invite.expiresAt;
  if (expiresAt == null) return 'Works for $who, until you revoke it.';
  final end = DateTime.fromMillisecondsSinceEpoch(expiresAt);
  final days = DateTime.utc(
    end.year,
    end.month,
    end.day,
  ).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
  final until = switch (days) {
    <= 0 => formatClock(end, use24Hour: use24Hour),
    1 => 'tomorrow',
    _ => dateLabel(end),
  };
  return 'Works for $who, until $until.';
}
