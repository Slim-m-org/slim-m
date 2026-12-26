// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Made-up conversations of every kind the direct messages page has to draw:
/// people, groups and bots, with text, pictures, calls and polls last.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_drafts.dart';
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../ui_snapshot_support.dart';
import 'fake_sync.dart';

/// The moment the page is looked at: a Saturday morning.
final conversationsNow = DateTime(2026, 12, 26, 10, 30);

int _ago({int days = 0, int hours = 0, int minutes = 0}) => conversationsNow
    .subtract(Duration(days: days, hours: hours, minutes: minutes))
    .millisecondsSinceEpoch;

const conversationsSelf = 'user-nick';

const _people = {
  'u-ada': ('Ada Marsh', 'online'),
  'u-bram': ('Bram Oduya', 'away'),
  'u-celia': ('Celia Voss', 'dnd'),
  'u-dmitri': ('Dmitri Hale', 'offline'),
  'u-esme': ('Esme Tran', 'online'),
  'u-farid': ('Farid Lund', 'offline'),
  'u-greta': ('Greta Oakes', 'online'),
  'u-hugo': ('Hugo Pell', 'offline'),
  'u-ines': ('Ines Bright', 'offline'),
  'u-long': (
    'Maximiliana Featherstonehaugh-Cholmondeley of the Northern Allotments',
    'online',
  ),
  'u-blocked': ('Rook Tarn', 'offline'),
  'u-bot': ('Weather bot', 'online'),
};

Map<String, Object?> _profile(String id, String name) => {
  'id': id,
  'username': id.substring(2),
  'display_name': name,
  'created_at': 0,
  'roles': <String>[],
  'is_bot': id == 'u-bot',
};

/// Answers like the shell's own fixture, with these people in the Space.
Future<http.Response> conversationsResponse(http.Request request) async {
  final path = request.url.path;
  final profiles = [
    for (final MapEntry(:key, :value) in _people.entries)
      _profile(key, value.$1),
  ];
  return switch (path) {
    '/users' || '/members' => jsonHttpResponse([
      ...profiles,
      {..._profile('u-self', 'Nick'), 'id': conversationsSelf},
    ]),
    '/presence' => jsonHttpResponse([
      for (final MapEntry(:key, :value) in _people.entries)
        {'user_id': key, 'status': value.$2},
    ]),
    '/blocks' => jsonHttpResponse(['u-blocked']),
    '/channels/dm-circle/voice/roster' => jsonHttpResponse({
      'participants': [
        {
          'user_id': 'u-ines',
          'identity': 'u-ines',
          'display_name': 'Ines Bright',
          'joined_at': 0,
          'muted': false,
          'video': false,
          'screen': false,
        },
      ],
    }),
    '/notification-preferences/channels' => jsonHttpResponse([
      {'channel_id': 'dm-farid', 'preference': 'nothing'},
      {'channel_id': 'dm-crew', 'preference': 'nothing'},
    ]),
    _ => fixtureResponse(request),
  };
}

final conversationsApi = apiProvider.overrideWith((ref) {
  final client = api.SlimmApi(
    baseUrl: Uri.parse('http://localhost:8080'),
    session: ref.watch(sessionProvider),
    httpClient: MockClient(conversationsResponse),
  );
  ref.onDispose(client.close);
  return client;
});

/// What a page test puts in place of the server and the clock.
List<Override> conversationsOverrides() => [
  conversationsApi,
  dmListTodayProvider.overrideWithValue(conversationsNow),
  syncControllerProvider.overrideWith(StubSyncController.new),
];

api.Channel conversation(
  String id,
  String name, {
  String? peer,
  List<String> group = const [],
  int createdAt = 0,
}) => api.Channel(
  id: id,
  name: name,
  kind: 'dm',
  createdAt: createdAt,
  dmParticipantId: peer,
  dmMemberIds: group.isEmpty ? const [] : [conversationsSelf, ...group],
);

api.Message said(
  String channelId,
  String authorId,
  int at,
  String text, {
  int seq = 1,
  List<api.Attachment> attachments = const [],
  api.Poll? poll,
  api.CallRecord? call,
  api.ForwardedMessage? forwarded,
}) => api.Message(
  id: '$channelId-$seq',
  channelId: channelId,
  authorId: authorId,
  authorDisplayName: _people[authorId]?.$1 ?? 'Nick',
  seq: seq,
  content: text,
  createdAt: at,
  editedAt: null,
  attachments: attachments,
  poll: poll,
  call: call,
  forwarded: forwarded,
);

api.Attachment attached(String name, String type, {api.VoiceInfo? voice}) =>
    api.Attachment(
      id: 'file-$name',
      filename: name,
      contentType: type,
      size: 1000,
      voice: voice,
    );

final _conversations = [
  conversation('dm-ada', 'Ada Marsh', peer: 'u-ada'),
  conversation(
    'dm-walk',
    'Sunday walk',
    group: ['u-bram', 'u-celia', 'u-greta'],
  ),
  conversation('dm-bot', 'Weather bot', peer: 'u-bot'),
  conversation('dm-celia', 'Celia Voss', peer: 'u-celia'),
  conversation('dm-circle', 'Reading circle', group: ['u-ines', 'u-celia']),
  conversation('dm-bram', 'Bram Oduya', peer: 'u-bram'),
  conversation('dm-long', _people['u-long']!.$1, peer: 'u-long'),
  conversation(
    'dm-crew',
    'Allotment crew',
    group: ['u-esme', 'u-farid', 'u-hugo'],
  ),
  conversation('dm-dmitri', 'Dmitri Hale', peer: 'u-dmitri'),
  conversation('dm-esme', 'Esme Tran', peer: 'u-esme'),
  conversation('dm-farid', 'Farid Lund', peer: 'u-farid'),
  conversation('dm-greta', 'Greta Oakes', peer: 'u-greta'),
  conversation('dm-gone', 'Jory Finch', peer: 'u-left'),
  conversation('dm-hugo', 'Hugo Pell', peer: 'u-hugo'),
  conversation('dm-blocked', 'Rook Tarn', peer: 'u-blocked'),
  conversation('dm-ines', 'Ines Bright', peer: 'u-ines', createdAt: 1),
];

final _messages = [
  for (var i = 1; i <= 3; i++)
    said(
      'dm-ada',
      'u-ada',
      _ago(minutes: 8 - i),
      'Shall we meet at the station at two? I can bring the tent',
      seq: i,
    ),
  for (var i = 1; i <= 120; i++)
    said(
      'dm-walk',
      'u-greta',
      _ago(minutes: 200 - i),
      '',
      seq: i,
      attachments: [attached('hill.jpg', 'image/jpeg')],
    ),
  said(
    'dm-bot',
    'u-bot',
    _ago(hours: 2),
    'Rain until noon, then **clear** skies',
  ),
  said('dm-celia', conversationsSelf, _ago(hours: 3), 'On my way'),
  said('dm-circle', 'u-ines', _ago(hours: 5), 'Chapter nine tonight?'),
  said(
    'dm-bram',
    'u-bram',
    _ago(days: 1),
    '',
    attachments: [
      attached(
        'note.ogg',
        'audio/ogg',
        voice: const api.VoiceInfo(
          duration: Duration(seconds: 9),
          waveform: [],
        ),
      ),
    ],
  ),
  said(
    'dm-long',
    'u-long',
    _ago(days: 1, hours: 2),
    'I have written down everything we said about the greenhouse, the water '
        'butt and the shed door, so nobody has to remember it',
  ),
  said(
    'dm-crew',
    'u-esme',
    _ago(days: 2),
    '',
    poll: const api.Poll(
      question: 'Which day for the seed swap?',
      options: [],
      totalVotes: 0,
      votedOption: null,
      closeAt: null,
      closed: false,
    ),
  ),
  said(
    'dm-dmitri',
    'u-dmitri',
    _ago(days: 3),
    '',
    call: const api.CallRecord(
      outcome: api.CallOutcome.timedOut,
      callerId: 'u-dmitri',
    ),
  ),
  said('dm-esme', 'u-esme', _ago(days: 4), 'The ending is ||a dream|| again'),
  said('dm-farid', 'u-farid', _ago(days: 9), 'See you in the new year'),
  said(
    'dm-greta',
    conversationsSelf,
    _ago(days: 20),
    '',
    attachments: [attached('seed-order-spring-final.pdf', 'application/pdf')],
  ),
  said('dm-gone', 'u-left', _ago(days: 40), 'Good luck with everything'),
  said('dm-hugo', 'u-hugo', _ago(days: 400), 'Happy new year!'),
  said('dm-blocked', 'u-blocked', _ago(days: 410), 'Words nobody should see'),
];

/// Replaces the shell fixture's own conversations with these, read up to where
/// each would be, one drafted and one in a call.
Future<void> seedConversations(ProviderContainer container) async {
  final store = await container.read(storeProvider.future);
  await clearConversations(container);
  await store.upsertChannels(_conversations);
  await store.applyMessages(_messages);
  for (final channel in _conversations) {
    final newest = _messages.where((m) => m.channelId == channel.id).lastOrNull;
    if (newest == null) continue;
    final left = switch (channel.id) {
      'dm-ada' => 3,
      'dm-walk' => 120,
      'dm-bram' || 'dm-farid' => 1,
      _ => 0,
    };
    await store.setReadMarker(channel.id, newest.seq - left);
  }
  container.read(channelDraftsProvider).save('dm-long', 'Thank you, that is');
}

Future<void> clearConversations(ProviderContainer container) async {
  final store = await container.read(storeProvider.future);
  for (final held in await store.allChannels()) {
    if (held.kind == 'dm') await store.removeChannel(held.id);
  }
}

Future<void> conversationFrames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}
