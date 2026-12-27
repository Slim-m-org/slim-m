// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:slimm_api/api.dart';

import 'call_card.dart';
import 'call_crypto.dart';
import 'call_place.dart';
import 'own_keys.dart';
import 'peer.dart';

/// Who gets this app's keys and whose keys it has, for one call (section 6).
///
/// Everything the server says is checked here or can only delay: it can keep people from hearing
/// each other, never make this app give a key to somebody who is not in [members].
class CallKeySession {
  CallKeySession({
    required CallCrypto crypto,
    required CallKeyServer server,
    required CallFrameKeys frames,
    required CallPlace place,
    required void Function(CallKeyEnd end) onEnd,
    void Function()? onChange,
    void Function(String userId)? onKeptOut,
  }) : _crypto = crypto,
       _server = server,
       _frames = frames,
       _place = place,
       _onEnd = onEnd,
       _onChange = onChange,
       _onKeptOut = onKeptOut,
       _pair = crypto.newPair();

  static const maxPeople = 50;
  static const _stuckAfter = Duration(seconds: 5);
  static const _nobodyAfter = Duration(seconds: 10);
  static const _sendTogether = Duration(milliseconds: 100);
  static const _waits = [1, 2, 4, 8, 16, 30];

  final CallCrypto _crypto;
  final CallKeyServer _server;
  final CallFrameKeys _frames;
  final CallPlace _place;
  final void Function(CallKeyEnd end) _onEnd;
  final void Function()? _onChange;
  final void Function(String userId)? _onKeptOut;
  final CallKeyPair _pair;

  late final Uint8List _card = CallCard(
    call: uuidBytes(_place.callId),
    channel: uuidBytes(_place.channelId),
    subject: uuidBytes(_place.userId),
    app: _place.app,
    boxPublic: _pair.public,
  ).encode();
  late final Uint8List _cardId = cardIdOf(_card);

  /// This app's card, as the heartbeat names it.
  late final String cardId = hexOf(_cardId);

  late final OwnKeys _own = OwnKeys(
    _crypto,
    _cardId,
    OwnKeysHost(
      useOwnKey: _frames.useOwnKey,
      clearOwnSlot: _frames.clearOwnSlot,
      sendToAll: _sendToAll,
      onSwitched: _forgetLeaving,
    ),
  );

  final _peers = <String, Peer>{};
  final _leaving = <String>{};
  final _refused = <String, String>{};

  /// Keys that came before their sender's card, which travels by another way.
  final _early = <String, Uint8List>{};
  final _goneAt = <String, int>{};
  int _news = 0;

  final _due = <String>{};
  Timer? _sendTimer;
  bool _isSending = false;
  int _sendTries = 0;

  Timer? _askTimer;
  int _asks = 0;
  bool _isAsking = false;
  bool _isReading = false;

  Timer? _bringTimer;
  bool _isBringing = false;
  int _bringTries = 0;

  Timer? _nobodyTimer;
  bool _isOver = false;

  /// Whether nobody's key came on the second try either, for which an app shows a button.
  bool isDeaf = false;

  /// Everybody who gets this app's keys, and nobody else.
  List<CallMember> get members => [
    for (final peer in _peers.values)
      CallMember(
        userId: peer.userId,
        cardId: peer.cardId,
        isHeard: !peer.isLacking,
        isStuck: peer.isStuck,
      ),
  ];

  /// People who are out, but can hear until the next key is in use.
  Set<String> get leaving => Set.unmodifiable(_leaving);

  /// People whose card was not taken, with the reason.
  Map<String, String> get refused => Map.unmodifiable(_refused);

  /// The cards the call's words cover, this app's included.
  List<Uint8List> get wordCards => [
    _cardId,
    for (final peer in _peers.values) cardIdOf(peer.person.card),
  ];

  /// Makes the first key, which is in place when this returns, and brings the card.
  void start() {
    _own.begin();
    unawaited(_bring());
  }

  /// Fetches what may have been missed, after the live connection was away.
  void catchUp() {
    if (!_isOver) unawaited(_read());
  }

  void onNews(String callId, CallKeyNews news) {
    if (_isOver || callId != _place.callId) return;
    _news++;
    switch (news) {
      case CallCardAdded(:final person, :final replaces):
        if (person.userId == _place.userId) {
          if (replaces == cardId) _end(CallKeyEnd.replaced);
          return;
        }
        _goneAt.remove(person.cardId);
        _take(person);
      case CallCardGone(cardId: final gone):
        _goneAt[gone] = _news;
        if (_peers[gone] case final peer?) _drop(peer);
      case CallKeptOut(:final userId):
        _onKeptOut?.call(userId);
      case CallKeySent(:final fromCard, :final toCard, :final sealed):
        if (toCard == cardId) _open(fromCard, sealed);
      case CallKeyWanted(:final fromCard):
        if (_peers.containsKey(fromCard)) _sendTo(fromCard);
    }
  }

  /// The heartbeat's answer: the only thing that shows a missed key or card.
  void onPulse(CallPulse pulse) {
    if (_isOver) return;
    if (pulse.isReplaced) return _end(CallKeyEnd.replaced);
    if (!pulse.isKnown) return unawaited(_bring());
    var isBehind = pulse.numbers.keys.any(
      (id) => id != cardId && !_peers.containsKey(id),
    );
    for (final peer in _peers.values) {
      final number = pulse.numbers[peer.cardId];
      if (number == null) {
        isBehind |= pulse.isComplete;
      } else {
        peer.announce(number);
      }
    }
    if (isBehind) unawaited(_read());
    _askSoon();
  }

  void dispose() {
    if (_isOver) return;
    _isOver = true;
    for (final timer in [_sendTimer, _askTimer, _bringTimer, _nobodyTimer]) {
      timer?.cancel();
    }
    for (final peer in _peers.values) {
      peer.dispose();
    }
    _peers.clear();
    _early.clear();
    _own.dispose();
    _pair.dispose();
  }

  void _end(CallKeyEnd end) {
    if (_isOver) return;
    dispose();
    _onEnd(end);
  }

  // The people.

  Future<void> _bring() async {
    if (_isBringing || _isOver) return;
    _isBringing = true;
    _bringTimer?.cancel();
    final asOf = _news;
    try {
      final state = await _server.putCard(_card);
      if (_isOver) return;
      _bringTries = 0;
      _apply(state, asOf);
      // A server that did not know the card has none of its keys either.
      if (!_isOver) _peers.keys.forEach(_sendTo);
    } on ApiException catch (error) {
      if (_isOver) return;
      if (!_endsWith(error)) {
        if (!_mayPass(error)) return _end(CallKeyEnd.refused);
        _bringTimer = Timer(_wait(_bringTries++), () => unawaited(_bring()));
      }
    } finally {
      _isBringing = false;
    }
  }

  Future<void> _read() async {
    if (_isReading || _isOver) return;
    _isReading = true;
    final asOf = _news;
    try {
      final state = await _server.readKeys(cardId);
      if (!_isOver) _apply(state, asOf);
    } on ApiException catch (error) {
      if (!_isOver) _handle(error);
    } finally {
      _isReading = false;
    }
  }

  /// Takes a list that was asked for when [asOf] pieces of news had come; later news wins.
  void _apply(CallKeysState state, int asOf) {
    if (state.callId != _place.callId) return _end(CallKeyEnd.callOver);
    for (final person in state.people) {
      if (person.userId == _place.userId) continue;
      if ((_goneAt[person.cardId] ?? -1) > asOf) continue;
      _take(person);
      _peers[person.cardId]?.announce(person.number);
    }
    if (state.isComplete) {
      final listed = {for (final person in state.people) person.cardId};
      _peers.values
          .where((p) => p.since <= asOf && !listed.contains(p.cardId))
          .toList()
          .forEach(_drop);
    }
    for (final key in state.keys) {
      _open(key.cardId, key.sealed);
    }
  }

  void _take(CallPerson person) {
    if (_peers.containsKey(person.cardId)) return;
    final reason = _faultOf(person);
    if (reason != null) {
      _early.remove(person.cardId);
      _refused[person.userId] = reason;
      _onChange?.call();
      return;
    }
    _refused.remove(person.userId);
    final before = _peers.values.where((p) => p.userId == person.userId);
    before.toList().forEach(_drop);
    if (_peers.length >= maxPeople - 1) return;
    final peer = Peer(person, _news);
    _peers[person.cardId] = peer;
    _nobodyTimer ??= Timer(_nobodyAfter, _checkHeard);
    _watch(peer);
    if (!_own.changeForNewcomer()) _sendTo(peer.cardId);
    if (_early.remove(person.cardId) case final sealed?) {
      _open(person.cardId, sealed);
    }
    _onChange?.call();
  }

  /// Why a person gets no key, or null when every check holds.
  String? _faultOf(CallPerson person) {
    final CallCard card;
    try {
      card = _crypto.checkCard(
        person.card,
        vouch: person.vouch,
        pinnedServer: _place.serverKey,
        call: uuidBytes(_place.callId),
        channel: uuidBytes(_place.channelId),
      );
      if (!samePublicBytes(card.subject, uuidBytes(person.userId))) {
        return 'subject';
      }
    } on RefusedBytes catch (refused) {
      return refused.reason;
    } on FormatException {
      return 'subject';
    }
    if (card.role != CallRole.person.wire) return 'role';
    if (hexOf(cardIdOf(person.card)) != person.cardId) return 'card id';
    if (!(_place.mayBeHere?.call(person.userId) ?? true)) return 'stranger';
    return null;
  }

  void _drop(Peer peer) {
    _peers.remove(peer.cardId);
    _due.remove(peer.cardId);
    peer.forget(
      _crypto,
      (slot, noise) => _frames.clearSlot(peer.userId, slot, noise),
    );
    _leaving.add(peer.userId);
    _own.changeSoon();
    if (_peers.isEmpty) {
      _nobodyTimer?.cancel();
      _nobodyTimer = null;
    }
    _onChange?.call();
  }

  void _forgetLeaving() {
    if (_leaving.isEmpty) return;
    _leaving.clear();
    _onChange?.call();
  }

  // Their keys.

  void _open(String fromCard, Uint8List sealed) {
    final peer = _peers[fromCard];
    if (peer == null) {
      if (_early.length < maxPeople) _early[fromCard] = sealed;
      return;
    }
    final (int, Uint8List)? opened;
    try {
      opened = _crypto.openKey(
        sealed,
        KeyEnds(
          from: peer.person.card,
          to: _card,
          toSecret: _pair.secret,
          last: peer.last,
        ),
      );
    } on RefusedBytes catch (refused) {
      AppLog.info(LogTag.voice, 'A call key was not taken: ${refused.reason}');
      return;
    }
    if (opened == null) return;
    peer.take(
      opened.$1,
      opened.$2,
      _crypto,
      install: (slot, key) => _frames.setKey(peer.userId, slot, key),
      clear: (slot, noise) => _frames.clearSlot(peer.userId, slot, noise),
    );
    if (!peer.isLacking) {
      peer.stuckTimer?.cancel();
      peer.stuckTimer = null;
      peer.isStuck = false;
    }
    isDeaf = false;
    _onChange?.call();
  }

  void _watch(Peer peer) {
    if (peer.stuckTimer != null || peer.isStuck) return;
    peer.stuckTimer = Timer(_stuckAfter, () {
      peer.stuckTimer = null;
      peer.isStuck = peer.isLacking;
      _onChange?.call();
    });
    // Somebody new to wait for begins with the short waits again.
    _asks = 0;
    _askTimer?.cancel();
    _askTimer = null;
    _askSoon();
  }

  void _askSoon() {
    final lacking = _peers.values.where((peer) => peer.isLacking);
    if (lacking.isEmpty) return;
    lacking.toList().forEach(_watch);
    if (_isAsking) return;
    _askTimer ??= Timer(_wait(_asks++), () => unawaited(_ask()));
  }

  /// First what the server kept, then the senders themselves.
  Future<void> _ask() async {
    _askTimer = null;
    _isAsking = true;
    await _read();
    _isAsking = false;
    if (_isOver) return;
    final lacking = [
      for (final peer in _peers.values)
        if (peer.isLacking) peer.cardId,
    ];
    if (lacking.isEmpty) return;
    _askSoon();
    try {
      await _server.wantKeys(cardId, lacking);
    } on ApiException catch (error) {
      if (!_isOver) _handle(error);
    }
  }

  void _checkHeard() {
    if (_peers.values.any((peer) => peer.isHeard)) return;
    if (!_place.isSecondTry) return _end(CallKeyEnd.nobodyHeard);
    isDeaf = true;
    _onChange?.call();
  }

  // This app's keys.

  bool _sendToAll() {
    _due.addAll(_peers.keys);
    if (_due.isEmpty) return false;
    _sendTries = 0;
    _sendTimer?.cancel();
    unawaited(_send());
    return true;
  }

  void _sendTo(String card) {
    _due.add(card);
    if (_sendTimer?.isActive ?? false) return;
    _sendTimer = Timer(_sendTogether, () => unawaited(_send()));
  }

  Future<void> _send() async {
    if (_isSending || _isOver) return;
    _isSending = true;
    try {
      while (_due.isNotEmpty && !_isOver) {
        final number = _own.number;
        final to = _due.where(_peers.containsKey).toList();
        _due.clear();
        if (to.isEmpty) return;
        try {
          await _server.sendKeys(cardId, number, [
            for (final card in to) _sealFor(_peers[card]!),
          ]);
        } on ApiException catch (error) {
          if (_isOver) return;
          _due.addAll(to);
          _handle(error);
          if (_isOver) return;
          _sendTimer?.cancel();
          _sendTimer = Timer(_wait(_sendTries++), () => unawaited(_send()));
          return;
        }
        if (_isOver) return;
        _sendTries = 0;
        _own.onSent(number);
      }
    } finally {
      _isSending = false;
    }
  }

  SealedCallKey _sealFor(Peer peer) => SealedCallKey(
    cardId: peer.cardId,
    sealed: _crypto.sealKey(
      from: _card,
      to: peer.person.card,
      fromSecret: _pair.secret,
      number: _own.number,
      secret: _own.secret,
    ),
  );

  // What the server refuses.

  void _handle(ApiException error) {
    if (_endsWith(error)) return;
    if (error case ConflictException(code: CallRefusal.cardUnknown)) {
      unawaited(_bring());
    }
  }

  /// Ends the session when [error] says that there is nothing left to do here.
  bool _endsWith(ApiException error) {
    final end = switch (error) {
      ConflictException(code: CallRefusal.isOver) => CallKeyEnd.callOver,
      ConflictException(code: CallRefusal.cardReplaced) => CallKeyEnd.replaced,
      ConflictException(code: CallRefusal.isFull) => CallKeyEnd.full,
      _ => null,
    };
    if (end != null) _end(end);
    return end != null;
  }

  bool _mayPass(ApiException error) => switch (error) {
    BadRequestException() ||
    ForbiddenException() ||
    NotFoundException() ||
    NotConfiguredException() => false,
    _ => true,
  };

  Duration _wait(int tries) =>
      Duration(seconds: _waits[tries.clamp(0, _waits.length - 1)]);
}
