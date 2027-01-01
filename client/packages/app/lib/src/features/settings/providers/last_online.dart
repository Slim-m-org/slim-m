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

enum MemberOrder { name, longestAway, mostRecent }

/// Real members, bots left out; one never seen leads [MemberOrder.longestAway].
List<api.UserProfile> membersInOrder(
  List<api.UserProfile> members,
  Map<String, int> lastOnline,
  MemberOrder order,
) {
  int seen(api.UserProfile m) => lastOnline[m.id] ?? -1;
  int byName(api.UserProfile a, api.UserProfile b) =>
      a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
  int compare(api.UserProfile a, api.UserProfile b) {
    final bySeen = switch (order) {
      MemberOrder.name => 0,
      MemberOrder.longestAway => seen(a).compareTo(seen(b)),
      MemberOrder.mostRecent => seen(b).compareTo(seen(a)),
    };
    return bySeen != 0 ? bySeen : byName(a, b);
  }

  return [
    for (final m in members)
      if (!m.isBot) m,
  ]..sort(compare);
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
