// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A channel whose row has not been read yet is not drawn as a direct message.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_data/data.dart';

import '../../channel_history_harness.dart';

class _RowNeverRead extends MessageStore {
  _RowNeverRead(super.db);

  @override
  Stream<Channel?> watchChannelRow(String channelId) =>
      StreamController<Channel?>().stream;
}

void main() {
  testWidgets('nothing about a direct message before the channel is known', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    await mountChannel(
      tester,
      serverSeqs: const [],
      seededSeqs: const [],
      syncStatus: SyncStatus.live,
      storeFactory: _RowNeverRead.new,
    );

    expect(find.textContaining('just between'), findsNothing);
    expect(find.text('This is the start of your conversation.'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });
}
