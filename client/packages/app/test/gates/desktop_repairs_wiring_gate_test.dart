// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Desktop repairs that hang on one line of startup code each, which no test of
/// the parts they connect would miss.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/source_gates.dart';

String _code(String path) => codeOnly(File(path).readAsStringSync());

void main() {
  test('the window shell gives the own-window share guard both its hooks', () {
    final shell = _code('lib/src/desktop/desktop_window_shell.dart');

    expect(
      shell,
      contains('beforeLeavingScreen: shareGuard.beforeLeavingScreen'),
    );
    expect(shell, contains('shareGuard.follow(container)'));
  });

  test('main names Linux notifications before the platform starts', () {
    final main = _code('lib/main.dart');

    final named = main.indexOf('LocalNotifications.nameLinuxNotifications()');
    expect(named, isNonNegative);
    expect(main.indexOf('startPlatform('), greaterThan(named));
  });

  test('main starts on the binding that repairs semantics updates', () {
    expect(_code('lib/main.dart'), contains('ensureAppBinding()'));
  });

  test('main lets a link show the window a Mac has hidden', () {
    expect(
      _code('lib/main.dart'),
      contains('bringForward: shell.raiseForLink'),
    );
  });
}
