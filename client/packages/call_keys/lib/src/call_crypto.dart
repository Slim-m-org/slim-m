// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart';

import 'call_card.dart';

const _kindKey = 2;
const _nonceBytes = 24;
const _orderBytes = 4;
const _plainBytes = 134;
const sealedKeyBytes = _nonceBytes + 16 + _plainBytes;

const callWordCount = 5;

/// Every try of somebody who looks for two calls with the same words costs this much.
const _wordPasses = 16;
const _wordBits = 11;

/// A card or key message that is not taken. [reason] is for logs and tests and holds no secret.
class RefusedBytes implements Exception {
  const RefusedBytes(this.reason);

  final String reason;

  @override
  String toString() => 'RefusedBytes: $reason';
}

/// This app's key pair for one call.
class CallKeyPair {
  CallKeyPair(this.public, this.secret);

  final Uint8List public;
  final SecureKey secret;

  void dispose() => secret.dispose();
}

/// Both ends of a key message as the receiver knows them, and the last secret of this sender.
class KeyEnds {
  const KeyEnds({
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

/// What a key message holds. [order] counts its sender's messages. [secret] is null when it repeats the last one; [list] is the hash of
/// everybody its sender knows of in the call, and counts either way.
typedef OpenedKey = ({
  int order,
  int number,
  Uint8List? secret,
  Uint8List list,
});

/// The bytes of docs/call-encryption.md, section 5, with libsodium.
class CallCrypto {
  CallCrypto(this._sodium)
    : _probe = SecureKey.fromList(
        _sodium,
        Uint8List(32)..fillRange(0, 32, 0x42),
      );

  static Future<CallCrypto> load() async =>
      CallCrypto(await SodiumSumoInit.init());

  final SodiumSumo _sodium;
  final SecureKey _probe;

  CallKeyPair newPair() {
    final pair = _sodium.crypto.box.keyPair();
    return CallKeyPair(pair.publicKey, pair.secretKey);
  }

  /// Tells two secrets apart later without keeping either.
  Uint8List traceOf(Uint8List secret) =>
      labelledHash('slim-m call key seen v1\u0000', secret);

  Uint8List random(int length) => _sodium.randombytes.buf(length);

  /// The card in [bytes] if every check of section 5.1 holds, in the order given there.
  CallCard checkCard(
    Uint8List bytes, {
    required Uint8List vouch,
    required Uint8List pinnedServer,
    required Uint8List call,
    required Uint8List channel,
  }) {
    if (bytes.length != cardBytes) throw const RefusedBytes('length');
    if (bytes[0] != 1) throw const RefusedBytes('version');
    if (bytes[1] != kindCard) throw const RefusedBytes('kind');
    if (bytes[2] < 1) throw const RefusedBytes('highest version');
    final card = CallCard.decode(bytes);
    final appFits = switch (CallRole.of(card.role)) {
      CallRole.person => card.app == 1 || card.app == 2,
      CallRole.bot || CallRole.spokenText => card.app == 3,
      null => throw const RefusedBytes('role'),
    };
    if (!appFits) throw const RefusedBytes('app');
    if (!samePublicBytes(card.call, call)) throw const RefusedBytes('call');
    if (!samePublicBytes(card.channel, channel)) {
      throw const RefusedBytes('channel');
    }
    if (_isWeak(card.boxPublic)) throw const RefusedBytes('weak key');
    if (vouch.length != 64 || !_isVouched(bytes, vouch, pinnedServer)) {
      throw const RefusedBytes('vouch');
    }
    return card;
  }

  bool _isVouched(Uint8List card, Uint8List vouch, Uint8List server) =>
      _sodium.crypto.sign.verifyDetached(
        message: joinBytes([
          ascii.encode('slim-m call card vouch v1\u0000'),
          card,
        ]),
        signature: vouch,
        publicKey: server,
      );

  /// libsodium refuses a shared point of zero, which is what a key of small order gives.
  bool _isWeak(Uint8List public) {
    try {
      _sodium.crypto.scalarmult(n: _probe, p: public).dispose();
      return false;
    } on SodiumException {
      return true;
    }
  }

  /// [secret] with its [number] and the sender's [list], sealed from the owner of [fromSecret] for the card [to].
  /// The nonce is [order], higher in each message of this sender, and [noise], which is random;
  /// only a test gives its own.
  Uint8List sealKey({
    required Uint8List from,
    required Uint8List to,
    required SecureKey fromSecret,
    required int order,
    required int number,
    required Uint8List secret,
    required Uint8List list,
    Uint8List? noise,
  }) {
    final plain = joinBytes([
      [1, _kindKey],
      cardIdOf(from),
      cardIdOf(to),
      _fourBytes(number),
      secret,
      list,
    ]);
    final once = joinBytes([
      _fourBytes(order),
      noise ?? random(_nonceBytes - _orderBytes),
    ]);
    final box = _sodium.crypto.box.easy(
      message: plain,
      nonce: once,
      publicKey: CallCard.decode(to).boxPublic,
      secretKey: fromSecret,
    );
    plain.fillRange(0, plain.length, 0);
    return joinBytes([once, box]);
  }

  static Uint8List _fourBytes(int count) =>
      (ByteData(4)..setUint32(0, count)).buffer.asUint8List();

  /// What is in [message] if every check of section 5.2 holds.
  OpenedKey openKey(Uint8List message, KeyEnds ends) {
    if (message.length != sealedKeyBytes) throw const RefusedBytes('length');
    final Uint8List plain;
    try {
      plain = _sodium.crypto.box.openEasy(
        cipherText: message.sublist(_nonceBytes),
        nonce: message.sublist(0, _nonceBytes),
        publicKey: CallCard.decode(ends.from).boxPublic,
        secretKey: ends.toSecret,
      );
    } on SodiumException {
      throw const RefusedBytes('does not open');
    }
    try {
      final order = ByteData.sublistView(message).getUint32(0);
      return _readKey(plain, ends, order);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  OpenedKey _readKey(Uint8List plain, KeyEnds ends, int order) {
    if (plain[0] != 1) throw const RefusedBytes('version');
    if (plain[1] != _kindKey) throw const RefusedBytes('kind');
    if (!samePublicBytes(plain.sublist(2, 34), cardIdOf(ends.from))) {
      throw const RefusedBytes('sender');
    }
    if (!samePublicBytes(plain.sublist(34, 66), cardIdOf(ends.to))) {
      throw const RefusedBytes('receiver');
    }
    final number = ByteData.sublistView(plain, 66, 70).getUint32(0);
    final secret = plain.sublist(70, 102);
    final list = plain.sublist(102);
    if (number == 0) throw const RefusedBytes('number');
    if (ends.last case (final last, final known)) {
      if (number < last) throw const RefusedBytes('old key');
      if (number == last) {
        if (_sodium.memcmp(secret, known)) {
          return (order: order, number: number, secret: null, list: list);
        }
        throw const RefusedBytes('changed key');
      }
    }
    return (order: order, number: number, secret: secret, list: list);
  }

  /// What LiveKit gets for the sender with [cardId] (section 5.3).
  Uint8List mediaKey(Uint8List secret, Uint8List cardId, int number) =>
      _derive(secret, 'slim-m call media v1', cardId, number);

  /// Set aside for captions made on the speaker's own device (section 9).
  Uint8List captionKey(Uint8List secret, Uint8List cardId, int number) =>
      _derive(secret, 'slim-m call caption v1', cardId, number);

  Uint8List _derive(Uint8List secret, String label, Uint8List id, int number) {
    final master = SecureKey.fromList(_sodium, secret);
    try {
      final key = _sodium.crypto.kdfHkdfSha256.expand(
        masterKey: master,
        context:
            '$label ${hexOf(id)} ${number.toRadixString(16).padLeft(8, '0')}',
        outLen: 32,
      );
      try {
        return key.extractBytes();
      } finally {
        key.dispose();
      }
    } finally {
      master.dispose();
    }
  }

  /// The five words for the people with [cardIds] (section 5.4). Takes 64 MiB
  /// and a good moment, so an app computes it away from its interface.
  List<String> callWords(List<Uint8List> cardIds, List<String> wordList) {
    final digest = labelledHash(
      'slim-m call code v1\u0000',
      countedAndSorted(cardIds),
    );
    final salt = labelledHash('slim-m call code salt v1\u0000', const []);
    final hashed = _sodium.crypto.pwhash.callRaw(
      outLen: 16,
      password: Int8List.sublistView(digest),
      salt: salt.sublist(0, 16),
      opsLimit: _wordPasses,
      memLimit: 64 * 1024 * 1024,
      alg: CryptoPwhashAlgorithm.argon2id13,
    );
    final bytes = hashed.extractBytes();
    hashed.dispose();
    return [
      for (var word = 0; word < callWordCount; word++)
        wordList[_bitsAt(bytes, word * _wordBits)],
    ];
  }
}

int _bitsAt(List<int> bytes, int firstBit) {
  var value = 0;
  for (var bit = firstBit; bit < firstBit + _wordBits; bit++) {
    value = (value << 1) | ((bytes[bit ~/ 8] >> (7 - bit % 8)) & 1);
  }
  return value;
}
