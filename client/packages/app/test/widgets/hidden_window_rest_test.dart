// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A minimised desktop window asks for no frames while somebody is talking.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_design_system/design_system.dart';

import '../desktop/support/desktop_shell_fixture.dart';
import '../desktop/support/fake_desktop_window_port.dart';

void main() {
  testWidgets('the speaking ring stops with the window and comes back', (
    tester,
  ) async {
    final port = FakeDesktopWindowPort();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          desktopWindowShellProvider.overrideWithValue(shellFor(port)),
          mobileLifecycleHostProvider.overrideWithValue(false),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          builder: appChromeBuilder,
          home: const Center(
            child: AppSpeakingRing(
              size: 40,
              color: Color(0xFF00AA00),
              child: SizedBox.square(dimension: 40),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isTrue);

    port.minimized = true;
    port.emit(DesktopWindowEventKind.minimize);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.binding.hasScheduledFrame, isFalse);

    port.minimized = false;
    port.emit(DesktopWindowEventKind.show);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isTrue);
  });
}
