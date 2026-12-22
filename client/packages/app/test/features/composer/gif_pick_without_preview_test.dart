// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picking a gif whose thumbnail failed to load still attaches it.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/composer/widgets/gif_picker.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Map<String, Object?> _result(String id) => {
  'id': id,
  'title': 'a cat',
  'width': 100,
  'height': 100,
};

Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

void main() {
  testWidgets('a pick with a failed thumbnail still attaches the gif', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final picked = <api.Attachment>[];
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        mockApiOverride((request) async {
          final path = request.url.path;
          final json = {'content-type': 'application/json'};
          if (path == '/gifs/trending') {
            return http.Response(
              jsonEncode({
                'results': [_result('tok-1')],
              }),
              200,
              headers: json,
            );
          }
          if (path == '/gifs/select') {
            return http.Response(
              jsonEncode({
                'id': 'att-1',
                'filename': 'cat.gif',
                'content_type': 'image/gif',
                'size': 3,
                'width': 100,
                'height': 100,
              }),
              201,
              headers: json,
            );
          }
          return http.Response('', 503);
        }),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(body: GifPickerBody(onPicked: picked.add)),
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => find.bySemanticsLabel('Pick: a cat').evaluate().isNotEmpty,
    );

    await tester.tap(find.bySemanticsLabel('Pick: a cat'));
    await _pumpUntil(tester, () => picked.isNotEmpty);

    expect(picked.single.id, 'att-1');
    semantics.dispose();
  });
}
