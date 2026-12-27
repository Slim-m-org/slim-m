// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every portal goes through [AppOverlayPortal]: a bare one that shares a row
/// with another is missing from the tree a desktop screen reader walks.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/source_gates.dart';

void main() {
  test('no code builds an OverlayPortal of its own', () {
    final bare = RegExp(r'(?<!\w)OverlayPortal(\.\w+)?\(');
    final found = [
      for (final root in const ['lib', '../design_system/lib'])
        for (final file in Directory(
          root,
        ).listSync(recursive: true).whereType<File>())
          if (file.path.endsWith('.dart') &&
              !file.path.endsWith('/surfaces/overlay_portal.dart') &&
              bare.hasMatch(codeOnly(file.readAsStringSync())))
            file.path,
    ];
    expect(found, isEmpty, reason: 'use AppOverlayPortal');
  });
}
