// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decision 0086: everyone in the call is overlapping avatars at the canvas corner that open a list, each row opening the menu a call tile has.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_people_session.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_people_sheet.dart';
import 'package:slimm_app/src/features/canvas/widgets/canvas_roster_avatar.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_people_cluster.dart';
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_rtc/rtc.dart';

import '../voice/voice_controller_harness.dart';

VoiceParticipant _person(
  String id, {
  bool local = false,
  bool speaking = false,
  bool muted = false,
}) => VoiceParticipant(
  identity: id,
  name: id.toUpperCase(),
  isSpeaking: speaking,
  isMuted: muted,
  isLocal: local,
  isScreenSharing: false,
);

BuildContext? scopeContext;

Future<void> _pump(
  WidgetTester tester,
  List<VoiceParticipant> participants, {
  double width = 800,
  Set<String> poor = const {},
  String? viewedChannel,
  String? callChannel,
  bool besidePanel = false,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      channelBotUiProvider.overrideWith((ref, _) async => const []),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: FakeSession()),
      ),
      voiceParticipantsProvider.overrideWithValue(participants),
      voiceFlagsProvider.overrideWithValue(VoiceFlags(channelId: callChannel)),
      if (poor.isNotEmpty)
        poorConnectionsProvider.overrideWith(
          (ref) => ListenableState(ValueNotifier(poor)),
        ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: besidePanel
            ? Row(
                children: [
                  // The shell's pane navigator, whose own Overlay the side panel paints above.
                  Expanded(
                    child: Navigator(
                      onGenerateRoute: (_) => MaterialPageRoute<void>(
                        builder: (_) =>
                            _body(viewedChannel, Alignment.topRight),
                      ),
                    ),
                  ),
                  const SizedBox(
                    width: 300,
                    child: ColoredBox(color: Color(0xFF123456)),
                  ),
                ],
              )
            : _body(viewedChannel, Alignment.topLeft),
      ),
    ),
  );
}

Widget _body(String? viewedChannel, Alignment alignment) => Scaffold(
  body: CanvasPeopleScope(
    channelId: viewedChannel,
    child: Builder(
      builder: (context) {
        scopeContext = context;
        return Align(
          alignment: alignment,
          child: const Padding(
            padding: EdgeInsets.all(12),
            child: CanvasPeopleCluster(),
          ),
        );
      },
    ),
  ),
);

Finder _row(String name) =>
    find.ancestor(of: find.text(name), matching: find.byType(AppListRow)).first;

Future<void> _openList(WidgetTester tester) async {
  await tester.tap(find.byTooltip('People here'));
  // A speaking ring never settles.
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('a canvas does not list the call of another channel', (
    tester,
  ) async {
    await _pump(
      tester,
      [_person('me', local: true), _person('bob')],
      viewedChannel: 'a',
      callChannel: 'b',
    );

    expect(find.byTooltip('People here'), findsNothing);
  });

  testWidgets('a canvas lists the call of its own channel', (tester) async {
    await _pump(
      tester,
      [_person('me', local: true), _person('bob')],
      viewedChannel: 'a',
      callChannel: 'a',
    );

    expect(find.byTooltip('People here'), findsOneWidget);
  });

  testWidgets('alone in the call there is nothing to list', (tester) async {
    await _pump(tester, [_person('me', local: true)]);

    expect(find.byType(CanvasRosterAvatar), findsNothing);
  });

  testWidgets('the pill overlaps the first three, the rest fold into +n', (
    tester,
  ) async {
    await _pump(tester, [
      _person('me', local: true),
      for (var i = 0; i < 5; i++) _person('p$i'),
    ]);

    expect(find.byType(CanvasRosterAvatar), findsNWidgets(3));
    expect(find.text('+3'), findsOneWidget);
  });

  testWidgets('a speaker is never folded away', (tester) async {
    await _pump(tester, [
      _person('me', local: true),
      for (var i = 0; i < 5; i++) _person('p$i', speaking: i == 4),
    ]);

    final shown = tester
        .widgetList<CanvasRosterAvatar>(find.byType(CanvasRosterAvatar))
        .map((a) => a.participant.identity);
    expect(shown, contains('p4'));
  });

  testWidgets('clicking the pill lists everyone with their name', (
    tester,
  ) async {
    await _pump(tester, [
      _person('me', local: true),
      _person('bob', speaking: true),
      _person('cy', muted: true),
    ]);

    await _openList(tester);

    expect(_row('BOB'), findsOneWidget);
    expect(_row('CY'), findsOneWidget);
    expect(_row('ME'), findsOneWidget);
    expect(find.byIcon(AppIcons.micOff), findsNWidgets(2));
  });

  testWidgets('the list says in words whose connection is unstable', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      [_person('me', local: true), _person('bob'), _person('cy')],
      poor: {'bob'},
    );
    await _openList(tester);
    expect(
      find.bySemanticsLabel(RegExp('BOB.*connection is unstable')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp('CY.*connection is unstable')),
      findsNothing,
    );
    semantics.dispose();
  });

  testWidgets('the list paints above a side panel beside the pane', (
    tester,
  ) async {
    await _pump(tester, [
      _person('me', local: true),
      _person('bob'),
    ], besidePanel: true);
    await _openList(tester);

    final name = find.text('BOB');
    final point = tester.getCenter(name);
    expect(point.dx, greaterThan(500));
    final hit = tester.hitTestOnBinding(point).path.map((e) => e.target);
    expect(hit, contains(tester.renderObject(name)));
  });

  testWidgets('a row menu beside a side panel paints above the list', (
    tester,
  ) async {
    await _pump(tester, [
      _person('me', local: true),
      _person('bob'),
    ], besidePanel: true);
    await _openList(tester);

    await tester.tap(_row('BOB'), buttons: kSecondaryMouseButton);
    await tester.pump(const Duration(milliseconds: 400));

    final item = find.text('Mute for me');
    final hit = tester
        .hitTestOnBinding(tester.getCenter(item))
        .path
        .map((e) => e.target);
    expect(hit, contains(tester.renderObject(item)));
  });

  testWidgets('clicking outside closes the list', (tester) async {
    await _pump(tester, [_person('me', local: true), _person('bob')]);
    await _openList(tester);

    await tester.tapAt(const Offset(600, 600));
    await tester.pumpAndSettle();

    expect(find.text('People here'), findsNothing);
  });

  testWidgets('right-clicking a row opens the same menu a call tile has', (
    tester,
  ) async {
    await _pump(tester, [_person('me', local: true), _person('bob')]);
    await _openList(tester);

    await tester.tap(_row('BOB'), buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();

    expect(find.text('Mute for me'), findsOneWidget);
  });

  testWidgets('on a phone the pill opens the participants sheet', (
    tester,
  ) async {
    await _pump(tester, [
      _person('me', local: true),
      _person('bob'),
    ], width: 390);
    await _openList(tester);

    expect(find.byType(CanvasPeopleSheet), findsOneWidget);
    expect(_row('BOB'), findsOneWidget);
  });

  testWidgets(
    'the phone sheet keeps the channel, so another call is not listed',
    (tester) async {
      await _pump(
        tester,
        [_person('me', local: true), _person('bob')],
        width: 390,
        viewedChannel: 'a',
        callChannel: 'b',
      );
      unawaited(showCanvasPeopleSheet(scopeContext!));
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('People here'), findsWidgets);
      expect(find.text('BOB'), findsNothing);
    },
  );

  testWidgets('a poor connection marks that person, and only them', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      [_person('me', local: true), _person('bob')],
      poor: {'bob'},
    );

    expect(find.byKey(poorConnectionBadgeKey), findsOneWidget);
    await _openList(tester);
    expect(find.byKey(poorConnectionBadgeKey), findsNWidgets(2));
    semantics.dispose();
  });
}
