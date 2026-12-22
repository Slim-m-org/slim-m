// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The consent prompt drawn beside the routed page, as the app mounts it: Escape reaches it and nothing under it, and all the app's chrome steps aside for picture-in-picture.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/call_audio_ask.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart'
    show FeedKind;
import 'package:slimm_app/src/features/voice/providers/picture_in_picture.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/call_audio_prompt.dart';
import 'package:slimm_app/src/features/voice/widgets/picture_in_picture_gate.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/fake_sync.dart';
import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart' show FakeSession;

const _tokens = api.TokenPair(
  userId: 'me',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 4102444800000,
);

final _floating = StateProvider<bool>((ref) => false);

Map<String, dynamic> _asking() => {
  'module_id': 'transcript',
  'module_name': 'Transcript',
  'purpose': 'Writes down what is said.',
  'keeps': 'The text, for 30 days.',
  'status': 'asking',
  'asked_by': 'asker',
  'included': ['asker'],
  'pending': ['me'],
  'expires_at_ms': DateTime.now().millisecondsSinceEpoch + 60000,
  'full': false,
};

class _Rig {
  _Rig(this.container, this.requests, this.events);

  final ProviderContainer container;
  final List<String> requests;
  final StreamController<api.ServerEvent> events;

  int get declines => requests.where((r) => r.contains('decline')).length;
}

/// The prompt as a sibling of the routed page, the way `appChromeBuilder` mounts it.
Future<_Rig> _pump(
  WidgetTester tester, {
  FocusNode? pageField,
  bool appChrome = false,
  VoidCallback? onMute,
}) async {
  tester.view.physicalSize = const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final requests = <String>[];
  final container = ProviderContainer(
    overrides: [
      liveEventsProvider.overrideWithValue(events.stream),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      voiceControllerProvider.overrideWith(
        (ref) => FakeVoiceController(ref, session: FakeSession()),
      ),
      voiceFlagsProvider.overrideWithValue(const VoiceFlags(channelId: 'c1')),
      userProfileProvider.overrideWith((ref, id) async => null),
      pictureInPictureFeedProvider.overrideWith(
        (ref) => ref.watch(_floating)
            ? (identity: 'u', name: 'U', kind: FeedKind.screenShare)
            : null,
      ),
      apiProvider.overrideWith((ref) {
        final client = testApi((request) async {
          requests.add('${request.method} ${request.url.path}');
          return http.Response(
            jsonEncode({'session': _asking(), 'startable': <Object>[]}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }, session: api.SessionStore(tokens: _tokens));
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  addTearDown(container.dispose);
  container.read(sessionProvider).set(_tokens);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        builder: appChrome
            ? appChromeBuilder
            : (context, page) =>
                  Stack(children: [page!, const CallAudioPrompt()]),
        home: CallbackShortcuts(
          bindings: {
            if (onMute != null)
              const SingleActivator(LogicalKeyboardKey.keyM, control: true):
                  onMute,
          },
          child: Scaffold(
            body: Center(
              child: pageField == null
                  ? TextButton(
                      autofocus: true,
                      onPressed: () {},
                      child: const Text('page'),
                    )
                  : TextField(focusNode: pageField),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return _Rig(container, requests, events);
}

void main() {
  testWidgets('Escape works with the prompt beside a focused page', (
    tester,
  ) async {
    final rig = await _pump(tester);
    final before = rig.requests.length;

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(CallAudioPrompt.cardKey), findsNothing);
    expect(rig.requests.length, before, reason: 'nothing was sent');
  });

  testWidgets('a page shortcut still fires while the prompt is up', (
    tester,
  ) async {
    var muted = 0;
    await _pump(tester, onMute: () => muted++);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

    expect(muted, 1);
    expect(find.byKey(CallAudioPrompt.cardKey), findsOneWidget);
  });

  testWidgets('Escape works again after the person leaves a text field', (
    tester,
  ) async {
    final field = FocusNode();
    addTearDown(field.dispose);
    await _pump(tester, pageField: field);
    field.requestFocus();
    await tester.pump();
    field.unfocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(CallAudioPrompt.cardKey), findsNothing);
  });

  testWidgets('Escape stays with a field the person is typing in', (
    tester,
  ) async {
    final field = FocusNode();
    addTearDown(field.dispose);
    await _pump(tester, pageField: field);
    field.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byKey(CallAudioPrompt.cardKey), findsOneWidget);
  });

  for (final promptFirst in [true, false]) {
    final order = promptFirst ? 'after' : 'before';
    testWidgets('Escape answers only the prompt over a ring that came $order', (
      tester,
    ) async {
      final rig = await _pump(tester, appChrome: true);
      final prompt = find.byKey(CallAudioPrompt.cardKey);
      final ring = find.text('Incoming call');
      final closed = rig.container.read(callAudioDismissedProvider.notifier);
      Future<void> settle() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      if (!promptFirst) {
        closed.state = rig.container.read(pendingCallAudioAskProvider)!.key;
        await settle();
        expect(prompt, findsNothing);
      }
      rig.events.add(
        const api.CallRinging(
          channelId: 'dm-1',
          ringId: 'ring-1',
          callerId: 'caller-1',
        ),
      );
      await settle();
      closed.state = null;
      await settle();
      expect(prompt, findsOneWidget);
      expect(ring, findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle();
      expect(prompt, findsNothing);
      expect(ring, findsOneWidget);
      expect(rig.declines, 0);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle();
      expect(ring, findsNothing);
      expect(rig.declines, 1);
    });
  }

  testWidgets('the app hides its prompt and toasts while the call floats, and '
      'shows them after', (tester) async {
    final rig = await _pump(tester, appChrome: true);
    final toasts = rig.container.read(toastsProvider.notifier);
    toasts.show('Saved.');
    await tester.pump();
    final prompt = find.byKey(CallAudioPrompt.cardKey);
    final toast = find.text('Saved.');
    expect(prompt, findsOneWidget);
    expect(toast, findsOneWidget);

    rig.container.read(_floating.notifier).state = true;
    await tester.pump();
    expect(find.byKey(pictureInPictureFeedKey), findsOneWidget);
    expect(prompt, findsNothing);
    expect(toast, findsNothing);

    rig.container.read(_floating.notifier).state = false;
    await tester.pump(const Duration(milliseconds: 400));
    expect(prompt, findsOneWidget);
    expect(toast, findsOneWidget);

    toasts.dismiss(rig.container.read(toastsProvider).single.id);
    await tester.pump();
  });
}
