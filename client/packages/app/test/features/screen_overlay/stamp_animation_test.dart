// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An animated stamp baked for the overlay runner, through the real decoder
/// (decision 0121): a PNG per frame on the GIF's own clock, bounded in frames
/// and pixels, and held on the runner like any still.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/overlay_stamp_images.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/stamp_animation.dart';

import 'animated_gif.dart';
import 'overlay_rig.dart';

const _red = ui.Color(0xFFFF0000);
const _green = ui.Color(0xFF00FF00);
const _blue = ui.Color(0xFF0000FF);

const _ms100 = Duration(milliseconds: 100);

Future<(int, int)> _sizeOf(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final size = (image.width, image.height);
  image.dispose();
  codec.dispose();
  return size;
}

Future<List<ui.Color>> _colours(List<StampFrame> frames) async => [
  for (final frame in frames) await centreOf(frame.png),
];

List<StampFrame> _fakeFrames(int count) => [
  for (var i = 0; i < count; i++)
    (png: Uint8List.fromList([i]), duration: _ms100),
];

/// A runner that refuses the frame put under [refused].
class _Refusing extends FakeOverlay {
  _Refusing(this.refused);

  final String refused;

  @override
  Future<bool> putImage(String key, Uint8List png) async =>
      key != refused && await super.putImage(key, png);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('baking', () {
    test('each frame bakes to a PNG with its own picture and delay', () async {
      final frames = await bakeStampAnimation(
        animatedGif(const [_red, _green, _blue], width: 40, height: 20),
      );
      expect(await _colours(frames!), [_red, _green, _blue]);
      expect(frames.map((f) => f.duration), everyElement(_ms100));
      expect(await _sizeOf(frames.first.png), (40, 20));
    });

    test('a picture with one frame is a still, not an animation', () async {
      expect(await bakeStampAnimation(animatedGif(const [_red])), isNull);
    });

    test(
      'past the frame cap it keeps every other frame, each shown for both',
      () async {
        final frames = await bakeStampAnimation(
          animatedGif(const [_red, _green, _blue], frames: 8),
          maxFrames: 4,
        );
        expect(await _colours(frames!), [_red, _blue, _green, _red]);
        expect(
          frames.map((f) => f.duration),
          everyElement(const Duration(milliseconds: 200)),
        );
      },
    );

    test('frames that would pass the pixel budget bake smaller', () async {
      final frames = await bakeStampAnimation(
        animatedGif(const [_red, _green], frames: 4, width: 64, height: 32),
        maxPixels: 4 * 32 * 16,
      );
      expect(frames, hasLength(4));
      expect(await _sizeOf(frames!.first.png), (32, 16));
    });

    test('a frame that asks for no delay shows for 100 ms', () async {
      final frames = await bakeStampAnimation(
        animatedGif(const [_red, _green], delay: Duration.zero),
      );
      expect(frames!.map((f) => f.duration), everyElement(_ms100));
    });

    test('frames after the stamp has faded are not baked', () async {
      final frames = await bakeStampAnimation(
        animatedGif(
          const [_red, _green, _blue],
          frames: 6,
          delay: const Duration(seconds: 4),
        ),
      );
      expect(await _colours(frames!), [_red, _green, _blue]);
    });

    test('the frame shown follows the clock and loops', () {
      const durations = [_ms100, Duration(milliseconds: 300), _ms100];
      int at(int ms) => frameIndexAt(durations, Duration(milliseconds: ms));
      expect(
        [at(0), at(99), at(100), at(399), at(400), at(500)],
        [0, 0, 1, 1, 2, 0],
      );
    });
  });

  group('on the runner', () {
    test('every frame is put once, then named by the time shown', () async {
      final overlay = FakeOverlay();
      final images = OverlayStampImages(overlay);
      Future<List<StampFrame>?> bake() async => _fakeFrames(3);

      expect(images.frameAt('a:x', Duration.zero), isNull);
      expect(await images.ensureAnimation('a:x', bake), isTrue);
      expect(await images.ensureAnimation('a:x', bake), isTrue);
      expect(overlay.puts, ['a:x#0', 'a:x#1', 'a:x#2']);
      expect(images.frameAt('a:x', const Duration(milliseconds: 150)), 'a:x#1');
      expect(images.frameAt('a:x', const Duration(milliseconds: 350)), 'a:x#0');
    });

    test('a still has no animation and puts nothing', () async {
      final overlay = FakeOverlay();
      final images = OverlayStampImages(overlay);
      expect(await images.ensureAnimation('e:k', () async => null), isFalse);
      expect(overlay.puts, isEmpty);
      expect(images.frameAt('e:k', Duration.zero), isNull);
    });

    test('past three animations the oldest is dropped, every frame', () async {
      final overlay = FakeOverlay();
      final images = OverlayStampImages(overlay);
      for (var i = 0; i <= overlayAnimationsKept; i++) {
        await images.ensureAnimation('a:$i', () async => _fakeFrames(2));
      }
      expect(overlay.drops, ['a:0#0', 'a:0#1']);
      expect(images.frameAt('a:0', Duration.zero), isNull);
      expect(
        images.frameAt('a:$overlayAnimationsKept', Duration.zero),
        isNotNull,
      );
    });

    test('a refused frame takes back the ones put before it', () async {
      final overlay = _Refusing('a:x#2');
      final images = OverlayStampImages(overlay);
      expect(
        await images.ensureAnimation('a:x', () async => _fakeFrames(4)),
        isFalse,
      );
      expect(overlay.images, isEmpty);
      expect(images.frameAt('a:x', Duration.zero), isNull);
    });

    test('hiding the window forgets the animations with it', () async {
      final overlay = FakeOverlay();
      final images = OverlayStampImages(overlay);
      await images.ensureAnimation('a:x', () async => _fakeFrames(2));
      images.forget();
      expect(images.frameAt('a:x', Duration.zero), isNull);
      await images.ensureAnimation('a:x', () async => _fakeFrames(2));
      expect(overlay.puts.where((k) => k == 'a:x#0'), hasLength(2));
    });
  });
}
