// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The gif of a link in a copied message plays like any other gif: by the
/// reader's setting, silent, in a loop, only while it is seen, and in a box
/// that has its size before the video is there.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/media_preferences.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_gif_player.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_video_player.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_view.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import 'attachment_video_fakes.dart';

const _link = 'https://klipy.com/gifs/a-cat-that-waves';
const _surface = Key('gif-surface');
const _player = ValueKey('attachment-menu-g1');
const _gif = api.Attachment(
  id: 'g1',
  filename: 'a-cat-that-waves.mp4',
  contentType: 'video/mp4',
  size: 400000,
  width: 960,
  height: 480,
  gif: api.AttachmentGif(link: _link),
);

class _Side {
  _Side() {
    addTearDown(() => container?.dispose());
  }

  ProviderContainer? container;
  final players = <FakePlayer>[];
  final source = ScriptedSource([Media('http://localhost:1/gif.mp4')]);
}

Future<void> _pump(
  WidgetTester tester,
  _Side side, {
  required GifAutoplay autoplay,
  ScrollController? scroll,
  api.Attachment attachment = _gif,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  SharedPreferences.setMockInitialValues({gifAutoplayKey: autoplay.name});
  final container = side.container ??= ProviderContainer(
    overrides: [
      preferencesProvider.overrideWith(
        (ref) => SharedPreferences.getInstance(),
      ),
      apiProvider.overrideWithValue(
        api.SlimmApi(baseUrl: Uri.parse('http://localhost:1')),
      ),
      attachmentVideoSourceProvider.overrideWithValue(() => side.source),
      attachmentPlayerProvider.overrideWithValue(() {
        side.players.add(FakePlayer());
        return side.players.last;
      }),
      attachmentVideoControllerProvider.overrideWithValue(
        (_) => FakeVideoController(),
      ),
      attachmentGifSurfaceProvider.overrideWithValue(
        (_) => const SizedBox.expand(key: _surface),
      ),
    ],
  );
  await container.read(gifAutoplayControllerProvider.notifier).restore();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: ListView(
            controller: scroll,
            children: [
              AttachmentView(attachment: attachment),
              const SizedBox(height: 2000),
            ],
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  testWidgets('it plays by itself, silent and in a loop', (tester) async {
    final side = _Side();
    await _pump(tester, side, autoplay: GifAutoplay.autoplay);

    final player = side.players.single;
    expect(player.plays, 1);
    expect(player.state.volume, 0);
    expect(player.playlistMode, PlaylistMode.loop);
    expect(find.byKey(_surface), findsOneWidget);
  });

  testWidgets('its box has its size before the video is there', (tester) async {
    final side = _Side();
    await _pump(tester, side, autoplay: GifAutoplay.autoplay);
    final size = tester.getSize(find.byKey(_surface));
    expect(size, gifFrameSize(_gif));
    expect(size, const Size(kInlineImageMax, kInlineImageMax / 2));

    final whole = tester.getSize(find.byKey(_player));
    await tester.pumpWidget(const SizedBox());
    final waiting = _Side();
    waiting.source.isHeld = true;
    await _pump(tester, waiting, autoplay: GifAutoplay.autoplay);
    expect(find.byKey(_surface), findsNothing);
    expect(tester.getSize(find.byKey(_player)), whole);
  });

  testWidgets('held from playing by itself it waits for a pointer or a tap', (
    tester,
  ) async {
    final side = _Side();
    await _pump(tester, side, autoplay: GifAutoplay.tapToPlay);
    final player = side.players.single;
    expect(player.autoplay, [false]);
    expect(player.plays, 0);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byKey(_surface)));
    await tester.pump();
    expect((player.plays, player.pauses), (1, 0));
    await mouse.moveTo(const Offset(790, 590));
    await tester.pump();
    expect((player.plays, player.pauses), (1, 1));

    await tester.tapAt(tester.getCenter(find.byKey(_surface)));
    await tester.pump();
    expect((player.plays, player.pauses), (2, 1));
  });

  testWidgets('it stops when the setting is turned off', (tester) async {
    final side = _Side();
    await _pump(tester, side, autoplay: GifAutoplay.autoplay);
    final setting = side.container!.read(
      gifAutoplayControllerProvider.notifier,
    );
    await setting.select(GifAutoplay.tapToPlay);
    await tester.pump();
    final player = side.players.single;
    expect((player.plays, player.pauses), (1, 1));
  });

  testWidgets('it holds still while the window is not in front', (
    tester,
  ) async {
    final side = _Side();
    await _pump(tester, side, autoplay: GifAutoplay.autoplay);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(side.players.single.pauses, 1);
    expect(find.byKey(_surface), findsOneWidget);
  });

  testWidgets('its player goes when it is scrolled away and comes back', (
    tester,
  ) async {
    final side = _Side();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await _pump(tester, side, autoplay: GifAutoplay.autoplay, scroll: scroll);
    final box = tester.getSize(find.byKey(_player)).height;

    // Still mounted, since the list keeps what is just outside.
    scroll.jumpTo(box + 20);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(_player, skipOffstage: false), findsOneWidget);
    expect(side.players.single.disposed, isTrue);

    scroll.jumpTo(0);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(side.players, hasLength(2));
    expect(side.players.last.plays, 1);
  });

  testWidgets('one that does not load says so and is tried again', (
    tester,
  ) async {
    final side = _Side();
    side.source.outcomes.insert(0, Exception('gone'));
    await _pump(tester, side, autoplay: GifAutoplay.autoplay);
    expect(find.text('Could not load'), findsOneWidget);
    expect(side.players.single.disposed, isTrue);
    await tester.tap(find.text('Retry'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(side.players.last.plays, 1);
  });

  testWidgets('a screen reader hears that it is a gif, and its name once', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, _Side(), autoplay: GifAutoplay.autoplay);
    expect(find.bySemanticsLabel(RegExp(r'\bGIF\b')), findsOneWidget);
    final said = <String>[];
    void read(SemanticsNode node) {
      said.add(node.label);
      node.visitChildren((child) {
        read(child);
        return true;
      });
    }

    read(tester.getSemantics(find.byKey(_player)));
    final whole = said.join(' ');
    expect(_gif.filename.allMatches(whole), hasLength(1), reason: whole);
    handle.dispose();
  });

  testWidgets('a small one that does not load has room for its retry', (
    tester,
  ) async {
    final side = _Side();
    side.source.outcomes.insert(0, Exception('gone'));
    const small = api.Attachment(
      id: 'g1',
      filename: 'a-cat-that-waves.mp4',
      contentType: 'video/mp4',
      size: 400000,
      width: 100,
      height: 60,
      gif: api.AttachmentGif(link: _link),
    );
    await _pump(
      tester,
      side,
      autoplay: GifAutoplay.autoplay,
      attachment: small,
    );
    final text = find.text('Could not load');
    // Drawn as large as it is laid out, not shrunk to fit.
    final drawn = tester.getRect(text).height;
    expect(drawn, moreOrLessEquals(tester.getSize(text).height));
  });
}
