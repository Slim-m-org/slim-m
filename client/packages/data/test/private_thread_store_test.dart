// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A stored private thread names the channel it is under, and has that one's default level.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_data/src/rail_channel.dart';

api.Channel _under(api.NotificationPreference level) => api.Channel(
      id: 'c1',
      name: 'help',
      kind: 'text',
      createdAt: 1,
      defaultNotification: level,
    );

api.Channel _thread({String? under = 'c1'}) => api.Channel(
      id: 't1',
      name: 'ticket',
      kind: 'text',
      createdAt: 2,
      privateUnder: under,
    );

void main() {
  late SlimmDatabase db;
  late MessageStore store;

  setUp(() {
    db = SlimmDatabase(NativeDatabase.memory());
    store = MessageStore(db);
  });
  tearDown(() => db.close());

  Future<Channel> thread() async => (await store.channelRow('t1'))!;

  test('it is listed among the channels, with the one it is under', () async {
    await store.replaceChannels(
        [_under(api.NotificationPreference.everything), _thread()]);
    expect((await thread()).privateUnder, 'c1');
    final listed = await store.watchRailChannels().first;
    expect(listed.map((one) => one.id), containsAll(['c1', 't1']));
  });

  test('it takes the default of that channel, also when it changes', () async {
    await store.upsertChannels(
        [_thread(), _under(api.NotificationPreference.nothing)]);
    expect((await thread()).defaultNotification, 'nothing');
    await store.upsertChannels([_under(api.NotificationPreference.mentions)]);
    expect((await thread()).defaultNotification, 'mentions');
    await store.upsertChannels([_thread()]);
    expect((await thread()).defaultNotification, 'mentions');
  });

  test('one whose channel is not held keeps what the server said', () async {
    await store.upsertChannels([_thread(under: 'gone')]);
    expect((await thread()).defaultNotification, 'everything');
  });

  test('the rail is told when a row learns where it is', () async {
    await store.upsertChannels([_thread(under: null)]);
    final before = railChannelKey(await thread());
    await store.upsertChannels([_thread()]);
    expect(railChannelKey(await thread()), isNot(before));
  });
}
