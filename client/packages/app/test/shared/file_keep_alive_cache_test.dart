// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Files kept in memory are bounded by what they weigh, less on a phone.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/providers/cache_for.dart';

const _mb = 1024 * 1024;

/// A cache of 4 MB, 2 on a phone, and the files read through it.
class _Files {
  final cache = FileKeepAliveCache(desktopMb: 4, phoneMb: 2);
  final container = ProviderContainer();
  final loads = <int>[];

  late final provider = FutureProvider.autoDispose.family<Uint8List?, int>((
    ref,
    kb,
  ) {
    return cache.file(
      ref,
      kb,
      name: 'file-$kb',
      load: () async {
        loads.add(kb);
        if (kb < 0) throw StateError('no such file');
        return kb == 0 ? null : Uint8List(kb * 1024);
      },
    );
  });

  /// Reads a file of [kb] KB the way a row scrolling past does.
  Future<void> look(int kb) async {
    final seen = container.listen(provider(kb), (_, _) {});
    try {
      await container.read(provider(kb).future);
    } on StateError {
      cache.release(kb);
    }
    seen.close();
    await Future<void>.delayed(Duration.zero);
  }
}

Future<_Files> _looked(List<int> sizes) async {
  final files = _Files();
  addTearDown(files.container.dispose);
  for (final kb in sizes) {
    await files.look(kb);
  }
  return files;
}

void main() {
  void desktop() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  }

  test('many small files stay where a few large ones do not', () async {
    desktop();
    final small = await _looked([for (var kb = 1; kb <= 60; kb++) kb]);
    await small.look(1);
    expect(small.loads, hasLength(60));

    final large = await _looked([1500, 1501, 1502]);
    expect(large.cache.heldBytes, lessThanOrEqualTo(4 * _mb));
    await large.look(1502);
    expect(large.loads, [1500, 1501, 1502]);
    await large.look(1500);
    expect(large.loads, [1500, 1501, 1502, 1500]);
  });

  test('a phone keeps less', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final files = await _looked([1000, 1001, 1002]);
    expect(files.cache.heldBytes, lessThanOrEqualTo(2 * _mb));
    await files.look(1000);
    expect(files.loads, [1000, 1001, 1002, 1000]);
  });

  test('the newest file is kept even alone past the limit', () async {
    desktop();
    final files = await _looked([100, 5000]);
    await files.look(5000);
    expect(files.loads, [100, 5000]);
    expect(files.cache.heldBytes, 5000 * 1024);
  });

  test('a file looked at again is the last to go', () async {
    desktop();
    final files = await _looked([1500, 1501]);
    await files.look(1500);
    await files.look(1502);
    await files.look(1500);
    expect(files.loads, [1500, 1501, 1502]);
  });

  test('no picture weighs nothing, and a failure is not kept', () async {
    desktop();
    final files = await _looked([0, -1]);
    expect(files.cache.heldBytes, 0);
    await files.look(0);
    await files.look(-1);
    expect(files.loads, [0, -1, -1]);
  });
}
