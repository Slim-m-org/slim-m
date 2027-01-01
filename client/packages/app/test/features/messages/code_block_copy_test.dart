// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A fenced block carries its own copy button, shown without a hover.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_app/src/features/modules/providers/code_block_runner.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('a tap copies exactly the code', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [codeBlockRunnerProvider.overrideWith((ref) async => [])],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: MessageBody(
              content: 'Your code:\n```\n123456\n```\nEnter it.',
              knownUsernames: {},
              messageId: 'm1',
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Copy code'));
    await tester.pump();

    expect(copied, '123456');
    // Lets the notice leave, so its timer does not outlive the test.
    await tester.pump(const Duration(seconds: 10));
  });
}
