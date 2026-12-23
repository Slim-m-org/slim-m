// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What gives way to what in a narrow window, one rule at a time, in the real
/// shell (desktop-vs-mobile.md, "When the panes do not all fit").
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/providers/canvas_open.dart';
import 'package:slimm_app/src/features/channels/providers/rail_width_preference.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_app/src/features/modules/providers/module_panels.dart';
import 'package:slimm_app/src/features/video/providers/desktop_video.dart';
import 'package:slimm_app/src/features/voice/screens/voice_text_pane.dart';
import 'package:slimm_app/src/routing/pane_room.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import '../../support/call_details_fixture.dart';
import '../video/fake_video_player.dart';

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

final _chat = find.text('Message #hangout');
final _roster = find.textContaining('MEMBERS');
final _slot = find.byKey(voiceCallSlotKey, skipOffstage: false);
const _video = 'https://youtu.be/dQw4w9WgXcQ';

Future<CallDetailsShell> _shell(
  WidgetTester tester,
  double width, {
  double rail = 248,
  FakeVideoPlayer? player,
}) async {
  autoWatchPrefs();
  final s = await pumpCallDetailsShell(
    tester,
    width: width,
    participants: _people,
    extraOverrides: [
      if (player != null)
        desktopVideoPlayerFactoryProvider.overrideWithValue(() => player),
    ],
  );
  s.container.read(railWidthControllerProvider.notifier).preview(rail);
  await _rest(tester);
  return s;
}

Future<void> _rest(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

/// The width the shell promised the pane against the width it got.
void _expectSettledIsReal(WidgetTester tester, String at) {
  final under = tester.element(_slot);
  expect(
    SettledPaneWidth.maybeOf(under),
    closeTo(tester.getSize(find.byKey(const ValueKey('voice-body'))).width, .5),
    reason: at,
  );
}

bool _rosterDocks(WidgetTester tester) =>
    MemberRoom.maybeOf(tester.element(_slot))!.docks;

void main() {
  testWidgets('a dragged rail gives its extra width back to a chat', (
    tester,
  ) async {
    final s = await _shell(tester, 1000, rail: 360);
    final before = tester.getRect(_slot).left;
    s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
    await _rest(tester);
    expect(tester.getRect(_slot).left, lessThan(before));
    expect(tester.getSize(_slot).width, greaterThanOrEqualTo(kMinCallWidth));
    expect(_chat, findsOneWidget);
    _expectSettledIsReal(tester, 'chat beside, rail given back');
    await s.dispose(tester);
  });

  for (final width in [970.0, 1000.0, 1040.0]) {
    testWidgets('a canvas with a wide rail keeps its chat at $width', (
      tester,
    ) async {
      final s = await _shell(tester, width, rail: 360);
      s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
      s.container.read(canvasOpenProvider.notifier).state = detailsVoiceId;
      await _rest(tester);
      expect(_chat, findsOneWidget);
      await s.dispose(tester);
    });
  }

  testWidgets('open details count against the member list', (tester) async {
    final s = await _shell(tester, 1100);
    expect(_roster, findsOneWidget);
    s.container.read(callDetailsOpenProvider.notifier).state = true;
    await _rest(tester);
    expect(_roster, findsNothing);
    expect(_rosterDocks(tester), isFalse);
    await s.dispose(tester);
  });

  testWidgets('a module panel and a thread take the list\'s place', (
    tester,
  ) async {
    final s = await _shell(tester, 1700);
    _expectSettledIsReal(tester, 'list docked');
    s.container.read(openModulePanelProvider.notifier).state =
        const api.ModulePanel(moduleId: 'm', command: 'panel', name: 'P');
    await _rest(tester);
    expect(_rosterDocks(tester), isFalse);
    _expectSettledIsReal(tester, 'module panel');
    s.container.read(openModulePanelProvider.notifier).state = null;
    dockThread(s.container, 't-1', besideChannelId: detailsVoiceId);
    await _rest(tester);
    expect(_rosterDocks(tester), isFalse);
    _expectSettledIsReal(tester, 'thread');
    await s.dispose(tester);
  });

  testWidgets('a narrowed rail leaves the list the width it freed', (
    tester,
  ) async {
    final s = await _shell(tester, 1180);
    s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
    await _rest(tester);
    expect(_rosterDocks(tester), isFalse);
    s.container.read(channelRailExpandedProvider.notifier).state = false;
    await _rest(tester);
    expect(_rosterDocks(tester), isTrue);
    _expectSettledIsReal(tester, 'narrowed rail');
    await s.dispose(tester);
  });

  testWidgets('the list under a docked video stays beside a chat', (
    tester,
  ) async {
    final s = await _shell(tester, 1100, player: FakeVideoPlayer());
    s.container.read(voiceChatPaneVisibleProvider.notifier).state = true;
    final message = Object();
    s.container.read(desktopVideoProvider.notifier)
      ..playIn(
        message,
        _video,
        const api.LinkPreview(
          url: _video,
          title: 'A talk',
          videoProvider: api.LinkPreviewVideoProvider.youtube,
          videoId: 'dQw4w9WgXcQ',
        ),
      )
      ..leave(message);
    await _rest(tester);
    expect(_roster, findsOneWidget);
    expect(_rosterDocks(tester), isTrue);
    _expectSettledIsReal(tester, 'docked video');
    await s.dispose(tester);
  });

  for (final (what, open) in [
    (
      'thread',
      (CallDetailsShell s) =>
          dockThread(s.container, 't-1', besideChannelId: detailsVoiceId),
    ),
    (
      'module panel',
      (CallDetailsShell s) =>
          s.container.read(openModulePanelProvider.notifier).state =
              const api.ModulePanel(moduleId: 'm', command: 'p', name: 'P'),
    ),
  ]) {
    testWidgets('a board\'s members button closes the $what', (tester) async {
      final semantics = tester.ensureSemantics();
      final s = await _shell(tester, 1400);
      s.container.read(canvasOpenProvider.notifier).state = detailsVoiceId;
      open(s);
      await _rest(tester);
      expect(_roster, findsNothing);
      await tester.tap(find.bySemanticsLabel('Toggle member list'));
      await _rest(tester);
      expect(_roster, findsOneWidget);
      semantics.dispose();
      await s.dispose(tester);
    });
  }
}
