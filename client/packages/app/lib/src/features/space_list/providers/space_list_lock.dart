// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Locks the list of Spaces with the person's password in the official Space.
/// The format and the reasons are in docs/decisions/0174-your-spaces-follow-you.md.
library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';

import 'space_list_records.dart';

const _version = 1;
const _saltLength = 16;
const _nonceLength = 24;
const _tagLength = 16;
const _headerLength = 1 + _saltLength + _nonceLength;

/// The text is always filled up to this, so its size does not say how many Spaces there are.
const _paddedLength = 16 * 1024;

const _context = 'slim-m space list v1';
const _proofContext = 'slim-m space list v1 read';

/// A key made from a password, and the salt it was made with.
@immutable
class SpaceListKey {
  const SpaceListKey({required this.salt, required this.bytes});

  /// Null when what was saved cannot be used.
  static SpaceListKey? tryFromJson(Object? json) {
    if (json is! Map) return null;
    try {
      final salt = base64Decode('${json['salt']}');
      final bytes = base64Decode('${json['key']}');
      if (salt.length != _saltLength || bytes.length != 32) return null;
      return SpaceListKey(salt: salt, bytes: bytes);
    } on FormatException {
      return null;
    }
  }

  final Uint8List salt;
  final Uint8List bytes;

  /// Shown to the server to read the list back; says nothing about the key it is made from.
  List<int> get proof => const DartHmac(DartSha256())
      .calculateMacSync(
        utf8.encode(_proofContext),
        secretKeyData: SecretKeyData(bytes),
        nonce: const [],
      )
      .bytes;

  Map<String, Object?> toJson() => {
    'salt': base64Encode(salt),
    'key': base64Encode(bytes),
  };
}

/// Makes a key; swapped in tests, where the real one is slow and needs an isolate.
typedef SpaceListKeyMaker =
    Future<SpaceListKey> Function(
      String password, {
      required String userId,
      required Uint8List salt,
    });

Uint8List newSpaceListSalt() =>
    Uint8List.fromList(SecretKeyData.random(length: _saltLength).bytes);

/// Argon2id with the server's own password parameters, off the UI thread where there is another one.
///
/// The associated data is what keeps a server from handing out the salt of its stored
/// password hash and so already knowing the key.
Future<SpaceListKey> makeSpaceListKey(
  String password, {
  required String userId,
  required Uint8List salt,
}) async => SpaceListKey(
  salt: salt,
  bytes: await compute(_derive, (password, userId, salt)),
);

Future<Uint8List> _derive((String, String, Uint8List) from) async {
  final (password, userId, salt) = from;
  final key =
      await const DartArgon2id(
        memory: 19456,
        iterations: 2,
        parallelism: 1,
        hashLength: 32,
      ).deriveKey(
        secretKey: SecretKey(utf8.encode(password)),
        nonce: salt,
        associatedData: utf8.encode('$_context|$userId'),
      );
  return Uint8List.fromList(await key.extractBytes());
}

/// The list does not fit; nothing was locked.
class SpaceListTooBig implements Exception {
  const SpaceListTooBig();
}

/// A newer app wrote the list in a way this one does not know.
class SpaceListTooNew implements Exception {
  const SpaceListTooNew();
}

/// The salt the list was locked with.
///
/// Throws [SpaceListTooNew] for a newer format, and a [FormatException] for what is no list at all.
Uint8List spaceListSaltOf(Uint8List sealed) {
  if (sealed.isEmpty) throw const FormatException('an empty list of Spaces');
  if (sealed.first > _version) throw const SpaceListTooNew();
  if (sealed.first != _version || sealed.length < _headerLength + _tagLength) {
    throw const FormatException('not a list of Spaces');
  }
  return Uint8List.sublistView(sealed, 1, 1 + _saltLength);
}

/// The package's own Dart code everywhere, so a list locked in a browser opens on a phone.
const _cipher = DartXchacha20.poly1305Aead();

List<int> _authenticated(Uint8List salt, String userId) => [
  _version,
  ...salt,
  ...utf8.encode('$_context|$userId'),
];

Future<Uint8List> lockSpaceList(
  SpaceRecords records,
  SpaceListKey key, {
  required String userId,
}) async {
  final text = utf8.encode(jsonEncode({'spaces': records.toJson()}));
  if (text.length > _paddedLength - 4) throw const SpaceListTooBig();
  final padded = Uint8List(_paddedLength);
  ByteData.sublistView(padded).setUint32(0, text.length);
  padded.setAll(4, text);
  final box = await _cipher.encrypt(
    padded,
    secretKey: SecretKeyData(key.bytes),
    aad: _authenticated(key.salt, userId),
  );
  return Uint8List.fromList([
    _version,
    ...key.salt,
    ...box.nonce,
    ...box.cipherText,
    ...box.mac.bytes,
  ]);
}

/// Null when [key] is not the one it was locked with, or somebody changed it on the way.
Future<SpaceRecords?> openSpaceList(
  Uint8List sealed,
  SpaceListKey key, {
  required String userId,
}) async {
  final salt = spaceListSaltOf(sealed);
  final box = SecretBox(
    Uint8List.sublistView(sealed, _headerLength, sealed.length - _tagLength),
    nonce: Uint8List.sublistView(sealed, 1 + _saltLength, _headerLength),
    mac: Mac(Uint8List.sublistView(sealed, sealed.length - _tagLength)),
  );
  final Uint8List padded;
  try {
    padded = Uint8List.fromList(
      await _cipher.decrypt(
        box,
        secretKey: SecretKeyData(key.bytes),
        aad: _authenticated(salt, userId),
      ),
    );
  } on SecretBoxAuthenticationError {
    return null;
  }
  final length = ByteData.sublistView(padded).getUint32(0);
  final json = jsonDecode(utf8.decode(padded.sublist(4, 4 + length)));
  return SpaceRecords.fromJson((json as Map<String, dynamic>)['spaces']);
}

/// Makes a person's keys, and tries a password on a list from the server.
class SpaceListLocksmith {
  const SpaceListLocksmith(this._makeKey);

  final SpaceListKeyMaker _makeKey;

  Future<SpaceListKey> freshKey(String userId, String password) =>
      _makeKey(password, userId: userId, salt: newSpaceListSalt());

  /// The key [password] makes for [sealed], and what it opens; a damaged list opens for nobody.
  Future<(SpaceListKey, SpaceRecords?)> tryOpen(
    String userId,
    String password,
    Uint8List sealed,
  ) async {
    final Uint8List salt;
    try {
      salt = spaceListSaltOf(sealed);
    } on FormatException {
      return (await freshKey(userId, password), null);
    }
    final key = await _makeKey(password, userId: userId, salt: salt);
    return (key, await openSpaceList(sealed, key, userId: userId));
  }
}
