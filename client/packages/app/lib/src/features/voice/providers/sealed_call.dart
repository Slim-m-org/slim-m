// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One encrypted call: its keys ([CallKeySession]) and what they are used on ([CallSeal]).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:slimm_api/api.dart' show CallKeyNews, CallPulse;
import 'package:slimm_call_keys/call_keys.dart';
import 'package:slimm_rtc/rtc.dart' show CallSeal;

import 'call_encryption_state.dart';

/// What a [SealedCall] tells whoever runs the call.
class SealedCallHost {
  const SealedCallHost({
    required this.onEnd,
    required this.onBroken,
    required this.onChange,
    required this.onClosed,
  });

  /// The keys are over: the call can neither send nor hear any more.
  final void Function(CallKeyEnd end) onEnd;

  /// Something could not be encrypted, so the call must end.
  final void Function(Object error) onBroken;
  final void Function() onChange;

  /// The call's room is gone.
  final void Function() onClosed;
}

class SealedCall {
  SealedCall({
    required CallCrypto crypto,
    required CallKeyServer server,
    required this.place,
    required SealedCallHost host,
    CallSeal? seal,
  }) : seal = seal ?? CallSeal(),
       _host = host {
    keys = CallKeySession(
      crypto: crypto,
      server: server,
      frames: _SealKeys(this.seal),
      place: place,
      onEnd: (end) => _tell(() => _host.onEnd(end)),
      onChange: () => _tell(_host.onChange),
      onKeptOut: (userId) {
        _keptOut.add(userId);
        _tell(_host.onChange);
      },
    );
    this.seal
      ..onFrameWithoutKey = keys.onFrameWithoutKey
      ..onBroken = ((error) => _tell(() => _host.onBroken(error)))
      ..onClosed = () {
        dispose();
        _host.onClosed();
      };
  }

  final CallPlace place;
  final CallSeal seal;
  final SealedCallHost _host;
  late final CallKeySession keys;
  final _keptOut = <String>{};
  bool _isDisposed = false;

  /// Whether the media is connected; until then nothing is said to be encrypted.
  bool isConnected = false;

  void _tell(void Function() what) {
    if (!_isDisposed) what();
  }

  /// Makes this app's first key, which the media needs before it connects, and brings the card.
  void start() => keys.start();

  void onNews(String callId, CallKeyNews news) => keys.onNews(callId, news);

  void onPulse(CallPulse pulse) => keys.onPulse(pulse);

  bool hears(String userId) =>
      keys.members.any((member) => member.userId == userId && member.isHeard);

  CallEncryptionState get state {
    final members = keys.members;
    final isOpen = members.isEmpty || members.any((member) => member.isHeard);
    return CallEncryptionState(
      phase: isConnected && isOpen
          ? CallEncryptionPhase.encrypted
          : CallEncryptionPhase.waitingForKeys,
      channelId: place.channelId,
      waiting: {
        for (final member in members)
          if (!member.isHeard && !member.isStuck) member.userId,
      },
      cannotDecrypt: {
        for (final member in members)
          if (member.isStuck) member.userId,
        ...keys.refused.keys,
      },
      leaving: keys.leaving,
      listsDiffer: keys.disagreeing,
      keptOut: {..._keptOut},
      isDeaf: keys.isDeaf,
      people: {for (final member in members) member.userId},
      cards: {for (final card in keys.wordCards) base64.encode(card)},
    );
  }

  /// Puts noise over every key; whatever still runs sends what nobody can open.
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    keys.dispose();
  }
}

class _SealKeys implements CallFrameKeys {
  const _SealKeys(this._seal);

  final CallSeal _seal;

  @override
  void useOwnKey(int slot, Uint8List key) => _seal.useOwnKey(slot, key);
  @override
  void clearOwnSlot(int slot, Uint8List noise) =>
      _seal.clearOwnSlot(slot, noise);
  @override
  void setKey(String userId, int slot, Uint8List key) =>
      _seal.setKey(userId, slot, key);
  @override
  void clearSlot(String userId, int slot, Uint8List noise) =>
      _seal.clearSlot(userId, slot, noise);
}
