// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  test('a drawer takes the sunken surface, not a generated shade', () {
    for (final (brightness, tokens) in [
      (Brightness.dark, AppTokens.dark),
      (Brightness.light, AppTokens.light),
      (Brightness.dark, AppTokens.halloween),
    ]) {
      final theme = buildTheme(brightness, tokens).drawerTheme;
      expect(theme.backgroundColor, tokens.surfaceSunken);
      expect(theme.surfaceTintColor, Colors.transparent);
    }
  });
}
