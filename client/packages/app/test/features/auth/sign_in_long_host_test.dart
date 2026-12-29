// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// On a phone the sign-in form shows the Space's address in full.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/auth/screens/sign_in_destination.dart';
import 'package:slimm_app/src/features/auth/widgets/server_identity_chip.dart';
import 'package:slimm_design_system/design_system.dart';

const _host = 'harbour-hikers.slim-m.space';

void main() {
  for (final answered in [false, true]) {
    testWidgets('a long address is not cut (answered: $answered)', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: SizedBox(
              width: 260,
              child: SignInDestination(
                title: 'Create your account',
                host: _host,
                version: answered
                    ? const api.Version(
                        name: 'slim-m',
                        version: '0.1.0',
                        protocol: 1,
                        spaceName: 'Harbour Hikers',
                      )
                    : null,
                status: ServerIdentityStatus.confirmed,
              ),
            ),
          ),
        ),
      );
      final shown = find.byWidgetPredicate(
        // Broken into lines of its own, so the breaks are taken out again.
        (w) =>
            w is RichText &&
            w.text.toPlainText().replaceAll('\n', '').contains(_host),
      );
      // The unseen copy that holds the row's height comes first.
      final line = tester.renderObject<RenderParagraph>(shown.last);
      final lines = line.text.toPlainText().split('\n');
      final address = lines.skipWhile((l) => !l.startsWith('harbour')).toList();
      expect(
        address.skip(1),
        everyElement(startsWith('.')),
        reason: 'a line of the address starts before a dot: $lines',
      );
      expect(line.didExceedMaxLines, isFalse);
      expect(line.overflow, isNot(TextOverflow.ellipsis));
      expect(tester.takeException(), isNull);
    });
  }
}
