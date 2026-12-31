// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a copied Discord server brings beside its messages: its sounds in the
/// soundboard and the settings, its emoji and stickers in the picker, and the
/// report's lines, on a phone and a desktop window in both themes. PNGs are
/// written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/providers/composer_panel.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_inline_picker.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_picker_panel.dart';
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker_grid.dart';
import 'package:slimm_app/src/features/voice/widgets/soundboard_button.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/move_server/move_server_harness.dart';
import '../support/async_wait.dart';
import '../support/fake_api.dart';
import '../support/space_screens.dart';
import '../ui_snapshot_support.dart';

const _phone = 'phone', _desktop = 'desktop';
const _sizes = {_phone: Size(390, 844), _desktop: Size(1280, 900)};

const _tokens = api.TokenPair(
  userId: 'user-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

const _soundNames = [
  'airhorn',
  'quack',
  'anguish-from-the-depths-of-hell',
  'ba dum tss',
  'Crickets',
  'WHATDIDYOUJUSTSAYABOUTMYTROMBONE',
  'golf clap',
  'sad violin 2',
  'the whole lobby laughing at once',
  'vine boom',
];

final _clips = [
  for (var i = 0; i < 160; i++)
    {
      'id': 'c$i',
      'name': i < 10 ? _soundNames[i] : '${_soundNames[i % 5]} $i',
      'emoji': i.isEven ? 'e${540 + i % 60}' : null,
      'duration_ms': 700 + 37 * i % 4800,
      'created_at': i,
      'volume': 0.5,
    },
];

final _emoji = [
  for (var i = 0; i < 600; i++)
    api.CustomEmoji(
      id: 'e$i',
      name: i < 540 ? 'emoji_$i' : 'wumpus_waves_hello_${i - 540}',
      uploaderId: null,
      createdAt: i,
    ),
];

late final List<Uint8List> _pictures;

/// A round face for an emoji and a taller, outlined figure for a sticker.
Future<Uint8List> _draw(int i) async {
  final isSticker = i >= 30;
  final color = HSLColor.fromAHSL(1, (i * 47) % 360, 0.7, 0.55).toColor();
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final body = isSticker
      ? RRect.fromLTRBR(14, 4, 50, 60, const Radius.circular(14))
      : RRect.fromLTRBR(4, 4, 60, 60, const Radius.circular(28));
  if (isSticker) {
    canvas.drawRRect(body.inflate(4), Paint()..color = Colors.white);
  }
  canvas.drawRRect(body, Paint()..color = color);
  final ink = Paint()..color = const Color(0xFF202020);
  canvas.drawCircle(const Offset(25, 26), 4, ink);
  canvas.drawCircle(const Offset(39, 26), 4, ink);
  canvas.drawArc(const Rect.fromLTWH(22, 30, 20, 16), 0, math.pi, true, ink);
  final image = await recorder.endRecording().toImage(64, 64);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

int _pictureOf(String id) {
  final i = int.parse(id.substring(1));
  return i < 540 ? i % 30 : 30 + i % 30;
}

Future<http.Response> _answer(http.Request request) async =>
    switch (request.url.path) {
      '/soundboard' => http.Response(
        jsonEncode(_clips),
        200,
        headers: const {'content-type': 'application/json'},
      ),
      _ => http.Response('{}', 404),
    };

/// Mounts [child], runs [open], and writes both themes as `copied-[name]-[size]`.
Future<void> _capture(
  WidgetTester tester,
  String name,
  String size,
  Widget child, {
  required Future<void> Function() open,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = _sizes[size]!;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      mockApiOverride(_answer),
      customEmojiProvider.overrideWith((ref) async => _emoji),
      customEmojiImageProvider.overrideWith(
        (ref, id) async => _pictures[_pictureOf(id)],
      ),
    ],
  );
  Widget build(String theme) => UncontrolledProviderScope(
    container: container,
    child: RepaintBoundary(
      key: snapshotBoundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: snapshotThemeData(theme),
        home: child,
      ),
    ),
  );
  await tester.pumpWidget(build('dark'));
  await pumpFrames(tester);
  await open();
  await _drawn(tester);
  await checkDarkThenLight(tester, build, (theme) async {
    await _drawn(tester);
    expect(tester.takeException(), isNull);
    await writeSnapshot(tester, 'copied-$name-$size-$theme');
  });
  // First, or a sync the page started asks again after the test is over.
  container.dispose();
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

/// Lets the pictures decode and the menus and themes finish moving.
Future<void> _drawn(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Finder get _field => find.byWidgetPredicate(
  (w) => w is AppInput && w.placeholder!.startsWith('Search'),
);

Widget _bottom(Widget child) => Scaffold(
  body: Align(
    alignment: Alignment.bottomCenter,
    child: Padding(padding: const EdgeInsets.all(AppSpacing.s16), child: child),
  ),
);

Widget _picker(String size) => size == _phone
    ? Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: ComposerInlinePicker(
            request: const ComposerPanelRequest(ComposerPanel.emoji),
            height: 336,
            showGifTab: true,
            onSelectEmoji: (_) {},
            onPickedGif: (_) {},
            onClose: () {},
          ),
        ),
      )
    : _bottom(
        ComposerPickerPanel(
          initialTab: ComposerPickerTab.emoji,
          onSelectEmoji: (_) {},
          onPickedGif: (_) {},
          onClose: () {},
        ),
      );

void main() {
  setUpAll(() async {
    await loadRealFonts();
    _pictures = [for (var i = 0; i < 60; i++) await _draw(i)];
  });

  for (final size in _sizes.keys) {
    testWidgets('the soundboard, $size', (tester) async {
      Future<void> open() async {
        await tester.tap(find.byTooltip('Soundboard'));
        await pumpFrames(tester, frames: 20);
      }

      final button = _bottom(const SoundboardButton(channelId: 'c1'));
      await _capture(tester, 'sounds', size, button, open: open);
      await _capture(
        tester,
        'sounds-search',
        size,
        button,
        open: () async {
          await open();
          await tester.enterText(_field, 'quack 1');
        },
      );
    });

    testWidgets('the clips in the settings, $size', (tester) async {
      await _capture(
        tester,
        'clips',
        size,
        const SoundboardScreen(),
        open: () async {},
      );
    });

    testWidgets('stickers among the emoji, $size', (tester) async {
      await _capture(
        tester,
        'emoji',
        size,
        _picker(size),
        open: () async {
          final cells = find.byWidgetPredicate(
            (w) => w is EmojiCell && w.emoji.token.startsWith(':emoji_'),
          );
          final first = cells.first;
          final cell = tester.getRect(first);
          final columns = [
            for (var i = 0; i < cells.evaluate().length; i++)
              tester.getTopLeft(cells.at(i)),
          ].where((at) => at.dy == cell.top).length;
          // Where the 540 emoji end and the stickers begin.
          Scrollable.of(tester.element(first)).position.jumpTo(
            540 / columns * (cell.height + AppSpacing.s4) - 120,
          );
        },
      );
      await _capture(
        tester,
        'emoji-search',
        size,
        _picker(size),
        open: () => tester.enterText(_field, 'Wumpus waves hello 3'),
      );
    });

    for (final brightness in Brightness.values) {
      testWidgets('the report, $size, ${brightness.name}', (tester) async {
        Map<String, dynamic> line(
          String kind,
          String subject,
          String detail, [
          int count = 1,
        ]) => {
          'kind': kind,
          'subject': subject,
          'detail': detail,
          'count': count,
        };
        await pumpMoveServer(
          tester,
          size: Size(_sizes[size]!.width, 1300),
          brightness: brightness,
          (world) => world.import = importJson('done', {
            'report': {
              'channels': 12,
              'messages': 48210,
              'people': 34,
              'seconds': 95,
              'differences': [
                line('emoji_copied', 'emoji', '540 came', 540),
                line('stickers_as_emoji', 'stickers', '60 copied as emoji', 60),
                line('sounds_copied', 'soundboard-sounds', '146 came', 146),
                line(
                  'emoji_left_out',
                  'Party_8',
                  'Discord does not have it any more',
                ),
                line(
                  'sticker_left_out',
                  'Wumpus waves hello',
                  'it is a Lottie animation, which cannot become an emoji',
                ),
                line(
                  'sound_left_out',
                  'the whole lobby laughing at once',
                  'Discord did not provide it yet; this server retries automatically',
                ),
                line('sound_renamed', 'quack', 'quack 2'),
                line('emoji_renamed', 'Pog', 'pog_2'),
                line('sticker_renamed', '\u{41e}\u{439} hey', 'hey'),
                line('emoji_limit_raised', 'emoji', 'from 300 to 600'),
              ],
            },
          }),
        );
        for (final group in [
          'Not copied',
          'Looks different',
          'Emoji, stickers and sounds',
        ]) {
          await tester.tap(find.text(group));
          await settle(tester);
        }
        expect(find.text('60 stickers copied as emoji'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await writeSnapshot(tester, 'copied-report-$size-${brightness.name}');
      });
    }
  }
}
