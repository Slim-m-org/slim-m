// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// With something stored, the home shows at once whatever the connection does,
/// says it is offline, and keeps the person signed in.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_failure.dart';

import '../../support/offline_world.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

/// Not hit-testable while the boot splash covers the home.
bool _reachable(String text) =>
    find.text(text).hitTestable().evaluate().isNotEmpty;

Future<void> _at(WidgetTester tester, Duration wait) async {
  await tester.pump(wait);
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  for (final size in [_phone, _desktop]) {
    for (final mood in [
      ServerMood.hang,
      ServerMood.slow,
      ServerMood.dropHalf,
      ServerMood.gone,
    ]) {
      testWidgets('${size.width.toInt()} ${mood.name}: stored home in 1 s', (
        tester,
      ) async {
        final app = OfflineApp(OfflineServer(mood));
        await app.boot(tester, size: size);

        await _at(tester, const Duration(seconds: 1));
        expect(_reachable('general'), isTrue);

        await _at(tester, const Duration(seconds: 9));
        expect(find.text(offlineWithStoredSentence), findsOneWidget);
        expect(_reachable('general'), isTrue);

        await _at(tester, const Duration(minutes: 2));
        expect(find.text('Still connecting'), findsNothing);
        expect(app.container.read(sessionProvider).isSignedIn, isTrue);
        await app.close(tester);
      });
    }
  }

  testWidgets('a phone with nothing stored still holds the splash', (
    tester,
  ) async {
    final app = OfflineApp(OfflineServer(), stored: false);
    await app.boot(tester);
    await _at(tester, const Duration(seconds: 21));

    expect(find.text('Still connecting'), findsOneWidget);
    expect(find.text(offlineWithStoredSentence), findsNothing);
    await app.close(tester);
  });
}
