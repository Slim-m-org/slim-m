// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A Space that is read only offers no composer, and no bar of its own either.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/composer/widgets/composer_read_only_bar.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/widgets/read_only_banner_host.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channel_history_harness.dart';

void main() {
  testWidgets('the composer is not offered while the Space is read only', (
    tester,
  ) async {
    var readOnly = false;
    final harness = await mountChannel(
      tester,
      serverSeqs: const [1],
      seededSeqs: const [1],
      answerFirst: (request) async => request.url.path == '/version'
          ? http.Response(
              jsonEncode({
                'name': 'slim-m',
                'version': '0.1.0',
                'protocol': 1,
                'read_only': readOnly,
              }),
              200,
              headers: {'content-type': 'application/json'},
            )
          : null,
    );
    final sendBar = find.byKey(const Key('composer-action-bar'));
    expect(sendBar, findsOneWidget);

    readOnly = true;
    harness.container.invalidate(serverInfoProvider);
    await flush(tester);

    expect(sendBar, findsNothing);
    expect(find.text(ComposerReadOnlyBar.message), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await flush(tester);
  });

  testWidgets('the read only line spans the window', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [readOnlySpaceProvider.overrideWithValue(true)],
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const ReadOnlyBannerHost(child: SizedBox.shrink()),
        ),
      ),
    );

    final banner = find.byKey(const Key('read-only-banner'));
    expect(find.text(readOnlySpaceNotice), findsOneWidget);
    expect(tester.getSize(banner).width, 800);
  });
}
