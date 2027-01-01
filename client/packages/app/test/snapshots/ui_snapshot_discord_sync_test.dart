// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeping up with Discord as people meet it: answering a ping from there, the
/// three states of such a reply, and the owner's settings. The overflow
/// checks run everywhere; PNGs need SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/discord_sync/providers/discord_reply.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/messages/providers/pending_reply.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/role_ladder.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../features/discord_sync/discord_sync_harness.dart';
import '../features/move_server/move_server_harness.dart';
import '../support/fake_sync.dart';
import '../ui_snapshot_support.dart';

const _viewports = {'phone-portrait': '390', 'laptop-1280': '1280'};
const _channel = 'c-empty';

api.Message _said(
  int seq,
  String author,
  String content, {
  String? replyTo,
  api.DiscordReply? sent,
}) => api.Message(
  id: 'd$seq',
  channelId: _channel,
  authorId: author == 'Nick' ? 'user-nick' : 'user-$author',
  authorDisplayName: author,
  seq: seq,
  content: content,
  createdAt: 1700000000000 + seq * 240000,
  editedAt: null,
  replyToId: replyTo,
  onDiscord: author != 'Nick',
  sentToDiscord: sent,
);

final _ping = _said(
  3,
  'Juniper',
  '@nick can you open the hall at six tomorrow? The key is with you.',
);

/// A channel in step with Discord, in which somebody there pinged the reader.
Future<ProviderContainer> _talk(
  WidgetTester tester,
  List<api.Message> more,
) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byKey(snapshotBoundary)),
    listen: false,
  );
  final store = await container.read(storeProvider.future);
  await store.upsertChannels([
    const api.Channel(
      id: _channel,
      name: 'meetups',
      kind: 'text',
      createdAt: 0,
      discordSync: api.DiscordLinkMode.replies,
    ),
  ]);
  await store.applyMessages([
    _said(1, 'Osk', 'The ridge path is open again.'),
    _said(2, 'Juniper', 'Good, then we go on Saturday.'),
    _ping,
    ...more,
  ]);
  await settle(tester);
  return container;
}

Future<void> _answer(WidgetTester tester) async {
  final container = await _talk(tester, const []);
  container.read(pendingReplyProvider.notifier).state = Message(
    id: _ping.id,
    channelId: _channel,
    authorId: _ping.authorId,
    authorDisplayName: _ping.authorDisplayName,
    seq: _ping.seq,
    content: _ping.content,
    createdAt: _ping.createdAt,
    onDiscord: true,
    pending: false,
    failed: false,
  );
  await settle(tester);
}

api.UserProfile _person(String name, {int? colour}) => api.UserProfile(
  id: name == 'Nick' ? 'user-nick' : 'user-$name',
  username: name == 'Nick' ? 'nick' : '${name.toLowerCase()}@discord',
  displayName: name,
  createdAt: 0,
  isImported: name != 'Nick',
  copiedRoles: [
    if (colour != null)
      api.CopiedRole(id: 'r$colour', name: 'Trail crew', color: colour),
  ],
);

final _people = [
  _person('Nick'),
  _person('Juniper', colour: 7),
  _person('Osk'),
];

/// The people of the talk as they are known, and a connection that stands.
List<Override> _talkers(DiscordReplyOffer offer) => [
  discordReplyOfferProvider(_channel).overrideWithValue(offer),
  syncControllerProvider.overrideWith(StubSyncController.new),
  for (final who in _people)
    userProfileProvider(who.id).overrideWith((ref) async => who),
  batchProfilesControllerProvider.overrideWith(
    (ref) => _KnownPeople(ref)..know(),
  ),
];

class _KnownPeople extends BatchProfilesController {
  _KnownPeople(super.ref);

  void know() => state = {for (final who in _people) who.id: who};
}

final _sent = [
  _said(
    4,
    'Nick',
    'Yes, I am there at half past five.',
    replyTo: 'd3',
    sent: api.DiscordReply.sent,
  ),
  _said(5, 'Osk', 'Can somebody bring the big table?'),
  _said(
    6,
    'Nick',
    'I have one that folds.',
    replyTo: 'd5',
    sent: api.DiscordReply.refused,
  ),
  _said(7, 'Juniper', 'And who has the maps?'),
  _said(
    8,
    'Nick',
    'Mira brings them.',
    replyTo: 'd7',
    sent: api.DiscordReply.waiting,
  ),
];

/// The fixture's server, which also keeps up with Discord.
List<Override> _space(MoveWorld world) => [
  syncControllerProvider.overrideWith(StubSyncController.new),
  roleLadderProvider.overrideWithValue(
    const RoleLadder(permissions: 0, isOwner: true),
  ),
  initialSyncCompleteProvider.overrideWith((ref) => true),
  channelNames,
  apiProvider.overrideWith((ref) {
    final client = testApi(
      (request) async => request.url.path.startsWith('/discord-')
          ? world.answer(request)
          : await fixtureResponse(request),
    );
    ref.onDispose(client.close);
    return client;
  }),
];

final Map<String, ({Map<String, dynamic>? link, bool hosted, String? tap})>
_settings = {
  'begin': (link: null, hosted: false, tap: null),
  'start': (link: null, hosted: false, tap: 'Start'),
  'start-hosted': (link: null, hosted: true, tap: 'Start'),
  'code': (
    link: linkJson('waiting', {
      'code': 'KTPQ-7H2M',
      'code_seconds_left': 600,
      'invite_url': 'https://discord.com/x',
    }),
    hosted: false,
    tap: null,
  ),
  'link': (
    link: linkJson('waiting', {
      'ask': {
        'url': 'https://start.example/sync/kq3v-8wtn-c2rm',
        'until': DateTime.now().millisecondsSinceEpoch + 6 * 86400000,
      },
    }),
    hosted: true,
    tap: null,
  ),
  'running': (
    link: linkJson('running', {
      'last_message_at': DateTime.now().millisecondsSinceEpoch - 240000,
    }),
    hosted: false,
    tap: null,
  ),
  'channels': (link: linkJson('running'), hosted: false, tap: 'Channels'),
  'behind': (
    link: linkJson('running', {'live': false, 'catching_up': 12}),
    hosted: false,
    tap: null,
  ),
  'away': (
    link: linkJson('running', {'reachable': false}),
    hosted: false,
    tap: null,
  ),
  'paused': (link: linkJson('paused'), hosted: false, tap: null),
  'held': (
    link: linkJson('running', {
      'held_from_discord': 38,
      'undone_from_discord': 38,
    }),
    hosted: false,
    tap: null,
  ),
  'stopping': (
    link: linkJson('running', {'undone_from_discord': 38}),
    hosted: false,
    tap: 'Stop sync...',
  ),
};

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: viewport, value: width) in _viewports.entries) {
    for (final (scene, offer, arrange) in [
      ('reply', DiscordReplyOffer.toSend, _answer),
      ('no-account', DiscordReplyOffer.toLink, _answer),
      (
        'sent',
        DiscordReplyOffer.toSend,
        (WidgetTester tester) => _talk(tester, _sent),
      ),
    ]) {
      testWidgets('$scene, $width', (tester) async {
        await renderSurface(
          tester,
          '/channels/$_channel',
          viewport,
          darkAndLight,
          'discord-sync-$scene-$width-$darkAndLight',
          overrides: _talkers(offer),
          afterSettle: arrange,
        );
      });
    }

    for (final MapEntry(key: scene, value: state) in _settings.entries) {
      testWidgets('settings $scene, $width', (tester) async {
        final world = MoveWorld();
        withLink(state.link, hosted: state.hosted)(world);
        await renderSurface(
          tester,
          Routes.spaceSettingsPane(SpacePane.importExport),
          viewport,
          darkAndLight,
          'discord-sync-settings-$scene-$width-$darkAndLight',
          overrides: _space(world),
          afterSettle: (tester) async {
            await settle(tester);
            if (state.tap case final label?) {
              await tester.tap(find.text(label).last);
              await settle(tester);
            }
          },
        );
      });
    }
  }
}
