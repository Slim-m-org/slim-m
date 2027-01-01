// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A made-up server that copies from Discord, in the shapes
/// docs/discord-compat/import-screens.md names, and the pane against it.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/host/providers/host.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/move_server/providers/host_move.dart';
import 'package:slimm_app/src/features/move_server/providers/import_offer.dart';
import 'package:slimm_app/src/features/move_server/providers/slack_upload.dart';
import 'package:slimm_app/src/features/move_server/screens/move_server_screen.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../../ui_snapshot_support.dart' show snapshotBoundary;

const progressJson = {
  'channels': 3,
  'channels_done': 1,
  'messages': 1200,
  'messages_expected': 4000,
  'files_waiting': 7,
  'files_failed': 0,
  'seconds_left': 240,
};

/// An import as the server sends it; [more] replaces fields.
Map<String, dynamic> importJson(
  String state, [
  Map<String, dynamic> more = const {},
]) => {
  'id': 'i1',
  'state': state,
  'phase': 'history',
  'bot_name': 'Mover',
  'space': 'https://space.example',
  'space_confirmed': true,
  'options': <String, dynamic>{},
  'progress': progressJson,
  'created_at': 1,
  'guild_id': '9',
  'guild_name': 'Harbour',
  ...more,
};

const channelsJson = [
  {'id': '1', 'name': 'general', 'kind': 'text', 'messages': 48000},
  {
    'id': '2',
    'name': 'photos',
    'kind': 'text',
    'category': 'Town',
    'messages': 900,
    'history_hidden': true,
  },
  {'id': '3', 'name': 'hangout', 'kind': 'voice', 'category': 'Town'},
];

const slackChannelsJson = [
  {'id': '1', 'name': 'general', 'kind': 'text', 'messages': 48000},
  {'id': '2', 'name': 'random', 'kind': 'text', 'messages': 200},
  {'id': '3', 'name': 'old-crew', 'kind': 'text', 'messages': 10},
];

/// The file of a Slack copy, of which [received] of 100 bytes are here.
Map<String, dynamic> exportJson({
  int received = 0,
  double? read,
  Map<String, dynamic>? preview,
}) => {
  'file_name': 'Harbour Slack export.zip',
  'size': 100,
  'received': received,
  'part_max_bytes': 40,
  'read': read,
  'preview': preview,
};

const previewJson = {
  'workspace': 'Harbour',
  'channels': 12,
  'archived': 3,
  'private_channels': 0,
  'direct': 0,
  'people': 34,
  'messages': 48210,
  'threads': 912,
  'files': 1840,
  'files_gone': 26,
  'oldest_ms': 1400000000000,
  'newest_ms': 1790000000000,
};

/// A copy from Slack; [export] is its file.
Map<String, dynamic> slackJson(
  String state, {
  Map<String, dynamic>? export,
  Map<String, dynamic> more = const {},
}) => importJson(state, {
  'origin': 'slack',
  'export': export,
  'bot_name': '',
  'progress': {...progressJson, 'seconds_left': null},
  ...more,
});

Map<String, dynamic> copiedJson({
  String name = 'Harbour',
  bool people = true,
}) => {'guild_id': '9', 'guild_name': name, 'has_people': people};

Map<String, dynamic> removalJson({int? finishedAt}) => {
  'guild_name': 'Harbour',
  'started_at': 1,
  'finished_at': finishedAt,
  'messages': 88210,
  'channels': 6,
  'roles': 4,
  'emoji': 2,
  'people': 213,
  'channels_kept': 2,
  'roles_kept': 1,
  'kept': ['#general', '@Helpers'],
};

/// The move as the host's page has it; [more] replaces fields.
Map<String, dynamic> hostJson(
  String state, [
  Map<String, dynamic> more = const {},
]) => {
  'state': state,
  'server': state == 'none' ? null : 'Harbour',
  'page': 'https://host.example/space/1/discord',
  'percent': null,
  'trouble': null,
  'bot_left_at': null,
  'bot_name': 'Harbour Pilot',
  ...more,
};

class MoveWorld {
  Map<String, dynamic>? import;

  /// The move on the page of whoever hosts the Space; null when nobody does.
  Map<String, dynamic>? hostMove;
  List<Map<String, dynamic>> channels = channelsJson;
  Map<String, dynamic>? removal;

  /// The last copy that brought something; [import] when that one is over and
  /// [broughtSomething].
  Map<String, dynamic>? lastCopy;
  bool broughtSomething = true;

  /// Refuses the list of channels, as with a token Discord no longer takes.
  bool channelsRefused = false;

  /// What of Discord is here, whatever the newest import is about.
  Map<String, dynamic>? copied;
  bool hasVideoTranscoder = false;
  List<Map<String, dynamic>> gone = [];

  /// Answers the next read with this status instead.
  int? readFault;
  List<Map<String, dynamic>> heldBack = [];
  bool namesShown = true;

  /// What the server says it can do; null answers no version.
  List<String>? capabilities;
  String version = '1';

  /// What the host says, or null where nobody hosts the Space; see [exampleHost].
  Map<String, dynamic>? host;

  /// Whether the owner has two-factor sign-in on.
  bool hasSecondStep = false;

  /// Whether people can link their Discord account.
  bool links = false;

  /// Copied people nobody has claimed.
  List<Map<String, dynamic>> people = [];

  /// How the Space keeps up with Discord; null from a server that cannot.
  Map<String, dynamic>? sync;

  /// Whether the server has the routes at all.
  bool knows = true;

  /// Refuses the next write with this status and sentence.
  (int, String)? refusal;

  /// The pages opened in a browser.
  final List<Uri> opened = [];

  /// Each write's method and path with its body, in order.
  final List<(String, Map<String, dynamic>)> writes = [];

  /// The query of each write, in order.
  final List<Map<String, String>> queries = [];

  /// Answers a write by itself when it is not null.
  http.Response? Function(String call)? onWriteAnswer;

  /// Takes a part of an export.
  http.Response Function(http.Request part)? onPart;

  /// What a write does to the copy.
  void Function(String call)? onWrite;

  int reads = 0;

  Map<String, dynamic>? get _last {
    final isOver = const {
      'done',
      'cancelled',
      'failed',
    }.contains(import?['state']);
    return isOver && broughtSomething ? import : lastCopy;
  }

  http.Response answer(http.Request request) {
    final path = request.url.path;
    final call = '${request.method} $path';
    if (!knows) return jsonHttpResponse({'error': 'not found'}, 404);
    if (call == 'GET /discord-import') {
      reads++;
      if (readFault case final status?) {
        readFault = null;
        return jsonHttpResponse({'error': 'fault'}, status);
      }
      return jsonHttpResponse({
        'names_shown': namesShown,
        'import': import,
        'last_copy': _last,
        'held_back': heldBack,
        'removal': removal,
        'copied': copied,
        'has_video_transcoder': hasVideoTranscoder,
        'gone': gone,
        'host_move': hostMove,
      });
    }
    if (call == 'GET /discord-link') {
      return sync == null
          ? jsonHttpResponse({'error': 'not found'}, 404)
          : jsonHttpResponse(sync);
    }
    if (call == 'GET /host') {
      return host == null
          ? jsonHttpResponse({'error': 'nobody hosts this server'}, 404)
          : jsonHttpResponse(host);
    }
    if (call == 'GET /auth/totp') {
      return jsonHttpResponse({
        'enabled': hasSecondStep,
        'pending': false,
        'recovery_codes_remaining': 0,
        'policy': 'optional',
      });
    }
    if (call == 'GET /version' && (capabilities != null || host != null)) {
      return jsonHttpResponse({
        'name': 'slim-m',
        'version': version,
        'protocol': 1,
        'discord_link_enabled': links,
        'capabilities': capabilities ?? const <String>[],
        'managed': host != null,
        'space_name': 'Harbour Hikers',
      });
    }
    if (call == 'GET /imported-people') {
      final asked = request.url.queryParameters['q'] ?? '';
      return jsonHttpResponse([
        for (final person in people)
          if ((person['display_name'] as String).contains(asked)) person,
      ]);
    }
    if (call == 'GET /discord-import/channels') {
      if (channelsRefused) return jsonHttpResponse({'error': 'no'}, 409);
      return jsonHttpResponse(channels);
    }
    if (request.method == 'GET') return jsonHttpResponse(const <Object>[]);
    if (call == 'PUT /slack-import/file') return onPart!(request);
    queries.add(request.url.queryParameters);
    writes.add((
      call,
      request.body.isEmpty
          ? const {}
          : jsonDecode(request.body) as Map<String, dynamic>,
    ));
    if (refusal case (final status, final sentence)) {
      return jsonHttpResponse({'error': sentence}, status);
    }
    if (onWriteAnswer?.call(call) case final answer?) return answer;
    onWrite?.call(call);
    if (path.startsWith('/host')) return jsonHttpResponse(host);
    final empty =
        path.contains('/roles') ||
        path.contains('/people/') ||
        path.endsWith('/names') ||
        path.contains('/gone/') ||
        path.startsWith('/discord-link/channels/') ||
        path.endsWith('/removal');
    if (empty) return http.Response('', 204);
    final isSync = path.startsWith('/discord-link');
    return jsonHttpResponse(isSync ? sync!['link'] : import);
  }
}

const members = [
  api.UserProfile(id: 'u1', username: 'ana', displayName: 'Ana', createdAt: 1),
  api.UserProfile(id: 'u2', username: 'ben', displayName: 'Ben', createdAt: 1),
];

final helpers = api.Role.fromJson(const {
  'id': 'r1',
  'name': 'Helpers',
  'permissions': 0,
  'is_everyone': false,
  'position': 1,
  'created_at': 1,
});

/// A second role of the same name, which Discord allows.
final otherHelpers = api.Role.fromJson(const {
  'id': 'r2',
  'name': 'Helpers',
  'permissions': 0,
  'is_everyone': false,
  'position': 2,
  'created_at': 1,
});

/// The pane for the Space owner, or for somebody else when [owner] is false.
Future<MoveWorld> pumpMoveServer(
  WidgetTester tester,
  void Function(MoveWorld world) arrange, {
  bool owner = true,
  List<Override> overrides = const [],
  Size size = const Size(900, 2400),
  double textScale = 1,
  Brightness brightness = Brightness.light,
  Future<SlackFile?> Function()? pickSlack,
  bool spaceIsNew = true,
  bool isPhoneApp = false,
  Widget pane = const MoveServerPane(),
  Stream<api.ServerEvent>? live,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final world = MoveWorld();
  arrange(world);
  await tester.pumpWidget(
    RepaintBoundary(
      key: snapshotBoundary,
      child: ProviderScope(
        overrides: [
          liveEventsProvider.overrideWithValue(live ?? const Stream.empty()),
          hostPageOpenerProvider.overrideWithValue((page) async {
            world.opened.add(page);
            return true;
          }),
          spaceIsNewProvider.overrideWithValue(spaceIsNew),
          phoneAppProvider.overrideWithValue(isPhoneApp),
          if (pickSlack != null)
            slackFilePickerProvider.overrideWithValue(pickSlack),
          roleLadderProvider.overrideWithValue(
            RoleLadder(permissions: 0, isOwner: owner),
          ),
          membersProvider.overrideWith((ref) async => members),
          rolesProvider.overrideWith((ref) async => [helpers, otherHelpers]),
          apiProvider.overrideWith((ref) {
            final client = testApi((request) async => world.answer(request));
            ref.onDispose(client.close);
            return client;
          }),
          externalUrlLauncherProvider.overrideWithValue((
            url, {
            mode = LaunchMode.platformDefault,
          }) async {
            world.opened.add(url);
            return true;
          }),
          ...overrides,
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(
            brightness,
            brightness == Brightness.light ? AppTokens.light : AppTokens.dark,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              // The page's own edges, so a picture of it looks like it.
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: pane,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await settle(tester);
  return world;
}

/// The only write so far, or the last of several.
void expectWrite(MoveWorld world, String call, Object? body, {int of = 1}) {
  expect(world.writes, hasLength(of));
  expect(world.writes.last.$1, call);
  expect(world.writes.last.$2, body);
}

/// A round trip and a sheet's entrance; polling never lets a tester settle.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
