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

const _theirs = (cause: ConnectionCause.person, pingMs: 240, lossShare: 0.06);

final _poor = ValueNotifier<Set<String>>({'user-bob'});
final _reading = StateProvider<ConnectionReading>((ref) => _theirs);

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  Size window = const Size(1200, 800),
  Size tile = const Size(200, 120),
  double scale = 1,
  ConnectionReading reading = _theirs,
  VoidCallback? onProfile,
  int marks = 1,
  Alignment at = Alignment.center,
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
      connectionCauseProvider.overrideWith(
        (ref) => ListenableState(ValueNotifier(reading.cause)),
      ),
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
          body: Align(
            alignment: at,
            child: Wrap(
              spacing: 8,
              children: [
                for (var i = 0; i < marks; i++)
                  CallParticipantTile(
                    key: ValueKey('tile-$i'),
                    participant: _bob,
                    poorConnection: true,
                    width: tile.width,
                    height: tile.height,
                    onTap: onProfile == null ? null : (_) => onProfile(),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  return container;
}

Future<TestGesture> _hover(WidgetTester tester, [Finder? mark]) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  addTearDown(mouse.removePointer);
  await mouse.moveTo(
    tester.getCenter(mark ?? find.byKey(poorConnectionBadgeKey)),
  );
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

  testWidgets('hover shows the card above the tile and leaving closes it', (
    tester,
  ) async {
    await _pump(tester);
    final face = tester.getRect(find.byKey(callTileAvatarKey));
    final mark = tester.getRect(find.byKey(poorConnectionBadgeKey));
    final mouse = await _hover(tester);
    expect(find.text('Bob'), findsNWidgets(2));
    expect(find.text('Ping 240 ms · Lost 6%'), findsOneWidget);
    final tile = tester.getRect(find.byKey(const ValueKey('tile-0')));
    expect(_card(tester).bottom, lessThan(tile.top));
    expect(tester.getRect(find.byKey(callTileAvatarKey)), face);
    expect(tester.getRect(find.byKey(poorConnectionBadgeKey)), mark);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsNothing);
  });

  testWidgets('a mouse click pins nothing and opens no profile', (
    tester,
  ) async {
    var profiles = 0;
    await _pump(tester, onProfile: () => profiles++);
    final mouse = await _hover(tester);
    await mouse.down(tester.getCenter(find.byKey(poorConnectionBadgeKey)));
    await mouse.up();
    await _settle(tester);
    expect(find.byKey(connectionCardKey), findsOneWidget);
    await mouse.moveTo(Offset.zero);
    await _settle(tester);
    expect(find.byKey(connectionCardKey), findsNothing);
    expect(profiles, 0);
  });

  testWidgets('two marks never show two cards', (tester) async {
    await _pump(tester, marks: 2);
    final second = find.byKey(poorConnectionBadgeKey).last;
    await tester.tap(find.byKey(poorConnectionBadgeKey).first);
    await tester.pump();
    await tester.tap(second);
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsOneWidget);
    final mouse = await _hover(tester, second);
    await mouse.moveTo(
      tester.getCenter(find.byKey(poorConnectionBadgeKey).first),
    );
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsOneWidget);
  });

  testWidgets('a touch card goes on a tap elsewhere or after a while', (
    tester,
  ) async {
    var profiles = 0;
    await _pump(tester, onProfile: () => profiles++);
    await tester.tap(find.byKey(poorConnectionBadgeKey));
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsNothing);
    await tester.tap(find.byKey(poorConnectionBadgeKey));
    await tester.pump(connectionCardTouchTime);
    await tester.pump();
    expect(find.byKey(connectionCardKey), findsNothing);
    expect(profiles, 0);
  });

  testWidgets('a tile at the top gets its card below', (tester) async {
    await _pump(tester, at: Alignment.topCenter);
    await _hover(tester);
    final tile = tester.getRect(find.byKey(const ValueKey('tile-0')));
    expect(_card(tester).top, greaterThan(tile.bottom));
  });

  testWidgets('with no room above or below it stands beside', (tester) async {
    await _pump(
      tester,
      window: const Size(700, 260),
      tile: const Size(200, 220),
    );
    await _hover(tester);
    final tile = tester.getRect(find.byKey(const ValueKey('tile-0')));
    expect(_card(tester).overlaps(tile), isFalse);
    expect(_card(tester).left, greaterThan(tile.right));
  });

  testWidgets('the sheet goes when the connection recovers', (tester) async {
    await _pump(tester, window: const Size(390, 700));
    await tester.tap(find.byKey(poorConnectionBadgeKey));
    await _settle(tester);
    _poor.value = {};
    await tester.pump();
    await _settle(tester);
    expect(find.byKey(connectionCardKey), findsNothing);
  });

  testWidgets('keyboard focus shows it and moving on takes it away', (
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
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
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
    await tester.pump(connectionCardTouchTime);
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

    await read((cause: ConnectionCause.person, pingMs: null, lossShare: 0.12));
    expect(find.text('Lost 12%'), findsOneWidget);
    await read((cause: ConnectionCause.person, pingMs: 90, lossShare: null));
    expect(find.text('Ping 90 ms'), findsOneWidget);
    await read((cause: ConnectionCause.person, pingMs: null, lossShare: null));
    expect(find.text('Connection is unstable'), findsOneWidget);
    await read((
      cause: ConnectionCause.connection,
      pingMs: 610,
      lossShare: 0.09,
    ));
    expect(find.text('Your connection is unstable.'), findsOneWidget);
    expect(find.text('Ping 610 ms · Lost 9%'), findsOneWidget);
    await read((
      cause: ConnectionCause.connection,
      pingMs: null,
      lossShare: null,
    ));
    expect(find.text('Your connection is unstable.'), findsOneWidget);
    expect(find.text('Connection is unstable'), findsNothing);
  });

  test('a ping that rounds to nothing is left out, not told as 0 ms', () {
    expect(
      connectionNumbers((
        cause: ConnectionCause.unclear,
        pingMs: 0,
        lossShare: 0,
      )),
      'Lost 0%',
    );
  });

  testWidgets('a cause nobody can tell is marked and said without blame', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      reading: (cause: ConnectionCause.unclear, pingMs: 240, lossShare: 0.06),
    );
    final mark = tester.widget<Icon>(find.byKey(poorConnectionBadgeKey));
    expect(mark.color, AppTokens.dark.textSecondary);
    expect(
      find.bySemanticsLabel('Bob, the sound is breaking up, show details'),
      findsOneWidget,
    );
    await _hover(tester);
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('The sound is breaking up.'), findsOneWidget);
    expect(find.text('Ping 240 ms · Lost 6%'), findsOneWidget);
    semantics.dispose();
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
        reading: (
          cause: ConnectionCause.connection,
          pingMs: 10000,
          lossShare: 1,
        ),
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
      await tester.pump(connectionCardTouchTime);
    });
  }
}
