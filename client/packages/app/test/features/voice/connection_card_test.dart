// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card a tile's connection mark opens beside the tile, never across it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/features/voice/widgets/call_tile_badges.dart'
    show callTileAvatarKey;
import 'package:slimm_app/src/features/voice/widgets/connection_card.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';

const _bob = VoiceParticipant(
  identity: 'user-bob',
  name: 'Bob',
  isSpeaking: false,
  isMuted: true,
  isLocal: false,
  isScreenSharing: false,
);

const _theirs = (own: false, pingMs: 240, lossShare: 0.06);

final _poor = ValueNotifier<Set<String>>({'user-bob'});
final _reading = StateProvider<ConnectionReading>((ref) => _theirs);

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  Size window = const Size(1200, 800),
  Size tile = const Size(200, 120),
  double scale = 1,
  ConnectionReading reading = _theirs,
  VoidCallback? onProfile,
}) async {
  _poor.value = {'user-bob'};
  tester.view
    ..physicalSize = window
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      poorConnectionsProvider.overrideWith((ref) => ListenableState(_poor)),
      connectionReadingProvider.overrideWith((ref, id) => ref.watch(_reading)),
    ],
  );
  addTearDown(container.dispose);
  container.read(_reading.notifier).state = reading;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        builder: (context, child) => MediaQuery(
          data: MediaQueryData.fromView(
            View.of(context),
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(
          body: Center(
            child: CallParticipantTile(
              participant: _bob,
              poorConnection: true,
              width: tile.width,
              height: tile.height,
              onTap: onProfile == null ? null : (_) => onProfile(),
            ),
          ),
        ),
      ),
    ),
  );
  return container;
}

Future<TestGesture> _hover(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  await mouse.moveTo(tester.getCenter(find.byKey(poorConnectionBadgeKey)));
  await tester.pump();
  return mouse;
}

/// One frame to start the card's transition, one past its end.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Rect _card(WidgetTester tester) =>
    tester.getRect(find.byKey(connectionCardKey));

void main() {
  setUpAll(loadRealFonts);

  testWidgets('hover shows the card beside the tile and leaving closes it', (
    tester,
  ) async {
    await _pump(tester);
    final face = tester.getRect(find.byKey(callTileAvatarKey));
    final mark = tester.getRect(find.byKey(poorConnectionBadgeKey));
    final mouse = await _hover(tester);
    expect(find.text('Bob'), findsNWidgets(2));
    expect(find.text('Ping 240 ms · Lost 6%'), findsOneWidget);
    expect(_card(tester).overlaps(face), isFalse);
    expect(tester.getRect(find.byKey(callTileAvatarKey)), face);
    expect(tester.getRect(find.byKey(poorConnectionBadgeKey)), mark);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsNothing);
  });

  testWidgets('a press keeps it open until a press outside', (tester) async {
    var profiles = 0;
    await _pump(tester, onProfile: () => profiles++);
    await tester.tap(find.byKey(poorConnectionBadgeKey));
    await _settle(tester);
    expect(find.byKey(connectionCardKey), findsOneWidget);
    expect(profiles, 0);
    await tester.tapAt(const Offset(5, 5));
    await _settle(tester);
    expect(find.byKey(connectionCardKey), findsNothing);
  });

  testWidgets('it goes by itself when the connection recovers', (tester) async {
    await _pump(tester);
    await tester.tap(find.byKey(poorConnectionBadgeKey));
    await _settle(tester);
    _poor.value = {};
    await tester.pump();
    await _settle(tester);
    expect(find.byKey(connectionCardKey), findsNothing);
  });

  testWidgets('the keyboard reaches it, opens it and closes it', (
    tester,
  ) async {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    await _pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _settle(tester);
    expect(find.byKey(connectionCardKey), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsNothing);
  });

  testWidgets('a screen reader gets a button and then the numbers', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);
    final button = find.bySemanticsLabel(
      'Bob, connection is unstable, show details',
    );
    expect(button, findsOneWidget);
    tester.semantics.tap(
      find.semantics.byLabel('Bob, connection is unstable, show details'),
    );
    await _settle(tester);
    expect(
      find.bySemanticsLabel(RegExp('Ping 240 ms · Lost 6%')),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('it follows new readings and says only what is known', (
    tester,
  ) async {
    final container = await _pump(tester);
    await _hover(tester);
    Future<void> read(ConnectionReading reading) async {
      container.read(_reading.notifier).state = reading;
      await tester.pump();
    }

    await read((own: false, pingMs: null, lossShare: 0.12));
    expect(find.text('Lost 12%'), findsOneWidget);
    await read((own: false, pingMs: 90, lossShare: null));
    expect(find.text('Ping 90 ms'), findsOneWidget);
    await read((own: false, pingMs: null, lossShare: null));
    expect(find.text('Connection is unstable'), findsOneWidget);
    await read((own: true, pingMs: 610, lossShare: 0.09));
    expect(find.text(ownConnectionTitle), findsOneWidget);
    expect(find.text('Ping 610 ms · Lost 9%'), findsOneWidget);
    await read((own: true, pingMs: null, lossShare: null));
    expect(find.text(ownConnectionTitle), findsOneWidget);
    expect(find.text('Connection is unstable'), findsNothing);
  });

  for (final (window, tile, scale) in const [
    (Size(320, 640), Size(116, 72), 1.0),
    (Size(320, 640), Size(116, 72), 2.5),
    (Size(1200, 800), Size(116, 72), 2.0),
  ]) {
    testWidgets('it stays inside a $window window, tile $tile, text $scale', (
      tester,
    ) async {
      final screen = Offset.zero & window;
      await _pump(
        tester,
        window: window,
        tile: tile,
        scale: scale,
        reading: (own: true, pingMs: 10000, lossShare: 1),
      );
      final mouse = await _hover(tester);
      expect(screen.contains(_card(tester).topLeft), isTrue);
      expect(screen.contains(_card(tester).bottomRight), isTrue);
      await mouse.moveTo(Offset.zero);
      await tester.tap(find.byKey(poorConnectionBadgeKey));
      await _settle(tester);
      expect(screen.contains(_card(tester).topLeft), isTrue);
      expect(screen.contains(_card(tester).bottomRight), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
