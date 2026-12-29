// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a call tile stands on: its owner's banner, a colour or the plain
/// surface, with the name and the speaking ring readable on each.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/banner_bytes.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/members/widgets/profile_banner.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/features/voice/widgets/video_label_pill.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

const _edge = Key('edge');
const _tile = Size(320, 200);

VoiceParticipant _ada({bool speaking = false}) => VoiceParticipant(
  identity: 'u-ada',
  name: 'Ada',
  isSpeaking: speaking,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
);

api.UserProfile _profile({
  api.CallTileGround? ground,
  int rgb = 0x336699,
  int? tileRgb,
  int? banner,
}) => api.UserProfile(
  id: 'u-ada',
  username: 'ada',
  displayName: 'Ada',
  createdAt: 0,
  profileColor: 1,
  profileColorRgb: rgb,
  callTile: ground,
  callTileRgb: tileRgb,
  bannerUpdatedAt: banner,
);

Widget _app(
  api.UserProfile profile, {
  AppTokens tokens = AppTokens.dark,
  bool speaking = false,
  Uint8List? picture,
  List<String>? asked,
}) => ProviderScope(
  overrides: [
    userProfileProvider('u-ada').overrideWith((ref) async => profile),
    bannerBytesProvider.overrideWith((ref, key) async {
      asked?.add(key.userId);
      return picture;
    }),
  ],
  child: MaterialApp(
    theme: buildTheme(Brightness.dark, tokens),
    home: Scaffold(
      body: Center(
        child: RepaintBoundary(
          key: _edge,
          child: CallParticipantTile(
            participant: _ada(speaking: speaking),
            width: _tile.width,
            height: _tile.height,
          ),
        ),
      ),
    ),
  ),
);

Future<void> _show(WidgetTester tester, Widget app) async {
  await tester.pumpWidget(app);
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
  }
  await tester.pump();
}

/// The colours the tile really paints, read back at the given points.
Future<List<Color>> _painted(WidgetTester tester, List<Offset> points) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_edge),
  );
  late ByteData data;
  late int width;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    width = image.width;
    data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
  });
  return [
    for (final p in points)
      () {
        final at = (p.dy.toInt() * width + p.dx.toInt()) * 4;
        return Color.fromARGB(
          data.getUint8(at + 3),
          data.getUint8(at),
          data.getUint8(at + 1),
          data.getUint8(at + 2),
        );
      }(),
  ];
}

Future<Uint8List> _flat(WidgetTester tester, Color colour) async {
  late Uint8List png;
  await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    Canvas(
      recorder,
    ).drawRect(const Rect.fromLTWH(0, 0, 1280, 427), Paint()..color = colour);
    final image = await recorder.endRecording().toImage(1280, 427);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    png = data!.buffer.asUint8List();
  });
  return png;
}

const _corner = Offset(24, 150);
const _leftEdge = Offset(1, 100);
const _palettes = {
  'light': AppTokens.light,
  'dark': AppTokens.dark,
  'trueBlack': AppTokens.trueBlack,
  'mocha': AppTokens.mocha,
  'soft': AppTokens.soft,
  'forest': AppTokens.forest,
  'halloween': AppTokens.halloween,
};

void main() {
  testWidgets('the speaking line shows over the tile, not under its fill', (
    tester,
  ) async {
    await _show(tester, _app(_profile(), speaking: true));
    final [edge] = await _painted(tester, const [_leftEdge]);
    expect(edge, AppTokens.dark.accent);
  });

  testWidgets('each choice fills the tile with what it names', (tester) async {
    const surface = Color(0xFF1F2226);
    for (final (ground, tileRgb, colour) in [
      // A server without the choice: the profile colour at full strength, as before.
      (null, null, const Color(0xFF336699)),
      (api.CallTileGround.color, null, const Color(0xFF336699)),
      (api.CallTileGround.color, 0xAA3311, const Color(0xFFAA3311)),
      (api.CallTileGround.plain, 0xAA3311, surface),
    ]) {
      await _show(tester, const SizedBox());
      await _show(tester, _app(_profile(ground: ground, tileRgb: tileRgb)));
      expect(
        (await _painted(tester, const [_corner])).single,
        colour,
        reason: '$ground $tileRgb',
      );
    }
  });

  testWidgets('without a picture the banner ground is the card\'s soft wash', (
    tester,
  ) async {
    await _show(
      tester,
      _app(_profile(ground: api.CallTileGround.banner, rgb: 0x3366FF)),
    );
    final [fill] = await _painted(tester, const [_corner]);
    expect(fill, isNot(const Color(0xFF3366FF)));
    expect(fill, isNot(AppTokens.dark.surfaceRaised));
    expect(fill.b, greaterThan(fill.r));
  });

  testWidgets('the banner picture fills the tile, and only that choice asks', (
    tester,
  ) async {
    final red = await _flat(tester, const Color(0xFFCC2211));
    for (final ground in [null, ...api.CallTileGround.values]) {
      final asked = <String>[];
      await _show(tester, const SizedBox());
      await _show(
        tester,
        _app(
          _profile(ground: ground, banner: 1),
          picture: red,
          asked: asked,
        ),
      );
      final [fill] = await _painted(tester, const [_corner]);
      final wanted = ground == api.CallTileGround.banner;
      expect(asked, wanted ? ['u-ada'] : isEmpty, reason: '$ground');
      expect(fill == const Color(0xFFCC2211), wanted, reason: '$ground');
      expect(
        find.byKey(videoLabelPillKey),
        wanted ? findsOneWidget : findsNothing,
      );
    }
  });

  testWidgets('the speaking line shows on a picture of its own colour', (
    tester,
  ) async {
    final picture = await _flat(tester, const Color(0xFFCC2211));
    await _show(
      tester,
      _app(
        _profile(ground: api.CallTileGround.banner, banner: 1),
        speaking: true,
        picture: picture,
      ),
    );
    final [edge] = await _painted(tester, const [_leftEdge]);
    expect(edge, AppTokens.dark.accent);
  });

  test('the name reads on every wash and on the pill over any picture', () {
    const colours = [
      0xFFFFFF, 0x000000, 0xF5E663, 0x00FFFF, 0xFF00FF, 0x808080, 0x1B1E22, //
      0x3366FF, 0xFF0000, 0x00FF00, 0x6B4B2A,
    ];
    for (final MapEntry(key: name, value: tokens) in _palettes.entries) {
      for (final rgb in colours) {
        final wash =
            (profileWashDecoration(
                      Color(0xFF000000 | rgb),
                      tokens.surfaceRaised,
                      tokens.textPrimary,
                    )
                    as BoxDecoration)
                .gradient!;
        for (final stop in wash.colors) {
          expect(
            contrastRatio(tokens.textPrimary, stop),
            greaterThanOrEqualTo(4.5),
            reason: '$name wash of ${rgb.toRadixString(16)}',
          );
        }
      }
      for (var grey = 0; grey <= 255; grey += 5) {
        final under = Color.fromARGB(255, grey, grey, grey);
        final pill = Color.alphaBlend(videoLabelPillColour(tokens), under);
        expect(
          contrastRatio(tokens.textPrimary, pill),
          greaterThanOrEqualTo(4.5),
          reason: '$name pill over grey $grey',
        );
      }
    }
  });

  testWidgets('a picture is decoded at the tile\'s size, once', (tester) async {
    final picture = await _flat(tester, const Color(0xFFCC2211));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    imageCache
      ..clear()
      ..clearLiveImages();
    Widget app({required bool speaking}) => _app(
      _profile(ground: api.CallTileGround.banner, banner: 1),
      picture: picture,
      speaking: speaking,
    );
    await _show(tester, app(speaking: false));
    final decoded = tester.widget<RawImage>(_rawImage).image!;
    expect(decoded.height, _tile.height);
    expect(imageCache.liveImageCount, 1);
    for (final speaking in [true, false, true]) {
      await _show(tester, app(speaking: speaking));
      expect(imageCache.liveImageCount, 1);
      expect(
        tester.widget<RawImage>(_rawImage).image!.isCloneOf(decoded),
        isTrue,
      );
    }
  });

  testWidgets('a gif behind a tile holds still while the window is away', (
    tester,
  ) async {
    final picture = await _flat(tester, const Color(0xFFCC2211));
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await _show(
      tester,
      _app(
        _profile(ground: api.CallTileGround.banner, banner: 1),
        picture: picture,
      ),
    );
    bool plays() => TickerMode.valuesOf(tester.element(_rawImage)).enabled;
    expect(plays(), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(plays(), isFalse);
  });
}

final _rawImage = find.byWidgetPredicate(
  (w) => w is RawImage && w.image != null,
);
