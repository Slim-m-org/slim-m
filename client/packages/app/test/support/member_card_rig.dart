// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A member card or quick menu over a fake call, a fake roster and a fake overwrite store.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/features/voice/providers/member_voice_channel.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/widgets/participant_call_menu.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';

import '../features/voice/voice_controller_harness.dart'
    show FakeSession, tokens;
import 'fake_api.dart';
import 'fake_sync.dart';
import 'reduced_motion_harness.dart';

const voiceId = 'channel-voice';

const bot = api.UserProfile(
  id: 'user-bot',
  username: 'jellyfin',
  displayName: 'Jellyfin',
  isBot: true,
  createdAt: 0,
);

const maya = api.UserProfile(
  id: 'user-maya',
  username: 'maya',
  displayName: 'maya',
  createdAt: 0,
);

/// Every bit a moderator of this channel needs, and no administrator.
const modPerms = Perm.viewChannel | Perm.connect | Perm.kickMembers;

class ScreenAudioSession extends FakeSession {
  @override
  bool hasScreenAudio(String identity) => true;
}

/// The base role of an open Space: everybody sees and joins.
const everyoneRole = api.Role(
  id: 'role-everyone',
  name: 'everyone',
  permissions: Perm.viewChannel | Perm.connect,
  isEveryone: true,
  createdAt: 0,
);

data.Channel voiceChannel() => const data.Channel(
  id: voiceId,
  name: 'voice',
  kind: 'voice',
  createdAt: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  isPersonalSpace: false,
  joinMuted: false,
  position: 0,
  slowModeSeconds: 0,
);

VoiceParticipant participantFor(api.UserProfile p, {bool sharing = false}) =>
    VoiceParticipant(
      identity: p.id,
      name: p.displayName,
      isSpeaking: false,
      isMuted: false,
      isLocal: false,
      isScreenSharing: sharing,
    );

class MemberCardRig {
  MemberCardRig({
    this.member = bot,
    int permissions = 0,
    this.sharing = false,
    api.Me? me,
    Future<void>? meGate,
    this.overwrite,
    this.listed = true,
    this.roles = const [everyoneRole],
    this.roleOverwrites = const [],
    this.seenByServer = const [true],
    this.followsCategory = false,
    this.channel,
    this.refusesKick = false,
    int? spacePermissions,
    bool rolesFail = false,
    this.hiddenStatus,
    List<Override> overrides = const [],
  }) : _own = overwrite,
       session = ScreenAudioSession() {
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
        myPermissionsProvider.overrideWithValue(
          spacePermissions ?? permissions,
        ),
        liveEventsProvider.overrideWithValue(_events.stream),
        syncControllerProvider.overrideWith(NoopSyncController.new),
        membersProvider.overrideWith((ref) async => [member]),
        rolesProvider.overrideWith(
          (ref) async =>
              rolesFail ? throw const api.ForbiddenException('no') : roles,
        ),
        visibleVoiceChannelsProvider.overrideWith(
          (ref) => Stream.value([voiceChannel()]),
        ),
        channelByIdProvider.overrideWith(
          (ref, id) => Stream.value(channel ?? voiceChannel()),
        ),
        myVisibleChannelsProvider.overrideWith((ref) async {
          channelListReads++;
          return [
            api.Channel(
              id: voiceId,
              name: 'voice',
              kind: 'voice',
              createdAt: 0,
              permissions: permissions,
            ),
          ];
        }),
        currentVoiceRosterProvider.overrideWith(
          (ref, id) => AsyncData([
            if (listed)
              api.VoiceRosterParticipant(
                userId: member.id,
                displayName: member.displayName,
                isSharingScreen: sharing,
              ),
          ]),
        ),
        // Signed in, the own profile is read; by default from a server with no role ladder.
        meProvider.overrideWith((ref) async {
          await meGate;
          return me ??
              api.Me(
                id: tokens.userId,
                username: 'mod',
                displayName: 'mod',
                createdAt: 0,
                permissions: permissions,
              );
        }),
        channelJoinMutedProvider.overrideWithValue((_) async => false),
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(ref, session: session),
        ),
        mockApiOverride((request) => _answer(request, permissions)),
        ...overrides,
      ],
    );
    addTearDown(container.dispose);
    addTearDown(_events.close);
  }

  final _events = StreamController<api.ServerEvent>.broadcast();

  /// Somebody else denies the member the voice channel, and the socket says so.
  void denyFromElsewhere() {
    _own = (allow: 0, deny: Perm.viewChannel);
    _events.add(const api.OverwriteChanged(channelId: voiceId));
  }

  final api.UserProfile member;
  final bool sharing;

  /// Whether the roster shows the member in the voice channel's call.
  final bool listed;

  /// The member's own overwrite on the voice channel, as allow and deny bits.
  final ({int allow, int deny})? overwrite;

  final List<api.Role> roles;

  /// Role overwrites on the voice channel, `@everyone`'s among them.
  final List<({String id, int allow, int deny})> roleOverwrites;

  /// Whether the server lists the member in the channel, one answer per question and the last one after that.
  /// Null answers the question with a failure.
  final List<bool?> seenByServer;

  final bool followsCategory;

  /// Stands in for the voice channel where a test needs another kind of one.
  final data.Channel? channel;

  final bool refusesKick;

  /// A status the hidden-channels read fails with, until a test clears it.
  int? hiddenStatus;

  /// How often the whole channel list was asked for.
  int channelListReads = 0;

  /// How often a pumped menu asked to be closed.
  int closed = 0;

  /// The member's own overwrite as the writes so far have left it.
  ({int allow, int deny})? _own;
  int _asked = 0;

  final ScreenAudioSession session;
  late final ProviderContainer container;
  final List<String> requests = [];
  final List<String> bodies = [];

  Future<http.Response> _answer(http.Request request, int permissions) async {
    const json = {'content-type': 'application/json'};
    final path = request.url.path;
    requests.add('${request.method} $path');
    if (request.method == 'PUT') {
      bodies.add(request.body);
      final entry =
          ((jsonDecode(request.body) as Map<String, dynamic>)['overwrites']
                      as List)
                  .single
              as Map<String, dynamic>;
      _own = (allow: entry['allow'] as int, deny: entry['deny'] as int);
    }
    if (request.method == 'DELETE') _own = null;
    if (refusesKick && path.endsWith('/kick')) {
      return http.Response('{"error":"insufficient permissions"}', 403);
    }
    if (hiddenStatus case final status?
        when path.endsWith('/hidden-channels')) {
      return http.Response('', status);
    }
    Object? body;
    if (path.endsWith('/voice/token')) {
      body = {
        'url': 'wss://sfu.example.com',
        'room': voiceId,
        'token': 'jwt',
        'expires_at': 0,
        'can_publish': true,
      };
    } else if (path == '/channels/$voiceId/permissions') {
      body = {'permissions': permissions};
    } else if (path.endsWith('/hidden-channels')) {
      body = {
        'channel_ids': [
          if ((_own?.deny ?? 0) & Perm.viewChannel != 0 &&
              permissions & Perm.manageRoles != 0)
            voiceId,
        ],
      };
    } else if (path == '/channels/$voiceId/overwrites') {
      body = {
        'synced': followsCategory,
        'overwrites': [
          for (final o in roleOverwrites)
            {'kind': 'role', 'id': o.id, 'allow': o.allow, 'deny': o.deny},
          if (_own case final o?)
            {
              'kind': 'member',
              'id': member.id,
              'allow': o.allow,
              'deny': o.deny,
            },
        ],
      };
    } else if (path == '/members') {
      final first = !request.url.queryParameters.containsKey('after');
      final seen =
          seenByServer[_asked < seenByServer.length
              ? _asked
              : seenByServer.length - 1];
      if (first) _asked++;
      if (seen == null) return http.Response('', 500);
      body = [
        if (seen && first)
          {
            'id': member.id,
            'username': member.username,
            'display_name': member.displayName,
            'created_at': 0,
          },
      ];
    } else if (path.endsWith('/note')) {
      body = {'body': null, 'updated_at': null};
    }
    if (body == null) return http.Response('', 204);
    return http.Response(jsonEncode(body), 200, headers: json);
  }

  Future<void> joinCall(WidgetTester tester) async {
    await container.read(voiceControllerProvider.notifier).join(voiceId);
    session.emitState(VoiceSessionState.connected);
    session.emitParticipants([participantFor(member, sharing: sharing)]);
    await settleFrames(tester);
  }

  Future<void> leave(WidgetTester tester) async {
    await container.read(voiceControllerProvider.notifier).leave();
    await settleFrames(tester);
  }

  Future<void> pumpCard(
    WidgetTester tester, {
    bool compact = false,
    String? channelId,
    Size size = const Size(800, 1600),
    double textScale = 1,
    VoidCallback? onDone,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final body = MemberProfileBody(
      profile: member,
      compact: compact,
      channelId: channelId,
      onDone: onDone ?? () {},
    );
    await tester.pumpWidget(
      _app(
        compact ? body : Align(alignment: Alignment.topLeft, child: body),
        size,
      ),
    );
    await settleFrames(tester);
  }

  /// The right-click menu's rows, as a tile (no [channelId]) or a rail row asks for them.
  Future<void> pumpMenu(WidgetTester tester, {String? channelId}) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        Consumer(
          builder: (context, ref, _) {
            ref.watch(membersProvider);
            return AppMenu(
              width: 248,
              children: participantCallMenuItems(
                context,
                ref,
                participant: participantFor(member, sharing: sharing),
                channelId: channelId,
                close: () => closed++,
              ),
            );
          },
        ),
        const Size(800, 1600),
      ),
    );
    await settleFrames(tester);
  }

  // A router, which the card's own voice chip reads.
  Widget _app(Widget child, Size size) => reducedMotionRouterApp(
    container: container,
    size: size,
    router: GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Scaffold(body: child),
        ),
      ],
    ),
  );
}

/// Enough frames for a permission, then roles, then overwrites reply to land.
Future<void> settleFrames(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 40));
  }
}
