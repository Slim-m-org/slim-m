// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The roles list, one role's Permissions and Members tabs, and the
/// Notifications pane: a two-member Space, a very large one with long names,
/// and the same at 130% text.
library;

import 'dart:convert';

import 'package:flutter/widgets.dart' show TextScaler;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/providers/notification_preference_controller.dart';
import 'package:slimm_app/src/features/settings/providers/notification_schedule_controller.dart';
import 'package:slimm_app/src/providers/providers.dart'
    show apiProvider, sessionProvider;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../ui_snapshot_support.dart';

const _longRole = 'Senior Community Trust and Safety Moderation Lead Emeritus';
const _longName = 'Christoph Bartholomew Fitzgerald-Huang III';

Map<String, Object?> _role(
  String id,
  String name, {
  int permissions = 6,
  int members = 0,
  int position = 0,
  int? color,
  bool bots = false,
}) => {
  'id': id,
  'name': name,
  'permissions': permissions,
  'is_everyone': id == 'r-everyone',
  'is_bots_role': bots,
  'member_count': members,
  'position': position,
  'color': color,
  'created_at': 0,
};

Map<String, Object?> _member(
  String id,
  String name, {
  List<String> roles = const [],
  bool bot = false,
}) => {
  'id': id,
  'username': id,
  'display_name': name,
  'created_at': 0,
  'role_ids': roles,
  'is_bot': bot,
};

/// Two members, one of them a bot that does not hold the admin role yet.
final _small = <String, Object>{
  '/roles': [
    _role('r-admin', 'admin', permissions: 1, members: 1, position: 2),
    _role('r-bots', 'Bots', members: 1, position: 1, bots: true),
    _role('r-everyone', 'everyone', members: 2),
  ],
  '/members': [
    _member('mira', 'Mira', roles: ['r-admin']),
    _member('helper', 'Helper', bot: true, roles: ['r-bots']),
  ],
  '/members/activity': <Object>[],
};

final _large = <String, Object>{
  '/roles': [
    _role('r-admin', 'admin', permissions: 1, members: 3, position: 6),
    _role('r-long', _longRole, members: 40, position: 5, color: 2),
    _role('r-mod', 'Moderators', members: 12, position: 4, color: 6),
    _role('r-bots', 'Bots', members: 9, position: 3, bots: true),
    _role('r-artist', 'Artists', members: 310, position: 2, color: 4),
    _role('r-new', 'Newcomers', members: 1893, position: 1),
    _role('r-everyone', 'everyone', members: 4000),
  ],
  '/members': [
    for (var i = 0; i < 40; i++)
      _member(
        'held-$i',
        i == 1 ? _longName : 'Holder $i',
        roles: ['r-long'],
        bot: i == 0,
      ),
    _member('free-long', '$_longName, the Younger'),
    _member('free-bot', 'Ticket Helper', bot: true),
    for (var i = 0; i < 158; i++) _member('free-$i', 'Newcomer $i'),
  ],
  '/members/activity': [
    for (final (i, id) in ['free-long', 'free-bot', 'free-9'].indexed)
      {
        'user_id': id,
        'last_posted_at': DateTime.now()
            .subtract(Duration(hours: 2 + i * 30))
            .millisecondsSinceEpoch,
      },
  ],
};

api.SlimmApi _apiWith(Ref ref, Map<String, Object> paths) {
  final client = testApi((request) async {
    final body = request.url.path == '/version'
        ? {
            'name': 'slim-m',
            'space_name': 'Book club',
            'version': '1.0.0',
            'protocol': 1,
          }
        : paths[request.url.path];
    if (body == null) return fixtureResponse(request);
    // The roster is paged by the last id seen; every fixture fits the first page.
    if (request.url.queryParameters.containsKey('after')) {
      return http.Response('[]', 200);
    }
    return http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json'},
    );
  }, session: ref.watch(sessionProvider));
  ref.onDispose(client.close);
  return client;
}

final _schedule = api.NotificationSchedule(
  timezone: 'UTC',
  days: [
    for (var day = 0; day < 5; day++)
      api.NotificationScheduleDay(
        weekday: day,
        startMinute: 540,
        endMinute: 1020,
      ),
  ],
  offHoursMode: api.OffHoursMode.mentions,
  snoozeUntil: null,
  allowedUserIds: const [],
  allowedChannelIds: const [],
);

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.textContaining(text).first;
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  // The route's own entrance outlasts one frame, and so does the data behind it.
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

typedef _Shot = ({
  String name,
  Map<String, Object> space,
  String page,
  List<String> taps,
});

final _shots = <_Shot>[
  (name: 'list-large', space: _large, page: 'roles', taps: const []),
  (
    name: 'permissions-admin',
    space: _small,
    page: 'roles',
    taps: const ['admin'],
  ),
  (
    name: 'members-small',
    space: _small,
    page: 'roles',
    taps: const ['admin', 'Members'],
  ),
  (
    name: 'members-large',
    space: _large,
    page: 'roles',
    taps: const [_longRole, 'Members'],
  ),
  (
    name: 'notifications',
    space: _small,
    page: 'personal',
    taps: const ['Notifications'],
  ),
];

void main() {
  setUpAll(loadRealFonts);

  for (final shot in _shots) {
    for (final (viewport, scale) in const [
      ('phone-portrait', 1.0),
      ('phone-portrait', 1.3),
      ('desktop', 1.0),
    ]) {
      final phone = viewport.startsWith('phone');
      final size = '${phone ? 'phone' : 'desktop'}${scale > 1 ? '-130' : ''}';
      testWidgets('${shot.name} at $size', (tester) async {
        await renderSurface(
          tester,
          switch (shot.page) {
            'personal' => '/settings',
            _ when phone => '/settings/roles',
            _ => '/settings/space',
          },
          viewport,
          darkAndLight,
          'role-pages-${shot.name}-$size-$darkAndLight',
          settleNestedResolve: true,
          textScaler: scale > 1 ? TextScaler.linear(scale) : null,
          overrides: [
            apiProvider.overrideWith((ref) => _apiWith(ref, shot.space)),
            notificationScheduleProvider.overrideWith((ref) async => _schedule),
            notificationPreferenceProvider.overrideWith(
              (ref) async => api.NotificationPreference.mentions,
            ),
          ],
          afterSettle: (tester) async {
            if (!phone && shot.page == 'roles') {
              final row = find.widgetWithText(AppListRow, 'Roles');
              await tester.ensureVisible(row);
              await tester.pump();
              await tester.tap(row);
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 700));
            }
            for (final text in shot.taps) {
              await _tap(tester, text);
            }
          },
        );
      });
    }
  }
}
