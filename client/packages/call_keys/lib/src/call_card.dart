// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

/// The highest version of the formats this app can do, as it tells the server.
const callKeysVersion = 1;

/// How many keys of one sender WebRTC holds; a key's slot is its number modulo this.
const keySlots = 16;

const cardBytes = 86;
const kindCard = 1;

/// Who a card is about; the numbers are part of the format.
enum CallRole {
  person(1),
  bot(2),
  spokenText(3);

  const CallRole(this.wire);

  final int wire;

  static CallRole? of(int wire) =>
      values.where((role) => role.wire == wire).firstOrNull;
}

/// The fields of a card (section 5.1).
class CallCard {
  const CallCard({
    this.highest = callKeysVersion,
    required this.call,
    required this.channel,
    required this.subject,
    this.role = 1,
    required this.app,
    this.abilities = 0,
    required this.boxPublic,
  });

  /// [bytes] have the length of a card.
  factory CallCard.decode(Uint8List bytes) => CallCard(
    highest: bytes[2],
    call: bytes.sublist(3, 19),
    channel: bytes.sublist(19, 35),
    subject: bytes.sublist(35, 51),
    role: bytes[51],
    app: bytes[52],
    abilities: bytes[53],
    boxPublic: bytes.sublist(54),
  );

  static const installedApp = 1;
  static const browser = 2;

  final int highest;
  final Uint8List call;
  final Uint8List channel;
  final Uint8List subject;
  final int role;
  final int app;
  final int abilities;
  final Uint8List boxPublic;

  Uint8List encode() => joinBytes([
    [1, kindCard, highest],
    call,
    channel,
    subject,
    [role, app, abilities],
    boxPublic,
  ]);
}

Uint8List cardIdOf(Uint8List card) =>
    labelledHash('slim-m call card id v1\u0000', card);

/// Everybody a sender knows of in the call, themselves included, in any order (section 5.2).
Uint8List callListHash(List<Uint8List> cardIds) =>
    labelledHash('slim-m call list v1\u0000', countedAndSorted(cardIds));

Uint8List countedAndSorted(List<Uint8List> cardIds) {
  final byText = {for (final id in cardIds) hexOf(id): id};
  final sorted = [
    for (final text in byText.keys.toList()..sort()) byText[text]!,
  ];
  final count = ByteData(2)..setUint16(0, sorted.length);
  return joinBytes([count.buffer.asUint8List(), ...sorted]);
}

Uint8List labelledHash(String label, List<int> body) =>
    Uint8List.fromList(sha256.convert([...ascii.encode(label), ...body]).bytes);

Uint8List joinBytes(List<List<int>> parts) {
  final out = BytesBuilder(copy: false);
  parts.forEach(out.add);
  return out.takeBytes();
}

String hexOf(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// The 16 bytes of a UUID in its usual spelling.
Uint8List uuidBytes(String uuid) {
  final digits = uuid.replaceAll('-', '');
  if (digits.length != 32) throw FormatException('Not a UUID', uuid);
  return Uint8List.fromList([
    for (var at = 0; at < 32; at += 2)
      int.parse(digits.substring(at, at + 2), radix: 16),
  ]);
}

/// The one way to write [id], which the server uses everywhere.
String uuidText(List<int> id) {
  final hex = hexOf(id);
  return [
    for (final (from, to) in [(0, 8), (8, 12), (12, 16), (16, 20), (20, 32)])
      hex.substring(from, to),
  ].join('-');
}

/// For public values only; secrets are compared by libsodium.
bool samePublicBytes(List<int> a, List<int> b) => hexOf(a) == hexOf(b);
