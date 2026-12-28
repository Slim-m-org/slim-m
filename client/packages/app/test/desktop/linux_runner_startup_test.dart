// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Linux runner shows its window even when Flutter never paints, and a failed
/// registration never activates an application whose startup did not run. The
/// process ends without the C exit handlers, which free the GL driver under a
/// raster thread that is still drawing. A widget is never destroyed in the middle
/// of a draw, where a channel handler can run.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_test_support/source_gates.dart';

void main() {
  final source = codeOnly(
    File('linux/runner/my_application.cc').readAsStringSync(),
  );

  test('a watchdog shows the window when no first frame arrives', () {
    expect(source, contains('g_timeout_add_seconds('));
    expect(source, contains('first_frame_watchdog_cb'));
    final watchdog = source.substring(
      source.indexOf('first_frame_watchdog_cb(gpointer'),
    );
    expect(
      watchdog.substring(0, watchdog.indexOf('}')),
      contains('gtk_widget_show'),
    );
  });

  test('the first frame cancels the watchdog', () {
    final start = source.indexOf('static void first_frame_cb');
    final body = source.substring(start, source.indexOf('}', start));
    expect(body, contains('g_source_remove'));
  });

  test('a failed registration exits instead of activating', () {
    final start = source.indexOf('g_application_register(');
    final branch = source.substring(
      start,
      source.indexOf('return TRUE;', start),
    );
    expect(branch, isNot(contains('my_application_activate')));
    expect(branch, contains('*exit_status = 1'));
  });

  test('the runner ends the process without the C exit handlers', () {
    final runner = codeOnly(
      File('linux/runner/main.cc').readAsStringSync(),
    ).replaceAll(RegExp(r'\s+'), ' ');
    final afterLoop = runner.substring(runner.indexOf('g_application_run('));
    expect(afterLoop, contains('_exit(status); }'));
    expect(afterLoop, isNot(matches(RegExp(r'\breturn\b'))));
  });

  test('the runner destroys widgets only through the draw guard', () {
    final direct = Directory('linux/runner')
        .listSync()
        .whereType<File>()
        .where((file) => file.path.endsWith('.cc'))
        .where((file) => !file.path.endsWith('/draw_destroy_guard.cc'))
        .where((file) {
          return codeOnly(
            file.readAsStringSync(),
          ).contains('gtk_widget_destroy(');
        })
        .map((file) => file.path);
    expect(direct, isEmpty, reason: 'use draw_destroy_guard_destroy');
  });

  test('the window guards are installed once GTK has started', () {
    final start = source.indexOf('static void my_application_startup');
    final body = source.substring(start, source.indexOf('\n}', start));
    final started = body.indexOf('->startup(application)');
    for (final guard in const [
      'gl_context_guard_install(fl_view_get_type())',
      'draw_destroy_guard_install()',
      'view_present_guard_install(fl_view_get_type())',
    ]) {
      expect(body.indexOf(guard), greaterThan(started), reason: guard);
    }
  });

  test('the key order guard has both of its halves', () {
    expect(source, contains('key_order_channel_register(self->messenger)'));
    expect(
      codeOnly(
        File('lib/src/desktop/platform_startup.dart').readAsStringSync(),
      ),
      contains('if (isLinuxHost) answerKeyOrder('),
    );
  });
}
