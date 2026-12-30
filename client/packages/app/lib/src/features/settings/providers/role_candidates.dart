// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who a role's Members tab offers to add, most recently active first.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../format.dart';
import '../../../providers/providers.dart';
import '../../../role_ladder.dart';
import '../../../providers/live_events.dart';

/// When each member last posted where the viewer can read, by user id.
final memberActivityProvider = FutureProvider.autoDispose<Map<String, int>>(
  (ref) => rereadFailedOnLive(ref).watch(apiProvider).listMemberActivity(),
);

/// The people and bots [role] could be given, newest poster first, then by
/// name, narrowed by [query].
List<api.UserProfile> roleCandidates({
  required List<api.UserProfile> members,
  required api.Role role,
  required RoleLadder ladder,
  required Map<String, int> activity,
  String query = '',
}) {
  return [
    for (final m in members)
      if (!m.roleIds.contains(role.id) &&
          api.personMatches(query, m) &&
          ladder.lockOf(role, member: m, held: false) == null)
        m,
  ]..sort((a, b) {
    final byActivity = (activity[b.id] ?? -1).compareTo(activity[a.id] ?? -1);
    if (byActivity != 0) return byActivity;
    return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
  });
}

/// "Posted 3d ago", or "No posts yet" for a member with no [lastPostedAt].
String postedLabel(int? lastPostedAt, {DateTime? now}) =>
    switch (lastPostedAt) {
      final at? => 'Posted ${formatRelativeAgeMs(at, now: now, weeks: true)}',
      null => 'No posts yet',
    };
