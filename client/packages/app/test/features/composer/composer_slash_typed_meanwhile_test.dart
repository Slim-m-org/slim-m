// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A slash command that finishes after the person started the next message must not wipe it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_app/src/features/channels/providers/channel_drafts.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_slash.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _roll = api.SlashCommand(
  moduleId: 'dice',
  command: 'roll',
  name: 'roll',
  description: 'Roll',
);

/// Runs `/roll 20` against an api that answers only once [gate] completes.
Future<TextEditingController> _startRoll(
  Completer<void> gate, {
  bool Function()? isMounted,
  ChannelDraftsController? drafts,
  int status = 200,
  void Function(String)? fail,
}) async {
  final controller = TextEditingController(text: '/roll 20');
  addTearDown(controller.dispose);
  final client = testApi((request) async {
    await gate.future;
    return http.Response(
      jsonEncode(
        status == 200 ? {'ok': true, 'message_id': 'm1'} : {'error': 'x'},
      ),
      status,
      headers: {'content-type': 'application/json'},
    );
  });
  unawaited(
    sendSlashCommand(
      api: client,
      command: _roll,
      args: '20',
      channelId: 'c1',
      controller: controller,
      isMounted: isMounted ?? () => true,
      onPosted: () {},
      fail: fail ?? (_) {},
      drafts: drafts,
    ),
  );
  return controller;
}

Future<void> _finish(Completer<void> gate) async {
  gate.complete();
  await Future<void>.delayed(const Duration(milliseconds: 20));
}

void main() {
  test('what was typed while the command ran survives it', () async {
    final gate = Completer<void>();
    final controller = await _startRoll(gate);

    controller.text = '/roll 20 and then some';
    await _finish(gate);

    expect(controller.text, ' and then some');
  });

  test('a field rewritten while the command ran is left alone', () async {
    final gate = Completer<void>();
    final controller = await _startRoll(gate);

    controller.text = 'something else entirely';
    await _finish(gate);

    expect(controller.text, 'something else entirely');
  });

  test('an untouched field is cleared when the command finishes', () async {
    final gate = Completer<void>();
    final controller = await _startRoll(gate);

    await _finish(gate);

    expect(controller.text, isEmpty);
  });

  test(
    'a command that finishes after the composer left clears its saved draft',
    () async {
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          sessionProvider.overrideWithValue(
            api.SessionStore(
              tokens: const api.TokenPair(
                userId: 'u',
                accessToken: 'a',
                refreshToken: 'r',
                accessExpiresAt: 0,
              ),
            ),
          ),
          storeProvider.overrideWith((ref) async => throw StateError('n/a')),
        ],
      );
      addTearDown(container.dispose);
      final drafts = container.read(channelDraftsProvider)
        ..save('c1', '/roll 20');
      final gate = Completer<void>();
      var mounted = true;
      await _startRoll(gate, isMounted: () => mounted, drafts: drafts);

      mounted = false;
      await _finish(gate);

      expect(drafts.draftFor('c1'), isEmpty);
    },
  );

  test('a new composer holding the finished command drops it', () async {
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(
          api.SessionStore(
            tokens: const api.TokenPair(
              userId: 'u',
              accessToken: 'a',
              refreshToken: 'r',
              accessExpiresAt: 0,
            ),
          ),
        ),
        storeProvider.overrideWith((ref) async => throw StateError('n/a')),
      ],
    );
    addTearDown(container.dispose);
    final drafts = container.read(channelDraftsProvider);
    final field = TextEditingController(text: '/roll 20');
    addTearDown(field.dispose);
    final stop = drafts.listenForGiveBack(
      'c1',
      (_) {},
      onSent: (text) {
        if (field.text == text) field.clear();
      },
    );
    addTearDown(stop);
    final gate = Completer<void>();

    await _startRoll(gate, isMounted: () => false, drafts: drafts);
    await _finish(gate);

    expect(field.text, isEmpty);
  });

  test('a failure after the composer left is not shown there', () async {
    final gate = Completer<void>();
    final shown = <String>[];

    await _startRoll(
      gate,
      isMounted: () => false,
      status: 500,
      fail: shown.add,
    );
    await _finish(gate);

    expect(shown, isEmpty);
  });
}
