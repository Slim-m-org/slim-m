// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call tile says so, quietly, when someone's audio is breaking up, and says
/// nothing while it is fine.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/call_health_format.dart';
import 'package:slimm_app/src/features/settings/widgets/call_health_row.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/features/voice/widgets/call_stage_layout.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';

const _bob = VoiceParticipant(
  identity: 'user-bob',
  name: 'Bob',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
);

Widget _app(Widget child, {List<Override> overrides = const []}) =>
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Align(alignment: Alignment.topLeft, child: child),
        ),
      ),
    );

class _NoCamera implements VoiceController {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// The call stage's own tile builder, so dropping its health argument fails here.
class _StageTile extends StatelessWidget {
  const _StageTile(this.participant);

  final VoiceParticipant participant;

  @override
  Widget build(BuildContext context) =>
      participantTile(context, participant, _NoCamera(), (_, _) {});
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('a healthy tile shows no hint', (tester) async {
    await tester.pumpWidget(_app(const CallParticipantTile(participant: _bob)));
    expect(find.byKey(poorConnectionBadgeKey), findsNothing);
  });

  testWidgets('a poor connection shows the hint and names it to a reader', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(const CallParticipantTile(participant: _bob, poorConnection: true)),
    );
    expect(find.byKey(poorConnectionBadgeKey), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('connection is unstable')),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('the hint follows the health model and goes away again', (
    tester,
  ) async {
    final poor = ValueNotifier<Set<String>>({});
    await tester.pumpWidget(
      _app(
        const _StageTile(_bob),
        overrides: [
          poorConnectionsProvider.overrideWith((ref) => ListenableState(poor)),
        ],
      ),
    );
    expect(find.byKey(poorConnectionBadgeKey), findsNothing);
    poor.value = {'user-bob'};
    await tester.pump();
    expect(find.byKey(poorConnectionBadgeKey), findsOneWidget);
    poor.value = {};
    await tester.pump();
    expect(find.byKey(poorConnectionBadgeKey), findsNothing);
  });

  testWidgets('our own tile leaves the saying to the banner', (tester) async {
    const me = VoiceParticipant(
      identity: 'user-me',
      name: 'Me',
      isSpeaking: false,
      isMuted: false,
      isLocal: true,
      isScreenSharing: false,
    );
    final poor = ValueNotifier<Set<String>>({'user-me'});
    await tester.pumpWidget(
      _app(
        const _StageTile(me),
        overrides: [
          poorConnectionsProvider.overrideWith((ref) => ListenableState(poor)),
        ],
      ),
    );
    expect(find.byKey(poorConnectionBadgeKey), findsNothing);
  });

  testWidgets('hovering the glyph says it, and leaving takes it away', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(const CallParticipantTile(participant: _bob, poorConnection: true)),
    );
    final glyph = tester.getCenter(find.byKey(poorConnectionBadgeKey));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    await tester.pump();
    await mouse.moveTo(glyph);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Connection is unstable.'), findsOneWidget);

    await mouse.down(glyph);
    await mouse.up();
    await mouse.moveTo(const Offset(700, 500));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Connection is unstable.'), findsNothing);
    await mouse.removePointer();
  });

  testWidgets('a tap on a touch screen says it, and it goes by itself', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(const CallParticipantTile(participant: _bob, poorConnection: true)),
    );
    await tester.tap(find.byKey(poorConnectionBadgeKey));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Connection is unstable.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Connection is unstable.'), findsNothing);
  });

  testWidgets('tapping the glyph does not open the profile', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      _app(
        CallParticipantTile(
          participant: _bob,
          poorConnection: true,
          onTap: (_) => opened++,
        ),
      ),
    );
    await tester.tap(find.byKey(poorConnectionBadgeKey));
    await tester.tap(
      find.byKey(poorConnectionBadgeKey),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(seconds: 6));
    expect(opened, 0);
  });

  group('the last call on the Troubleshooting page', () {
    final summary = CallHealthSummary.of(
      endedAt: DateTime(2026),
      remote: {
        'Bob': [
          const HealthInterval(
            seconds: 5,
            samples: 240000,
            concealedSamples: 2400,
            bufferMs: 42,
            rttMs: 23,
          ),
        ],
      },
    );

    testWidgets('says so before any call has ended', (tester) async {
      await tester.pumpWidget(
        _app(
          const CallHealthRow(),
          overrides: [
            lastCallHealthProvider.overrideWith(
              (ref) => ListenableState<CallHealthSummary?>(ValueNotifier(null)),
            ),
          ],
        ),
      );
      expect(find.text('Numbers appear here after a call.'), findsOneWidget);
    });

    testWidgets('shows the medians and the worst of the last call', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          const CallHealthRow(),
          overrides: [
            lastCallHealthProvider.overrideWith(
              (ref) =>
                  ListenableState<CallHealthSummary?>(ValueNotifier(summary)),
            ),
          ],
        ),
      );
      expect(find.text('Breaking up: 1.0% median, 1.0% worst'), findsOneWidget);
      expect(
        find.text('Round trip: 23 ms median, 23 ms worst'),
        findsOneWidget,
      );
    });

    test('a measure with no samples says so instead of zero', () {
      final lines = describeCallHealth(
        CallHealthSummary.of(endedAt: DateTime(2026), remote: {}).remote,
      );
      expect(lines, everyElement(endsWith('no data')));
    });
  });
}
