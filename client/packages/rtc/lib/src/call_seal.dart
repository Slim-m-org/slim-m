// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Encrypts what one call sends and opens what it receives, decided on this device alone.
library;

import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_api/api.dart' show AppLog, LogLevel, LogTag;

import 'readable_failure.dart';

/// [CallSeal.named] takes no participant id with a bar, so nobody else can be given this app's own keys.
const _me = 'me|';
const _slots = 16;
const _keyBytes = 32;

/// The keys and cryptors of one encrypted call (docs/call-encryption.md, sections 6 and 11).
///
/// Orders are carried out one after the other in the order they were given, so a track that is
/// published while a key changes gets either the old key or the new one, never none.
class CallSeal {
  CallSeal({
    this.onFrameWithoutKey,
    this.onBroken,
    this.onClosed,
    rtc.FrameCryptorFactory? factory,
  }) : _factory = factory ?? rtc.frameCryptorFactory;

  /// How long a frame may be ahead of its key before it counts as missing.
  static const keyMayFollow = Duration(seconds: 1);

  /// Told of a member whose frames have used a slot for a while in which this app has no key.
  void Function(String userId, int slot)? onFrameWithoutKey;

  /// Told once when something could not be encrypted or a key did not go in; the call must end.
  void Function(Object error)? onBroken;

  /// Told when the call's room is gone.
  void Function()? onClosed;

  final rtc.FrameCryptorFactory _factory;
  final _covers = <SealCover>{};
  final _keys = <String, Map<int, Uint8List>>{};
  final _newest = <String, int>{};

  /// By participant id, whose it is, for as long as the call runs.
  final _names = <String, String>{};
  final _waiting = <Timer>{};
  Future<rtc.KeyProvider>? _provider;
  Future<void> _last = Future.value();
  int? _slot;
  int _keyNews = 0;
  bool _isBroken = false;
  bool _isClosed = false;

  /// Completes when every key given so far is in place; throws when this app has none of its own.
  Future<void> ready() => _inOrder(() async {
        await _keysOfCall;
        if (_slot == null) throw const CallKeyMissing();
      });

  /// Puts this app's key into [slot] and moves every running track to it.
  void useOwnKey(int slot, Uint8List key) => _order(() async {
        await _put(_me, slot, key);
        _slot = slot;
        for (final cover in _covers.where((cover) => cover.sends)) {
          await _use(cover);
        }
      });

  void clearOwnSlot(int slot, Uint8List noise) =>
      _order(() => _put(_me, slot, noise));

  void setKey(String userId, int slot, Uint8List key) {
    _keyNews++;
    (_keys[userId] ??= {})[slot] = key;
    _newest[userId] = slot;
    _orderFor(userId, slot, key);
  }

  void clearSlot(String userId, int slot, Uint8List noise) {
    _keys[userId]?.remove(slot);
    _orderFor(userId, slot, noise);
  }

  void _orderFor(String userId, int slot, Uint8List key) {
    final ids = [
      for (final MapEntry(key: id, value: user) in _names.entries)
        if (user == userId) id,
    ];
    if (ids.isEmpty) return;
    _order(() async {
      for (final id in ids) {
        await _put(id, slot, key);
      }
    });
  }

  /// Says whose participant ids are whose, which the call often learns after their first track.
  ///
  /// An id that changes hands ends the call: one member would be heard under another's name.
  void named(Iterable<(String, String)> people) {
    for (final (id, user) in people) {
      if (id.isEmpty || user.isEmpty) continue;
      final known = _names[id];
      if (known == user) continue;
      if (known != null || id.contains('|')) {
        return failed(const CallPeopleMixedUp());
      }
      _names[id] = user;
      final keys = {...?_keys[user]};
      if (keys.isEmpty) continue;
      _keyNews++;
      _order(() async {
        for (final MapEntry(key: slot, value: key) in keys.entries) {
          // Cleared since: the order that puts noise there may already be behind this one.
          if (_keys[user]?[slot] == key) await _put(id, slot, key);
        }
      });
    }
  }

  /// Encrypts [sender] from its first frame; throws rather than let it send in the clear.
  Future<SealCover> coverSender(rtc.RTCRtpSender sender) => _inOrder(() async {
        if (_slot == null) throw const CallKeyMissing();
        final cryptor = await _factory.createFrameCryptorForRtpSender(
          participantId: _me,
          sender: sender,
          algorithm: rtc.Algorithm.kAesGcm,
          keyProvider: await _keysOfCall,
        );
        return _start(SealCover._(cryptor, sender.track?.id, sends: true));
      });

  /// Opens what [receiver] gets with the keys of whoever [participantId] is; without one it plays nothing.
  Future<SealCover> coverReceiver(
    rtc.RTCRtpReceiver receiver,
    String participantId,
  ) =>
      _inOrder(() async {
        final cryptor = await _factory.createFrameCryptorForRtpReceiver(
          participantId: participantId,
          receiver: receiver,
          algorithm: rtc.Algorithm.kAesGcm,
          keyProvider: await _keysOfCall,
        );
        return _start(SealCover._(cryptor, null, sends: false));
      });

  Future<SealCover> _start(SealCover cover) async {
    _covers.add(cover);
    cover._cryptor.onFrameCryptorStateChanged =
        (id, state) => _heard(cover, id, state);
    await _use(cover);
    if (!await cover._cryptor.setEnabled(true)) throw const CallKeyMissing();
    return cover;
  }

  /// Receivers read the slot off each frame; the order only makes the cryptor ready.
  Future<void> _use(SealCover cover) async {
    final slot = cover.sends ? _slot! : 0;
    if (!await cover._cryptor.setKeyIndex(slot)) throw const CallKeyMissing();
  }

  Future<void> _put(String id, int slot, Uint8List key) async {
    final keys = await _keysOfCall;
    if (!await keys.setKey(participantId: id, index: slot, key: key)) {
      throw const CallKeyMissing();
    }
  }

  Future<rtc.KeyProvider> get _keysOfCall =>
      _provider ??= _factory.createDefaultKeyProvider(
        rtc.KeyProviderOptions(
          sharedKey: false,
          ratchetSalt: Uint8List.fromList('LKFrameEncryptionKey'.codeUnits),
          ratchetWindowSize: 0,
          failureTolerance: -1,
          // Random, so that no frame can pass as one the server left open on purpose.
          uncryptedMagicBytes: _randomBytes(),
          keyRingSize: _slots,
          discardFrameWhenCryptorNotReady: true,
          keyDerivationAlgorithm: rtc.KeyDerivationAlgorithm.kHKDF,
        ),
      );

  void _heard(SealCover cover, String id, rtc.FrameCryptorState state) {
    cover._state = state;
    if (_isClosed) return;
    if (state == rtc.FrameCryptorState.FrameCryptorStateNew ||
        state == rtc.FrameCryptorState.FrameCryptorStateOk) {
      return;
    }
    AppLog.at(
      cover.sends ? LogLevel.warning : LogLevel.debug,
      LogTag.voice,
      'Call encryption for $id: ${state.name}',
    );
    if (state != rtc.FrameCryptorState.FrameCryptorStateMissingKey) return;
    if (cover.sends) return _broke(const CallKeyMissing());
    _waitForKey(cover, id);
  }

  /// WebRTC names no slot; one that was never filled can only be the next.
  void _waitForKey(SealCover cover, String id) {
    final news = _keyNews;
    late final Timer timer;
    timer = Timer(keyMayFollow, () {
      _waiting.remove(timer);
      final user = _names[id];
      final newest = _newest[user];
      if (user == null || newest == null || news != _keyNews) return;
      if (cover._state != rtc.FrameCryptorState.FrameCryptorStateMissingKey) {
        return;
      }
      onFrameWithoutKey?.call(user, (newest + 1) % _slots);
    });
    _waiting.add(timer);
  }

  /// Lets go of a cover whose sender or receiver carries nothing any more.
  Future<void> uncover(SealCover cover) => _inOrder(() async {
        if (_covers.remove(cover)) await cover._cryptor.dispose();
      });

  /// Frees everything, after what was ordered before it; the call's connections are closed by then.
  Future<void> close() async {
    if (_isClosed) return;
    _isClosed = true;
    for (final timer in _waiting) {
      timer.cancel();
    }
    _keys.clear();
    onClosed?.call();
    await _inOrder(() async {
      for (final cover in _covers.toList()) {
        await cover._cryptor.dispose();
      }
      _covers.clear();
      await (await _provider)?.dispose();
    });
  }

  Future<T> _inOrder<T>(Future<T> Function() work) {
    final done = _last.then((_) => work());
    _last = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  void _order(Future<void> Function() work) {
    if (_isClosed) return;
    _inOrder(work).then((_) {}, onError: _broke);
  }

  /// Tells the call that something could not be encrypted.
  void failed(Object error) => _broke(error);

  void _broke(Object error) {
    if (_isBroken || _isClosed) return;
    _isBroken = true;
    AppLog.warning(LogTag.voice, 'Call encryption failed', error: error);
    onBroken?.call(error);
  }
}

Uint8List _randomBytes() {
  final random = Random.secure();
  return Uint8List.fromList(
    [for (var i = 0; i < _keyBytes; i++) random.nextInt(256)],
  );
}

/// One sender or receiver whose frames are encrypted or opened.
class SealCover {
  SealCover._(this._cryptor, this.trackId, {required this.sends});

  final rtc.FrameCryptor _cryptor;

  /// The track a sender began with, which its offer names.
  final String? trackId;
  final bool sends;
  rtc.FrameCryptorState _state = rtc.FrameCryptorState.FrameCryptorStateNew;
}

/// The server gave one participant id to two people.
class CallPeopleMixedUp implements Exception, ReadableFailure {
  const CallPeopleMixedUp();

  @override
  String toString() => 'Two people share one place in this call.';
}

/// An encrypted call has no key for what it was about to send.
class CallKeyMissing implements Exception, ReadableFailure {
  const CallKeyMissing();

  @override
  String toString() => 'This call has no key to encrypt with.';
}
