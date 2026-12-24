// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one sentence for something else answering at a Space's address, and its way to look again.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail_foreign_notice.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/sync_failure.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_sync.dart';

class _CountingSync extends NoopSyncController {
  _CountingSync(super.ref);

  var starts = 0;

  @override
  Future<void> start() async => starts++;
}

void main() {
  testWidgets('it shows only for a foreign answer and looks again when asked', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [syncControllerProvider.overrideWith(_CountingSync.new)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: ForeignAnswerNotice()),
        ),
      ),
    );

    container.read(syncFailureProvider.notifier).state =
        SyncFailure.unreachable;
    await tester.pump();
    expect(find.text(foreignAnswerSentence), findsNothing);

    container.read(syncFailureProvider.notifier).state = SyncFailure.foreign;
    await tester.pump();
    expect(find.text(foreignAnswerSentence), findsOneWidget);

    final sync =
        container.read(syncControllerProvider.notifier) as _CountingSync;
    final before = sync.starts;
    await tester.tap(find.text('Look again'));
    expect(sync.starts, before + 1);
  });
}
