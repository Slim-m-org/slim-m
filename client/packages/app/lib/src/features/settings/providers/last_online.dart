// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When each member was last connected, for an admin deciding who has gone quiet.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../format.dart';
import '../../../providers/providers.dart';
import '../../../providers/live_events.dart';

/// Unix milliseconds by user id; a member never seen is absent. Needs MANAGE_SERVER.
final memberLastOnlineProvider = FutureProvider.autoDispose<Map<String, int>>(
  (ref) => rereadFailedOnLive(ref).watch(apiProvider).listMemberLastOnline(),
);

/// A connection this recent reads as online now, since the server stamps it as the present moment.
const onlineNowWithin = Duration(minutes: 2);

/// Real members, bots left out, ordered by [longestAgoFirst]; a member never seen leads the longest-ago order.
List<api.UserProfile> membersByLastOnline(
  List<api.UserProfile> members,
  Map<String, int> lastOnline, {
  required bool longestAgoFirst,
}) {
  final people = [
    for (final m in members)
      if (!m.isBot) m,
  ];
  int seen(api.UserProfile m) => lastOnline[m.id] ?? -1;
  people.sort((a, b) {
    final bySeen = longestAgoFirst
        ? seen(a).compareTo(seen(b))
        : seen(b).compareTo(seen(a));
    if (bySeen != 0) return bySeen;
    return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
  });
  return people;
}

/// "Online now", "Last online 3d ago", or "Never seen".
String lastOnlineLabel(int? lastOnlineAt, {DateTime? now}) {
  if (lastOnlineAt == null) return 'Never seen';
  final clock = now ?? DateTime.now();
  final age = clock.difference(
    DateTime.fromMillisecondsSinceEpoch(lastOnlineAt),
  );
  if (age < onlineNowWithin) return 'Online now';
  return 'Last online ${formatRelativeAgeMs(lastOnlineAt, now: clock, weeks: true)}';
}
