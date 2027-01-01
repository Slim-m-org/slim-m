// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'call_card.dart';
import 'list_doubts.dart';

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

/// What one person last told, against this app's own list.
class _Told {
  final doubts = ListDoubts();

  /// The place of their newest key message among all of theirs.
  int order = 0;
  String list = '';

  /// When they first said it.
  int at = 0;

  /// Since when they and this app have not agreed, if they do not.
  int since = 0;

  /// Since when they agree, if they do.
  int agreesSince = 0;

  /// When they said the same again although this app has another list.
  int? againAt;

  /// When they were last told this app's list because of what they said.
  int? answeredAt;
  bool isShown = false;
}

/// Compares the list of people in every key message with this app's own
/// (docs/call-encryption.md, section 6, "One list for everybody").
class ListCheck {
  ListCheck(this._host) : _bytes = callListHash(_host.cardIds());

  /// How long others may still tell a list this app had: a round every ten seconds, and the way.
  static const _isLateFor = 12;
  static const _answerAfter = 8;
  static const _betweenAnswers = 10;

  /// Sooner, somebody may only not have heard yet of whoever came or left.
  static const _againCountsAfter = 7;
  static const shownAfter = 10;
  static const shownAnywayAfter = 60;

  /// They must agree this long before what is shown goes: an instant is easily arranged.
  static const _agreesFor = 10;

  static const _mostGone = 256;
  static const _betweenReads = 3;

  /// From then on the server is asked every ten seconds: a newer list may have been lost.
  static const _readsAgainAfter = 15;
  static const _betweenLaterReads = 10;
  static const _gather = Duration(seconds: 2);
  static const _betweenRounds = Duration(seconds: 10);

  final ListCheckHost _host;
  final _told = <String, _Told>{};

  /// Of cards that are gone: whoever comes back with the same card goes on where they were.
  final _gone = <String, _Told>{};

  /// By card, the list this app last told them.
  final _said = <String, String>{};

  /// Lists this app had, until when, and who was in them.
  final _past = <String, (int, Set<String>)>{};
  late Set<String> _here = _textOf(_host.cardIds());
  Uint8List _bytes;
  late String _own = hexOf(_bytes);
  Timer? _clock;
  int _now = 0;
  int _nextRead = 0;
  int _lastAnswer = 0;
  int _lastDiffered = 0;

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

  static Set<String> _textOf(List<Uint8List> cardIds) => {
    for (final id in cardIds) hexOf(id),
  };

  /// Somebody came or went.
  void changed() {
    final cardIds = _host.cardIds();
    final bytes = callListHash(cardIds);
    final own = hexOf(bytes);
    if (_isOver || own == _own) return;
    final before = _own;
    _past[before] = (_now, _here);
    _past.remove(own);
    _own = own;
    _bytes = bytes;
    _here = _textOf(cardIds);
    _ownSince = _now;
    for (final told in _told.values) {
      told.doubts.explains(own);
      if (told.list == own) _agrees(told);
      if (told.list != before && told.list != own) continue;
      told
        ..since = _now
        ..againAt = null
        ..answeredAt = null;
    }
    _run();
    _planRound();
  }

  void gone(String card) {
    _said.remove(card);
    final told = _told.remove(card);
    if (told == null) return;
    _show(told, false);
    _gone.remove(card);
    _gone[card] = told..list = '';
    if (_gone.length > _mostGone) _gone.remove(_gone.keys.first);
  }

  /// A message of [card] held [list]. One that comes late or once more, which its [order] shows,
  /// says nothing. One that the server kept, not [isLive], is from some time after the last answer,
  /// which did not hold it.
  void heard(String card, Uint8List list, int order, {bool isLive = true}) {
    final known = _told[card];
    final told = known ?? _gone[card] ?? _Told();
    if (order <= told.order) return;
    _gone.remove(card);
    _told[card] = told..order = order;
    final hash = hexOf(list);
    if (hash == told.list) {
      if (hash != _own) {
        told.againAt = isLive ? _now : max(told.againAt ?? 0, _lastAnswer);
      }
      return;
    }
    // What agreed last counts, however often they have named other lists since.
    final hasDiffered = known != null && known.list != _own;
    final past = _past[hash];
    told
      ..since = past?.$1 ?? (hasDiffered ? told.since : _now)
      ..list = hash
      ..at = _now
      ..againAt = null
      ..answeredAt = null;
    if (past != null) told.doubts.names(past.$2);
    if (hash == _own) _agrees(told);
    _run();
  }

  void _agrees(_Told told) {
    told
      ..agreesSince = _now
      ..doubts.names(_here);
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
    _past.removeWhere((_, past) => _now - past.$1 >= shownAnywayAfter);
    // It goes on for as long as a difference is remembered, or that would last longer.
    if (_past.isEmpty &&
        _now - _lastDiffered > ListDoubts.remembered &&
        _told.values.every((told) => told.list == _own && !told.isShown)) {
      _clock?.cancel();
      _clock = null;
      return;
    }
    for (final told in _told.values.toList()) {
      _weigh(told);
    }
    if (_isReading || _now < _nextRead) return;
    if (_told.values.any((told) => told.list != _own && _isDue(told))) {
      unawaited(_look());
    }
  }

  /// What needs no answer of the server.
  void _weigh(_Told told) {
    if (told.list == _own) {
      if (_now - told.agreesSince >= _agreesFor) _show(told, false);
      return;
    }
    _lastDiffered = _now;
    final strange = _past.containsKey(told.list) ? null : told.list;
    final isEnough = told.doubts.differs(_now, _here, strange);
    if (isEnough || _now - told.since >= shownAnywayAfter) _show(told, true);
  }

  bool _isDue(_Told told) =>
      _mayAnswer(told) ||
      _mayShow(told) ||
      !told.isShown &&
          (_now - told.since >= _readsAgainAfter || told.doubts.isCounting) &&
          _now - _lastAnswer >= _betweenLaterReads;

  bool _mayAnswer(_Told told) =>
      _now - (told.answeredAt ?? -_betweenAnswers) >= _betweenAnswers &&
      _now - max(told.at, told.since) >= _answerAfter &&
      _now - (_past[told.list]?.$1 ?? -_isLateFor) >= _isLateFor;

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
      told.answeredAt = _now;
      _host.tell(card);
    }
  }

  void dispose() {
    _isOver = true;
    _clock?.cancel();
    _round?.cancel();
  }
}
