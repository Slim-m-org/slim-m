// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Recovery sends a reset code and a new password, so it must not open for a
/// pinned server that never answered the identity check.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/screens/reset_password_sheet.dart';
import 'package:slimm_app/src/features/auth/widgets/server_identity_confirmation.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

final _server = Uri.parse('https://chat.example');

void main() {
  testWidgets('a pinned server that hangs up never gets the sheet', (
    tester,
  ) async {
    final keyStore = InMemoryKeyStore();
    await keyStore.put(identityHandleFor(_server), 'pinned-key');
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(keyStore),
        probeApiProvider.overrideWithValue(
          (baseUrl) => SlimmApi(
            baseUrl: baseUrl,
            httpClient: MockClient(
              (_) async => throw const SocketException('hung up'),
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    Object? thrown;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Consumer(
            builder: (context, ref, _) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  try {
                    await startAccountRecovery(context, ref, _server);
                  } on Object catch (e) {
                    thrown = e;
                  }
                },
                child: const Text('go'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('go'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));

    expect(thrown, isA<TransportException>());
    expect(find.text('Reset your password'), findsNothing);
  });
}
