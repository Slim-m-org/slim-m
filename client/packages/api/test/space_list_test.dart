// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `/me/space-list` at the HTTP boundary, and the frame that says it changed.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:test/test.dart';

void main() {
  late http.Request sent;
  SlimmApi answering(Object? body) => testApi((request) async {
        sent = request;
        return jsonHttpResponse(body ?? const <String, Object?>{});
      });

  test('asking whether there is one brings no bytes', () async {
    expect(await answering({'revision': 7}).keepsSpaceList(), isTrue);
    expect(sent.method, 'GET');
    expect(sent.url.path, '/me/space-list');
    expect(await answering({'revision': null}).keepsSpaceList(), isFalse);
  });

  test('reading sends the password or the proof, never both by itself',
      () async {
    final api = answering({'sealed': 'AQID', 'revision': 7});
    final kept = await api.openSpaceList(password: 'pw');
    expect(sent.method, 'POST');
    expect(sent.url.path, '/me/space-list/open');
    expect(jsonDecode(sent.body), {'password': 'pw'});
    expect(kept!.sealed, [1, 2, 3]);
    expect(kept.revision, 7);
    await api.openSpaceList(proof: [1, 2, 3]);
    expect(jsonDecode(sent.body), {'proof': 'AQID'});
    final none = answering({'sealed': null, 'revision': null});
    expect(await none.openSpaceList(proof: [1]), isNull);
  });

  test('a start sends the password, a change the revision it replaces',
      () async {
    final api = answering({'revision': 8});
    expect(await api.putSpaceList([1, 2, 3], proof: [4], password: 'pw'), 8);
    expect(sent.method, 'PUT');
    expect(
      jsonDecode(sent.body),
      {'sealed': 'AQID', 'proof': 'BA==', 'password': 'pw'},
    );
    await api.putSpaceList([1, 2, 3], proof: [4], replaces: 8);
    expect(
      jsonDecode(sent.body),
      {'sealed': 'AQID', 'proof': 'BA==', 'replaces': 8},
    );
  });

  test('the frame carries nothing but that it changed', () {
    expect(
      ServerEvent.parse('{"type":"space_list.changed"}'),
      isA<SpaceListChanged>(),
    );
  });
}
