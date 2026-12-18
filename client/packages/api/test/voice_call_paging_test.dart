// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call history pages back with `before`, and a call lists every
/// transcript it has, falling back to the one an older server names.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

Map<String, Object?> _call(int at, Map<String, Object?> extra) => {
      'started_at': at,
      'ended_at': at + 1,
      'events': <Object>[],
      'canvas': <Object>[],
      ...extra,
    };

SlimmApi _api(List<Object> calls, List<Uri> seen) => SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u1',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient((request) async {
        seen.add(request.url);
        return http.Response(
          jsonEncode({
            'retention_days': 30,
            'canvas_object_count': 0,
            'calls': calls,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );

void main() {
  test('before and limit go out as query parameters', () async {
    final seen = <Uri>[];
    await _api(const [], seen).listVoiceCalls('c', limit: 20, before: 5000);
    expect(seen.single.queryParameters, {'limit': '20', 'before': '5000'});
  });

  test('no before leaves the query alone', () async {
    final seen = <Uri>[];
    await _api(const [], seen).listVoiceCalls('c');
    expect(seen.single.queryParameters, isEmpty);
  });

  test('transcript_ids reads in order and transcript_id is the last', () async {
    final history = await _api([
      _call(1, {
        'transcript_id': 'c',
        'transcript_ids': ['a', 'b', 'c'],
      }),
    ], []).listVoiceCalls('c');
    expect(history.calls.single.transcriptIds, ['a', 'b', 'c']);
    expect(history.calls.single.transcriptId, 'c');
  });

  test('an older server names one transcript and the list holds it', () async {
    final history = await _api([
      _call(1, {'transcript_id': 'only'}),
      _call(2, const {}),
    ], []).listVoiceCalls('c');
    expect(history.calls[0].transcriptIds, ['only']);
    expect(history.calls[1].transcriptIds, isEmpty);
  });
}
