// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'call_card.dart';

/// What [ListCheck] needs of its call.
class ListCheckHost {
  const ListCheckHost({
    required this.cardIds,
    required this.isComplete,
    required this.read,
    required this.tell,
    required this.onChange,
  });

  /// Everybody this app shows in the call, itself included.
  final List<Uint8List> Function() cardIds;

  /// Whether the server's list was complete when it was last read.
  final bool Function() isComplete;

  /// Asks the server for its list and takes it over; false when no answer came.
  final Future<bool> Function() read;

  /// Sends the owner of this card a key message, which holds this app's list.
  final void Function(String card) tell;

  /// The answer of [ListCheck.disagreeing] is another one.
  final void Function() onChange;
}

/// The last list somebody told, against this app's own.
class _Told {
  _Told(this.list, this.nonce, this.at, this.since);

  final String list;
  Uint8List nonce;

  /// When they first said it.
  final int at;

  /// Since when they and this app have not agreed, if they do not.
  int since;

  /// When they said the same again although this app has another list.
  int? againAt;
  bool isAnswered = false;
  bool isShown = false;
}

/// Compares the list of people in every key message with this app's own
/// (docs/call-encryption.md, section 6, "One list for everybody").
class ListCheck {
  ListCheck(this._host) : _bytes = callListHash(_host.cardIds());

  /// How long others may still tell a list this app had: a round every ten seconds, and the way.
  static const _isLateFor = 12;
  static const _answerAfter = 5;

  /// Sooner, somebody may only not have heard yet of whoever came or left.
  static const _againCountsAfter = 3;
  static const shownAfter = 10;
  static const shownAnywayAfter = 60;
  static const _betweenReads = 3;

  /// From then on the server is asked every ten seconds: a newer list may have been lost.
  static const _readsAgainAfter = 15;
  static const _betweenLaterReads = 10;
  static const _gather = Duration(seconds: 2);
  static const _betweenRounds = Duration(seconds: 10);

  final ListCheckHost _host;
  final _told = <String, _Told>{};

  /// By card, the list this app last told them.
  final _said = <String, String>{};

  /// Lists this app had, and until when.
  final _past = <String, int>{};
  Uint8List _bytes;
  late String _own = hexOf(_bytes);
  Timer? _clock;
  int _now = 0;
  int _nextRead = 0;
  int _lastAnswer = 0;

  /// Since when this app's list is what it is.
  int _ownSince = 0;
  bool _isReading = false;
  Timer? _round;
  bool _isPausing = false;
  bool _isOver = false;

  /// Cards whose owners go on naming other people than this app shows.
  Set<String> get disagreeing => {
    for (final MapEntry(key: card, value: told) in _told.entries)
      if (told.isShown) card,
  };

  /// This app's list, as it goes into a key message for [card].
  Uint8List say(String card) {
    _said[card] = _own;
    return _bytes;
  }

  /// Somebody came or went.
  void changed() {
    final bytes = callListHash(_host.cardIds());
    final own = hexOf(bytes);
    if (_isOver || own == _own) return;
    final before = _own;
    _past[before] = _now;
    _past.remove(own);
    _own = own;
    _bytes = bytes;
    _ownSince = _now;
    for (final told in _told.values) {
      if (told.list != before && told.list != own) continue;
      told
        ..since = _now
        ..againAt = null
        ..isAnswered = false;
      _show(told, false);
    }
    _run();
    _planRound();
  }

  void gone(String card) {
    _said.remove(card);
    if (_told.remove(card)?.isShown ?? false) _host.onChange();
  }

  /// A key message of [card] held [list]. The same message again, by its [nonce], says nothing new.
  void heard(String card, Uint8List list, Uint8List nonce) {
    final hash = hexOf(list);
    final before = _told[card];
    if (before != null && before.list == hash) {
      if (samePublicBytes(before.nonce, nonce)) return;
      before.nonce = nonce;
      if (hash != _own) before.againAt = _now;
      return;
    }
    // What agreed last counts, however often they have named other lists since.
    final since =
        _past[hash] ?? (before?.list == _own ? null : before?.since) ?? _now;
    final told = _told[card] = _Told(hash, nonce, _now, since);
    if (before?.isShown ?? false) {
      // Still another list than this app's: what is shown stays until they agree.
      told.isShown = hash != _own;
      if (!told.isShown) _host.onChange();
    }
    if (hash != _own) _run();
  }

  void _show(_Told told, bool isShown) {
    if (told.isShown == isShown) return;
    told.isShown = isShown;
    _host.onChange();
  }

  // Telling the others when the list changed and no new key went out with it.

  void _planRound() {
    if (_round != null || _isPausing) return;
    _round = Timer(_gather, _tellAll);
  }

  void _tellAll() {
    _round = null;
    _isPausing = false;
    final late = [
      for (final MapEntry(key: card, value: list) in _said.entries)
        if (list != _own) card,
    ];
    if (late.isEmpty) return;
    late.forEach(_host.tell);
    _isPausing = true;
    _round = Timer(_betweenRounds, _tellAll);
  }

  // The clock, which runs only while there is something to wait for.

  void _run() =>
      _clock ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());

  void _tick() {
    _now++;
    _past.removeWhere((_, until) => _now - until >= shownAnywayAfter);
    final others = _told.values.where((told) => told.list != _own);
    if (others.isEmpty && _past.isEmpty) {
      _clock?.cancel();
      _clock = null;
      return;
    }
    for (final told in others.toList()) {
      if (_now - told.since >= shownAnywayAfter) _show(told, true);
    }
    if (_isReading || _now < _nextRead || !others.any(_isDue)) return;
    unawaited(_look());
  }

  bool _isDue(_Told told) =>
      _mayAnswer(told) ||
      _mayShow(told) ||
      !told.isShown &&
          _now - told.since >= _readsAgainAfter &&
          _now - _lastAnswer >= _betweenLaterReads;

  bool _mayAnswer(_Told told) =>
      !told.isAnswered &&
      _now - max(told.at, told.since) >= _answerAfter &&
      _now - (_past[told.list] ?? -_isLateFor) >= _isLateFor;

  /// Counted from when both lists are what they are: while people come and go, what others say is
  /// always a little behind.
  bool _mayShow(_Told told) {
    final bothSince = max(max(told.at, told.since), _ownSince);
    return !told.isShown &&
        _now - max(told.since, _ownSince) >= shownAfter &&
        (told.againAt ?? bothSince) - bothSince >= _againCountsAfter;
  }

  /// The server may know of somebody this app does not; only what it cannot explain counts.
  Future<void> _look() async {
    _isReading = true;
    final isRead = await _host.read();
    _isReading = false;
    _nextRead = _now + _betweenReads;
    if (isRead) _lastAnswer = _now;
    if (_isOver || !isRead || !_host.isComplete()) return;
    for (final MapEntry(key: card, value: told) in _told.entries.toList()) {
      if (told.list == _own) continue;
      if (_mayShow(told)) _show(told, true);
      if (!_mayAnswer(told)) continue;
      told.isAnswered = true;
      _host.tell(card);
    }
  }

  void dispose() {
    _isOver = true;
    _clock?.cancel();
    _round?.cancel();
  }
}
