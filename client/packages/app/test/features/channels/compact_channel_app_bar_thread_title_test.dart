// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A thread opened from a notification stands under the phone app bar, and its
/// row has no name: the bar showed a bare "#".
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show ThreadParent;
import 'package:slimm_app/src/features/channels/providers/channel_by_id_provider.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/channels/widgets/compact_channel_app_bar.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('a thread is named, with the channel it hangs from', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          channelByIdProvider('t1').overrideWith(
            (ref) => Stream.value(
              const Channel(
                id: 't1',
                name: '',
                kind: 'text',
                createdAt: 0,
                cursor: 0,
                lastReadSeq: 0,
                mentionedSeq: 0,
                position: 0,
                slowModeSeconds: 0,
                joinMuted: false,
                manuallyUnread: false,
                restricted: false,
                isPersonalSpace: false,
                createsRooms: false,
                parentMessageId: 'm1',
              ),
            ),
          ),
          threadParentProvider('t1').overrideWith(
            (ref) async => const ThreadParent(
              parentChannelId: 'c1',
              parentChannelName: 'feature-requests',
              parentMessageId: 'm1',
            ),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: Scaffold(
            appBar: CompactChannelAppBar(channelId: 't1', onBack: () {}),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Thread'), findsOneWidget);
    expect(find.text('in #feature-requests'), findsOneWidget);
  });
}
