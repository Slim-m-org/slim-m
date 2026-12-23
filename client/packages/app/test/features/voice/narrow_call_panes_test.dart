// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The owner: at about 960 px, with the rail, a running call, its chat and the
/// member list all open, the call was left 160 px and its dock drew over
/// itself. Each pane judged the window as if it were the only one open.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/channels/providers/rail_width_preference.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/members/widgets/member_pane.dart';
import 'package:slimm_app/src/features/voice/screens/call_details_pane.dart';
import 'package:slimm_app/src/features/voice/screens/voice_text_pane.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_hint.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_call_controls.dart';
import 'package:slimm_app/src/routing/pane_room.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/async_wait.dart';
import '../../support/call_details_fixture.dart';

const _people = [
  VoiceParticipant(
    identity: 'bob',
    name: 'bob',
    isSpeaking: false,
    isMuted: false,
    isLocal: true,
    isScreenSharing: false,
  ),
];

const _dockIcons = [
  AppIcons.mic,
  AppIcons.headphones,
  AppIcons.cameraOff,
  AppIcons.screenShare,
  AppIcons.moreHorizontal,
  AppIcons.leaveCall,
];

final _slot = find.byKey(voiceCallSlotKey);
final _members = find.byWidgetPredicate(
  (w) => w is AppMemberPane && w.channelId == detailsVoiceId,
);
final _details = find.byKey(callDetailsPanelKey);

Finder _button(IconData icon) =>
    find.byWidgetPredicate((w) => w is CallDockButton && w.icon == icon);

Map<IconData, Rect> _dock(WidgetTester tester) => {
  for (final icon in _dockIcons)
    if (_button(icon).evaluate().isNotEmpty)
      icon: tester.getRect(_button(icon).first),
};

/// Nothing overlaps, runs off, or leaves the call less room than it needs.
void _expectSound(WidgetTester tester, Size size, String at) {
  expect(tester.takeException(), isNull, reason: at);
  final buttons = _dock(tester);
  for (final a in buttons.entries) {
    for (final b in buttons.entries) {
      if (a.key == b.key) continue;
      final shared = a.value.intersect(b.value);
      expect(
        shared.width > 0.5 && shared.height > 0.5,
        isFalse,
        reason: '$at: two dock buttons share $shared',
      );
    }
  }
  if (_slot.evaluate().isEmpty) return;
  final slot = tester.getRect(_slot);
  for (final rect in buttons.values) {
    expect(
      rect.left >= slot.left - 0.5 && rect.right <= slot.right + 0.5,
      isTrue,
      reason: '$at: a dock button $rect leaves the call $slot',
    );
    expect(rect.bottom, lessThanOrEqualTo(size.height), reason: at);
  }
  final lines = {for (final rect in buttons.values) rect.center.dy.round()};
  expect(lines, hasLength(1), reason: '$at: the call row is one line');
  expect(buttons, contains(AppIcons.mic), reason: at);
  expect(
    buttons.keys,
    anyElement(isIn([AppIcons.headphones, AppIcons.headphonesOff])),
    reason: at,
  );
  expect(buttons, contains(AppIcons.leaveCall), reason: at);
  if (size.width >= 600) {
    expect(slot.width, greaterThanOrEqualTo(kMinCallWidth), reason: at);
  }
  final facts = find.text('1 in call');
  if (facts.evaluate().isNotEmpty) {
    expect(
      tester.getRect(facts).right,
      lessThanOrEqualTo(slot.right),
      reason: '$at: the facts line runs past the call',
    );
  }
}

Future<void> _resize(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

void main() {
  testWidgets('at the owner\'s size the call keeps its room', (tester) async {
    final s = await pumpCallDetailsShell(
      tester,
      width: 960,
      height: 1080,
      participants: _people,
    );
    s.container.read(railWidthControllerProvider.notifier).preview(200);
    s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
    await _resize(tester, const Size(960, 1080));

    _expectSound(tester, const Size(960, 1080), 'owner 960x1080');
    expect(_members, findsNothing, reason: 'the list gave way first');
    expect(
      s.container.read(memberPaneVisibleProvider),
      isTrue,
      reason: 'and the choice to show it is kept',
    );
    await s.dispose(tester);
  });

  testWidgets('what gave way comes back when the window widens', (
    tester,
  ) async {
    final s = await pumpCallDetailsShell(
      tester,
      width: 1600,
      participants: _people,
    );
    s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
    await _resize(tester, const Size(1600, 900));
    expect(_members, findsOneWidget);
    final wide = tester.getRect(_slot).width;

    await _resize(tester, const Size(1100, 900));
    expect(_members, findsNothing);
    expect(_slot, findsOneWidget, reason: 'the chat is still beside the call');

    await _resize(tester, const Size(800, 900));
    expect(_slot, findsNothing, reason: 'the chat takes the call\'s place');
    expect(s.container.read(voiceChatPaneVisibleProvider), isTrue);

    await _resize(tester, const Size(1600, 900));
    expect(_members, findsOneWidget);
    expect(tester.getRect(_slot).width, wide);
    await s.dispose(tester);
  });

  testWidgets('with no room for both, the list opens over the chat', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final s = await pumpCallDetailsShell(
      tester,
      width: 1100,
      participants: _people,
    );
    s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
    await _resize(tester, const Size(1100, 900));
    final slot = tester.getRect(_slot);
    expect(
      find.bySemanticsLabel('Toggle member list'),
      findsNothing,
      reason: 'no lit toggle over an absent list',
    );

    await tester.tap(find.bySemanticsLabel('Show members'));
    await pumpFrames(tester, frames: 30);

    expect(_members, findsOneWidget);
    expect(tester.getRect(_members).right, 1100);
    expect(tester.getRect(_slot), slot, reason: 'nothing was squashed');
    semantics.dispose();
    await s.dispose(tester);
  });

  testWidgets('a dock with room for two keeps mute and hang up', (
    tester,
  ) async {
    final s = await pumpCallDetailsShell(
      tester,
      width: 300,
      participants: _people,
    );
    _expectSound(tester, const Size(300, 900), '300 wide');
    final buttons = _dock(tester);
    expect(buttons.keys, contains(AppIcons.moreHorizontal));
    expect(buttons.keys, isNot(contains(AppIcons.screenShare)));
    expect(
      buttons[AppIcons.mic]!.height,
      greaterThanOrEqualTo(AppSizes.rowTouch),
      reason: 'hit targets keep their size',
    );
    await s.dispose(tester);
  });

  const widths = <double>[
    320, 390, 480, 600, 640, 720, 800, 880, 960, //
    1040, 1120, 1200, 1280, 1360, 1440, 1520, 1600,
  ];
  for (final height in [400.0, 700.0, 1000.0]) {
    testWidgets('every pane mix is sound at every width, $height high', (
      tester,
    ) async {
      final s = await pumpCallDetailsShell(
        tester,
        width: 1600,
        height: height,
        participants: _people,
      );
      final c = s.container;
      final rail = c.read(railWidthControllerProvider.notifier);
      for (final (chat, details, members, thread) in const [
        (false, false, true, false),
        (true, false, true, false),
        (true, false, false, false),
        (false, true, true, false),
        (true, false, true, true),
      ]) {
        c.read(voiceChatPaneVisibleProvider.notifier).state = chat;
        c.read(callDetailsOpenProvider.notifier).state = details;
        c.read(memberPaneVisibleProvider.notifier).state = members;
        if (thread) {
          dockThread(c, 't-thread', besideChannelId: detailsVoiceId);
        }
        for (final railWidth in [railMinWidth, 248.0, railMaxWidth]) {
          rail.preview(railWidth);
          // Narrowing then widening again, so nothing is lost on the way down.
          for (final width in [...widths.reversed, 1600.0]) {
            final size = Size(width, height);
            await _resize(tester, size);
            _expectSound(
              tester,
              size,
              'chat $chat details $details members $members thread $thread '
              'rail $railWidth at $size',
            );
          }
          expect(c.read(voiceChatPaneVisibleProvider), chat);
          expect(c.read(memberPaneVisibleProvider), members);
          expect(c.read(callDetailsOpenProvider), details);
          if (!thread) expect(_details.evaluate().isNotEmpty, details);
        }
      }
      await s.dispose(tester);
    });
  }

  testWidgets('the dock is one row at every call width from 330 up', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.share_hint_seen': true,
    });
    final s = await pumpCallDetailsShell(
      tester,
      width: 330,
      height: 800,
      participants: _people,
    );
    for (var width = 330.0; width <= 1000; width += 10) {
      await _resize(tester, Size(width, 800));
      _expectSound(tester, Size(width, 800), 'dock at $width');
      expect(
        _dock(tester).keys,
        contains(AppIcons.moreHorizontal),
        reason: 'the canvas toggle and the folded ones are in More at $width',
      );
    }
    await s.dispose(tester);
  });

  for (final size in const [Size(390, 844), Size(820, 700)]) {
    testWidgets('the mic cue sits over no name at ${size.width}', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({
        'slimm.voice.share_hint_seen': true,
      });
      final s = await pumpCallDetailsShell(
        tester,
        width: size.width,
        height: size.height,
        participants: _people,
      );
      await _resize(tester, size);
      final bubble = find.byKey(DockHintAnchor.bubbleKey);
      final person = find.byKey(const ValueKey('person:bob'));
      expect(bubble, findsOneWidget);
      expect(
        tester.getRect(person).bottom,
        lessThanOrEqualTo(tester.getRect(bubble).top),
      );
      s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
      await _resize(tester, size);
      s.container.read(voiceChatPaneVisibleProvider.notifier).state = false;
      // Twice: the new anchor resolves, shows and measures its bubble before the stage can answer.
      await _resize(tester, size);
      await _resize(tester, size);
      expect(
        tester.getRect(person).bottom,
        lessThanOrEqualTo(tester.getRect(bubble).top),
        reason: 'still clear once the dock has remounted',
      );
      final kept = tester.getRect(person).bottom;

      await tester.pump(dockHintDuration);
      await _resize(tester, size);
      expect(bubble, findsNothing);
      expect(
        tester.getRect(person).bottom,
        greaterThan(kept),
        reason: 'the room goes back to the stage',
      );
      await s.dispose(tester);
    });
  }
}
