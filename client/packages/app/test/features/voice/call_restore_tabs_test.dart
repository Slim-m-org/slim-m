// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Two tabs of one browser share the record of the running call.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:slimm_app/src/features/voice/providers/call_restore.dart';

Future<void> _join(CallRestore tab, String channelId) =>
    tab.remember(channelId: channelId, userId: 'user-1', muted: false);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    CallRestore.resetClosing();
    SharedPreferences.setMockInitialValues({});
  });

  test('the call another tab took over keeps its record', () async {
    final prefs = await SharedPreferences.getInstance();
    final first = CallRestore(prefs);
    await _join(first, 'voice-1');
    await _join(CallRestore(prefs), 'voice-2');

    await first.forget('user-1');

    expect(CallRestore(prefs).peek('user-1')?.channelId, 'voice-2');
  });

  test('two tabs in one channel keep the record of the second', () async {
    final prefs = await SharedPreferences.getInstance();
    final first = CallRestore(prefs);
    await _join(first, 'voice-1');
    await _join(CallRestore(prefs), 'voice-1');

    await first.forget('user-1');

    expect(CallRestore(prefs).peek('user-1'), isNotNull);
  });

  test('a write made by another tab is read before forgetting', () async {
    final prefs = await SharedPreferences.getInstance();
    final first = CallRestore(prefs);
    await _join(first, 'voice-1');
    // Straight into the store, past this tab's cache, as a second tab does.
    await SharedPreferencesStorePlatform.instance.setValue(
      'String',
      'flutter.$callRestoreKey',
      CallToRestore(
        channelId: 'voice-2',
        userId: 'user-1',
        at: DateTime.now(),
        muted: false,
        tab: 'other',
      ).encode(),
    );

    await first.forget('user-1');
    await prefs.reload();

    expect(CallRestore(prefs).peek('user-1')?.channelId, 'voice-2');
  });

  test('a tab still forgets its own call', () async {
    final prefs = await SharedPreferences.getInstance();
    final tab = CallRestore(prefs);
    await _join(tab, 'voice-1');

    await tab.forget('user-1');

    expect(tab.peek('user-1'), isNull);
  });
}
