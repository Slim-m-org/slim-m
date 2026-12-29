// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The words on a call tile stay readable: over a picture while its person is
/// reconnecting, and a bot's name beside its tag at large text.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/banner_bytes.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/widgets/call_facts.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/features/voice/widgets/call_tile_badges.dart';
import 'package:slimm_app/src/features/voice/widgets/video_label_pill.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart' show loadRealFonts;
import '../screen_overlay/animated_gif.dart';

const _edge = Key('edge');

Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  String name = 'Ada',
  AppTokens tokens = AppTokens.dark,
  Uint8List? picture,
  CallPresence presence = CallPresence.live,
  bool isBot = false,
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        userProfileProvider('u-ada').overrideWith(
          (ref) async => api.UserProfile(
            id: 'u-ada',
            username: 'ada',
            displayName: name,
            createdAt: 0,
            profileColor: 1,
            callTile: api.CallTileGround.banner,
            bannerUpdatedAt: picture == null ? null : 1,
          ),
        ),
        bannerBytesProvider.overrideWith((ref, key) async => picture),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, tokens),
        home: Scaffold(
          body: Center(
            child: RepaintBoundary(
              key: _edge,
              child: CallParticipantTile(
                participant: VoiceParticipant(
                  identity: 'u-ada',
                  name: name,
                  isSpeaking: false,
                  isMuted: false,
                  isLocal: false,
                  isScreenSharing: false,
                  presence: presence,
                ),
                isBot: isBot,
                width: size.width,
                height: size.height,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
  }
  await tester.pump();
}

/// The best contrast any pixel of [words] has with the pill just left of it, as painted.
Future<double> _painted(WidgetTester tester, Finder words) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_edge),
  );
  final box = tester
      .getRect(words)
      .shift(-tester.getTopLeft(find.byKey(_edge)));
  late ByteData data;
  late int width;
  await tester.runAsync(() async {
    final image = await boundary.toImage();
    width = image.width;
    data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
  });
  Color at(int x, int y) {
    final i = (y * width + x) * 4;
    return Color.fromARGB(
      255,
      data.getUint8(i),
      data.getUint8(i + 1),
      data.getUint8(i + 2),
    );
  }

  final pill = at(box.left.toInt() - 2, box.center.dy.toInt());
  var best = 1.0;
  for (var x = box.left.ceil(); x < box.right.floor(); x++) {
    for (var y = box.top.ceil(); y < box.bottom.floor(); y++) {
      best = math.max(best, contrastRatio(at(x, y), pill));
    }
  }
  return best;
}

void main() {
  setUpAll(loadRealFonts);

  for (final (theme, tokens) in const [
    ('dark', AppTokens.dark),
    ('light', AppTokens.light),
    ('true black', AppTokens.trueBlack),
    ('mocha', AppTokens.mocha),
  ]) {
    for (final (ground, colour) in const [
      ('white', Color(0xFFFFFFFF)),
      ('grey', Color(0xFF808080)),
      ('black', Color(0xFF000000)),
    ]) {
      testWidgets('a reconnecting tile reads over $ground in $theme', (
        tester,
      ) async {
        await _pump(
          tester,
          size: const Size(320, 200),
          tokens: tokens,
          picture: animatedGif([colour]),
          presence: CallPresence.unconfirmed,
        );
        expect(find.byKey(videoLabelPillKey), findsNWidgets(2));
        for (final words in ['Ada', CallFact.reconnecting.word]) {
          expect(
            await _painted(tester, find.text(words)),
            greaterThanOrEqualTo(4.5),
            reason: words,
          );
        }
      });
    }
  }

  testWidgets('reconnecting still dims the face', (tester) async {
    await _pump(
      tester,
      size: const Size(320, 200),
      picture: animatedGif(const [Color(0xFF808080)]),
      presence: CallPresence.unconfirmed,
    );
    final dimmed = find.ancestor(
      of: find.byKey(callTileAvatarKey),
      matching: find.byWidgetPredicate(
        (w) => w is Opacity && w.opacity == unvouchedOpacity,
      ),
    );
    expect(dimmed, findsOne);
  });

  final tag = find.text('BOT');
  double shown(WidgetTester tester, String name) =>
      tester.getSize(find.text(name)).width;

  // The size of a tile in a call of six on a phone held sideways.
  const small = Size(116, 72);
  for (final name in const ['Benno', 'Dario of the long name']) {
    testWidgets('at 200 % a bot\'s tag gives way to "$name"', (tester) async {
      await _pump(
        tester,
        size: small,
        name: name,
        picture: animatedGif(const [Color(0xFF808080)]),
        isBot: true,
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      expect(tag, findsNothing);
      expect(shown(tester, name), greaterThan(72));
    });
  }

  testWidgets('with room a bot keeps its tag, beside a cut name too', (
    tester,
  ) async {
    for (final (size, scale) in const [
      (Size(320, 200), 2.0),
      (Size(320, 200), 1.0),
      (Size(144, 90), 1.0),
    ]) {
      const name = 'Dario of the very long name that goes on';
      await _pump(
        tester,
        size: size,
        name: name,
        isBot: true,
        textScale: scale,
      );
      expect(tag, findsOne, reason: '$size at $scale');
      expect(shown(tester, name), greaterThan(40 * scale));
    }
  });
}
