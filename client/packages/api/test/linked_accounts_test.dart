// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The linked-accounts model and its JSON routes, at the HTTP boundary.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _link = {
  'provider': 'discord',
  'username': 'nick#0',
  'display_name': 'Nick',
  'linked_at': 1700000000000,
};

SlimmApi _api(List<http.Request> seen, http.Response Function(http.Request) r) {
  return testApi((request) async {
    seen.add(request);
    return r(request);
  },
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'user-1',
          accessToken: 'access',
          refreshToken: 'refresh',
          accessExpiresAt: 0,
        ),
      ));
}

http.Response _json(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

void main() {
  test('LinkedAccount.fromJson reads every field', () {
    final link = LinkedAccount.fromJson(_link);
    expect(link.isDiscord, isTrue);
    expect(link.username, 'nick#0');
    expect(link.displayName, 'Nick');
    expect(link.linkedAt, 1700000000000);
  });

  test('a Slack link carries the name and the workspace', () {
    final link = LinkedAccount.fromJson({
      ..._link,
      'provider': 'slack',
      'username': 'U0BEN',
      'display_name': 'Ben',
      'workspace': 'Harbour',
    });
    expect((link.displayName, link.workspace), ('Ben', 'Harbour'));
  });

  test('a workspace that is null or absent stays null', () {
    expect(LinkedAccount.fromJson(_link).workspace, isNull);
    expect(
      LinkedAccount.fromJson({..._link, 'workspace': null}).workspace,
      isNull,
    );
  });

  test('a null display name stays null', () {
    final link = LinkedAccount.fromJson({..._link, 'display_name': null});
    expect(link.displayName, isNull);
  });

  test('myLinkedAccounts and linkedAccountsOf hit their routes', () async {
    final seen = <http.Request>[];
    final api = _api(seen, (_) => _json([_link]));
    expect((await api.myLinkedAccounts()).single.username, 'nick#0');
    expect((await api.linkedAccountsOf('u-2')).single.username, 'nick#0');
    expect(seen.map((r) => '${r.method} ${r.url.path}'), [
      'GET /me/links',
      'GET /users/u-2/links',
    ]);
  });

  test('startDiscordLink answers the url', () async {
    final seen = <http.Request>[];
    final api = _api(seen, (_) => _json({'url': 'https://discord.com/x'}));
    final start = await api.startDiscordLink();
    expect(start.url, 'https://discord.com/x');
    expect(start.lifetime, isNull);
    expect(seen.single.method, 'POST');
    expect(seen.single.url.path, '/me/links/discord/start');
  });

  test('a 501 start is NotConfiguredException', () async {
    final api = _api([], (_) => http.Response('', 501));
    expect(api.startDiscordLink(), throwsA(isA<NotConfiguredException>()));
  });

  test('completeDiscordLink posts the code and answers the account', () async {
    final seen = <http.Request>[];
    final api = _api(seen, (_) => _json(_link));
    final linked = await api.completeDiscordLink('ABCDE-FGHJK');
    expect(linked.username, 'nick#0');
    expect(seen.single.method, 'POST');
    expect(seen.single.url.path, '/me/links/discord/complete');
    expect(jsonDecode(seen.single.body), {'code': 'ABCDE-FGHJK'});
  });

  test('a refused code is NotFound and a taken account is Conflict', () async {
    final refused = _api([], (_) => _json({'error': 'nope'}, 404));
    expect(
      refused.completeDiscordLink('x'),
      throwsA(isA<NotFoundException>()),
    );
    final taken = _api([], (_) => _json({'error': 'taken'}, 409));
    expect(taken.completeDiscordLink('x'), throwsA(isA<ConflictException>()));
  });

  test('Slack is linked at its own routes', () async {
    final seen = <http.Request>[];
    final api = _api(seen, (request) {
      if (request.method == 'DELETE') return http.Response('', 204);
      return _json(request.url.path.endsWith('start')
          ? {'url': 'https://slack.com/x'}
          : {..._link, 'provider': 'slack', 'username': 'U0BEN'});
    });
    expect((await api.startSlackLink()).url, 'https://slack.com/x');
    final linked = await api.completeSlackLink('ABCDE');
    expect(linked.isSlack, isTrue);
    await api.unlinkSlack();
    expect(seen.map((r) => '${r.method} ${r.url.path}'), [
      'POST /me/links/slack/start',
      'POST /me/links/slack/complete',
      'DELETE /me/links/slack',
    ]);
  });

  test('unlinkDiscord sends DELETE and accepts 204', () async {
    final seen = <http.Request>[];
    final api = _api(seen, (_) => http.Response('', 204));
    await api.unlinkDiscord();
    expect(seen.single.method, 'DELETE');
    expect(seen.single.url.path, '/me/links/discord');
  });

  test('avatar_updated_at is read, and absent means no picture', () {
    final withPicture =
        LinkedAccount.fromJson({..._link, 'avatar_updated_at': 5});
    expect(withPicture.avatarUpdatedAt, 5);
    expect(LinkedAccount.fromJson(_link).avatarUpdatedAt, isNull);
  });

  test('fetchLinkedDiscordAvatar returns the stored bytes', () async {
    final seen = <http.Request>[];
    final api = _api(
      seen,
      (_) => http.Response.bytes([1, 2], 200,
          headers: {'content-type': 'image/png'}),
    );
    final fetched = await api.fetchLinkedDiscordAvatar('u-2');
    expect(fetched.bytes, [1, 2]);
    expect(seen.single.url.path, '/users/u-2/links/discord/avatar');
  });

  test('a link and a visit read what an older server leaves out', () {
    final named = LinkedAccount.fromJson(const {
      'provider': 'slack',
      'username': 'U0BEN',
      'display_name': 'Ben',
      'workspace': 'Example Studio',
      'linked_at': 1,
    });
    expect((named.displayName, named.workspace), ('Ben', 'Example Studio'));
    final start = LinkStart.fromJson(const {
      'url': 'https://x.example',
      'expires_in_seconds': 600,
    });
    expect(start.lifetime, const Duration(minutes: 10));
  });
}
