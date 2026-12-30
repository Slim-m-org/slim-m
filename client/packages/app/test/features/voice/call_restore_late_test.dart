// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call that comes back after a restart waits on checks first; what happened meanwhile decides whether it still does.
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
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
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

final _putAway = StateProvider<bool>((ref) => false);

class _Rig {
  _Rig(this.tester);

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
        phonePutAwayProvider.overrideWith((ref) => ref.watch(_putAway)),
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

  void putAway(bool away) => container.read(_putAway.notifier).state = away;

  Future<void> answerLate() async {
    await tester.pump(const Duration(seconds: 3));
    notice.read.complete();
    await settle();
  }

  bool get stillOnOffer => prefs.getString(callRestoreKey) != null;
}

void main() {
  setUp(CallRestore.resetClosing);

  testWidgets('a call comes back however long the checks took', (tester) async {
    final rig = _Rig(tester);
    await rig.start(onScreen: true);
    await rig.showGate();
    await rig.answerLate();
    expect(rig.rejoins, ['voice-1']);
    expect(find.text(_question), findsNothing);
  });

  testWidgets('a phone put away meanwhile is asked first', (tester) async {
    final rig = _Rig(tester);
    await rig.start(onScreen: true);
    await rig.showGate();
    rig.putAway(true);
    await rig.answerLate();
    expect(rig.rejoins, isEmpty);

    rig.putAway(false);
    await rig.settle();
    expect(find.text(_question), findsOneWidget);
    await tester.tap(find.byKey(callRestoreRejoinKey));
    await rig.settle();
    expect(rig.rejoins, ['voice-1']);
  });

  group('a Space out of view', () {
    Future<void> restoring(_Rig rig, void Function() meanwhile) async {
      unawaited(rig.container.read(offScreenCallRestoreProvider)());
      await rig.settle();
      meanwhile();
      await rig.answerLate();
    }

    testWidgets('gets its call back', (tester) async {
      final rig = _Rig(tester);
      await rig.start(onScreen: false);
      await restoring(rig, () {});
      expect(rig.rejoins, ['voice-1']);
      expect(rig.stillOnOffer, isFalse);
    });

    testWidgets('keeps the offer when it was opened meanwhile', (tester) async {
      final rig = _Rig(tester);
      await rig.start(onScreen: false);
      await restoring(
        rig,
        () => rig.container.read(accountActiveProvider.notifier).state = true,
      );
      expect(rig.rejoins, isEmpty);
      expect(rig.stillOnOffer, isTrue);
    });

    testWidgets('keeps the offer when the phone was put away', (tester) async {
      final rig = _Rig(tester);
      await rig.start(onScreen: false);
      await restoring(rig, () => rig.putAway(true));
      expect(rig.rejoins, isEmpty);
      expect(rig.stillOnOffer, isTrue);
    });

    testWidgets('ends no call begun in another Space meanwhile', (
      tester,
    ) async {
      final host = AccountHost(
        store: AccountStore(InMemoryKeyStore()),
        createContainer: (_) => throw UnimplementedError(),
        startServices: (_) async {},
        onActivate: (_) async {},
        readSession: (_) async => true,
        signOutRuntime: (_, {deleteTrial = false}) async => true,
      );
      addTearDown(host.dispose);
      AccountSlot slot() =>
          AccountSlot(chooseServer: (_, _) => throw UnimplementedError());
      final other = ProviderContainer();
      addTearDown(other.dispose);
      final rig = _Rig(tester);
      await rig.start(onScreen: false, host: host);
      host.adoptFirst(rig.container, slot());
      final there = host.adoptFirst(other, slot());
      await restoring(rig, () => there.inCall = true);
      expect(rig.rejoins, isEmpty);
      expect(rig.stillOnOffer, isTrue);
    });
  });
}
