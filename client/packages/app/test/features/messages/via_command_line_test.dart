// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The line that says who used which command, above a bot's answer.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/app_commands/providers/app_command_runs.dart';
import 'package:slimm_app/src/features/members/providers/blocks_controller.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart'
    show MessageExtras;
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/features/messages/widgets/via_command_line.dart';

import '../../support/fake_blocks.dart';
import 'message_row_harness.dart';

Widget _row(api.ViaCommand? via, {bool editing = false}) => harness(
  MessageRow(
    message: message(authorDisplayName: 'Ledger', content: 'rolled 12'),
    grouped: false,
    showNewDivider: false,
    knownUsernames: const {},
    actions: noActions,
    editing: editing,
    callbacks: MessageRowCallbacks(
      onRetry: () {},
      onDiscard: () {},
      onPickReaction: (_) {},
      onReactionTap: (_) {},
      onVote: (_) {},
      onSubmitEdit: (_) {},
      onCancelEdit: () {},
    ),
    extras: MessageExtras(viaCommand: via),
  ),
);

Finder _line(String words) => find.text(words, findRichText: true);

void main() {
  testWidgets('it names the person and the command, above the answer', (
    tester,
  ) async {
    await tester.pumpWidget(
      _row(
        const api.ViaCommand(name: 'roll', userId: 'u-ana', displayName: 'Ana'),
      ),
    );
    final line = _line('Ana used /roll');
    expect(line, findsOneWidget);
    expect(
      tester.getBottomLeft(line).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.text('rolled 12')).dy),
    );
    expect(
      tester.getTopLeft(line).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text('Ledger')).dy - 2),
      reason: 'the bot is the author, the line stands under its name',
    );
  });

  testWidgets('a command from a menu has no slash', (tester) async {
    await tester.pumpWidget(
      _row(
        const api.ViaCommand(
          name: 'Quote it',
          kind: api.AppCommandKind.message,
          userId: 'u-ana',
          displayName: 'Ana',
        ),
      ),
    );
    expect(_line('Ana used Quote it'), findsOneWidget);
  });

  testWidgets('somebody the reader blocked is not named', (tester) async {
    await tester.pumpWidget(
      harness(
        const Column(
          children: [
            ViaCommandLine(
              command: api.ViaCommand(
                name: 'roll',
                userId: 'u-ana',
                displayName: 'Ana',
              ),
            ),
            ViaCommandLine(
              command: api.ViaCommand(
                name: 'roll',
                userId: 'u-bo',
                displayName: 'Bo',
              ),
            ),
          ],
        ),
        overrides: [
          blocksProvider.overrideWith(
            (ref) =>
                FixedBlocksController(ref, const BlocksState(ids: {'u-ana'})),
          ),
        ],
      ),
    );
    expect(_line('Someone you blocked used /roll'), findsOneWidget);
    expect(_line('Bo used /roll'), findsOneWidget);
    expect(find.textContaining('Ana', findRichText: true), findsNothing);
  });

  testWidgets('a message no command caused has no line', (tester) async {
    await tester.pumpWidget(_row(null));
    expect(find.textContaining(' used ', findRichText: true), findsNothing);
  });

  testWidgets('a private answer names the command this client ran', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        const Column(
          key: Key('lines'),
          children: [
            OwnCommandLine(interactionId: 'mine'),
            OwnCommandLine(interactionId: 'elsewhere'),
          ],
        ),
      ),
    );
    expect(find.textContaining(' used ', findRichText: true), findsNothing);
    ProviderScope.containerOf(tester.element(find.byKey(const Key('lines'))))
        .read(usedCommandNamesProvider.notifier)
        .rememberTyped('mine', '/roll 2d6');
    await tester.pump();
    expect(_line('You used /roll'), findsOneWidget);
  });
}
