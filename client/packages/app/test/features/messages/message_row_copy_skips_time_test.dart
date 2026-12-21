// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Selecting and copying a follow-up message copies its words only: the time
/// that appears at the end of its line on hover, and the edited marker beside
/// it, are labels, not message text.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'package:slimm_app/src/features/settings/providers/display_density.dart';

import 'message_row_harness.dart';

String? _clipboard;

void _fakeClipboard() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            _clipboard = (call.arguments as Map)['text'] as String?;
            return null;
          case 'Clipboard.getData':
            return _clipboard == null ? null : {'text': _clipboard};
          case 'Clipboard.hasStrings':
            return {'value': _clipboard != null};
          default:
            return null;
        }
      });
}

final _area = GlobalKey<SelectionAreaState>();
const _row = Key('row');

Future<String?> _copyAll(WidgetTester tester) async {
  final state = _area.currentState!;
  state.selectableRegion.selectAll();
  await tester.pump();
  // ignore: deprecated_member_use
  state.selectableRegion.copySelection(SelectionChangedCause.keyboard);
  return (await Clipboard.getData(Clipboard.kTextPlain))?.text;
}

Future<void> _pumpHovered(WidgetTester tester, {int? editedAt}) async {
  await tester.pumpWidget(
    harness(
      SelectionArea(
        key: _area,
        child: MessageRow(
          key: _row,
          message: message(content: '!watch project', editedAt: editedAt),
          grouped: true,
          showNewDivider: false,
          knownUsernames: const {},
          actions: noActions,
          editing: false,
          callbacks: MessageRowCallbacks(
            onRetry: () {},
            onDiscard: () {},
            onPickReaction: (_) {},
            onReactionTap: (_) {},
            onVote: (_) {},
            onSubmitEdit: (_) {},
            onCancelEdit: () {},
          ),
        ),
      ),
      overrides: [
        continuationMarkerControllerProvider.overrideWith(
          (ref) =>
              ContinuationMarkerController(ref)
                ..state = ContinuationMarker.tree,
        ),
      ],
    ),
  );
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  addTearDown(mouse.removePointer);
  await mouse.addPointer(location: Offset.zero);
  await mouse.moveTo(tester.getCenter(find.byKey(_row)));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUp(() {
    _clipboard = null;
    _fakeClipboard();
  });

  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );

  testWidgets('copying a hovered follow-up leaves its time out', (
    tester,
  ) async {
    await _pumpHovered(tester);
    expect(find.textContaining(RegExp(r'\d:\d\d')), findsWidgets);
    expect(await _copyAll(tester), '!watch project');
  });

  testWidgets('copying an edited follow-up leaves the marker out', (
    tester,
  ) async {
    await _pumpHovered(tester, editedAt: 1700000060000);
    expect(await _copyAll(tester), '!watch project');
  });
}
