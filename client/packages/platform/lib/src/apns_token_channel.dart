// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Bridges the APNs device token from native iOS code.
///
/// Registration is asynchronous and native-driven: the token, or a failure,
/// can land before Dart ever asks (a fast relaunch) or long after (the user
/// takes a while on the permission prompt, or never answers). Caching
/// whichever arrives first on the native side, and replaying it here, means
/// neither ordering loses the result. See `AppDelegate.swift` for the other
/// half of this channel.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import 'host_platform.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

const _channelName = 'top.npcserver.slimm/push';

/// The lowercase, unseparated hex APNs and the push relay expect for a device
/// token. `AppDelegate.swift` performs the equivalent conversion on the actual
/// token bytes (deliberately not `Data.description`, which iOS now redacts to
/// something like "32 bytes"); this pure copy exists so the wire format has a
/// test that can run without Xcode, which this project's iOS side otherwise
/// cannot be.
String hexEncodeToken(List<int> bytes) {
  final buffer = StringBuffer();
  for (final byte in bytes) {
    buffer.write(byte.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// What asking the native side for a device token came back with.
///
/// Kept distinct from a plain nullable [String] because a caller reporting
/// push status honestly needs to say which of these happened: those are three
/// different stories to tell a tester ("this device cannot", "still
/// waiting", "it tried and failed"), not one flat "no token".
sealed class ApnsTokenResult {
  const ApnsTokenResult();
}

/// This platform has no push channel: nothing native answers it.
class ApnsUnsupported extends ApnsTokenResult {
  const ApnsUnsupported();
}

/// A usable device token.
class ApnsTokenReady extends ApnsTokenResult {
  const ApnsTokenReady(this.token);
  final String token;
}

/// Neither a token nor an error arrived within the wait: the permission
/// prompt has not been answered yet, or the round trip is just slow.
class ApnsTokenPending extends ApnsTokenResult {
  const ApnsTokenPending();
}

/// The native side reported the device token request itself failed.
/// [reason] is `Error.localizedDescription` from `AppDelegate.swift`, worth
/// showing verbatim: it is the one piece of native diagnosis that reaches
/// Dart at all.
class ApnsRegistrationFailed extends ApnsTokenResult {
  const ApnsRegistrationFailed(this.reason);
  final String reason;
}

/// Fetches the APNs device token registered by native code, as the lowercase
/// hex string APNs and the push relay expect.
///
/// A clean no-op everywhere but iOS: nothing on Linux desktop, Android or the
/// web answers this channel (Android registers through [FcmTokenChannel]
/// instead, and a browser has no APNs at all), so [fetch] reports
/// [ApnsUnsupported] there rather than touching it. Push is a nice-to-have; it
/// must never be the reason the app fails to start or sign in.
class ApnsTokenChannel {
  ApnsTokenChannel({MethodChannel? channel, bool? isIOS})
      : _channel = channel ?? const MethodChannel(_channelName),
        _isIOS = isIOS ?? isIOSHost {
    if (_isIOS) _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;
  final bool _isIOS;
  Completer<String?>? _pending;

  /// Why registration failed, when that arrived live and not from the native cache.
  String? _liveError;
  final _voipTokens = StreamController<String>.broadcast();

  /// Fires when PushKit issues or rotates this device's VoIP token, which can
  /// land well after the device token and again later in the app's life.
  Stream<String> get onVoipToken => _voipTokens.stream;

  final _tokens = StreamController<String>.broadcast();

  /// Fires for every device token APNs hands native code, including one that
  /// rotates long after [fetch] returned.
  Stream<String> get onToken => _tokens.stream;

  /// Plays the native `onToken` call, for tests.
  @visibleForTesting
  Future<void> debugDeliverToken(String token) =>
      _onCall(MethodCall('onToken', token));

  /// Plays the native `onBackgroundTaskExpired` call, for tests.
  @visibleForTesting
  Future<void> debugExpireBackgroundTask(int id) =>
      _onCall(MethodCall('onBackgroundTaskExpired', id));

  /// Who to tell when iOS ends a task by itself, by task id.
  final _taskExpiries = <int, void Function()>{};

  Future<void> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'onVoipToken':
        final token = call.arguments as String?;
        if (token != null) _voipTokens.add(token);
      case 'onToken':
        final token = call.arguments as String?;
        if (token != null) _tokens.add(token);
        _complete(token);
      case 'onRegistrationError':
        if (_pending != null) {
          _liveError = call.arguments as String? ?? 'unknown';
        }
        _complete(null);
      case 'onBackgroundTaskExpired':
        _taskExpiries.remove(call.arguments)?.call();
    }
  }

  void _complete(String? token) {
    final pending = _pending;
    _pending = null;
    pending?.complete(token);
  }

  /// The device token, distinguishing every way one can be missing so a
  /// caller can report push status honestly instead of a flat null.
  ///
  /// The completer is installed before the first probe, not after it. Each
  /// probe is an async round trip to the native side, and the token can land in
  /// the gap between them; with nothing waiting, that delivery is dropped and
  /// the wait then times out having already been handed the answer. Since a
  /// dropped token means the device registers for push and never tells the
  /// server, it fails as silence rather than an error.
  Future<ApnsTokenResult> fetch(
      {Duration timeout = const Duration(seconds: 10)}) async {
    if (!_isIOS) return const ApnsUnsupported();

    await _requestAuthorization();

    // Installed before the first probe so a token landing between probes is
    // not dropped. See the doc comment above.
    _liveError = null;
    final pending = _pending ??= Completer<String?>();
    try {
      final cached = await _channel.invokeMethod<String>('getToken');
      if (cached != null) {
        _pending = null;
        return ApnsTokenReady(cached);
      }
      if (pending.isCompleted) return _resultOf(await pending.future);

      final error = await _channel.invokeMethod<String>('getRegistrationError');
      if (pending.isCompleted) return _resultOf(await pending.future);
      if (error != null) {
        _pending = null;
        return ApnsRegistrationFailed(error);
      }

      // Neither has arrived; wait for whichever the native side delivers first,
      // capped so an unanswered permission prompt cannot hang registration.
      final token = await pending.future.timeout(timeout, onTimeout: () {
        _pending = null;
        return null;
      });
      return _resultOf(token);
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(
          LogTag.platform,
          'This build has no Apple push registration; waiting for a token',
          error,
          stack);
      _pending = null;
      return const ApnsTokenPending();
    } on PlatformException catch (e, stack) {
      AppLog.swallowed(
          LogTag.platform, 'Apple push registration failed', e, stack);
      _pending = null;
      return ApnsRegistrationFailed(e.message ?? e.code);
    }
  }

  /// Shows the system notification prompt if it has not been answered yet;
  /// native answers once the person has chosen. Callers reach it only after
  /// sign-in, which is what gives the prompt its context.
  Future<void> _requestAuthorization() async {
    try {
      await _channel.invokeMethod<void>('requestAuthorization');
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.platform,
          'This build has no notification permission request', error, stack);
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(LogTag.platform,
          'Requesting notification permission failed', error, stack);
    }
  }

  /// Drops this install's device token so the next [fetch] waits for a fresh
  /// one; false when this is not iOS or the build has no such call.
  Future<bool> resetRegistration() async {
    if (!_isIOS) return false;
    try {
      await _channel.invokeMethod<void>('resetRegistration');
      return true;
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.platform,
          'This build cannot reset its push registration', error, stack);
      return false;
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(
          LogTag.platform, 'Resetting push registration failed', error, stack);
      return false;
    }
  }

  /// The PushKit VoIP token native already holds, or null when this is not iOS,
  /// PushKit has not issued one yet, or the bridge is unavailable. A token that
  /// lands later arrives on [onVoipToken] instead of being waited for here, so
  /// a missing one never delays or fails registration.
  Future<String?> cachedVoipToken() async {
    if (!_isIOS) return null;
    try {
      return await _channel.invokeMethod<String>('getVoipToken');
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.platform,
          'This build has no stored VoIP push token', error, stack);
      return null;
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(LogTag.platform,
          'This build has no stored VoIP push token', error, stack);
      return null;
    }
  }

  /// Whether iOS lets this app show alerts: false only when the user denied
  /// them, true while still undecided; null off iOS or when native cannot say.
  Future<bool?> notificationsAllowed() async {
    if (!_isIOS) return null;
    try {
      final status =
          await _channel.invokeMethod<String>('getNotificationAuthorization');
      return status == null ? null : status != 'denied';
    } on MissingPluginException catch (error, stack) {
      AppLog.swallowed(LogTag.platform,
          'This build cannot read the notification permission', error, stack);
      return null;
    } on PlatformException catch (error, stack) {
      AppLog.swallowed(LogTag.platform,
          'Reading the notification permission failed', error, stack);
      return null;
    }
  }

  /// Runs [work] inside a native background task assertion, so iOS keeps the
  /// process alive until it finishes instead of suspending mid-request.
  Future<T> whileKeptAlive<T>(Future<T> Function() work) async {
    final id = await beginBackgroundTask();
    try {
      return await work();
    } finally {
      if (id != null) await endBackgroundTask(id);
    }
  }

  /// Asks iOS for background time, answering the task to end; null where it cannot.
  /// [onExpired] runs when iOS ends the task before [endBackgroundTask] does.
  Future<int?> beginBackgroundTask({void Function()? onExpired}) async {
    if (!_isIOS) return null;
    try {
      final id = await _channel.invokeMethod<int>('beginBackgroundTask');
      if (id != null && onExpired != null) _taskExpiries[id] = onExpired;
      return id;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Ends a task [beginBackgroundTask] answered; harmless when iOS already did.
  Future<void> endBackgroundTask(int id) async {
    _taskExpiries.remove(id);
    try {
      await _channel.invokeMethod<void>('endBackgroundTask', id);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  ApnsTokenResult _resultOf(String? token) {
    if (token != null) return ApnsTokenReady(token);
    final error = _liveError;
    _liveError = null;
    return error == null
        ? const ApnsTokenPending()
        : ApnsRegistrationFailed(error);
  }
}
