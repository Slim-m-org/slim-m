// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An animated stamp plays on the sharer's own screen (decision 0121), not
/// only on viewers' tiles: the overlay runner is handed every frame and the
/// draw frames walk through them on the GIF's own clock.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/overlay_marks.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/stamp_images.dart';
import 'package:slimm_platform/platform.dart';

import 'animated_gif.dart';
import 'overlay_rig.dart';
import 'stamp_frames.dart';

const _red = ui.Color(0xFFFF0000);
const _green = ui.Color(0xFF00FF00);
const _blue = ui.Color(0xFF0000FF);
const _yellow = ui.Color(0xFFFFFF00);

StampImageCache _serving(Uint8List gif) => StampImageCache(
  fetchStill: (_) async => gif,
  fetchOriginal: (_) async => gif,
  customEmojiBytes: (_) async => gif,
  customIndex: () => const {'spin': 'emoji-1'},
);

Set<String> _paintedKeys(FakeOverlay overlay) => {
  for (final draw in overlay.draws)
    for (final stamp in draw.whereType<OverlayStamp>()) stamp.image,
};

/// Waits, on the real clock and well inside a stamp's life, until the runner was told to paint [count] different stamp pictures.
Future<void> _untilPainted(FakeOverlay overlay, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 6));
  while (_paintedKeys(overlay).length < count &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

/// The colours of the stamp pictures the runner was told to paint.
Future<Set<ui.Color>> _paintedColours(FakeOverlay overlay) async => {
  for (final key in _paintedKeys(overlay)) await centreOf(overlay.images[key]!),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an animated picture stamp moves on the sharer\'s overlay', () async {
    final rig = OverlayRig(
      stampImages: _serving(animatedGif(const [_red, _green, _blue, _yellow])),
    );
    addTearDown(rig.container.dispose);
    await pumpEventQueue();

    rig.stamp(attachment: 'spin-gif', animated: true);
    await _untilPainted(rig.overlay, 5);

    expect(await _paintedColours(rig.overlay), {_red, _green, _blue, _yellow});
  });

  test('an animated custom emoji stamp moves on it too', () async {
    final rig = OverlayRig(
      stampImages: _serving(animatedGif(const [_red, _green])),
    );
    addTearDown(rig.container.dispose);
    await pumpEventQueue();

    rig.stamp(emoji: ':spin:');
    await _untilPainted(rig.overlay, 3);

    expect(await _paintedColours(rig.overlay), {_red, _green});
  });

  test('with reduced motion it keeps its still frame', () async {
    final overlay = FakeOverlay();
    final stamps = _serving(animatedGif(const [_red, _green]));
    final marks = OverlayMarks(
      overlay,
      clock: DateTime.now,
      stamps: () => stamps,
      reduceMotion: () => true,
    );
    addTearDown(marks.dispose);

    marks.add(stampFrame(attachment: 'spin-gif', animated: true));
    await _untilPainted(overlay, 1);
    await Future<void>.delayed(const Duration(milliseconds: 500));

    expect(_paintedKeys(overlay), {'a:spin-gif'});
    expect(overlay.puts, ['a:spin-gif']);
  });
}
