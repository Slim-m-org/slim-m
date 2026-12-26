// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The compiled what's-new entries and the asset's, checked as one list.
/// Reads the shipped asset, so it runs on the VM only.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/whats_new/providers/older_whats_new_provider.dart';
import 'package:slimm_app/src/whats_new/whats_new_content.dart';

import '../support/older_whats_new.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the app loads exactly the entries of the asset file', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final loaded = await container.read(olderWhatsNewProvider.future);

    expect(
      [for (final e in loaded) (e.version, e.headline, e.points.length)],
      [
        for (final e in olderWhatsNewFromDisk())
          (e.version, e.headline, e.points.length),
      ],
    );
  });

  group('whats-new assembly', () {
    // Guards the archive split (the compiled files plus the JSON asset) against a move that drops, duplicates, or reorders an entry.
    test('every entry sorts strictly after the one before it', () {
      final entries = allWhatsNewEntries();
      for (var i = 1; i < entries.length; i++) {
        final previous = entries[i - 1].version;
        final current = entries[i].version;
        expect(
          compareVersions(current, previous),
          greaterThan(0),
          reason:
              'entry $current at index $i must sort strictly after $previous; '
              'this fails on a duplicated version, a version out of order, '
              'or the same entry appearing in two of the split files',
        );
      }
    });

    test('has every entry from the asset and the compiled files', () {
      // Bump alongside every new entry; a move across the archive split must never change this on its own.
      expect(allWhatsNewEntries().length, 142);
    });

    test('keeps everything from 0.150.0 on compiled, and nothing older', () {
      expect(recentWhatsNewEntries.first.version, '0.150.0');
      expect(
        compareVersions(olderWhatsNewFromDisk().last.version, '0.150.0'),
        lessThan(0),
      );
    });
  });
}
