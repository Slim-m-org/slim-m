// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

void main() {
  for (final token in ['fresh', 'lapsed']) {
    test('the role of an invite is named with a $token access token', () async {
      final asked = <String>[];
      final api = SlimmApi(
        baseUrl: Uri.parse('https://first.example'),
        session: SessionStore(
          tokens: TokenPair(
            userId: 'ann',
            accessToken: token,
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
        httpClient: MockClient((r) async {
          asked.add(r.url.path);
          if (r.url.path == '/auth/refresh') {
            return http.Response(
              jsonEncode({
                'user_id': 'ann',
                'access_token': 'fresh',
                'refresh_token': 'r2',
                'access_expires_at': 9999999999999,
              }),
              200,
            );
          }
          final isMember = r.headers['authorization'] == 'Bearer fresh';
          // As the server: the invite check takes a stale session for a stranger, other calls refuse it.
          if (r.url.path == '/me') {
            return isMember
                ? http.Response('{}', 200)
                : http.Response('{"error":"invalid credentials"}', 401);
          }
          return http.Response(
            jsonEncode({
              'usable': true,
              'community': {
                'name': 'First',
                'member_count': 3,
                if (isMember) 'role_name': 'Team',
              },
            }),
            200,
          );
        }),
      );
      addTearDown(api.close);

      final check = await api.checkInviteAsMember('abc') as InviteUsable;

      expect(check.community.roleName, 'Team', reason: '$asked');
    });
  }
}
