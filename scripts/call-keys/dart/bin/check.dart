// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Checks `scripts/call-keys/vectors.json` with libsodium: `dart run bin/check.dart`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:call_keys_vectors/protocol.dart';
import 'package:sodium/sodium_sumo.dart';

typedef Json = Map<String, dynamic>;

var _checks = 0;

void _same(Object? got, Object? wanted, String what) {
  _checks++;
  if ('$got' != '$wanted') throw StateError('$what: got $got, wanted $wanted');
}

String? _refusal(void Function() run) {
  try {
    run();
    return null;
  } on Refused catch (refused) {
    return refused.reason;
  }
}

Future<void> main() async {
  final here = File.fromUri(Platform.script).parent.parent.parent;
  final made =
      jsonDecode(File('${here.path}/vectors.json').readAsStringSync()) as Json;
  final words = File(
    '${here.path}/../../crates/slimm-server/src/identity_wordlist.txt',
  ).readAsLinesSync();
  final sodium = await SodiumSumoInit.init();
  final calls = CallKeys(sodium);

  final cards = <String, Json>{
    for (final card in (made['cards'] as List).cast<Json>())
      card['name'] as String: card,
  };
  final server = unhex(made['server_public'] as String);
  final call = unhex(cards['alice']!['call'] as String);
  final channel = unhex(cards['alice']!['channel'] as String);
  Card check(Json c) => calls.checkCard(
    unhex(c['card'] as String),
    vouch: unhex(c['vouch'] as String),
    pinnedServer: server,
    call: call,
    channel: channel,
  );

  for (final c in cards.values) {
    final secret = SecureKey.fromList(sodium, unhex(c['box_secret'] as String));
    final card = Card(
      highest: c['highest'] as int,
      call: call,
      channel: channel,
      subject: unhex(c['subject'] as String),
      role: c['role'] as int,
      app: c['app'] as int,
      abilities: c['abilities'] as int,
      boxPublic: sodium.crypto.scalarmult.base(n: secret),
    ).encode();
    _same(hex(card), c['card'], '${c['name']} card');
    _same(hex(cardId(card)), c['card_id'], '${c['name']} card id');
    _same(_refusal(() => check(c)), null, '${c['name']} accepted');
  }

  KeyContext context(Json c) {
    final last = c['last_number'] as int?;
    return KeyContext(
      from: unhex(cards[c['from']]!['card'] as String),
      to: unhex(cards[c['to']]!['card'] as String),
      toSecret: SecureKey.fromList(
        sodium,
        unhex(cards[c['to']]!['box_secret'] as String),
      ),
      last: last == null ? null : (last, unhex(c['last_key'] as String)),
    );
  }

  Uint8List listOf(Json k) => listHash([
    for (final name in k['people'] as List)
      cardId(unhex(cards[name]!['card'] as String)),
  ]);

  for (final k in (made['keys'] as List).cast<Json>()) {
    final what = '${k['from']} to ${k['to']}';
    final ends = context(k);
    final secret = unhex(k['secret'] as String);
    final plain = keyPlain(
      cardId(ends.from),
      cardId(ends.to),
      k['number'] as int,
      secret,
      listOf(k),
    );
    _same(hex(plain), k['plain'], '$what plain');
    final sealed = calls.sealKey(
      plain,
      nonce: unhex(k['nonce'] as String),
      to: Card.decode(ends.to).boxPublic,
      fromSecret: SecureKey.fromList(
        sodium,
        unhex(cards[k['from']]!['box_secret'] as String),
      ),
    );
    _same(hex(sealed), k['message'], '$what message');
    final (:number, secret: got, :list) = calls.openKey(sealed, ends);
    final opened = got!;
    _same(hex(list), k['list'], '$what list');
    _same(number, k['number'], '$what number');
    _same(hex(opened), k['secret'], '$what secret');
    _same(number % keyRing, k['key_index'], '$what key index');
    _same(
      hex(calls.derive(opened, infoMedia, cardId(ends.from), number)),
      k['media_key'],
      '$what media',
    );
    _same(
      hex(calls.derive(opened, infoCaption, cardId(ends.from), number)),
      k['caption_key'],
      '$what caption',
    );
  }

  for (final c in (made['codes'] as List).cast<Json>()) {
    final ids = [
      for (final name in c['cards'] as List)
        cardId(unhex(cards[name]!['card'] as String)),
    ];
    final (digest, code) = calls.callCode(ids, words);
    _same(hex(digest), c['digest'], 'code digest');
    _same(code, c['words'], 'code words');
    final (_, reversed) = calls.callCode(ids.reversed.toList(), words);
    _same(reversed, c['words'], 'code in another order');
  }

  final badCards = (made['refused_cards'] as List).cast<Json>();
  for (final c in badCards) {
    _same(_refusal(() => check(c)), c['reason'], c['name'] as String);
  }
  final badKeys = (made['refused_keys'] as List).cast<Json>();
  for (final k in badKeys) {
    final message = unhex(k['message'] as String);
    final got = _refusal(() => calls.openKey(message, context(k)));
    _same(got, k['reason'], k['name'] as String);
  }
  for (final k in (made['repeated_keys'] as List).cast<Json>()) {
    final message = unhex(k['message'] as String);
    final (number: _, :secret, :list) = calls.openKey(message, context(k));
    _same(secret, null, k['name'] as String);
    _same(hex(list), hex(listOf(k)), '${k['name']} list');
  }
  stdout.writeln(
    'dart: every vector matches with libsodium ${sodium.version}, '
    '${badCards.length + badKeys.length} refusals hold, $_checks checks',
  );
}
