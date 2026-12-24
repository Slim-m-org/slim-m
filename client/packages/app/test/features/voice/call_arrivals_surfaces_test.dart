// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the join notice and the header's pictures sit over a full screen view, and what they let through.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/modules/widgets/web_app_header.dart';
import 'package:slimm_app/src/features/voice/providers/call_arrivals.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/call_arrivals_notice.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_controls.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart';

VoiceParticipant _person(
  String name, {
  bool local = false,
  bool sharing = false,
  bool muted = false,
}) => VoiceParticipant(
  identity: 'u-$name',
  name: name,
  isSpeaking: false,
  isMuted: muted,
  isLocal: local,
  isScreenSharing: sharing,
);

final _base = [
  _person('Me', local: true),
  _person('Ada', sharing: true),
  _person('Bo', muted: true),
];

final _joined = find.byKey(const Key('call-joined-notice'));
final _strip = find.byKey(const Key('call-people-strip'));
final _close = find.bySemanticsLabel('Exit full screen');
const _title = "Ada's screen";

late FakeVoiceController _voice;

Future<void> _pump(
  WidgetTester tester,
  Size size,
  Widget home, {
  List<VoiceParticipant>? people,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        voiceControllerProvider.overrideWith(
          (ref) => _voice = FakeVoiceController(
            ref,
            session: FakeSession(),
            initial: VoiceState(
              channelId: 'c1',
              state: VoiceSessionState.connected,
              participants: people ?? _base,
            ),
          ),
        ),
      ],
      child: MaterialApp(
        key: _app,
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: home,
      ),
    ),
  );
  await tester.pump();
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byKey(_app)));

const _app = Key('app');

Future<void> _join(WidgetTester tester, List<String> names) async {
  _voice.show(
    _container(tester)
        .read(voiceControllerProvider)
        .copyWith(
          participants: [
            ..._container(tester).read(voiceControllerProvider).participants,
            for (final name in names) _person(name),
          ],
        ),
  );
  await tester.pump();
  await tester.pump(AppMotion.base);
}

/// Lets the notice and the controls' own timers run out before the tree goes.
Future<void> _drain(WidgetTester tester) async {
  await tester.pump(kArrivalShown);
  await tester.pump(AppMotion.base);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

const _fullscreen = FullscreenVideoView(
  identity: 'u-Ada',
  label: _title,
  kind: FullscreenVideoKind.screenShare,
);

void main() {
  for (final size in const [
    Size(1280, 720),
    Size(1920, 1080),
    Size(844, 390),
    Size(390, 844),
  ]) {
    testWidgets('clears the header and the dock at $size', (tester) async {
      await _pump(tester, size, _fullscreen);
      await _join(tester, ['Kiki']);

      final notice = tester.getRect(_joined);
      final title = tester.getRect(find.text(_title));
      final close = tester.getRect(_close);
      final strip = tester.getRect(_strip);
      final dock = tester.getRect(find.byKey(FullscreenVideoDock.dockKey));
      for (final other in [title, close, strip, dock]) {
        expect(notice.overlaps(other), isFalse, reason: '$notice on $other');
      }
      expect(strip.overlaps(title), isFalse, reason: '$strip on $title');
      expect(strip.overlaps(close), isFalse, reason: '$strip on $close');
      // Film captions live in the lower half, which the notice never reaches.
      expect(notice.bottom, lessThan(size.height / 2));
      expect(notice.right, lessThanOrEqualTo(size.width - AppSpacing.s8));
      expect(notice.left, greaterThanOrEqualTo(AppSpacing.s8));
      await _drain(tester);
    });
  }

  testWidgets('shows with the controls hidden, without waking them', (
    tester,
  ) async {
    await _pump(tester, const Size(1280, 720), _fullscreen);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(AppMotion.base);
    expect(_close, findsNothing);

    await _join(tester, ['Kiki']);

    expect(_joined, findsOneWidget);
    expect(find.text('Kiki joined'), findsOneWidget);
    expect(_close, findsNothing);
    expect(_strip, findsNothing);
    await _drain(tester);
  });

  testWidgets('a press on the notice reaches the picture under it', (
    tester,
  ) async {
    await _pump(tester, const Size(1280, 720), _fullscreen);
    await _join(tester, ['Kiki']);

    final hit = tester.hitTestOnBinding(tester.getCenter(_joined));
    final notice = tester.renderObject(_joined);

    expect(hit.path.map((e) => e.target), isNot(contains(notice)));
    await _drain(tester);
  });

  testWidgets('the header names who is there and who is muted', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, const Size(1280, 720), _fullscreen);

    expect(find.bySemanticsLabel('Ada'), findsOneWidget);
    expect(find.bySemanticsLabel('Bo, muted'), findsOneWidget);
    handle.dispose();
    await _drain(tester);
  });

  testWidgets('more than fit fold into a count', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(
      tester,
      const Size(390, 844),
      _fullscreen,
      people: [..._base, for (var i = 0; i < 12; i++) _person('P$i')],
    );

    expect(find.bySemanticsLabel(RegExp(r'^\d+ more in the call')), findsOne);
    final strip = tester.getRect(_strip);
    expect(strip.overlaps(tester.getRect(_close)), isFalse);
    expect(strip.overlaps(tester.getRect(find.text(_title))), isFalse);
    handle.dispose();
    await _drain(tester);
  });

  testWidgets('a join is read out once', (tester) async {
    final spoken = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    // Nothing takes it off by itself, so the next file of the bundle would get it.
    addTearDown(
      () => messenger.setMockDecodedMessageHandler<Object?>(
        SystemChannels.accessibility,
        null,
      ),
    );
    messenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      (message) async {
        final data = (message! as Map)['data'] as Map;
        spoken.add(data['message'] as String);
        return null;
      },
    );
    await _pump(
      tester,
      const Size(1280, 720),
      const Stack(
        children: [
          CallArrivalsOverlay(child: SizedBox.expand()),
          CallArrivalsOverlay(child: SizedBox.expand()),
        ],
      ),
    );
    await _join(tester, ['Kiki']);

    expect(spoken, ['Kiki joined']);
    await _drain(tester);
  });

  testWidgets('the pop-out shows the notice when it has room', (tester) async {
    const feed = (identity: 'u-Ada', name: 'Ada', kind: FeedKind.screenShare);
    await _pump(
      tester,
      const Size(480, 270),
      const PopOutWindowView(feed: feed),
    );
    await _join(tester, ['Kiki']);
    expect(_joined, findsOneWidget);

    tester.view.physicalSize = const Size(200, 120);
    await tester.pump();
    expect(_joined, findsNothing);
    await _drain(tester);
  });

  for (final width in const [390.0, 1280.0]) {
    testWidgets('a game bar at $width keeps the notice inside itself', (
      tester,
    ) async {
      await _pump(
        tester,
        Size(width, 720),
        Scaffold(
          body: Column(
            children: [
              WebAppHeader(
                title: 'Chess',
                playing: '2 playing',
                fullscreen: true,
                onBack: () {},
                onLeave: () {},
                onFullscreen: () {},
              ),
              const Spacer(),
            ],
          ),
        ),
      );
      await _join(tester, ['Kiki']);

      final bar = tester.getRect(find.byKey(const Key('web-app-header')));
      if (_joined.evaluate().isNotEmpty) {
        final notice = tester.getRect(_joined);
        expect(notice.top, greaterThanOrEqualTo(bar.top));
        expect(notice.bottom, lessThanOrEqualTo(bar.bottom));
        expect(notice.overlaps(tester.getRect(find.text('Chess'))), isFalse);
      } else {
        expect(width, lessThan(600), reason: 'a wide bar has room');
      }
      expect(tester.takeException(), isNull);
      await _drain(tester);
    });
  }
}
