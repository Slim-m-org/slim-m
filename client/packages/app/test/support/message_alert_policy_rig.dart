// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rig the message alert policy suites share: an account, its overrides,
/// blocks and posting rights, served by a fake API.
library;

import 'dart:async';
import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_notification_overrides_controller.dart';
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/features/messages/providers/message_alert_policy.dart';
import 'package:slimm_app/src/features/settings/providers/notification_schedule_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';
import 'fake_api.dart';

const alertTokens = api.TokenPair(
  userId: 'me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

http.Response alertJson(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

api.Message alertMessage(
  String channelId,
  String content, {
  String? authorId = 'alice',
  String? webhookUsername,
  bool mentionsMe = false,
  bool silent = false,
}) => api.Message(
  id: 'm-${content.hashCode}',
  channelId: channelId,
  authorId: authorId,
  authorDisplayName: authorId,
  seq: 1,
  content: content,
  createdAt: 0,
  editedAt: null,
  webhookUsername: webhookUsername,
  mentionsMe: mentionsMe,
  silent: silent,
);

/// A wired policy over a fake server. [account] is what `/push/preference`
/// answers, [overrides] what `/notification-preferences/channels` lists, and
/// [parentFails] makes the thread-parent lookup a 500.
class AlertRig {
  AlertRig({
    this.account = 'everything',
    this.accountFails = false,
    this.overrides = const {},
    this.parentFails = false,
    this.parentAuthorId,
    this.makeStore = MessageStore.new,
    this.framesApplied,
    this.visibility,
  });

  /// The presence the account chose, for the Do not disturb rule.
  final api.PresenceVisibility? visibility;

  /// Stands in for sync applying the frames already received; idle by default.
  final Future<void> Function()? framesApplied;

  /// Builds the store the policy reads, for a test that wants to observe how it is read.
  final MessageStore Function(SlimmDatabase db) makeStore;

  /// Both can change under the policy, like a setting changed on another device.
  String account;
  bool accountFails;

  /// When the schedule says the account is snoozed until, or null for none.
  int? snoozeUntil;
  bool scheduleFails = false;
  int scheduleRequests = 0;

  /// Lookups of this account's own profile, which the policy no longer makes.
  int meRequests = 0;
  final Map<String, String> overrides;
  final bool parentFails;

  /// Who wrote the message every thread hangs off, as `/thread-parent` reports it.
  final String? parentAuthorId;

  /// Channels this account can read but not post in.
  Set<String> readOnly = const {};

  /// Channels the schedule lets through while the account is snoozed.
  List<String> allowedWhileSnoozed = const [];

  /// Categories this account muted; `group-1` is filed under `cat-1`.
  Set<String> mutedCategories = const {};

  /// Author ids `GET /users` reports as `bot` or `webhook`.
  Map<String, String> automated = const {};

  /// Makes the author lookup a 500, or never answer.
  bool usersFail = false;
  bool usersHang = false;
  int permissionRequests = 0;
  final threadParentRequests = <String>[];

  /// Who is in the private thread, or null when the server cannot say.
  List<String>? threadPeople = const [];
  int threadPeopleRequests = 0;

  late final SlimmDatabase db;
  late final MessageStore store;
  late final ProviderContainer container;

  MessageAlertPolicy get policy => container.read(messageAlertPolicyProvider);

  final _wasNewChannelWait = alertNewChannelWait;

  Future<void> start() async {
    alertNewChannelWait = const Duration(milliseconds: 50);
    db = SlimmDatabase(NativeDatabase.memory());
    store = makeStore(db);
    await store.upsertChannels([
      const api.Channel(
        id: 'group-1',
        name: 'general',
        kind: 'text',
        createdAt: 0,
        categoryId: 'cat-1',
      ),
      const api.Channel(id: 'dm-1', name: 'Alice', kind: 'dm', createdAt: 0),
      const api.Channel(
        id: 'voice-1',
        name: 'hangout',
        kind: 'voice',
        createdAt: 0,
      ),
      const api.Channel(
        id: 'lobby-1',
        name: 'make-a-room',
        kind: 'voice',
        createdAt: 0,
        createsRooms: true,
      ),
      const api.Channel(
        id: 'thread-1',
        name: '',
        kind: 'text',
        createdAt: 0,
        parentMessageId: 'pm1',
      ),
      const api.Channel(
        id: 'private-1',
        name: 'ticket',
        kind: 'text',
        createdAt: 0,
        privateUnder: 'group-1',
        categoryId: 'cat-1',
      ),
    ]);
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(
          api.SessionStore(tokens: alertTokens),
        ),
        storeProvider.overrideWith((ref) async => store),
        syncFramesAppliedProvider.overrideWithValue(
          framesApplied ?? () async {},
        ),
        ownVisibilityProvider.overrideWithValue(visibility),
        mockApiOverride(_answer),
      ],
    );
    // Held alive for the session the way home_shell holds it; unobserved it would refetch on every read.
    container.listen(notificationScheduleProvider, (_, _) {});
    await container
        .read(channelNotificationOverridesProvider.notifier)
        .refresh();
  }

  Future<http.Response> _answer(http.Request request) async {
    final path = request.url.path;
    if (path == '/me') {
      meRequests++;
      return alertJson({
        'id': 'me',
        'username': 'nick',
        'display_name': 'Nick',
        'created_at': 0,
        'permissions': 0,
      });
    }
    if (path == '/push/preference') {
      return accountFails
          ? alertJson({'error': 'boom'}, 500)
          : alertJson({'preference': account});
    }
    if (path == '/notifications/schedule') {
      scheduleRequests++;
      if (scheduleFails) return alertJson({'error': 'boom'}, 500);
      return alertJson({
        'schedule': snoozeUntil == null
            ? null
            : {
                'timezone': 'UTC',
                'days': <Object>[],
                'off_hours_mode': 'mentions_and_dms',
                'snooze_until': snoozeUntil,
                'allowed_user_ids': <String>[],
                'allowed_channel_ids': allowedWhileSnoozed,
              },
      });
    }
    if (path == '/notification-preferences/categories') {
      return alertJson([
        for (final id in mutedCategories) {'category_id': id},
      ]);
    }
    if (path == '/notification-preferences/channels') {
      return alertJson([
        for (final e in overrides.entries)
          {'channel_id': e.key, 'preference': e.value},
      ]);
    }
    if (path.startsWith('/channels/') && path.endsWith('/permissions')) {
      permissionRequests++;
      final id = path.split('/')[2];
      return alertJson({'permissions': readOnly.contains(id) ? 2 : 6});
    }
    if (path == '/users') {
      if (usersHang) return Completer<http.Response>().future;
      if (usersFail) return alertJson({'error': 'boom'}, 500);
      final ids = request.url.queryParameters['ids']!.split(',');
      return alertJson([
        for (final id in ids)
          {
            'id': id,
            'username': id,
            'display_name': id,
            'created_at': 0,
            if (automated[id] == 'bot') 'is_bot': true,
            if (automated[id] == 'webhook') 'is_webhook': true,
          },
      ]);
    }
    // `thread-2` is a thread this device holds no row for, any other id a channel that is not one.
    if (path == '/channels/thread-1/thread-parent' ||
        path == '/channels/thread-2/thread-parent') {
      threadParentRequests.add(path);
      if (parentFails) return alertJson({'error': 'boom'}, 500);
      return alertJson({
        'parent_channel_id': 'group-1',
        'parent_message_id': 'pm1',
        'parent_deleted': false,
        if (parentAuthorId != null) 'parent_author_id': parentAuthorId,
      });
    }
    if (path.endsWith('/thread-members')) {
      threadPeopleRequests++;
      return switch (threadPeople) {
        final people? => alertJson([
          for (final id in people) {'user_id': id, 'joined_at': 0},
        ]),
        null => alertJson({'error': 'boom'}, 500),
      };
    }
    if (path.endsWith('/thread-parent')) {
      threadParentRequests.add(path);
      return alertJson({'parent_deleted': false});
    }
    return alertJson(const <Object>[]);
  }

  Future<void> dispose() async {
    alertNewChannelWait = _wasNewChannelWait;
    container.dispose();
    await db.close();
  }
}

Future<bool> alertsFor(AlertRig rig, api.Message message) async =>
    (await rig.policy.evaluate(message)) != null;
