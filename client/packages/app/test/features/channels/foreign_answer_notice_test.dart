// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one sentence for something else answering at a Space's address, and its way to look again.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_recheck.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail_foreign_notice.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/sync_failure.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/fake_sync.dart';

class _CountingChange extends ServerIdentityChange {
  var accepted = 0;

  @override
  Future<IdentityMismatch?> build() async => null;

  @override
  void useAnyway() => accepted++;
}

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
      overrides: [
        syncControllerProvider.overrideWith(_CountingSync.new),
        serverIdentityChangeProvider.overrideWith(_CountingChange.new),
        serverUrlProvider.overrideWithValue(Uri.parse('https://chat.example')),
      ],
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

    final change =
        container.read(serverIdentityChangeProvider.notifier)
            as _CountingChange;
    for (final (choice, accepted) in [
      ('Go back', 0),
      ('Trust the new server', 1),
    ]) {
      await tester.tap(find.text('Continue anyway'));
      await pumpFrames(tester, frames: 30);
      expect(change.accepted, 0);
      await tester.tap(find.text(choice));
      await pumpFrames(tester, frames: 30);
      expect(change.accepted, accepted);
    }
  });
}
