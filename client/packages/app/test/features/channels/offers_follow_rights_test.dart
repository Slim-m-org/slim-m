// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a member may not do in a channel is not offered there: no reactions
/// without Add reactions, no file button without Attach files.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/emoji/widgets/quick_reactions.dart';
import 'package:slimm_app/src/features/messages/widgets/message_context_menu.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channel_history_harness.dart';
import '../composer/composer_harness.dart';

const _writes = Perm.viewChannel | Perm.sendMessages;

void main() {
  /// Whether a message's own menu offers reactions to someone holding [bits].
  Future<bool> reactionsOffered(WidgetTester tester, int bits) async {
    await mountChannel(
      tester,
      serverSeqs: const [1],
      seededSeqs: const [1],
      answerFirst: (request) async =>
          request.url.path == '/channels/c1/permissions'
          ? http.Response(
              jsonEncode({'permissions': bits}),
              200,
              headers: {'content-type': 'application/json'},
            )
          : null,
    );
    final region = find.byWidgetPredicate(
      (w) => w is MessageContextMenuRegion && w.content.isNotEmpty,
    );
    await tester.longPressAt(tester.getCenter(region.first));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Reply'), findsOneWidget, reason: 'the menu is open');
    final offered = find
        .byWidgetPredicate((w) => w is QuickReactionRow && w.reacted.isEmpty)
        .evaluate()
        .isNotEmpty;
    await tester.pumpWidget(const SizedBox.shrink());
    await flush(tester);
    return offered;
  }

  /// Whether the message box offers a file button to someone holding [bits].
  Future<bool> filesOffered(WidgetTester tester, int bits) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: Sends(),
        platform: TargetPlatform.linux,
        extraOverrides: [
          myChannelPermissionsProvider('c1').overrideWithValue(bits),
          channelPermissionsProvider('c1').overrideWith((ref) async => bits),
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    return find
        .byWidgetPredicate(
          (w) =>
              w is AppIconButton &&
              w.semanticLabel == 'Attach a file' &&
              w.onPressed != null,
        )
        .evaluate()
        .isNotEmpty;
  }

  testWidgets('control: with the right, reactions are offered', (tester) async {
    expect(await reactionsOffered(tester, _writes | Perm.addReactions), isTrue);
  });

  testWidgets('without Add reactions the menu offers none', (tester) async {
    expect(await reactionsOffered(tester, _writes), isFalse);
  });

  testWidgets('control: with the right, files are offered', (tester) async {
    expect(await filesOffered(tester, _writes | Perm.attachFiles), isTrue);
  });

  testWidgets('without Attach files the message box offers none', (
    tester,
  ) async {
    expect(await filesOffered(tester, _writes), isFalse);
  });
}
