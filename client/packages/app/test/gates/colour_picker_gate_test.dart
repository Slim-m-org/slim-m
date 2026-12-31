// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The colour picker is opened only through `widgets/colour_picking.dart`, so
/// no caller can leave the recent colours out.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/source_gates.dart';

void main() {
  test('no code builds a colour picker of its own', () {
    final direct = RegExp(r'(?<!\w)AppColourPicker\(');
    final found = [
      for (final file in Directory(
        'lib',
      ).listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.dart') &&
            !file.path.endsWith('/widgets/colour_picking.dart') &&
            direct.hasMatch(codeOnly(file.readAsStringSync())))
          file.path,
    ];
    expect(found, isEmpty, reason: 'use pickAppColour');
  });
}
