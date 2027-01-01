// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a channel says of itself where its topic stands, once new messages
/// from Discord arrive in it.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_data/data.dart';

const _words = 'New messages from Discord appear here automatically.';

Future<String?> _about({String? topic, api.DiscordLinkMode? sync}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  await store.upsertChannels([
    api.Channel(
      id: 'c1',
      name: 'general',
      kind: 'text',
      createdAt: 0,
      topic: topic,
      discordSync: sync,
    ),
  ]);
  return (await store.watchChannelRow('c1').first)?.about;
}

void main() {
  test('an ordinary channel has its topic alone', () async {
    expect(await _about(), isNull);
    expect(await _about(topic: 'Say hello'), 'Say hello');
  });

  test('a channel in step says so, after its topic', () async {
    for (final sync in [
      api.DiscordLinkMode.replies,
      api.DiscordLinkMode.fromDiscord,
    ]) {
      expect(await _about(sync: sync), _words);
      expect(await _about(topic: '', sync: sync), _words);
      expect(
        await _about(topic: 'Say hello', sync: sync),
        'Say hello\n\n$_words',
      );
    }
  });

  test('a channel that is switched off says nothing', () async {
    expect(await _about(sync: api.DiscordLinkMode.off), isNull);
  });
}
