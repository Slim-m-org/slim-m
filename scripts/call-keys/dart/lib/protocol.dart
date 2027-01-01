// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bytes of docs/call-encryption.md, section 5, written for clarity and for checking only.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sodium/sodium_sumo.dart';

const labelCardId = 'slim-m call card id v1\u0000';
const labelVouch = 'slim-m call card vouch v1\u0000';
const labelList = 'slim-m call list v1\u0000';
const labelCode = 'slim-m call code v1\u0000';
const labelCodeSalt = 'slim-m call code salt v1\u0000';
const infoMedia = 'slim-m call media v1';

/// Set aside for captions made on the speaker's own device; nothing uses it yet.
const infoCaption = 'slim-m call caption v1';

const _version = 1;
const _kindCard = 1;
const _kindKey = 2;
const cardBytes = 86;
const keyBoxBytes = 24 + 16 + 134;
const keyRing = 16;
const codeWords = 5;

/// Every try of somebody who looks for two calls with the same words costs this much.
const _codePasses = 16;
const _wordBits = 11;

class Refused implements Exception {
  const Refused(this.reason);

  final String reason;
}

Uint8List unhex(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2)
    int.parse(text.substring(i, i + 2), radix: 16),
]);

String hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Uint8List _join(List<List<int>> parts) {
  final out = BytesBuilder(copy: false);
  parts.forEach(out.add);
  return out.takeBytes();
}

Uint8List _hash(String label, List<int> body) =>
    Uint8List.fromList(sha256.convert([...ascii.encode(label), ...body]).bytes);

/// Everybody a sender knows of in the call, themselves included, in any order.
Uint8List listHash(List<Uint8List> ids) => _hash(labelList, _counted(ids));

Uint8List _counted(List<Uint8List> ids) {
  final sorted = [...ids]..sort((a, b) => hex(a).compareTo(hex(b)));
  final count = ByteData(2)..setUint16(0, sorted.length);
  return _join([count.buffer.asUint8List(), ...sorted]);
}

Uint8List cardId(Uint8List card) => _hash(labelCardId, card);

/// For public values only; secrets are compared by libsodium.
bool _equal(List<int> a, List<int> b) => hex(a) == hex(b);

class Card {
  const Card({
    required this.highest,
    required this.call,
    required this.channel,
    required this.subject,
    required this.role,
    required this.app,
    required this.abilities,
    required this.boxPublic,
  });

  /// The caller has checked the length.
  factory Card.decode(Uint8List bytes) => Card(
    highest: bytes[2],
    call: bytes.sublist(3, 19),
    channel: bytes.sublist(19, 35),
    subject: bytes.sublist(35, 51),
    role: bytes[51],
    app: bytes[52],
    abilities: bytes[53],
    boxPublic: bytes.sublist(54),
  );

  final int highest;
  final Uint8List call;
  final Uint8List channel;
  final Uint8List subject;
  final int role;
  final int app;
  final int abilities;
  final Uint8List boxPublic;

  Uint8List encode() => _join([
    [_version, _kindCard, highest],
    call,
    channel,
    subject,
    [role, app, abilities],
    boxPublic,
  ]);
}

Uint8List keyPlain(
  Uint8List from,
  Uint8List to,
  int number,
  Uint8List secret,
  Uint8List list,
) {
  final n = ByteData(4)..setUint32(0, number);
  return _join([
    [_version, _kindKey],
    from,
    to,
    n.buffer.asUint8List(),
    secret,
    list,
  ]);
}

/// Both ends of one key message as the receiver knows them, and the last secret of this sender.
class KeyContext {
  const KeyContext({
    required this.from,
    required this.to,
    required this.toSecret,
    this.last,
  });

  final Uint8List from;
  final Uint8List to;
  final SecureKey toSecret;
  final (int, Uint8List)? last;
}

class CallKeys {
  CallKeys(this._sodium)
    : _probe = SecureKey.fromList(
        _sodium,
        Uint8List(32)..fillRange(0, 32, 0x42),
      );

  final SodiumSumo _sodium;
  final SecureKey _probe;

  bool _verified(
    Uint8List publicKey,
    String label,
    Uint8List card,
    Uint8List signature,
  ) => _sodium.crypto.sign.verifyDetached(
    message: _join([ascii.encode(label), card]),
    signature: signature,
    publicKey: publicKey,
  );

  /// libsodium refuses a shared point of zero, which is what a key of small order gives.
  bool _weakBoxKey(Uint8List publicKey) {
    try {
      _sodium.crypto.scalarmult(n: _probe, p: publicKey).dispose();
      return false;
    } on SodiumException {
      return true;
    }
  }

  Card checkCard(
    Uint8List bytes, {
    required Uint8List vouch,
    required Uint8List pinnedServer,
    required Uint8List call,
    required Uint8List channel,
  }) {
    if (bytes.length != cardBytes) throw const Refused('length');
    if (bytes[0] != _version) throw const Refused('version');
    if (bytes[1] != _kindCard) throw const Refused('kind');
    if (bytes[2] < _version) throw const Refused('highest version');
    final card = Card.decode(bytes);
    final appFits = switch (card.role) {
      1 => card.app == 1 || card.app == 2,
      2 || 3 => card.app == 3,
      _ => throw const Refused('role'),
    };
    if (!appFits) throw const Refused('app');
    if (!_equal(card.call, call)) throw const Refused('call');
    if (!_equal(card.channel, channel)) throw const Refused('channel');
    if (_weakBoxKey(card.boxPublic)) throw const Refused('weak key');
    if (!_verified(pinnedServer, labelVouch, bytes, vouch)) {
      throw const Refused('vouch');
    }
    return card;
  }

  Uint8List sealKey(
    Uint8List plain, {
    required Uint8List nonce,
    required Uint8List to,
    required SecureKey fromSecret,
  }) => _join([
    nonce,
    _sodium.crypto.box.easy(
      message: plain,
      nonce: nonce,
      publicKey: to,
      secretKey: fromSecret,
    ),
  ]);

  /// Without a secret when the message repeats the last one: only its list counts then.
  ({int number, Uint8List? secret, Uint8List list}) openKey(
    Uint8List message,
    KeyContext ends,
  ) {
    if (message.length != keyBoxBytes) throw const Refused('length');
    final Uint8List plain;
    try {
      plain = _sodium.crypto.box.openEasy(
        cipherText: message.sublist(24),
        nonce: message.sublist(0, 24),
        publicKey: Card.decode(ends.from).boxPublic,
        secretKey: ends.toSecret,
      );
    } on SodiumException {
      throw const Refused('does not open');
    }
    if (plain[0] != _version) throw const Refused('version');
    if (plain[1] != _kindKey) throw const Refused('kind');
    if (!_equal(plain.sublist(2, 34), cardId(ends.from))) {
      throw const Refused('sender');
    }
    if (!_equal(plain.sublist(34, 66), cardId(ends.to))) {
      throw const Refused('receiver');
    }
    final number = ByteData.sublistView(plain, 66, 70).getUint32(0);
    final secret = plain.sublist(70, 102);
    final list = plain.sublist(102);
    if (number == 0) throw const Refused('number');
    if (ends.last case (final last, final known)) {
      if (number < last) throw const Refused('old key');
      if (number == last) {
        if (_sodium.memcmp(secret, known)) {
          return (number: number, secret: null, list: list);
        }
        throw const Refused('changed key');
      }
    }
    return (number: number, secret: secret, list: list);
  }

  /// One key per use, sender and key number. The info is plain ASCII.
  Uint8List derive(
    Uint8List secret,
    String label,
    Uint8List sender,
    int number,
  ) => _sodium.crypto.kdfHkdfSha256
      .expand(
        masterKey: SecureKey.fromList(_sodium, secret),
        context:
            '$label ${hex(sender)} ${number.toRadixString(16).padLeft(8, '0')}',
        outLen: 32,
      )
      .extractBytes();

  (Uint8List, List<String>) callCode(List<Uint8List> ids, List<String> words) {
    final digest = _hash(labelCode, _counted(ids));
    final out = _sodium.crypto.pwhash
        .callRaw(
          outLen: 16,
          password: Int8List.sublistView(digest),
          salt: _hash(labelCodeSalt, const []).sublist(0, 16),
          opsLimit: _codePasses,
          memLimit: 64 * 1024 * 1024,
          alg: CryptoPwhashAlgorithm.argon2id13,
        )
        .extractBytes();
    final code = [
      for (var word = 0; word < codeWords; word++)
        words[_bitsAt(out, word * _wordBits)],
    ];
    return (digest, code);
  }
}

int _bitsAt(List<int> bytes, int firstBit) {
  var value = 0;
  for (var bit = firstBit; bit < firstBit + _wordBits; bit++) {
    value = (value << 1) | ((bytes[bit ~/ 8] >> (7 - bit % 8)) & 1);
  }
  return value;
}
