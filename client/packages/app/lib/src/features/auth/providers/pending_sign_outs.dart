// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Finishes a browser sign-out whose request never reached the server (decision 0141).
library;

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_platform/platform.dart';

import '../../../backoff.dart';
import '../../../providers/providers.dart';
import '../../accounts/providers/account.dart' show originOf, sessionHandleFor;
import 'browser_reach.dart';

/// The key-store handle of the list; it outlives the account it is about.
const pendingSignOutsHandle = 'slimm.pending_sign_outs';

/// What a tab holds while it changes the list.
const pendingSignOutsLock = 'slimm-pending-sign-outs';

const _retryAfter = Backoff(
  base: Duration(seconds: 5),
  cap: Duration(minutes: 5),
);

/// For a server that answers and will not take it, which asking often changes nothing about.
const _retryRefusedAfter = Backoff(
  base: Duration(seconds: 5),
  cap: Duration(hours: 6),
);

/// Past any outage or bad release; the session then runs out on the server by itself.
const _giveUpAfter = Duration(days: 7);

/// However long ago the first one was, a couple of refusals say too little.
const _giveUpRefusals = 5;

/// [busy] is a server that answers and says it cannot just now, which never counts against the sign-out.
enum _Outcome { done, unreached, busy, refused }

/// How long a sign-in keeps retries away, a second-factor code included.
const _signInTakes = Duration(minutes: 1);

/// Until the saved sign-in is gone too, which a retry would take for somebody back.
const _clearingTakes = Duration(seconds: 2);

/// The longest a sign-in or a sign-out waits on this.
const _waitAtMost = Duration(seconds: 5);

@immutable
class PendingSignOut {
  PendingSignOut(Uri server, this.userId)
    : origin = originOf(server),
      refusedSince = null,
      refusals = 0;

  const PendingSignOut._(
    this.origin,
    this.userId,
    this.refusedSince,
    this.refusals,
  );

  final String origin;
  final String userId;

  /// When the server first answered this with an error, in epoch milliseconds; not part of its identity.
  final int? refusedSince;

  final int refusals;

  PendingSignOut refusedAt(int now) =>
      PendingSignOut._(origin, userId, refusedSince ?? now, refusals + 1);

  Map<String, Object> toJson() => {
    'origin': origin,
    'user_id': userId,
    'refused_since': ?refusedSince,
    if (refusals > 0) 'refusals': refusals,
  };

  static PendingSignOut fromJson(Map<String, dynamic> json) => PendingSignOut._(
    json['origin'] as String,
    json['user_id'] as String,
    json['refused_since'] as int?,
    json['refusals'] as int? ?? 0,
  );

  @override
  bool operator ==(Object other) =>
      other is PendingSignOut &&
      other.origin == origin &&
      other.userId == userId;

  @override
  int get hashCode => Object.hash(origin, userId);
}

/// Builds the client that finishes one sign-out, on a session of its own.
typedef SignOutClient = SlimmApi Function(Uri server, SessionStore session);

SlimmApi _cookieClient(Uri server, SessionStore session) =>
    SlimmApi(baseUrl: server, session: session, webSession: true);

/// The sign-outs still to be finished, retried at launch, on reconnect and on a timer.
class PendingSignOuts extends ChangeNotifier with WidgetsBindingObserver {
  PendingSignOuts({
    required KeyStore keys,
    required CrossTab tabs,
    SignOutClient client = _cookieClient,
    Stream<void> Function() cameOnline = browserCameOnline,
  }) : _keys = keys,
       _tabs = tabs,
       _client = client,
       _cameOnline = cameOnline;

  final KeyStore _keys;
  final CrossTab _tabs;
  final SignOutClient _client;
  final Stream<void> Function() _cameOnline;

  Set<PendingSignOut> _waiting = const {};
  Future<void> _edits = Future.value();
  Future<void>? _running;
  Timer? _timer;
  int _attempt = 0;
  bool _onlyRefused = false;
  DateTime? _quietUntil;
  StreamSubscription<void>? _online;
  bool _disposed = false;

  bool waitsFor(Uri server) {
    final origin = originOf(server);
    return _waiting.any((entry) => entry.origin == origin);
  }

  /// Takes up what an earlier run left, and watches for the way back to the server; once per process.
  void start() {
    if (_online != null || _disposed) return;
    _online = _cameOnline().listen((_) => unawaited(retry()));
    WidgetsBinding.instance.addObserver(this);
    unawaited(retry());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(retry());
  }

  /// Remembers that [userId] signed out of [server] and the server does not know yet.
  Future<void> record(Uri server, String userId) async {
    final entry = PendingSignOut(server, userId);
    await _edit(
      (stored) => {
        ...stored.difference({entry}),
        entry,
      },
    ).timeout(
      _waitAtMost,
      onTimeout: () => AppLog.warning(
        LogTag.auth,
        'Saving an unfinished sign-out is taking long',
      ),
    );
    _attempt = 0;
    _onlyRefused = false;
    _quietUntil = clock.now().add(_clearingTakes);
    _schedule();
  }

  /// Drops the sign-out of somebody who is back, whose new session it would end.
  void signedIn(Uri server, String userId) {
    final entry = PendingSignOut(server, userId);
    unawaited(_edit((stored) => stored.difference({entry})));
  }

  /// Lets a running retry end and starts no other for a while.
  ///
  /// The reply to one clears the cookie, so it must not land on top of a sign-in.
  Future<void> standAside() async {
    if (_waiting.isEmpty) return;
    _quietUntil = clock.now().add(_signInTakes);
    await _running?.timeout(_waitAtMost, onTimeout: () {});
  }

  Future<void> retry() =>
      _running ??= _run().whenComplete(() => _running = null);

  Future<void> _run() async {
    _timer?.cancel();
    if (_quietUntil case final until? when clock.now().isBefore(until)) {
      return _schedule();
    }
    await _edit((stored) => stored);
    var unreached = false;
    for (final entry in _waiting) {
      switch (await _finish(entry)) {
        case _Outcome.done:
          await _edit((stored) => stored.difference({entry}));
        case _Outcome.unreached:
          unreached = true;
        case _Outcome.busy:
          break;
        case _Outcome.refused:
          await _noteRefusal(entry);
      }
    }
    _onlyRefused = !unreached;
    _schedule();
  }

  Future<void> _noteRefusal(PendingSignOut entry) async {
    final now = clock.now().millisecondsSinceEpoch;
    final since = entry.refusedSince;
    if (since != null &&
        now - since >= _giveUpAfter.inMilliseconds &&
        entry.refusals + 1 >= _giveUpRefusals) {
      AppLog.warning(
        LogTag.auth,
        'Giving up on a sign-out the server keeps refusing',
      );
      return _edit((stored) => stored.difference({entry}));
    }
    await _edit(
      (stored) => {
        for (final held in stored) held == entry ? held.refusedAt(now) : held,
      },
    );
  }

  Future<_Outcome> _finish(PendingSignOut entry) async {
    final session = SessionStore(
      // Dated now, or a database that does not know it for a while would count as an expired sign-in.
      tokens: TokenPair.fromStoredJson({
        'user_id': entry.userId,
        'access_expires_at': clock.now().millisecondsSinceEpoch,
      }),
    );
    final client = _client(Uri.parse(entry.origin), session);
    try {
      // The lock of every refresh, so two tabs never spend one cookie twice.
      await _tabs.exclusive(TabSessionSync.lockName, () async {
        if (await _isSignedIn(entry)) return;
        // Signing out needs an access token, which only the cookie can still give.
        await client.refresh();
        // The refresh took a while, and another tab's sign-in never reaches this tab's list.
        if (_waiting.contains(entry) && !await _isSignedIn(entry)) {
          await client.logout();
        }
      });
      return _Outcome.done;
    } on UnauthorizedException catch (refusal) {
      // Over on the server, or no cookie left to end it with; anything else may not be the server's word.
      final over =
          !session.isSignedIn || refusal.code == 'session_cookie_missing';
      return over ? _Outcome.done : _Outcome.refused;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'An earlier sign-out still did not reach the server',
        error,
        stack,
      );
      final answered =
          error is ApiException &&
          (error is! TransportException || error is UnreadableReplyException);
      if (!answered) return _Outcome.unreached;
      return switch (error) {
        RateLimitedException() || UnavailableException() => _Outcome.busy,
        ServerException(:final statusCode) when statusCode >= 500 =>
          _Outcome.busy,
        _ => _Outcome.refused,
      };
    } finally {
      client.close();
      unawaited(session.dispose());
    }
  }

  /// Another tab may have signed the same person in again.
  Future<bool> _isSignedIn(PendingSignOut entry) async {
    final stored = await _keys.read(sessionHandleFor(entry.origin));
    if (stored == null) return false;
    final held = jsonDecode(stored) as Map<String, dynamic>;
    return TokenPair.fromStoredJson(held).userId == entry.userId;
  }

  void _schedule() {
    _timer?.cancel();
    if (_waiting.isEmpty) _attempt = 0;
    if (_waiting.isEmpty || _disposed) return;
    final backoff = _onlyRefused ? _retryRefusedAfter : _retryAfter;
    _timer = Timer(backoff.delay(_attempt++), () => unawaited(retry()));
  }

  /// Changes the saved list, one change at a time in this tab and across tabs.
  Future<void> _edit(
    Set<PendingSignOut> Function(Set<PendingSignOut> stored) change,
  ) => _edits = _edits.then((_) async {
    // Known here at once; a store that fails still leaves this run its list.
    _show(change(_waiting));
    try {
      await _tabs.exclusive(pendingSignOutsLock, () async {
        final stored = await _read();
        final next = change(stored);
        if (_encode(next) != _encode(stored)) await _write(next);
        _show(next);
      });
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not save which sign-outs are unfinished',
        error,
        stack,
      );
    }
  });

  Future<Set<PendingSignOut>> _read() async {
    final raw = await _keys.read(pendingSignOutsHandle);
    if (raw == null) return const {};
    return {
      for (final row in jsonDecode(raw) as List<dynamic>)
        PendingSignOut.fromJson(row as Map<String, dynamic>),
    };
  }

  Future<void> _write(Set<PendingSignOut> entries) => entries.isEmpty
      ? _keys.delete(pendingSignOutsHandle)
      : _keys.put(pendingSignOutsHandle, _encode(entries));

  static String _encode(Set<PendingSignOut> entries) =>
      jsonEncode([for (final entry in entries) entry.toJson()]);

  void _show(Set<PendingSignOut> entries) {
    if (_disposed || _encode(entries) == _encode(_waiting)) return;
    _waiting = Set.unmodifiable(entries);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    if (_online case final online?) {
      unawaited(online.cancel());
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }
}

/// One per process in the app: the account a sign-out was for is gone, its container with it.
final pendingSignOutsProvider = Provider<PendingSignOuts>((ref) {
  final pending = PendingSignOuts(
    keys: ref.read(keyStoreProvider),
    tabs: ref.read(crossTabProvider),
  );
  ref.onDispose(pending.dispose);
  return pending;
});
