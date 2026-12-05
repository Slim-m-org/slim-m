// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A connectivity probe that cannot stall or fail a LiveKit join.
library;

import 'dart:async';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:slimm_api/api.dart' show AppLog, LogLevel, LogTag;

import 'host_reach.dart';
import 'voice_log.dart';

/// How long an unanswered probe is waited for before the host counts as online.
const connectivityProbeTimeout = Duration(seconds: 3);

/// How long the call's host gets to answer before an offline answer stands.
const connectivityReachTimeout = Duration(seconds: 2);

/// Whether [url]'s host answers within [timeout]; see [canReachHost].
typedef HostReach = Future<bool> Function(Uri url, Duration timeout);

/// Wraps the platform probe so an unanswered or failed query reads as online,
/// and an offline answer stands only once asked twice and the call's host does not answer either.
///
/// livekit_client awaits the probe on every join and refuses to dial on an
/// offline answer. On Linux it asks NetworkManager over the system bus, which
/// throws without NetworkManager (static IP, networkd, iwd) and never completes
/// when the bus socket is missing (Flatpak). On Windows it answers offline
/// whenever its Network List Manager calls fail, which left a running app
/// unable to join any call until it was restarted.
///
/// It is installed on every platform. Android and iOS rarely answer offline
/// wrongly, so there the host check only costs a truly offline join or
/// reconnect a failed lookup. livekit skips the probe on the web.
class GuardedConnectivity extends ConnectivityPlatform {
  GuardedConnectivity(
    this._inner, {
    this.timeout = connectivityProbeTimeout,
    VoiceLog? log,
    HostReach reach = canReachHost,
  })  : _log = log ?? _appLog,
        _reach = reach;

  final ConnectivityPlatform _inner;
  final Duration timeout;
  final VoiceLog _log;
  final HostReach _reach;
  bool _degraded = false;

  /// The signalling url of the call being dialled, whose host settles a doubted offline answer.
  Uri? callUrl;

  /// Replaces the registered platform once; a second call keeps the first wrapper.
  static void install({VoiceLog? log}) {
    if (ConnectivityPlatform.instance is GuardedConnectivity) return;
    ConnectivityPlatform.instance =
        GuardedConnectivity(ConnectivityPlatform.instance, log: log);
  }

  /// Points the installed guard at the call about to dial [url].
  static void dialling(Uri? url) {
    final guard = ConnectivityPlatform.instance;
    if (guard is GuardedConnectivity) guard.callUrl = url;
  }

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async {
    final first = await _ask();
    if (first == null || !_offline(first)) return first ?? _online;
    final second = await _ask();
    if (second == null || !_offline(second)) return second ?? _online;
    final url = callUrl;
    if (url == null || !await _reach(url, connectivityReachTimeout)) {
      return second;
    }
    _log(
        'connectivity probe answered $second but ${url.host} answers; '
        'assuming online',
        level: LogLevel.warning);
    return _online;
  }

  /// The platform's answer, or null when it failed or did not answer in time.
  Future<List<ConnectivityResult>?> _ask() async {
    final answer = Completer<List<ConnectivityResult>>();
    // The D-Bus client reports a missing bus socket as an uncaught zone error.
    unawaited(runZonedGuarded(() async {
      try {
        final result = await _inner.checkConnectivity();
        if (!answer.isCompleted) answer.complete(result);
      } catch (error) {
        if (!answer.isCompleted) answer.completeError(error);
      }
    }, (error, _) {
      if (!answer.isCompleted) answer.completeError(error);
    }));
    try {
      final result = await answer.future.timeout(timeout);
      _degraded = false;
      return result;
    } catch (error) {
      _degraded = true;
      _log('connectivity probe unanswered, assuming online: $error');
      return null;
    }
  }

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _degraded ? const Stream.empty() : _inner.onConnectivityChanged;
}

const _online = [ConnectivityResult.other];

/// The answers livekit refuses to dial on, or waits out a reconnect for.
bool _offline(List<ConnectivityResult> answer) =>
    answer.isEmpty || answer.contains(ConnectivityResult.none);

void _appLog(String message, {LogLevel level = LogLevel.info}) =>
    AppLog.at(level, LogTag.voice, message);
