// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A notification names a channel with its category, so two "chat" channels differ.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/desktop/providers/desktop_notification_text.dart';
import 'package:slimm_app/src/features/channels/providers/channel_notification_name.dart';
import 'package:slimm_data/data.dart';

Channel _chat(String? categoryId) => Channel(
  id: 'c-${categoryId ?? 'top'}',
  name: 'chat',
  kind: 'text',
  createdAt: 0,
  position: 0,
  categoryId: categoryId,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
);

void main() {
  late MessageStore store;

  setUp(() async {
    store = MessageStore(SlimmDatabase(NativeDatabase.memory()));
    await store.replaceCategories(const [
      api.ChannelCategory(
        id: 'games',
        name: 'Gaming',
        position: 0,
        createdAt: 0,
      ),
    ]);
  });

  tearDown(() => store.db.close());

  test('a channel in a category reads chat · Gaming', () async {
    expect(
      await notificationChannelName(store, _chat('games')),
      'chat · Gaming',
    );
  });

  test('a top-level channel stays bare', () async {
    expect(await notificationChannelName(store, _chat(null)), 'chat');
  });

  test('a category this client does not hold leaves the bare name', () async {
    expect(await notificationChannelName(store, _chat('gone')), 'chat');
  });

  test('the desktop title carries the category', () {
    final text = desktopNotificationText(
      const api.Message(
        id: 'm1',
        channelId: 'c1',
        authorId: 'u1',
        authorDisplayName: 'Ada',
        seq: 1,
        content: 'hi',
        createdAt: 0,
        editedAt: null,
      ),
      showText: true,
      isDm: false,
      channelName: channelNameWithCategory('chat', 'Gaming'),
    );
    expect(text.title, 'Ada in #chat · Gaming');
  });
}
