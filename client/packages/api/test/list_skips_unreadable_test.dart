// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A list entry this build cannot read is left out rather than failing the list.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:test/test.dart';

Map<String, dynamic> _message() => {
      'id': 'm',
      'channel_id': 'c',
      'author_id': 'u',
      'seq': 1,
      'content': 'hi',
      'created_at': 1,
      'edited_at': null,
    };

SlimmApi _answering(Object body) => SlimmApi(
      baseUrl: Uri.parse('http://localhost:8080'),
      session: SessionStore(
        tokens: const TokenPair(
          userId: 'u',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      ),
      httpClient: MockClient((_) async => http.Response(jsonEncode(body), 200)),
    );

void main() {
  test('a pin this build cannot read is left out, not the whole list',
      () async {
    final api = _answering([
      {'id': 'broken'},
      {..._message(), 'pinned_at': 42, 'pinned_by': 'u'},
    ]);

    final pins = await api.listPinnedMessages('c');

    expect(pins.map((p) => p.message.id), ['m']);
  });

  test('a saved message this build cannot read is left out too', () async {
    final api = _answering([
      {'id': 'broken'},
      {..._message(), 'saved_at': 7},
    ]);

    final saved = readEach(
      await api.savedMessagesJson(),
      SavedMessage.fromJson,
    );

    expect(saved.map((s) => s.message.id), ['m']);
  });
}
