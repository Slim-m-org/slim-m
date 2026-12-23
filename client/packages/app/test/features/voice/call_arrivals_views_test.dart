// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The notice on the views that give it no Material, a narrow bar or a notch of their own, and the dock's hint under it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/widgets/module_scene.dart';
import 'package:slimm_app/src/features/modules/widgets/module_scene_fullscreen.dart';
import 'package:slimm_app/src/features/modules/widgets/web_app_header.dart';
import 'package:slimm_app/src/features/video/widgets/desktop_video_fullscreen.dart';
import 'package:slimm_app/src/features/video/widgets/video_fullscreen.dart';
import 'package:slimm_app/src/features/voice/providers/call_arrivals.dart';
import 'package:slimm_app/src/features/voice/providers/call_dock_hint.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_hint.dart';
import 'package:slimm_app/src/features/voice/widgets/call_people_strip.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import '../../ui_snapshot_support.dart';
import '../video/fake_video_player.dart';
import 'voice_controller_harness.dart';

VoiceParticipant _person(
  String name, {
  bool local = false,
  bool sharing = false,
}) => VoiceParticipant(
  identity: 'u-$name',
  name: name,
  isSpeaking: false,
  isMuted: false,
  isLocal: local,
  isScreenSharing: sharing,
);

final _base = [_person('Me', local: true), _person('Ada', sharing: true)];

VoiceState _call(List<String> others) => VoiceState(
  channelId: 'c1',
  state: VoiceSessionState.connected,
  participants: [..._base, for (final name in others) _person(name)],
);

final _joined = find.byKey(const Key('call-joined-notice'));
final _left = find.byKey(const Key('call-left-notice'));
final _bar = find.byKey(const Key('web-app-header'));

const _fullscreen = FullscreenVideoView(
  identity: 'u-Ada',
  label: "Ada's screen",
  kind: FullscreenVideoKind.screenShare,
);

late FakeVoiceController _voice;

Future<void> _pump(
  WidgetTester tester,
  Size size,
  Widget home, {
  double textScale = 1,
  EdgeInsets padding = EdgeInsets.zero,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.view.padding = FakeViewPadding(top: padding.top);
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
        voiceControllerProvider.overrideWith(
          (ref) => _voice = FakeVoiceController(
            ref,
            session: FakeSession(),
            initial: _call(const []),
          ),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: home,
      ),
    ),
  );
  await tester.pump();
}

Future<void> _show(WidgetTester tester, List<String> others) async {
  _voice.show(_call(others));
  await tester.pump();
  await tester.pump(AppMotion.base);
}

Future<void> _drain(WidgetTester tester) async {
  await tester.pump(kArrivalShown + kArrivalLeaveGrace);
  await tester.pump(AppMotion.base);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
}

String _said(WidgetTester tester, Finder pill) => tester
    .widget<Text>(
      find.descendant(
        of: pill,
        matching: find.textContaining(RegExp(r' (joined|left)$')),
      ),
    )
    .data!;

RenderParagraph _paragraph(WidgetTester tester, String text) =>
    tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.text(text),
        matching: find.bySubtype<RichText>(),
      ),
    );

Widget _opener(void Function(BuildContext) open) => Builder(
  builder: (context) =>
      TextButton(onPressed: () => open(context), child: const Text('open')),
);

ModuleSceneFullscreen _scene() => ModuleSceneFullscreen(
  initial: parseModuleScene(
    r'{"$slim":"scene/1","width":3,"height":3,"ops":[],"status":"ready"}',
  )!,
  runCommand: (_) async => const api.RunModuleCommandResult(ok: true),
  title: 'life',
);

void main() {
  setUpAll(loadRealFonts);
  // The microphone's own hint goes first on a fresh device, so it counts as seen here.
  setUp(() => SharedPreferences.setMockInitialValues({micCueSeenKey: ''}));

  final views = <String, Widget>{
    'the module scene': _scene(),
    'the phone and web player': _opener(
      (context) => VideoFullscreenRoute().show(
        context,
        const SizedBox.expand(),
        () {},
        instant: true,
      ),
    ),
    'the desktop player': _opener(
      (context) => showDesktopVideoFullscreen(context, FakeVideoPlayer()),
    ),
  };
  for (final MapEntry(key: name, value: home) in views.entries) {
    testWidgets('$name draws the notice as ordinary text', (tester) async {
      await _pump(tester, const Size(1280, 720), home);
      if (find.text('open').evaluate().isNotEmpty) {
        await tester.tap(find.text('open'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }
      await _show(tester, ['Kiki']);

      final text = _paragraph(tester, 'Kiki joined').text as TextSpan;
      expect(text.style!.decoration, isNot(TextDecoration.underline));
      expect(text.style!.fontFamily, contains('IBM Plex Sans'));
      await _drain(tester);
    });
  }

  const long = 'Bartholomew Featherstonehaugh';
  for (final width in const [320.0, 390.0, 1280.0]) {
    for (final scale in const [1.0, 2.0]) {
      for (final (names, ending) in const [
        (['Bo', 'Maximilian Schneider'], ''),
        ([long, 'Maximilian Schneider'], ''),
        ([long, 'P1', 'P2', 'P3', 'P4'], ' and 4 others'),
      ]) {
        for (final verb in const ['joined', 'left']) {
          testWidgets('one run of text: $names $verb at $width x$scale', (
            tester,
          ) async {
            await _pump(
              tester,
              Size(width, 812),
              _fullscreen,
              textScale: scale,
            );
            await tester.pump(kArrivalSettle);
            await _show(tester, names);
            if (verb == 'left') {
              await tester.pump(kArrivalShown);
              await _show(tester, []);
              await tester.pump(kArrivalLeaveGrace);
              await tester.pump(AppMotion.base);
            }
            final pill = verb == 'left' ? _left : _joined;
            final said = _said(tester, pill);

            expect(said, endsWith('$ending $verb'));
            expect(said, contains(' and '));
            expect(_paragraph(tester, said).didExceedMaxLines, isFalse);
            expect(_paragraph(tester, said).textScaler.scale(10), 10 * scale);
            expect(
              tester.getRect(find.text(said)).right,
              lessThanOrEqualTo(tester.getRect(pill).right),
            );
            expect(tester.takeException(), isNull);
            await _drain(tester);
          });
        }
      }
    }
  }

  testWidgets('the picture goes before the name does', (tester) async {
    await _pump(
      tester,
      const Size(110, 844),
      const Scaffold(
        body: FullscreenHeaderTitle(noticeInline: true, title: Text('A')),
      ),
    );
    await _show(tester, ['Kiki']);

    expect(_said(tester, _joined), 'Kiki joined');
    expect(
      find.descendant(of: _joined, matching: find.text('K')),
      findsNothing,
    );
    await _drain(tester);
  });

  for (final (names, said) in const [
    (['Bartholomew', 'Bo', 'Cy', 'Di', 'Ed'], '5 joined'),
    (['Kiki', 'Maximilian'], '2 joined'),
  ]) {
    testWidgets('a header with no room for a name says $said', (tester) async {
      await _pump(
        tester,
        const Size(130, 844),
        const Scaffold(
          body: FullscreenHeaderTitle(noticeInline: true, title: Text('A')),
        ),
        textScale: 2,
      );
      await _show(tester, names);

      expect(_said(tester, _joined), said);
      expect(_paragraph(tester, said).didExceedMaxLines, isFalse);
      expect(_paragraph(tester, said).textScaler.scale(10), greaterThan(10));
      expect(tester.takeException(), isNull);
      await _drain(tester);
    });
  }

  for (final width in const [390.0, 1280.0]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('a game bar at $width names who joined at $scale', (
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
          textScale: scale,
        );
        await _show(tester, ['Kiki']);

        final bar = tester.getRect(_bar);
        final notice = tester.getRect(_joined);
        expect(notice.top, greaterThanOrEqualTo(bar.top));
        expect(notice.bottom, lessThanOrEqualTo(bar.bottom));
        expect(_said(tester, _joined), 'Kiki joined');
        expect(tester.takeException(), isNull);
        await _drain(tester);
      });
    }
  }

  testWidgets('a narrow header gives its title up to name who joined', (
    tester,
  ) async {
    await _pump(
      tester,
      const Size(390, 844),
      const Scaffold(
        body: Row(
          children: [
            Expanded(
              child: FullscreenHeaderTitle(
                noticeInline: true,
                title: Text(
                  'A long talk about something',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            SizedBox(width: AppSizes.rowTouch),
          ],
        ),
      ),
      textScale: 2,
    );
    await _show(tester, ['Kiki']);

    expect(_paragraph(tester, 'Kiki joined').didExceedMaxLines, isFalse);
    expect(tester.getSize(find.text('A long talk about something')).width, 0);

    await tester.pump(kArrivalShown);
    await tester.pump(AppMotion.base);
    expect(
      tester.getSize(find.text('A long talk about something')).width,
      greaterThan(0),
    );
    await _drain(tester);
  });

  testWidgets('a header row has one pill and the join wins it', (tester) async {
    await _pump(
      tester,
      const Size(1280, 720),
      Scaffold(
        body: WebAppHeader(
          title: 'Chess',
          playing: null,
          fullscreen: true,
          onBack: () {},
          onLeave: () {},
        ),
      ),
    );
    await tester.pump(kArrivalSettle);
    await _show(tester, ['Bo']);
    await tester.pump(kArrivalShown);
    await _show(tester, []);
    await tester.pump(kArrivalLeaveGrace - const Duration(seconds: 1));
    await _show(tester, ['Kiki']);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(AppMotion.base);

    expect(_joined, findsOneWidget);
    expect(_left, findsNothing);
    await _drain(tester);
  });

  testWidgets('a second pill leaves the first where it was', (tester) async {
    await _pump(tester, const Size(1280, 720), _fullscreen);
    await _show(tester, ['Bo']);
    await tester.pump(kArrivalShown);
    await _show(tester, []);
    await tester.pump(kArrivalLeaveGrace - const Duration(seconds: 1));
    await _show(tester, ['Bartholomew', 'Maximilian']);
    final before = tester.getRect(_joined);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 40));

    expect(_left, findsOneWidget);
    for (final element in _joined.evaluate()) {
      final box = element.renderObject! as RenderBox;
      expect(box.localToGlobal(Offset.zero), before.topLeft);
    }
    await _drain(tester);
  });

  testWidgets('the notice stays clear of a notch', (tester) async {
    await _pump(
      tester,
      const Size(390, 844),
      _fullscreen,
      padding: const EdgeInsets.only(top: 59),
    );
    await _show(tester, ['Kiki']);

    expect(
      tester.getRect(_joined).top,
      greaterThanOrEqualTo(59 + AppSpacing.s64),
    );
    await _drain(tester);
  });

  testWidgets('a folded dock shows no hint, and keeps it for later', (
    tester,
  ) async {
    await _pump(tester, const Size(390, 844), _fullscreen);
    await tester.pump();
    await tester.pump(dockHintDuration + const Duration(seconds: 1));

    expect(find.byKey(DockHintAnchor.bubbleKey), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(shareHintSeenKey), isNull);

    await tester.tapAt(const Offset(195, 400));
    await tester.pump(AppMotion.base);
    await tester.tap(find.byTooltip('Show controls'));
    for (var i = 0; i < 4; i++) {
      await tester.pump(AppMotion.base);
    }
    expect(find.text(shareHintText), findsOneWidget);
    await tester.pump(dockHintDuration);
    await _drain(tester);
  });
}
