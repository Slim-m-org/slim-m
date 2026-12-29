// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call comes back after a restart on every kind of screen, however long the checks take.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/accounts/providers/account_host.dart';
import 'package:slimm_app/src/features/accounts/providers/account_providers.dart';
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/voice/providers/call_restore.dart';
import 'package:slimm_app/src/features/voice/providers/transcription_notice.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_elsewhere.dart';
import 'package:slimm_app/src/features/voice/widgets/call_restore_gate.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_voice.dart';

const _question = 'Rejoin the call?';

class _SlowNotice implements TranscriptionNoticeActions {
  final read = Completer<void>();

  @override
  Future<bool> isDue() async => await dueNotice() != null;

  @override
  Future<TranscriptionNotice?> dueNotice() async {
    await read.future;
    return null;
  }

  @override
  Future<void> acknowledge() async {}
}

class _Rig {
  _Rig(this.tester, {required this.mobile});

  final bool mobile;

  final WidgetTester tester;
  final notice = _SlowNotice();
  final rejoins = <String>[];
  late final SharedPreferences prefs;
  late final ProviderContainer container;

  Future<void> start({required bool onScreen, AccountHost? host}) async {
    SharedPreferences.setMockInitialValues({
      callRestoreKey: CallToRestore(
        channelId: 'voice-1',
        userId: 'user-1',
        at: DateTime.now(),
        muted: false,
        restart: true,
      ).encode(),
    });
    prefs = await SharedPreferences.getInstance();
    container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(
          SessionStore(
            tokens: const TokenPair(
              userId: 'user-1',
              accessToken: 'access',
              refreshToken: 'refresh',
              accessExpiresAt: 0,
            ),
          ),
        ),
        preferencesProvider.overrideWith((ref) async => prefs),
        voiceControllerProvider.overrideWith(FakeVoiceController.new),
        restorableChannelProvider.overrideWithValue((_) async => 'Lounge'),
        voiceElsewhereCheckProvider.overrideWithValue((_) async => null),
        accountActiveProvider.overrideWith((ref) => onScreen),
        if (host != null) accountHostProvider.overrideWithValue(host),
        transcriptionNoticeActionsProvider.overrideWithValue(notice),
        mobileLifecycleHostProvider.overrideWithValue(mobile),
        callRestoreWatchProvider.overrideWithValue(null),
        rejoinRestoredCallProvider.overrideWithValue(
          (call) async => rejoins.add(call.channelId),
        ),
      ],
    );
    addTearDown(container.dispose);
  }

  Future<void> settle() async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> showGate() async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const CallRestoreGate(child: Scaffold(body: SizedBox())),
        ),
      ),
    );
    await settle();
  }

  Future<void> answerLate() async {
    await tester.pump(const Duration(seconds: 3));
    notice.read.complete();
    await settle();
  }
}

void _walk(WidgetTester tester, List<AppLifecycleState> states) {
  for (final state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
}

const _on = AppLifecycleState.resumed;
const _inactive = AppLifecycleState.inactive;
const _hidden = AppLifecycleState.hidden;

void main() {
  setUp(CallRestore.resetClosing);

  for (final (what, mobile, before, meanwhile) in [
    ('a phone in hand', true, [_on], <AppLifecycleState>[]),
    ('a phone with its shade down', true, [_on], [_inactive]),
    (
      'a phone locked and unlocked',
      true,
      [_on],
      [_inactive, _hidden, _inactive, _on],
    ),
    ('a phone that reports late', true, <AppLifecycleState>[], [_on]),
    ('an unfocused window', false, [_on], [_inactive]),
    ('a minimised window', false, [_on], [_inactive, _hidden]),
  ]) {
    testWidgets('$what gets its call back unasked', (tester) async {
      _walk(tester, before);
      final rig = _Rig(tester, mobile: mobile);
      await rig.start(onScreen: true);
      await rig.showGate();
      _walk(tester, meanwhile);
      await rig.answerLate();
      _walk(tester, [_on]);
      expect(rig.rejoins, ['voice-1']);
      expect(find.text(_question), findsNothing);
    });
  }

  testWidgets('a phone started in the background asks once it is opened', (
    tester,
  ) async {
    final rig = _Rig(tester, mobile: true);
    await rig.start(onScreen: true);
    await rig.showGate();
    await rig.answerLate();
    expect(rig.rejoins, isEmpty);
    _walk(tester, [_on]);
    await rig.settle();
    await tester.tap(find.byKey(callRestoreRejoinKey));
    await rig.settle();
    expect(rig.rejoins, ['voice-1']);
  });
}
