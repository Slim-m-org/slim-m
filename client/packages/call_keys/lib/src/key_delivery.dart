// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:slimm_api/api.dart';

/// What [KeyDelivery] needs of its call.
class KeyDeliveryHost {
  const KeyDeliveryHost({
    required this.cards,
    required this.send,
    required this.onRefused,
    required this.waitAfter,
  });

  /// Everybody who gets this app's keys at this moment.
  final Iterable<String> Function() cards;

  /// Sends the newest key, sealed for each of these cards.
  final Future<void> Function(List<String> cards) send;
  final void Function(ApiException error) onRefused;
  final Duration Function(int tries) waitAfter;
}

/// When this app's newest key goes to whom: in few requests, and again until it arrived.
class KeyDelivery {
  KeyDelivery(this._host);

  static const _together = Duration(milliseconds: 100);
  static const _betweenAnswers = Duration(seconds: 2);

  final KeyDeliveryHost _host;
  final _due = <String>{};
  final _wanted = <String>{};
  Timer? _timer;
  Timer? _answerPause;
  bool _isSending = false;
  bool _isOver = false;
  int _tries = 0;

  /// False when nobody is there to get it.
  bool sendToAll() {
    _due.addAll(_host.cards());
    if (_due.isEmpty) return false;
    _tries = 0;
    _timer?.cancel();
    unawaited(_send());
    return true;
  }

  void sendTo(String card) {
    _due.add(card);
    if (_timer?.isActive ?? false) return;
    _timer = Timer(_together, () => unawaited(_send()));
  }

  /// Somebody asks for the key again. All who ask are answered together and at most once in two
  /// seconds, so that no member can make this app use up what it may send.
  void answer(String card) {
    _wanted.add(card);
    if (_answerPause == null) _answerAll();
  }

  void _answerAll() {
    _answerPause = null;
    if (_wanted.isEmpty) return;
    _wanted.forEach(sendTo);
    _wanted.clear();
    _answerPause = Timer(_betweenAnswers, _answerAll);
  }

  Future<void> _send() async {
    if (_isSending || _isOver) return;
    _isSending = true;
    try {
      while (_due.isNotEmpty && !_isOver) {
        final to = _host.cards().where(_due.contains).toList();
        _due.clear();
        if (to.isEmpty) return;
        try {
          await _host.send(to);
        } on ApiException catch (error) {
          if (_isOver) return;
          _due.addAll(to);
          _host.onRefused(error);
          if (_isOver) return;
          _timer?.cancel();
          _timer = Timer(_host.waitAfter(_tries++), () => unawaited(_send()));
          return;
        }
        _tries = 0;
      }
    } finally {
      _isSending = false;
    }
  }

  void dispose() {
    _isOver = true;
    _timer?.cancel();
    _answerPause?.cancel();
  }
}
