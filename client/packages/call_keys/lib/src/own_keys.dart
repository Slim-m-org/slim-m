// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'dart:typed_data';

import 'call_card.dart';
import 'call_crypto.dart';

/// What [OwnKeys] needs of its call.
class OwnKeysHost {
  const OwnKeysHost({
    required this.useOwnKey,
    required this.clearOwnSlot,
    required this.sendToAll,
    required this.onSwitched,
  });

  final void Function(int slot, Uint8List key) useOwnKey;
  final void Function(int slot, Uint8List noise) clearOwnSlot;

  /// Sends the newest key to everybody; false when nobody is there to get it.
  final bool Function() sendToAll;

  /// Key [inUse] is in use, so whoever got none from it on hears nothing more.
  final void Function(int inUse) onSwitched;
}

/// This app's own secrets: when a new one is made and when it is used
/// (docs/call-encryption.md, section 6, "New secrets" and "Slots").
class OwnKeys {
  OwnKeys(this._crypto, this._cardId, this._host);

  /// Between sending a key and using it, so that it is there before the sound is.
  static const beforeUse = Duration(seconds: 1);

  /// By when a key is used although sending failed: a removed person must not go on hearing
  /// because the server refuses to pass a key on.
  static const latestUse = Duration(seconds: 5);
  static const keepOld = Duration(seconds: 10);
  static const gather = Duration(seconds: 1);
  static const joinGap = Duration(seconds: 10);
  static const longest = Duration(minutes: 10);

  final CallCrypto _crypto;
  final Uint8List _cardId;
  final OwnKeysHost _host;
  final _timers = <Timer>{};
  final _filled = <int>{};
  Timer? _change;
  Timer? _joinPause;
  Timer? _periodic;
  int _number = 0;
  int _inUse = 0;
  Uint8List _secret = Uint8List(0);

  /// The newest key, which may not be in use yet.
  int get number => _number;
  int get inUse => _inUse;
  Uint8List get secret => _secret;

  /// The first key is used at once: nobody can have heard anything yet.
  void begin() {
    _make();
    _use(_number, _secret);
  }

  /// Somebody came. True when a new key goes out to everybody because of it, now or in a
  /// moment; false when the newest one is young enough to be given to them.
  bool changeForNewcomer() {
    if (_change != null) return true;
    if (_joinPause != null) return false;
    _changeNow();
    return true;
  }

  /// Somebody is out: a new key, with everything that happens within a second taken together.
  void changeSoon() {
    _change ??= Timer(gather, _changeNow);
  }

  void _changeNow() {
    _change?.cancel();
    _change = null;
    _make();
    final (number, secret) = (_number, _secret);
    if (_host.sendToAll()) {
      _after(latestUse, () => _use(number, secret));
    } else {
      _use(number, secret);
    }
  }

  /// The server has key [number] and passes it on.
  void onSent(int number) {
    if (number != _number || number <= _inUse) return;
    final secret = _secret;
    _after(beforeUse, () => _use(number, secret));
  }

  void _make() {
    _number++;
    _secret = _crypto.random(32);
    _joinPause?.cancel();
    _joinPause = Timer(joinGap, () => _joinPause = null);
    _periodic?.cancel();
    _periodic = Timer(longest, _changeNow);
  }

  void _use(int number, Uint8List secret) {
    if (number <= _inUse) return;
    final old = _inUse;
    _inUse = number;
    _filled.add(number % keySlots);
    _host.useOwnKey(
      number % keySlots,
      _crypto.mediaKey(secret, _cardId, number),
    );
    if (old > 0) _after(keepOld, () => _clear(old));
    _host.onSwitched(number);
  }

  void _clear(int number) {
    final slot = number % keySlots;
    if (slot != _inUse % keySlots) _overwrite(slot);
  }

  void _overwrite(int slot) {
    _filled.remove(slot);
    _host.clearOwnSlot(slot, _crypto.random(32));
  }

  void _after(Duration wait, void Function() then) {
    late final Timer timer;
    timer = Timer(wait, () {
      _timers.remove(timer);
      then();
    });
    _timers.add(timer);
  }

  /// Every slot goes, the one in use too: what is still sent then, nobody can open.
  void dispose() {
    for (final timer in [..._timers, ?_change, ?_joinPause, ?_periodic]) {
      timer.cancel();
    }
    _timers.clear();
    _filled.toList().forEach(_overwrite);
    _secret.fillRange(0, _secret.length, 0);
  }
}
