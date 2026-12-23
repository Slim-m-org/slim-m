// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Panes opening, closing and giving way must never rebuild the running call:
/// a rebuilt call fades in from black and forgets the order of its shares.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/providers/rail_width_preference.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/members/widgets/member_pane.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_app/src/features/voice/providers/video_interest_relay.dart';
import 'package:slimm_app/src/features/voice/screens/voice_text_pane.dart';
import 'package:slimm_app/src/routing/pane_room.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import '../../support/call_details_fixture.dart';

VoiceParticipant _p(String id, {bool local = false, bool share = false}) =>
    VoiceParticipant(
      identity: id,
      name: id,
      isSpeaking: false,
      isMuted: false,
      isLocal: local,
      isScreenSharing: share,
    );

final _people = [
  _p('bob', local: true),
  _p('ann', share: true),
  _p('kiki', share: true),
];

final _share = find.byKey(const ValueKey('share:ann'));
final _chat = find.text('Message #hangout');

/// The lowest opacity anything above [element] paints it with.
double _opacity(Element element) {
  var lowest = 1.0;
  element.visitAncestorElements((ancestor) {
    final value = switch (ancestor.widget) {
      FadeTransition(:final opacity) => opacity.value,
      Opacity(:final opacity) => opacity,
      _ => 1.0,
    };
    lowest = value < lowest ? value : lowest;
    return true;
  });
  return lowest;
}

Future<CallDetailsShell> _shell(WidgetTester tester, double width) {
  autoWatchPrefs();
  return pumpCallDetailsShell(tester, width: width, participants: _people);
}

Future<void> _rest(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

/// Runs [change] and checks every frame after it: the same share element, shown.
Future<void> _keeps(
  WidgetTester tester,
  Element share,
  String what,
  void Function() change,
) async {
  change();
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    expect(_share, findsOneWidget, reason: what);
    expect(tester.element(_share), same(share), reason: '$what rebuilt it');
    expect(_opacity(share), 1.0, reason: '$what faded it');
  }
  await _rest(tester);
}

void main() {
  testWidgets('members and chat on and off leave the call as it was', (
    tester,
  ) async {
    final s = await _shell(tester, 1100);
    final chat = s.container.read(voiceChatPaneVisibleProvider.notifier);
    final members = s.container.read(memberPaneVisibleProvider.notifier);
    final share = tester.element(_share);

    await _keeps(tester, share, 'members off', () => members.state = false);
    await _keeps(tester, share, 'members on', () => members.state = true);
    await _keeps(tester, share, 'chat on', () => chat.state = true);
    await _keeps(tester, share, 'chat off', () => chat.state = false);
    await s.dispose(tester);
  });

  testWidgets('dragging the window or the rail leaves the call as it was', (
    tester,
  ) async {
    final s = await _shell(tester, 1240);
    final share = tester.element(_share);
    void width(double w) => tester.view.physicalSize = Size(w, 900);

    for (var w = 1230.0; w >= 1000; w -= 10) {
      await _keeps(tester, share, 'window $w', () => width(w));
    }
    width(1240);
    await _rest(tester);
    final rail = s.container.read(railWidthControllerProvider.notifier);
    s.container.read(railDraggingProvider.notifier).state = true;
    for (var w = 250.0; w <= 360; w += 10) {
      await _keeps(tester, share, 'rail $w', () => rail.preview(w));
    }
    await s.dispose(tester);
  });

  testWidgets('a wide rail gives way without the chat flashing over the call', (
    tester,
  ) async {
    final s = await _shell(tester, 1000);
    s.container.read(railWidthControllerProvider.notifier).preview(360);
    await _rest(tester);
    final chat = s.container.read(voiceChatPaneVisibleProvider.notifier);
    for (final width in [1000.0, 1040.0, 1240.0]) {
      tester.view.physicalSize = Size(width, 900);
      await _rest(tester);
      final share = tester.element(_share);
      await _keeps(tester, share, 'chat at $width', () => chat.state = true);
      await _keeps(tester, share, 'closing it', () => chat.state = false);
    }
    await s.dispose(tester);
  });

  testWidgets('what is typed, its caret and focus follow the chat over', (
    tester,
  ) async {
    final s = await _shell(tester, 1240);
    s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
    await _rest(tester);
    await tester.tap(_chat);
    await tester.pump();
    tester.testTextInput.enterText('half a sentence');
    await tester.pump();
    EditableTextState field() => FocusManager.instance.primaryFocus!.context!
        .findAncestorStateOfType<EditableTextState>()!;
    final typed = field();
    typed.widget.controller.selection = const TextSelection.collapsed(
      offset: 4,
    );

    for (final width in [900.0, 1240.0]) {
      tester.view.physicalSize = Size(width, 900);
      await _rest(tester);
      expect(field(), same(typed), reason: 'focus at $width');
      expect(typed.widget.controller.text, 'half a sentence');
      expect(typed.widget.controller.selection.baseOffset, 4);
    }
    await s.dispose(tester);
  });

  for (final (what, width, open) in [
    ('the chat', 900.0, (CallDetailsShell s) {}),
    (
      'the chat beside a docked thread',
      1240.0,
      (CallDetailsShell s) =>
          dockThread(s.container, 't-1', besideChannelId: detailsVoiceId),
    ),
  ]) {
    testWidgets('$what over the call keeps a way to end it', (tester) async {
      final semantics = tester.ensureSemantics();
      final s = await _shell(tester, width);
      open(s);
      s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
      await _rest(tester);
      expect(_share, findsNothing, reason: 'the chat covers the call');
      expect(find.bySemanticsLabel(RegExp('^Leave call')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('^(Unm|M)ute')), findsWidgets);

      await tester.tap(find.bySemanticsLabel('Return to call, hangout'));
      await _rest(tester);
      expect(_share, findsOneWidget);
      expect(_chat, findsNothing);
      semantics.dispose();
      await s.dispose(tester);
    });
  }

  testWidgets('a drag tells the pane room nothing until the answer changes', (
    tester,
  ) async {
    var builds = 0;
    final reader = Builder(
      builder: (context) {
        builds++;
        PaneRoom.sidePaneDocks(context);
        return const SizedBox();
      },
    );
    for (final width in [800.0, 801.0, 900.0, 600.0]) {
      await tester.pumpWidget(PaneRoom(width: width, child: reader));
    }
    expect(builds, 2);
  });

  for (final (width, hidden) in const [(390.0, true), (1100.0, false)]) {
    testWidgets('video is received only while the call shows, at $width', (
      tester,
    ) async {
      final shell = await _shell(tester, width);
      final container = shell.container;
      container.read(shareWatchProvider.notifier).watch('ann');
      await _rest(tester);
      final relay = container.read(videoInterestRelayProvider);
      expect(relay.resolved, contains('screen:ann'));

      final chat = container.read(voiceChatPaneVisibleProvider.notifier);
      chat.state = true;
      await _rest(tester);
      expect(
        relay.resolved,
        hidden ? isNot(contains('screen:ann')) : contains('screen:ann'),
      );

      chat.state = false;
      await tester.pump();
      expect(relay.resolved, contains('screen:ann'));
      await shell.dispose(tester);
    });
  }
}
