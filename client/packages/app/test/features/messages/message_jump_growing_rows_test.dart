// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// After a search jump the list settles: rows that grow once laid out (pictures, polls,
/// reactions) do not leave it scrolling by itself, and the target stays on screen.
library;

import 'dart:io' show sleep;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/channels/providers/channel_history.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/message_transcript.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_sync.dart';
import 'message_row_harness.dart' as h;

const _base = 1700000000000;
const _count = 240;
const _target = 'm60';
const _nearTop = 'm8';

/// The row text; rows past [grown] gain lines once, as a picture does when it loads.
String _body(int n, int extraLines) => 'body m$n${'\nmore text' * extraLines}';

List<Message> _messages(Set<int> grown, {int oldest = 1}) => [
  for (var n = oldest; n <= _count; n++)
    Message(
      id: 'm$n',
      channelId: 'c1',
      authorId: n.isEven ? 'ann' : 'bo',
      authorDisplayName: n.isEven ? 'Ann' : 'Bo',
      seq: n,
      content: _body(n, grown.contains(n) ? 6 : 0),
      createdAt: _base + n * 1000,
      pending: false,
      failed: false,
    ),
];

class _Rig {
  _Rig(this.controller, this.messages);

  final ScrollController controller;
  final ValueNotifier<List<Message>> messages;
}

Future<_Rig> _mount(
  WidgetTester tester, {
  String target = _target,
  void Function(ValueNotifier<List<Message>> messages)? onLoadOlder,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final controller = ScrollController();
  addTearDown(controller.dispose);
  final messages = ValueNotifier<List<Message>>(_messages({}));
  addTearDown(messages.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
        messageExtrasProvider.overrideWith(
          (ref) => MessageExtrasController(ref),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: ValueListenableBuilder<List<Message>>(
            valueListenable: messages,
            builder: (context, list, _) => MessageTranscript(
              channelId: 'c1',
              messages: list,
              syncStatus: SyncStatus.live,
              historyKnown: true,
              channelName: 'general',
              channelIsThread: false,
              jumpTargetId: target,
              jumpToken: 1,
              scrollController: controller,
              lastReadSeq: 999999,
              selfId: 'nick',
              knownUsernames: const {},
              customEmoji: const {},
              history: ChannelHistory(atStart: onLoadOlder == null),
              onLoadOlder: () => onLoadOlder?.call(messages),
              onRetryOlder: () {},
              actionsFor: (_, _) => h.noActions,
              onRetry: (_) {},
              onDiscard: (_) {},
              onPickReaction: (_, _) {},
              onReactionTap: (_, _) {},
              onVote: (_, _) {},
              onSubmitEdit: (_, _) {},
              onCancelEdit: () {},
              onJumpToReply: (_) {},
            ),
          ),
        ),
      ),
    ),
  );
  return _Rig(controller, messages);
}

/// How many times the offset changed direction across [offsets].
int _reversals(List<double> offsets) {
  var last = 0.0;
  var turns = 0;
  for (var i = 1; i < offsets.length; i++) {
    final step = offsets[i] - offsets[i - 1];
    if (step.abs() < 1) continue;
    if (last != 0 && step.sign != last.sign) turns++;
    last = step;
  }
  return turns;
}

Future<void> _expectSettles(
  WidgetTester tester,
  _Rig rig,
  String target, {
  void Function(int frame)? each,
}) async {
  final offsets = <double>[];
  var landed = 0.0;
  for (var frame = 0; frame < 400; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (frame == 15) landed = tester.getCenter(find.text('body $target')).dy;
    each?.call(frame);
    if (rig.controller.hasClients) offsets.add(rig.controller.offset);
  }
  final tail = offsets.sublist(offsets.length - 60);
  expect(
    tail.reduce((a, b) => a > b ? a : b) - tail.reduce((a, b) => a < b ? a : b),
    lessThan(2),
    reason: 'the offset is still moving in the last second',
  );
  expect(_reversals(offsets), lessThanOrEqualTo(2));
  final found = find.text('body $target');
  expect(found, findsOneWidget, reason: 'the target stays built');
  expect(
    tester.getCenter(found).dy,
    closeTo(landed, 60),
    reason: 'the target is still where the jump put it',
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 4));
}

void _growingRows({required bool slow}) {
  testWidgets(
    slow
        ? 'a slow machine does not end the hold before the rows grow'
        : 'rows that grow after the jump do not keep the list moving',
    (tester) async {
      final rig = await _mount(tester);
      await _expectSettles(
        tester,
        rig,
        _target,
        each: (frame) {
          // Real time passes while the test clock does not, as on a loaded runner.
          if (slow && frame == 18) sleep(const Duration(seconds: 3));
          if (frame == 20) {
            rig.messages.value = _messages({
              for (var n = 52; n <= 70; n += 2) n,
            });
          }
          if (frame == 40) {
            rig.messages.value = _messages({
              for (var n = 50; n <= 80; n++)
                if (n != 60) n,
            });
          }
        },
      );
    },
  );
}

void main() {
  for (final slow in [false, true]) {
    _growingRows(slow: slow);
  }

  testWidgets('a target near the oldest end settles while older rows load', (
    tester,
  ) async {
    var oldest = 1;
    final rig = await _mount(
      tester,
      target: _nearTop,
      onLoadOlder: (messages) {
        if (oldest <= -200) return;
        oldest -= 40;
        messages.value = _messages({}, oldest: oldest);
      },
    );
    await _expectSettles(
      tester,
      rig,
      _nearTop,
      each: (frame) {
        if (frame >= 30 && frame % 6 == 0 && frame < 90) {
          final upTo = 9 + (frame - 30) ~/ 6;
          rig.messages.value = _messages({
            for (var n = 9; n <= upTo; n++) n,
          }, oldest: oldest);
        }
      },
    );
  });
}
