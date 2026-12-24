// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A sent channel link in the edit field and on the clipboard.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/providers/linkable_channels.dart';
import 'package:slimm_app/src/features/messages/widgets/message_context_menu.dart';
import 'package:slimm_app/src/features/messages/widgets/message_edit_field.dart';
import 'package:slimm_app/src/features/messages/widgets/message_menu_body.dart';
import 'package:slimm_design_system/design_system.dart';

const _random = '00000000-0000-7000-8000-000000000002';
const _hidden = '00000000-0000-7000-8000-000000000009';
const _content = 'in <#$_random> not <#$_hidden>';

const _channels = <LinkableChannel>[
  (
    id: _random,
    name: 'random',
    kind: 'text',
    restricted: false,
    categoryId: null,
  ),
];

final _field = find.bySubtype<TextField>();

void main() {
  testWidgets('editing shows the name and saves the same link', (tester) async {
    final saved = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Material(
          child: MessageEditField(
            initialContent: _content,
            channels: _channels,
            onSubmit: saved.add,
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    final controller = tester.widget<TextField>(_field).controller!;
    expect(controller.text, 'in #random not <#$_hidden>');

    await tester.enterText(_field, 'now in #random not <#$_hidden>');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(saved, ['now in <#$_random> not <#$_hidden>']);
  });

  testWidgets('Copy text names the channel the reader can see', (tester) async {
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
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [linkableChannelsProvider.overrideWithValue(_channels)],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Material(
            child: SingleChildScrollView(
              child: MessageMenuBody(
                actions: MessageActions(
                  canReply: false,
                  onReply: () {},
                  canEdit: false,
                  onEdit: () {},
                  canDelete: false,
                  onDelete: () {},
                  canManagePins: false,
                  pinned: false,
                  onTogglePin: () {},
                  canReport: false,
                  onReport: () {},
                  canBlockAuthor: false,
                  onBlockAuthor: () {},
                  canOpenThread: false,
                  onOpenThread: () {},
                  canCopyLink: false,
                  onCopyLink: () {},
                  canForward: false,
                  onForward: () {},
                  canSave: false,
                  onSave: () {},
                ),
                content: _content,
                reacted: const {},
                onAddReaction: () {},
                onPickReaction: (_) {},
                close: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Copy text'));
    await tester.pump();
    expect(copied, 'in #random not <#$_hidden>');
  });
}
