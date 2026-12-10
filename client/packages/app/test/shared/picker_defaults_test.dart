// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which folder the first native file dialog opens in.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/picker_defaults.dart';

void main() {
  FirstPickDirectory windows({Future<String?> Function()? lookup}) =>
      FirstPickDirectory(
        enabled: true,
        lookup: lookup ?? () async => r'C:\Users\n\Downloads',
      );

  test(
    'the first dialog opens in the user folder, not the working dir',
    () async {
      String? seen = 'unset';
      await windows().run((start) async {
        seen = start;
        return 'file';
      });
      expect(seen, r'C:\Users\n\Downloads');
    },
  );

  test('after a pick the dialog is left to remember its own folder', () async {
    final first = windows();
    await first.run((start) async => 'file');
    String? seen = 'unset';
    await first.run((start) async {
      seen = start;
      return 'file';
    });
    expect(seen, isNull);
  });

  test('a cancelled dialog does not use up the starting folder', () async {
    final first = windows();
    await first.run<String>((start) async => null);
    String? seen;
    await first.run((start) async {
      seen = start;
      return 'file';
    });
    expect(seen, r'C:\Users\n\Downloads');
  });

  test('other platforms pass no folder and never look one up', () async {
    var looked = false;
    final picker = FirstPickDirectory(
      enabled: false,
      lookup: () async {
        looked = true;
        return '/home/n/Downloads';
      },
    );
    String? seen = 'unset';
    await picker.run((start) async {
      seen = start;
      return 'file';
    });
    expect(seen, isNull);
    expect(looked, isFalse);
  });

  test('a failing folder lookup still opens the dialog', () async {
    String? seen = 'unset';
    await windows(lookup: () async => throw StateError('no folder')).run((
      start,
    ) async {
      seen = start;
      return 'file';
    });
    expect(seen, isNull);
  });
}
