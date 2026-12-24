// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The warning is never shown for an address other than the one it was found at.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_recheck.dart';
import 'package:slimm_app/src/features/auth/widgets/server_identity_change_gate.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

final _first = Uri.parse('https://first.example');

class _FoundAtFirst extends ServerIdentityChange {
  @override
  Future<IdentityMismatch?> build() async =>
      IdentityMismatch(null, about: _first);
}

void main() {
  for (final (name, server, warns) in [
    ('the same address', _first, true),
    ('another address', Uri.parse('https://second.example'), false),
  ]) {
    testWidgets(
      'a mismatch read at $name ${warns ? 'warns' : 'is not shown'}',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              serverIdentityChangeProvider.overrideWith(_FoundAtFirst.new),
              serverUrlProvider.overrideWithValue(server),
            ],
            child: MaterialApp(
              theme: buildTheme(Brightness.light, AppTokens.light),
              home: const ServerIdentityChangeGate(child: Text('the app')),
            ),
          ),
        );
        await pumpFrames(tester, frames: 30);

        expect(find.text('the app'), warns ? findsNothing : findsOneWidget);
      },
    );
  }
}
