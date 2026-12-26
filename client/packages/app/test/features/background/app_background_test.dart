// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The picture behind the app: preparing one, painting it once under the
/// panes, taking it away for high contrast, and letting its bitmap go.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/background/providers/background_image_store.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/background/widgets/app_background_host.dart';
import 'package:slimm_app/src/features/settings/providers/display_preferences.dart';
import 'package:slimm_app/src/features/settings/providers/theme_pictures.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

Uint8List get _forest =>
    File('test/fixtures/background_forest.png').readAsBytesSync();

const _kept = KeptPicture('forest');
const _layer = Key('app_background_layer');

ThemeSlot _pictured([
  ThemePicture treatment = const ThemePicture(
    dim: 0.7,
    vignette: true,
    blur: 0,
  ),
]) => ThemeSlot(
  source: const MineThemeSource('m1'),
  document: builtInDocument(AppThemeChoice.dark).copyWith(picture: treatment),
  picture: _kept,
);

Future<Uint8List> _widePng(int w, int h) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = const Color(0xFF336644),
  );
  final image = await rec.endRecording().toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// One that no format makes small.
Future<Uint8List> _noisyPng(int w, int h) async {
  final random = math.Random(7);
  final buffer = await ui.ImmutableBuffer.fromUint8List(
    Uint8List.fromList([
      for (var i = 0; i < w * h; i++) ...[
        for (var c = 0; c < 3; c++) random.nextInt(256),
        255,
      ],
    ]),
  );
  final codec = await ui.ImageDescriptor.raw(
    buffer,
    width: w,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  ).instantiateCodec();
  final image = (await codec.getNextFrame()).image;
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<ProviderContainer> _container() async {
  final store = MemoryBackgroundImageStore();
  await store.write('forest', _forest);
  final container = ProviderContainer(
    overrides: [backgroundImageStoreProvider.overrideWithValue(store)],
  );
  addTearDown(container.dispose);
  return container;
}

/// Decodes the picture and keeps it, as the mounted host does by watching it.
Future<AppPicture?> _decoded(ProviderContainer c) {
  c.listen(appPictureProvider(_kept), (_, _) {});
  return c.read(appPictureProvider(_kept).future);
}

Future<void> _wear(ProviderContainer c, ThemeSlot slot) =>
    c.read(themeSelectionProvider.notifier).pick(slot, replacingDefault: true);

/// Holds back the picture called 'slow'.
class _SlowStore extends MemoryBackgroundImageStore {
  final gate = Completer<void>();

  @override
  Future<Uint8List?> read(String name) async {
    if (name == 'slow') await gate.future;
    return super.read(name);
  }
}

class _Probe extends StatefulWidget {
  const _Probe([this.builds]);

  final List<int>? builds;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  Widget build(BuildContext context) {
    widget.builds?.add(identityHashCode(this));
    return Text(
      AppBackgroundScope.paneColor(context, Colors.red).a.toStringAsFixed(2),
      textDirection: TextDirection.ltr,
    );
  }
}

Widget _host(ProviderContainer c, Widget child) => UncontrolledProviderScope(
  container: c,
  child: MaterialApp(
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    home: AppBackgroundHost(child: child),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a chosen picture is measured, and shrunk to 2560', () async {
    final forest = (await prepareThemePicture(_forest))!;
    expect(
      forest.range.lightest.computeLuminance(),
      greaterThan(forest.range.darkest.computeLuminance()),
    );
    final wide = (await prepareThemePicture(await _widePng(3600, 900)))!;
    final codec = await ui.instantiateImageCodec(wide.bytes);
    final image = (await codec.getNextFrame()).image;
    expect((image.width, image.height), (themePictureMaxSide, 640));
  });

  test('bytes that are not a picture are refused', () async {
    expect(await prepareThemePicture(Uint8List.fromList([1, 2, 3])), isNull);
  });

  test('a picture over the limit is shrunk before it is shared', () async {
    final large = await _noisyPng(1200, 800);
    expect(large.length, greaterThan(1 << 20));
    final small = await shareableThemePicture(large, maxBytes: 1 << 20);
    expect(small!.length, lessThanOrEqualTo(1 << 20));
    final fits = await _widePng(64, 64);
    expect(await shareableThemePicture(fits, maxBytes: 1 << 20), same(fits));
  });

  test('a picture nobody shows lets its bitmap go', () async {
    final c = await _container();
    final held = c.listen(appPictureProvider(_kept), (_, _) {});
    final image = (await c.read(appPictureProvider(_kept).future))!.image;
    expect(image.debugDisposed, isFalse);
    held.close();
    await pumpEventQueue();
    expect(image.debugDisposed, isTrue);
  });

  testWidgets('panes stay opaque with no picture', (tester) async {
    final c = await _container();
    await tester.pumpWidget(_host(c, const _Probe()));
    expect(find.text('1.00'), findsOneWidget);
    expect(find.byKey(_layer), findsNothing);
  });

  testWidgets('one layer under the panes, gone with high contrast', (
    tester,
  ) async {
    final c = await _container();
    await _wear(c, _pictured());
    await tester.runAsync(() => _decoded(c));
    await tester.pumpWidget(_host(c, const _Probe()));
    await tester.pump();
    expect(find.byKey(_layer), findsOneWidget);
    expect(find.text(kBackgroundPaneAlpha.toStringAsFixed(2)), findsOneWidget);

    await c.read(highContrastControllerProvider.notifier).select(true);
    await tester.pump();
    expect(find.byKey(_layer), findsNothing);
    expect(find.text('1.00'), findsOneWidget);
  });

  testWidgets('a picture coming and going keeps the state below', (
    tester,
  ) async {
    final c = await _container();
    final builds = <int>[];
    await tester.pumpWidget(_host(c, _Probe(builds)));
    await tester.runAsync(() => _decoded(c));
    await _wear(c, _pictured());
    await tester.pump();
    await tester.pump();
    expect(find.byKey(_layer), findsOneWidget);
    await _wear(c, const ThemeSlot.plainDark());
    await tester.pump();
    expect(find.byKey(_layer), findsNothing);
    expect(builds.toSet(), hasLength(1));
  });

  testWidgets('the last picture stays until the next one is decoded', (
    tester,
  ) async {
    final store = _SlowStore();
    await store.write('forest', _forest);
    await store.write('slow', _forest);
    final c = ProviderContainer(
      overrides: [backgroundImageStoreProvider.overrideWithValue(store)],
    );
    addTearDown(c.dispose);
    // Decoding only ends outside the fake clock, so each load starts there.
    Future<ProviderSubscription<Object?>> begin(
      ThemePictureRef picture,
    ) async => (await tester.runAsync(
      () async => c.listen(appPictureProvider(picture), (_, _) {}),
    ))!;
    Future<void> loaded(ThemePictureRef picture) =>
        tester.runAsync(() => c.read(appPictureProvider(picture).future));

    await _wear(c, _pictured());
    final first = await begin(_kept);
    await loaded(_kept);
    await tester.pumpWidget(_host(c, const _Probe()));
    await tester.pump();
    first.close();
    AppBackgroundPainter painted() =>
        tester.widget<CustomPaint>(find.byKey(_layer)).painter!
            as AppBackgroundPainter;
    final before = painted().image;

    const slow = KeptPicture('slow');
    final second = await begin(slow);
    final next = _pictured();
    await _wear(
      c,
      ThemeSlot(source: next.source, document: next.document, picture: slow),
    );
    for (var i = 0; i < 3; i++) {
      await tester.pump();
      expect(painted().image, same(before));
      expect(before.debugDisposed, isFalse);
    }

    await tester.runAsync(() async => store.gate.complete());
    await loaded(slow);
    await tester.pump();
    await tester.pump();
    second.close();
    expect(painted().image, isNot(same(before)));
    expect(before.debugDisposed, isTrue, reason: 'only one is held');

    await _wear(c, const ThemeSlot.plainDark());
    await tester.pump();
    expect(find.byKey(_layer), findsNothing);
  });

  testWidgets('the picture is never paler than its text allows', (
    tester,
  ) async {
    final c = await _container();
    await _wear(
      c,
      _pictured(const ThemePicture(dim: 0, vignette: false, blur: 0)),
    );
    final picture = (await tester.runAsync(() => _decoded(c)))!;
    await tester.pumpWidget(_host(c, const _Probe()));
    await tester.pump();
    final layer = tester.widget<AppBackgroundLayer>(
      find.byWidgetPredicate(
        (w) => w is AppBackgroundLayer && w.base == AppTokens.dark.surfaceBase,
      ),
    );
    expect(
      layer.style.dim,
      minimumBackgroundDim(AppTokens.dark, picture.range),
    );
  });
}
