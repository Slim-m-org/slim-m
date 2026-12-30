// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Invented people for profile card pictures, from somebody with nothing on
/// their card to somebody with everything, and the art drawn for them.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/avatar_bytes.dart';
import 'package:slimm_app/src/features/members/providers/banner_bytes.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/module_profile_slots.dart';
import 'package:slimm_app/src/features/members/providers/presence_activity.dart';
import 'package:slimm_app/src/features/members/providers/presence_view.dart';
import 'package:slimm_app/src/features/members/providers/user_linked_accounts.dart';
import 'package:slimm_app/src/features/members/widgets/activity_card.dart';
import 'package:slimm_app/src/features/members/widgets/activity_progress.dart'
    as track;
import 'package:slimm_app/src/features/modules/providers/module_display_settings.dart';
import 'package:slimm_app/src/features/voice/providers/member_voice_channel.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart' as data;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';

import '../features/voice/voice_snapshot_fixtures.dart';
import 'fake_api.dart';
import 'fake_sync.dart';

const _self = 'user-self';
const _createdAt = 1791000000000;
const _now = 1798000000000;

const _roleNames = [
  'Harbour crew',
  'Night shift',
  'Cartographers',
  'Tinkerers',
  'Book club',
  'Film night',
  'Chess',
  'Gardeners',
  'Bakers',
  'Cyclists',
  'Archivists',
  'Early birds',
];

final _roles = [
  const api.Role(
    id: 'everyone',
    name: 'everyone',
    permissions: 0,
    isEveryone: true,
    createdAt: 0,
  ),
  for (final (i, name) in _roleNames.indexed)
    api.Role(
      id: 'role-$i',
      name: name,
      permissions: 0,
      isEveryone: false,
      color: i % 6,
      position: _roleNames.length - i,
      createdAt: 0,
    ),
];

api.UserProfile _person(
  String id,
  String name,
  String handle, {
  int roles = 0,
  String? status,
  String? about,
  String? nickname,
  String? pronouns,
  bool picture = false,
  bool banner = false,
  bool isBot = false,
  int colour = 4,
}) => api.UserProfile(
  id: id,
  username: handle,
  displayName: nickname ?? name,
  nickname: nickname,
  accountDisplayName: nickname == null ? null : name,
  createdAt: _createdAt,
  roles: _roleNames.take(roles).toList(),
  roleIds: [for (var i = 0; i < roles; i++) 'role-$i'],
  roleColors: [for (var i = 0; i < roles; i++) i % 6],
  statusText: status,
  about: about,
  pronouns: pronouns,
  isBot: isBot,
  profileColor: colour,
  avatarUpdatedAt: picture ? 1 : null,
  bannerUpdatedAt: banner ? 1 : null,
);

const _gameArt =
    'https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/1/header.jpg';
const _songArt =
    'https://i.scdn.co/image/0000000000000000000000000000000000000001';

const _game = api.PresenceActivity(
  kind: api.ActivityKind.playing,
  title: 'Lantern Deep',
  source: 'steam',
  startedAt: _now - 24 * 60000,
  artUrl: _gameArt,
  steamAppId: 1,
);
const _tune = api.PresenceActivity(
  kind: api.ActivityKind.listening,
  title: 'Paper Moons',
  subtitle: 'Velvet Static',
);
const _song = api.PresenceActivity(
  kind: api.ActivityKind.listening,
  title: 'The Long Way Round the Harbour',
  subtitle: 'Low Tide Choir',
  source: 'Spotify',
  artUrl: _songArt,
  progress: api.ActivityProgress(
    positionMs: 82000,
    durationMs: 219000,
    sampledAtMs: _now,
  ),
);
const _otherGame = api.PresenceActivity(
  kind: api.ActivityKind.playing,
  title: 'Copper Skies: The Cartographer Expansion',
  startedAt: _now - 125 * 60000,
);

const _discord = api.LinkedAccount(
  provider: api.LinkedAccount.discord,
  username: 'junipervale',
  displayName: 'Juniper',
  linkedAt: 0,
);

class CardPerson {
  const CardPerson(
    this.profile, {
    this.activities = const [],
    this.links = const [],
    this.note,
    this.sections = const [],
    this.moderator = true,
    this.blocked = false,
    this.inCall = false,
    this.voiceChannel,
  });

  /// The voice channel their chip names, or null for none.
  final String? voiceChannel;

  final api.UserProfile profile;
  final List<api.PresenceActivity> activities;
  final List<api.LinkedAccount> links;
  final String? note;
  final List<api.ModuleProfileSection> sections;

  /// Whether the viewer may moderate them.
  final bool moderator;
  final bool blocked;
  final bool inCall;

  List<Override> overrides(CardArt art) => [
    keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
    sessionProvider.overrideWithValue(
      api.SessionStore(
        tokens: const api.TokenPair(
          userId: _self,
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
    ),
    syncControllerProvider.overrideWith(StubSyncController.new),
    meProvider.overrideWith(
      (ref) async => api.Me(
        id: _self,
        username: 'self',
        displayName: 'Self',
        createdAt: 0,
        isOwner: true,
        permissions: Perm.administrator,
        statusText: profile.id == _self ? profile.statusText : null,
      ),
    ),
    myPermissionsProvider.overrideWithValue(
      moderator ? Perm.kickMembers | Perm.manageRoles | Perm.changeNickname : 0,
    ),
    membersProvider.overrideWith((ref) async => [profile]),
    rolesProvider.overrideWith((ref) async => _roles),
    presenceForProvider.overrideWith((ref, id) => AppPresence.online),
    avatarBytesProvider.overrideWith((ref, key) async => art.portrait),
    bannerBytesProvider.overrideWith((ref, key) async => art.banner),
    activityArtImageProvider.overrideWithValue(
      (url) => MemoryImage(url == _gameArt ? art.game : art.song),
    ),
    activityClockProvider.overrideWithValue(
      () => DateTime.fromMillisecondsSinceEpoch(_now),
    ),
    track.activityClockProvider.overrideWithValue(
      () => DateTime.fromMillisecondsSinceEpoch(_now),
    ),
    userLinkedAccountsProvider.overrideWith((ref, id) async => links),
    moduleProfileSectionsShownProvider.overrideWithValue(true),
    moduleProfileSlotsProvider.overrideWith((ref, id) async => sections),
    visibleVoiceChannelsProvider.overrideWith((ref) => const Stream.empty()),
    if (inCall)
      voiceControllerProvider.overrideWith(
        (ref) => SnapshotVoiceController(
          ref,
          VoiceState(
            channelId: 'c-main',
            state: VoiceSessionState.connected,
            participants: [
              _seat(_self, 'Self', local: true),
              _seat(profile.id, profile.displayName),
            ],
          ),
        ),
      ),
    if (voiceChannel case final name?)
      memberVoiceChannelProvider.overrideWith(
        (ref, id) => data.Channel(
          // The channel of the viewer's own call, when they are in one.
          id: inCall ? 'c-main' : 'c-voice',
          name: name,
          kind: 'voice',
          createdAt: 0,
          cursor: 0,
          lastReadSeq: 0,
          mentionedSeq: 0,
          isPersonalSpace: false,
          joinMuted: false,
          position: 0,
          slowModeSeconds: 0,
        ),
      ),
    mockApiOverride(_answer),
  ];

  void seed(ProviderContainer container) => container
      .read(presenceActivityProvider.notifier)
      .apply(profile.id, activities);

  Future<http.Response> _answer(http.Request request) async {
    final path = request.url.path;
    final body = switch (path) {
      '/blocks' => [if (blocked) profile.id],
      _ when path.endsWith('/note') => {'body': note, 'updated_at': 1},
      _ => null,
    };
    return body == null
        ? http.Response('{}', 404)
        : http.Response(
            jsonEncode(body),
            200,
            headers: {'content-type': 'application/json'},
          );
  }
}

VoiceParticipant _seat(String id, String name, {bool local = false}) =>
    VoiceParticipant(
      identity: id,
      name: name,
      isLocal: local,
      isSpeaking: false,
      isMuted: false,
      isScreenSharing: false,
    );

final cardPeople = <String, CardPerson>{
  'other': CardPerson(
    _person(
      'user-juniper',
      'Juniper Vale',
      'junivale',
      roles: 4,
      status: 'back after lunch',
      picture: true,
    ),
    activities: const [_game, _tune],
    links: const [_discord],
  ),
  'own': CardPerson(
    _person(
      _self,
      'Wren Okafor',
      'wrenok',
      roles: 6,
      status: 'drawing maps',
      about: 'Maps, tides and too much tea.',
      picture: true,
      banner: true,
      colour: 2,
    ),
    activities: const [_song],
    links: const [
      api.LinkedAccount(
        provider: api.LinkedAccount.discord,
        username: 'wrenok',
        displayName: 'Wren',
        linkedAt: 0,
      ),
    ],
  ),
  'nothing': CardPerson(
    _person('user-pim', 'Pim', 'pimdejong', colour: 5),
    moderator: false,
  ),
  'everything': CardPerson(
    _person(
      'user-marlowe',
      'Marlowe Finch',
      'marlowefinch',
      nickname: 'Captain Marlowe of the Night Ferry',
      pronouns: 'they/them',
      roles: 12,
      status: 'writing the last chapter, back on Monday',
      about: 'Ferry captain by night. Ask me about knots, soup and old radios.',
      picture: true,
      banner: true,
    ),
    activities: const [_game, _song, _otherGame, _tune],
    links: const [_discord],
    note: 'Lent them the big atlas in October.',
    sections: const [
      api.ModuleProfileSection(
        moduleId: 'xp',
        name: 'level',
        title: 'Level',
        item: api.ModuleSlotItem(
          nodes: [
            api.ModuleSlotText('Level 12'),
            api.ModuleSlotProgress(value: 3, max: 10),
          ],
        ),
      ),
    ],
  ),
  'full': CardPerson(
    _person(
      'user-juniper',
      'Juniper Vale',
      'junivale',
      roles: 4,
      status: 'back after lunch',
      picture: true,
      banner: true,
    ),
    activities: const [_game],
    links: const [_discord],
    voiceChannel: 'voice',
  ),
  'long': CardPerson(
    _person(
      'user-ada',
      'Ada Brook',
      'adabrook',
      roles: 2,
      status:
          'writing the last chapter of the long report about the tides and '
          'the harbour, answering slowly until Monday morning at the latest',
      picture: true,
    ),
    voiceChannel: 'The long harbour planning room',
    links: const [_discord],
  ),
  'deleted': CardPerson(_person('user-gone', 'Deleted user', 'deleted-7f3a')),
  'together': CardPerson(
    _person(
      'user-juniper',
      'Juniper Vale',
      'junivale',
      roles: 4,
      picture: true,
      banner: true,
    ),
    links: const [_discord],
    inCall: true,
    voiceChannel: 'voice',
  ),
  'bot': CardPerson(
    _person('user-bot', 'Tidebot', 'tidebot', roles: 1, isBot: true, colour: 1),
  ),
  'blocked': CardPerson(
    _person('user-rook', 'Rook Adler', 'rook', roles: 1, colour: 3),
    blocked: true,
  ),
  'call': CardPerson(
    _person(
      'user-juniper',
      'Juniper Vale',
      'junivale',
      roles: 4,
      status: 'back after lunch',
      picture: true,
    ),
    activities: const [_tune],
    inCall: true,
  ),
};

typedef CardArt = ({
  Uint8List portrait,
  Uint8List banner,
  Uint8List game,
  Uint8List song,
});

/// Drawn in code, so no picture of a real person, game or record is needed.
Future<CardArt> cardArt(WidgetTester tester) async =>
    (await tester.runAsync(() async {
      return (
        portrait: await _png(const Size(192, 192), _portrait),
        banner: await _png(const Size(900, 300), _harbour),
        game: await _png(const Size(192, 192), _lantern),
        song: await _png(const Size(192, 192), _cover),
      );
    }))!;

Future<Uint8List> _png(Size size, void Function(Canvas, Size) draw) async {
  final recorder = ui.PictureRecorder();
  draw(Canvas(recorder), size);
  final image = await recorder.endRecording().toImage(
    size.width.toInt(),
    size.height.toInt(),
  );
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

Paint _fill(int colour) => Paint()..color = Color(colour);

void _sky(Canvas canvas, Size size, List<int> colours) => canvas.drawRect(
  Offset.zero & size,
  Paint()
    ..shader = ui.Gradient.linear(
      Offset.zero,
      Offset(0, size.height),
      [for (final c in colours) Color(c)],
      [for (var i = 0; i < colours.length; i++) i / (colours.length - 1)],
    ),
);

/// A figure in a yellow raincoat, seen from behind.
void _portrait(Canvas canvas, Size size) {
  _sky(canvas, size, [0xFF7FB6C9, 0xFFD9E3D2]);
  canvas.drawRect(const Rect.fromLTWH(0, 130, 192, 62), _fill(0xFF3F7284));
  canvas.drawOval(const Rect.fromLTWH(38, 104, 116, 130), _fill(0xFFE0A526));
  canvas.drawCircle(const Offset(96, 86), 40, _fill(0xFFF0BC3F));
  canvas.drawCircle(const Offset(96, 92), 27, _fill(0xFF5B3A29));
}

/// A harbour at dusk, its subject in the middle band.
void _harbour(Canvas canvas, Size size) {
  _sky(canvas, size, [0xFF2A2350, 0xFF8C4A6B, 0xFFF0A25E]);
  canvas.drawCircle(const Offset(640, 150), 44, _fill(0xFFFFE3A8));
  final hills = Path()..moveTo(0, 210);
  for (var x = 0.0; x <= 900; x += 20) {
    hills.lineTo(x, 185 - 34 * math.sin(x / 95) - 14 * math.sin(x / 37));
  }
  canvas.drawPath(
    hills
      ..lineTo(900, 300)
      ..lineTo(0, 300)
      ..close(),
    _fill(0xFF35274F),
  );
  canvas.drawRect(const Rect.fromLTWH(0, 222, 900, 78), _fill(0xFF1D2A4A));
  for (final (x, h) in const [(300.0, 96.0), (420.0, 70.0), (520.0, 84.0)]) {
    canvas.drawPath(
      Path()
        ..moveTo(x, 218 - h)
        ..lineTo(x + 48, 214)
        ..lineTo(x, 214)
        ..close(),
      _fill(0xFFF7EBD8),
    );
    canvas.drawRect(Rect.fromLTWH(x - 24, 218, 80, 10), _fill(0xFFB4483C));
  }
}

/// A lantern in a cave.
void _lantern(Canvas canvas, Size size) {
  _sky(canvas, size, [0xFF132235, 0xFF0B4F55]);
  canvas.drawCircle(
    const Offset(96, 100),
    78,
    Paint()
      ..shader = ui.Gradient.radial(const Offset(96, 100), 78, const [
        Color(0xFFFFC857),
        Color(0x00FFC857),
      ]),
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(70, 66, 52, 72),
      const Radius.circular(10),
    ),
    _fill(0xFF26190F),
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(80, 78, 32, 48),
      const Radius.circular(6),
    ),
    _fill(0xFFFFE9A8),
  );
}

/// A record sleeve: waves under a paper moon.
void _cover(Canvas canvas, Size size) {
  _sky(canvas, size, [0xFFE9D8C4, 0xFFE9B7A0]);
  canvas.drawCircle(const Offset(118, 70), 38, _fill(0xFFC44F3D));
  for (final (y, c) in const [
    (110.0, 0xFF3E6C7D),
    (134.0, 0xFF2C5163),
    (158.0, 0xFF1B3646),
  ]) {
    final wave = Path()..moveTo(0, y);
    for (var x = 0.0; x <= 192; x += 6) {
      wave.lineTo(x, y + 8 * math.sin((x + y) / 14));
    }
    canvas.drawPath(
      wave
        ..lineTo(192, 192)
        ..lineTo(0, 192)
        ..close(),
      _fill(c),
    );
  }
}
