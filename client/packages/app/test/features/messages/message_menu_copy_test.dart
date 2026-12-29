// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Copy text in a message's menu says that it copied, as the other copies do.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_context_menu.dart';
import 'package:slimm_app/src/features/messages/widgets/message_menu_body.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/toast_host.dart';

void main() {
  testWidgets('Copy text says so', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    void nothing() {}
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: MessageMenuBody(
              actions: MessageActions(
                canReply: false,
                onReply: nothing,
                canEdit: false,
                onEdit: nothing,
                canDelete: false,
                onDelete: nothing,
                canManagePins: false,
                pinned: false,
                onTogglePin: nothing,
                canReport: false,
                onReport: nothing,
                canBlockAuthor: false,
                onBlockAuthor: nothing,
                canOpenThread: false,
                onOpenThread: nothing,
                canCopyLink: false,
                onCopyLink: nothing,
                canForward: false,
                onForward: nothing,
                canSave: false,
                onSave: nothing,
              ),
              content: 'hello',
              reacted: const {},
              onAddReaction: nothing,
              onPickReaction: (_) {},
              close: nothing,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Copy text'));
    await tester.pump();
    expect(toastMessages(tester), ['Text copied.']);
    await expireToasts(tester);
  });
}
