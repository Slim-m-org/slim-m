// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the signed-in account still waits to be let into the Space, and
/// for what. docs/join-checks.md has the contract.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import '../../../push/providers/push_controller.dart';
import '../../accounts/providers/account.dart' show originOf;
import '../../first_run/providers/first_run_controller.dart';

/// Kept while an account waits, so a start shows the waiting screen at once
/// and an account that is gone can be told why.
String joinWaitingKey(Uri server) => 'slimm.join_waiting.${originOf(server)}';

enum JoinWaitPhase {
  /// The Space is open to this account, or nothing says otherwise.
  open,

  /// Just signed in; the server is being asked.
  checking,
  waiting,
}

@immutable
class JoinWaitState {
  const JoinWaitState({
    this.phase = JoinWaitPhase.open,
    this.status,
    this.isUnreachable = false,
  });

  final JoinWaitPhase phase;

  /// Null until the server said what is open.
  final JoinStatus? status;

  /// The last question got no answer.
  final bool isUnreachable;

  /// Whether the shell and the sync stay out of the way.
  bool get holds => phase != JoinWaitPhase.open;
}

class JoinWaitController extends Notifier<JoinWaitState> {
  String? _account;
  bool _isSigningIn = false;
  bool _isGone = false;

  /// Only the newest answer counts, so a slow one cannot bring back a step just done.
  int _asked = 0;

  @override
  JoinWaitState build() {
    final session = ref.read(sessionProvider);
    final changes = session.changes.listen(_onSession);
    ref.onDispose(() {
      _isGone = true;
      unawaited(changes.cancel());
    });
    _account = session.tokens?.userId;
    if (_account == null || !_isKnownToWait) return const JoinWaitState();
    unawaited(Future.microtask(refresh));
    return const JoinWaitState(phase: JoinWaitPhase.waiting);
  }

  /// The next session is a fresh sign-in, which is asked about before the shell opens.
  void signingIn() => _isSigningIn = true;

  void _onSession(TokenPair? tokens) {
    final account = tokens?.userId;
    if (account == _account) return;
    _account = account;
    _asked++;
    if (account == null) {
      state = const JoinWaitState();
      return;
    }
    if (!_isSigningIn) {
      if (_isKnownToWait) refused();
      return;
    }
    _isSigningIn = false;
    state = const JoinWaitState(phase: JoinWaitPhase.checking);
    unawaited(refresh());
  }

  String get _key => joinWaitingKey(ref.read(serverUrlProvider));

  /// A start with a kept session asks about nobody else first.
  bool get _isKnownToWait =>
      ref.read(preferencesProvider).valueOrNull?.getBool(_key) ?? false;

  /// The server answered a request with [joinPendingCode].
  void refused() {
    if (state.phase == JoinWaitPhase.waiting) return;
    state = const JoinWaitState(phase: JoinWaitPhase.waiting);
    unawaited(refresh());
  }

  bool _isCurrent(int asked) => !_isGone && asked == _asked;

  Future<void> refresh() async {
    if (_isGone) return;
    final asked = ++_asked;
    try {
      final status = await ref.read(apiProvider).joinStatus();
      if (_isCurrent(asked)) await _take(status);
    } on NotFoundException {
      // A server from before the checks lets everybody straight in.
      if (_isCurrent(asked)) await _open();
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not ask whether this account is in yet',
        error,
        stack,
      );
      if (!_isCurrent(asked)) return;
      state = state.phase == JoinWaitPhase.waiting
          ? JoinWaitState(
              phase: JoinWaitPhase.waiting,
              status: state.status,
              isUnreachable: true,
            )
          // The sync meets the refusal itself if there is one.
          : const JoinWaitState();
    }
  }

  Future<void> sendEmailCode(String address) =>
      ref.read(apiProvider).sendJoinEmailCode(address);

  Future<void> confirmEmailCode(String code) async {
    final account = _account;
    final status = await ref.read(apiProvider).confirmJoinEmailCode(code);
    if (!_isGone && account == _account) await _take(status);
  }

  Future<void> _take(JoinStatus status) async {
    _asked++;
    if (status.canOpenSpace) return _open();
    state = JoinWaitState(phase: JoinWaitPhase.waiting, status: status);
    await _remember(true);
  }

  Future<void> _open() async {
    final waited = state.phase == JoinWaitPhase.waiting;
    if (waited) _askAgain();
    state = const JoinWaitState();
    await _remember(false);
  }

  /// What was refused or decided while the account waited; the sync asks for the rest once it is live.
  void _askAgain() {
    ref.invalidate(meProvider);
    ref.invalidate(firstRunControllerProvider);
    unawaited(ref.read(pushControllerProvider.notifier).register());
  }

  Future<void> _remember(bool waits) async {
    final key = _key;
    try {
      final prefs = await ref.read(preferencesProvider.future);
      if (waits) {
        await prefs.setBool(key, true);
      } else if (prefs.containsKey(key)) {
        await prefs.remove(key);
      }
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not remember whether this account waits',
        error,
        stack,
      );
    }
  }
}

final joinWaitProvider = NotifierProvider<JoinWaitController, JoinWaitState>(
  JoinWaitController.new,
);
