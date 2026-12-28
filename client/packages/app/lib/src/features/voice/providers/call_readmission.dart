// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Gets an encrypted call back in when the server no longer counts this app as in it.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:slimm_api/api.dart';
import 'package:slimm_call_keys/call_keys.dart';

bool isNotInCall(Object error) =>
    error is ForbiddenException && error.code == CallRefusal.notInCall;

/// Asks for a new token once; refused again after that, the call is left rather than kept without keys.
class CallReadmission {
  CallReadmission({
    required Future<void> Function() ask,
    required void Function() onBack,
    required void Function() onRefused,
  }) : _ask = ask,
       _onBack = onBack,
       _onRefused = onRefused;

  final Future<void> Function() _ask;
  final void Function() _onBack;
  final void Function() _onRefused;
  bool _isAsking = false;
  bool _hasAsked = false;

  /// Which token a request went out under: a refusal of one sent before the newest says nothing.
  int turn = 0;

  /// The server has this app's card, so a later refusal is a new one.
  void onKnown() => _hasAsked = false;

  Future<void> refused(int sentIn) async {
    if (_isAsking || sentIn != turn) return;
    if (_hasAsked) return _onRefused();
    _hasAsked = _isAsking = true;
    try {
      await _ask();
    } on Object catch (error) {
      AppLog.info(LogTag.voice, 'No new token for this call', error: error);
      return _onRefused();
    } finally {
      _isAsking = false;
      turn++;
    }
    _onBack();
  }
}

/// Passes on what [_server] says, and tells [_readmission] when it is that this app is not in the call.
class ReadmittedKeyServer implements CallKeyServer {
  const ReadmittedKeyServer(this._server, this._readmission);

  final CallKeyServer _server;
  final CallReadmission _readmission;

  Future<T> _watched<T>(Future<T> Function() request) async {
    final sentIn = _readmission.turn;
    try {
      return await request();
    } on ForbiddenException catch (error) {
      if (isNotInCall(error)) unawaited(_readmission.refused(sentIn));
      rethrow;
    }
  }

  @override
  Future<CallKeysState> putCard(Uint8List card) =>
      _watched(() => _server.putCard(card));

  @override
  Future<CallKeysState> readKeys(String cardId) =>
      _watched(() => _server.readKeys(cardId));

  @override
  Future<void> sendKeys(String cardId, int number, List<SealedCallKey> keys) =>
      _watched(() => _server.sendKeys(cardId, number, keys));

  @override
  Future<CallKeysState> wantKeys(String cardId, List<String> fromCards) =>
      _watched(() => _server.wantKeys(cardId, fromCards));
}
