// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A sign-in the server ended moves on to another signed-in Space, and keeps
/// the ended one listed with its reason.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show AppLog, LogRecord, LogSink, SessionEnd;
import 'package:slimm_app/src/features/channels/providers/last_text_channel.dart';
import 'package:slimm_app/src/features/join_wait/providers/join_wait_controller.dart'
    show joinWaitingKey;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/providers/toasts.dart';

import 'account_host_harness.dart';

class _Sink implements LogSink {
  _Sink(this.messages);

  final List<String> messages;

  @override
  void write(LogRecord record) => messages.add(record.message);
}

const _first = 'https://first.example';
const _second = 'https://second.example';

Future<AccountHarness> _two({bool secondSignedIn = true}) async {
  final h = AccountHarness();
  await h.seed(_first, user: 'ann', active: true);
  await h.seed(_second, user: secondSignedIn ? 'bea' : null);
  await h.boot();
  addTearDown(h.dispose);
  // Read, as the server list on screen has it.
  await h.host.active!.container.read(serverInfoProvider.future);
  return h;
}

List<ToastMessage> _notes(AccountHarness h) =>
    h.host.active!.container.read(toastsProvider);

Future<void> _end(AccountHarness h, SessionEnd end) async {
  h.host.active!.container.read(sessionProvider).clear(end: end);
  await pumpEventQueueTimes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ended from another device: the other Space comes on screen', () async {
    final h = await _two();

    await _end(h, SessionEnd.signedOut);

    expect(h.host.active!.account!.origin, _second);
    expect(h.host.runtimeFor(_first), isNotNull, reason: 'kept, with drafts');
    expect(
      h.host.active!.container.read(toastsProvider).map((t) => t.message),
      ['You were signed out of First.'],
    );
  });

  test('with nobody else signed in, the sign-in page stays', () async {
    final h = await _two(secondSignedIn: false);

    await _end(h, SessionEnd.signedOut);

    expect(h.host.active!.account!.origin, _first);
  });

  test('signing in again stays on the Space', () async {
    final h = await _two();

    await _end(h, SessionEnd.signInAgain);

    expect(h.host.active!.account!.origin, _first);
  });

  test('a deleted account is said to be deleted', () async {
    final h = await _two();

    await _end(h, SessionEnd.accountDeleted);

    expect(_notes(h).map((t) => t.message), [
      'Your account on First was deleted.',
    ]);
  });

  test('an account still waiting to be let in stays to read why', () async {
    final h = await _two();
    final first = h.host.active!.container;
    final prefs = await first.read(preferencesProvider.future);
    await prefs.setBool(joinWaitingKey(first.read(serverUrlProvider)), true);

    await _end(h, SessionEnd.accountDeleted);

    expect(h.host.active!.account!.origin, _first);
  });

  test('the note stays until it is closed', () async {
    final h = await _two();

    await _end(h, SessionEnd.signedOut);

    expect(_notes(h).single.duration, Duration.zero);
  });

  test('the Space moved to takes no caret in its channel', () async {
    final h = await _two();
    final next = h.host.runtimeFor(_second)!.container;
    next.read(lastTextChannelProvider.notifier).state = 'general';

    await _end(h, SessionEnd.signedOut);

    expect(next.read(forcedChannelProvider), 'general');
  });

  test('a move that fails is logged, not thrown', () async {
    final h = await _two();
    h.onActivate = (_) async => throw StateError('no');
    final logged = <String>[];
    AppLog.install(_Sink(logged));
    addTearDown(() => AppLog.install(null));

    await _end(h, SessionEnd.signedOut);

    expect(logged, contains('Could not switch to another Space'));
  });
}
