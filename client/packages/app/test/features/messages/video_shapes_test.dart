// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Sizes players found, kept on the device for videos whose message has none.
library;

import 'dart:ui' show Size;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/messages/providers/video_shapes.dart';
import 'package:slimm_app/src/providers/providers.dart';

Future<VideoShapes> _open() async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await container.read(preferencesProvider.future);
  return container.read(videoShapesProvider);
}

Future<List<String>> _stored() async {
  await pumpEventQueue();
  final prefs = await SharedPreferences.getInstance();
  return prefs.getStringList(videoShapesKey) ?? const [];
}

void main() {
  test('a size is there again after a restart', () async {
    (await _open()).remember('${'a' * 40}1', const Size(1080, 1920));
    expect(await _stored(), hasLength(1));
    expect((await _open()).of('${'a' * 40}1'), const Size(1080, 1920));
  });

  test('two Spaces add to the same list', () async {
    final (one, two) = (await _open(), await _open());
    one.remember('one', const Size(100, 200));
    await _stored();
    two.remember('two', const Size(300, 200));
    expect(await _stored(), ['one 100 200', 'two 300 200']);
    expect(two.of('one'), const Size(100, 200));
  });

  test('the list stays short, and drops the oldest', () async {
    final shapes = await _open();
    for (var i = 0; i < 320; i++) {
      shapes.remember('v$i', Size(100, 100.0 + i));
    }
    final stored = await _stored();
    expect(stored, hasLength(300));
    expect(stored.last, 'v319 100 419');
    expect((await _open()).of('v0'), isNull);
  });

  test('a forgotten size is gone after a restart', () async {
    final shapes = await _open();
    shapes.remember('one', const Size(100, 200));
    shapes.remember('two', const Size(300, 200));
    await _stored();
    shapes.forget('one');
    expect(await _stored(), ['two 300 200']);
    expect(shapes.of('one'), isNull);
    shapes.remember('one', const Size(100, 200));
    expect(await _stored(), ['two 300 200', 'one 100 200']);
  });

  test('a damaged entry is passed over', () async {
    SharedPreferences.setMockInitialValues({
      videoShapesKey: ['', 'x', 'y 0 10', 'z 10 nan', 'good 90 160'],
    });
    final shapes = await _open();
    expect(shapes.of('good'), const Size(90, 160));
    expect(shapes.of('y'), isNull);
    expect(shapes.of('z'), isNull);
  });
}
