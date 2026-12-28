// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The wire side of encrypted calls (decision 0171), and that an older server changes nothing.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

final _cardId = 'ab' * 32;
final _person = {
  'user_id': 'u1',
  'card_id': _cardId,
  'card': base64.encode(Uint8List(86)),
  'vouch': base64.encode(Uint8List(64)),
};

const _token = {
  'url': 'wss://sfu.example.com',
  'room': 'channel-1',
  'token': 'jwt',
  'expires_at': 0,
  'can_publish': true,
};

SlimmApi _api(List<http.Request> seen, int status, [Object? body]) =>
    testApi((request) async {
      seen.add(request);
      return http.Response(
        body == null ? '' : jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );
    },
        session: SessionStore(
          tokens: const TokenPair(
            userId: 'alice',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ));

CallKeyNews? _news(Map<String, Object?> frame) {
  final event = ServerEvent.parse(
    jsonEncode({'channel_id': 'c1', 'call_id': 'k1', ...frame}),
  );
  return (event as CallKeysChanged?)?.news;
}

void main() {
  test('an app that says nothing of encryption asks as it always did',
      () async {
    final seen = <http.Request>[];
    final token = await _api(seen, 200, _token).voiceToken('c1');
    expect(seen.single.url.queryParameters.keys,
        isNot(anyElement(anyOf('encryption', 'not_encrypted'))));
    expect(token.call, isNull);
  });

  test('a token says what its call is, and an unknown reason is no lock',
      () async {
    final seen = <http.Request>[];
    Future<TokenCall?> call(Map<String, Object?> says) async =>
        (await _api(seen, 200, {
          ..._token,
          'call': {'call_id': 'k1', ...says},
        }).voiceToken('c1', encryption: 1, agreesToNormal: true))
            .call;
    expect((await call({'encrypted': true}))!.mode.isEncrypted, isTrue);
    expect(seen.single.url.queryParameters['encryption'], '1');
    expect(seen.single.url.queryParameters['not_encrypted'], 'true');
    final space = await call({'encrypted': false, 'normal_because': 'space'});
    expect(space!.mode.normalBecause, NormalCallReason.space);
    final later = await call({'encrypted': false, 'normal_because': 'moon'});
    expect(later!.mode.isEncrypted, isFalse);
    expect(later.mode.normalBecause, NormalCallReason.unknown);
    expect(await call({}), isNull);
  });

  test('a list with somebody unreadable in it is never complete', () async {
    CallKeysState state(List<Object?> people) => CallKeysState.fromJson({
          'call_id': 'k1',
          'people': people,
          'keys': [
            {'from_card': _cardId, 'sealed': base64.encode(Uint8List(174))},
            {'from_card': _cardId, 'sealed': '%'},
          ],
          'complete': true,
        });
    final good = state([_person]);
    expect(good.isComplete, isTrue);
    expect(good.keys, hasLength(1));
    final bad = state([
      _person,
      {..._person, 'card': '%'},
    ]);
    expect(bad.people, hasLength(1));
    expect(bad.isComplete, isFalse);
  });

  test('an older server answers the heartbeat with nothing', () async {
    final seen = <http.Request>[];
    expect(await _api(seen, 204).sendCallHeartbeat('c1', _cardId), isNull);
    final pulse = await _api(seen, 200, {
      'known': true,
      'replaced': false,
      'complete': true,
      'numbers': [
        {'card_id': _cardId, 'number': 3},
      ],
    }).sendCallHeartbeat('c1', _cardId);
    expect(pulse!.numbers, {_cardId: 3});
  });

  test('the frames of a call are read', () {
    final added =
        _news({'type': 'call.card', ..._person, 'replaces': 'cd' * 32});
    expect((added! as CallCardAdded).replaces, 'cd' * 32);
    final gone =
        _news({'type': 'call.card_gone', 'user_id': 'u1', 'card_id': _cardId});
    expect((gone! as CallCardGone).cardId, _cardId);
    final keptOut = _news({'type': 'call.kept_out', 'user_id': 'u1'});
    expect((keptOut! as CallKeptOut).userId, 'u1');
    final sent = _news({
      'type': 'call.keys',
      'from_card': _cardId,
      'to_card': 'cd' * 32,
      'number': 2,
      'sealed': base64.encode(Uint8List(174)),
    });
    expect((sent! as CallKeySent).sealed, hasLength(174));
    final wanted = _news({'type': 'call.keys_wanted', 'from_card': _cardId});
    expect((wanted! as CallKeyWanted).fromCard, _cardId);
    expect(_news({'type': 'call.keys', 'from_card': _cardId}), isNull);
    expect(_news({'type': 'call.card', ..._person, 'vouch': 4}), isNull);
  });

  test('a ring says what the call is when the server does', () {
    CallMode? ring(Map<String, Object?> says) => (ServerEvent.parse(jsonEncode({
          'type': 'call.ringing',
          'channel_id': 'c1',
          'ring_id': 'r1',
          'caller_id': 'u1',
          ...says,
        }))! as CallRinging)
            .mode;
    expect(ring({}), isNull);
    expect(ring({'encrypted': true})!.isEncrypted, isTrue);
  });
}
