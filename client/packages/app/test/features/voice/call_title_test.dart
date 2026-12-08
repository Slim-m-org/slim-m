// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The lock screen names the call after the channel, and follows a rename.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call.dart';
import 'package:slimm_data/data.dart';

Channel _channel(String name) => Channel(
  id: 'c1',
  name: name,
  kind: 'voice',
  createdAt: 0,
  position: 0,
  cursor: 0,
  lastReadSeq: 0,
  mentionedSeq: 0,
  slowModeSeconds: 0,
  joinMuted: false,
  isPersonalSpace: false,
);

final _refProvider = Provider((ref) => ref);

void main() {
  late StreamController<Channel?> rows;
  late ProviderContainer container;

  setUp(() {
    rows = StreamController<Channel?>();
    container = ProviderContainer(
      overrides: [channelByIdProvider('c1').overrideWith((ref) => rows.stream)],
    );
    addTearDown(container.dispose);
    addTearDown(rows.close);
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('the call is named after the channel and follows a rename', () async {
    final titles = <String>[];
    watchCallTitle(container.read(_refProvider), 'c1', titles.add);

    rows.add(_channel('lounge'));
    await settle();
    rows.add(_channel('lounge 2'));
    await settle();

    expect(titles, [
      'Voice call',
      'lounge',
      'lounge 2',
    ], reason: 'plain until the row loads');
  });

  test('a channel with no name reads as a plain voice call', () async {
    final titles = <String>[];
    watchCallTitle(container.read(_refProvider), 'c1', titles.add);

    rows.add(_channel('  '));
    await settle();

    expect(titles, ['Voice call', 'Voice call']);
  });

  test('stopping the watch stops the titles', () async {
    final titles = <String>[];
    final stop = watchCallTitle(container.read(_refProvider), 'c1', titles.add);

    stop();
    rows.add(_channel('lounge'));
    await settle();

    expect(titles, ['Voice call']);
  });
}
