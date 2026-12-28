// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `scripts/call-keys/vectors.json`, which the server and a second program in Rust check too.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:slimm_call_keys/src/call_card.dart';
import 'package:slimm_call_keys/src/call_crypto.dart';
import 'package:slimm_test_support/source_gates.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:test/test.dart';

typedef Json = Map<String, dynamic>;

Uint8List unhex(Object? text) => Uint8List.fromList([
  for (var i = 0; i < (text! as String).length; i += 2)
    int.parse((text as String).substring(i, i + 2), radix: 16),
]);

String? refusal(void Function() run) {
  try {
    run();
    return null;
  } on RefusedBytes catch (refused) {
    return refused.reason;
  }
}

Future<void> main() async {
  final root = findRepoRoot().path;
  final made =
      jsonDecode(
            File('$root/scripts/call-keys/vectors.json').readAsStringSync(),
          )
          as Json;
  final words = File(
    '$root/crates/slimm-server/src/identity_wordlist.txt',
  ).readAsLinesSync();
  final sodium = await SodiumSumoInit.init();
  final crypto = CallCrypto(sodium);
  List<Json> list(String name) => (made[name] as List).cast<Json>();
  final cards = {for (final card in list('cards')) card['name']: card};
  final alice = cards['alice']!;

  void check(Json c) => crypto.checkCard(
    unhex(c['card']),
    vouch: unhex(c['vouch']),
    pinnedServer: unhex(made['server_public']),
    call: unhex(alice['call']),
    channel: unhex(alice['channel']),
  );
  KeyEnds ends(Json key) => KeyEnds(
    from: unhex(cards[key['from']]!['card']),
    to: unhex(cards[key['to']]!['card']),
    toSecret: SecureKey.fromList(
      sodium,
      unhex(cards[key['to']]!['box_secret']),
    ),
    last: switch (key['last_number']) {
      final int number => (number, unhex(key['last_key'])),
      _ => null,
    },
  );

  Uint8List listOf(Json key) => callListHash([
    for (final name in key['people'] as List) unhex(cards[name]!['card_id']),
  ]);

  test('cards have the agreed bytes and ids', () {
    for (final c in cards.values) {
      final card = CallCard(
        highest: c['highest'] as int,
        call: unhex(c['call']),
        channel: unhex(c['channel']),
        subject: unhex(c['subject']),
        role: c['role'] as int,
        app: c['app'] as int,
        abilities: c['abilities'] as int,
        boxPublic: CallCard.decode(unhex(c['card'])).boxPublic,
      ).encode();
      expect(hexOf(card), c['card']);
      expect(hexOf(cardIdOf(card)), c['card_id']);
      expect(refusal(() => check(c)), isNull);
    }
  });

  test('a bad card is refused for its own reason', () {
    final bad = list('refused_cards');
    expect(bad, hasLength(greaterThan(10)));
    for (final c in bad) {
      expect(refusal(() => check(c)), c['reason'], reason: '${c['name']}');
    }
  });

  test('keys are sealed, opened and derived as agreed', () {
    for (final key in list('keys')) {
      final both = ends(key);
      final number = key['number'] as int;
      final nonce = unhex(key['nonce']);
      final order = ByteData.sublistView(nonce).getUint32(0);
      final sealed = crypto.sealKey(
        from: both.from,
        to: both.to,
        fromSecret: SecureKey.fromList(
          sodium,
          unhex(cards[key['from']]!['box_secret']),
        ),
        order: order,
        number: number,
        secret: unhex(key['secret']),
        list: listOf(key),
        noise: nonce.sublist(4),
      );
      expect(hexOf(sealed), key['message']);
      final opened = crypto.openKey(sealed, both);
      final (order: gotOrder, number: gotNumber, secret: got, :list) = opened;
      expect(gotOrder, order);
      final secret = got!;
      expect(hexOf(list), key['list']);
      expect(gotNumber, number);
      expect(hexOf(secret), key['secret']);
      final sender = cardIdOf(both.from);
      expect(hexOf(crypto.mediaKey(secret, sender, number)), key['media_key']);
      expect(
        hexOf(crypto.captionKey(secret, sender, number)),
        key['caption_key'],
      );
      expect(number % keySlots, key['key_index']);
    }
  });

  test('a bad key message is refused and a repeated one does nothing', () {
    final bad = list('refused_keys');
    expect(bad, hasLength(greaterThan(8)));
    for (final key in bad) {
      final reason = refusal(
        () => crypto.openKey(unhex(key['message']), ends(key)),
      );
      expect(reason, key['reason'], reason: '${key['name']}');
    }
    for (final key in list('repeated_keys')) {
      final opened = crypto.openKey(unhex(key['message']), ends(key));
      expect(opened.secret, isNull, reason: '${key['name']}');
      expect(hexOf(opened.list), hexOf(listOf(key)));
    }
  });

  test('everybody reads the same words, in whatever order they came', () {
    for (final code in list('codes')) {
      final ids = [
        for (final name in code['cards'] as List)
          unhex(cards[name]!['card_id']),
      ];
      expect(crypto.callWords(ids, words), code['words']);
      expect(crypto.callWords(ids.reversed.toList(), words), code['words']);
    }
  });
}
