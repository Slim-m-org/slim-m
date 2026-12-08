// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the admin Last online list orders and words members.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/providers/last_online.dart';

api.UserProfile _member(String id, String name, {bool bot = false}) =>
    api.UserProfile(
      id: id,
      username: id,
      displayName: name,
      createdAt: 0,
      isBot: bot,
    );

void main() {
  final members = [
    _member('a', 'Ada'),
    _member('b', 'Ben'),
    _member('c', 'Cy'),
    _member('d', 'Dee', bot: true),
  ];
  final seen = {'a': 3000, 'c': 1000};

  test('longest ago first leads with a member never seen, and drops bots', () {
    final ids = membersByLastOnline(
      members,
      seen,
      longestAgoFirst: true,
    ).map((m) => m.id);
    expect(ids, ['b', 'c', 'a']);
  });

  test('most recent first reverses it', () {
    final ids = membersByLastOnline(
      members,
      seen,
      longestAgoFirst: false,
    ).map((m) => m.id);
    expect(ids, ['a', 'c', 'b']);
  });

  test('the label says online now, how long ago, or never', () {
    final now = DateTime.fromMillisecondsSinceEpoch(10 * 86400000);
    int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;
    expect(
      lastOnlineLabel(ago(const Duration(seconds: 30)), now: now),
      'Online now',
    );
    expect(
      lastOnlineLabel(ago(const Duration(days: 3)), now: now),
      'Last online 3d ago',
    );
    expect(lastOnlineLabel(null, now: now), 'Never seen');
  });
}
