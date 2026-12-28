// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The header menu's delete and move-up/down run after their menu has closed.
/// A refused delete lands in a toast; a refused move stays in the category
/// order controller, which the rail shows inline with a retry. The happy paths
/// are covered by `manage_category_sheet_test.dart`; this pins the failures.
library;

import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_order_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_app/src/features/channels/widgets/manage_category_sheet.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/toast_host.dart';

const _general = ChannelCategoryRow(id: 'cat-a', name: 'General', position: 0);
const _voice = ChannelCategoryRow(id: 'cat-b', name: 'Voice', position: 1);

Future<({ProviderContainer container, MessageStore store})> _pump(
  WidgetTester tester, {
  required Widget Function(BuildContext, WidgetRef) button,
  Future<void>? answerAfter,
  List<String>? requests,
}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  for (final c in const [_general, _voice]) {
    await store.upsertCategory(
      api.ChannelCategory(
        id: c.id,
        name: c.name,
        position: c.position,
        createdAt: 0,
      ),
    );
  }
  final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'self',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      ),
      storeProvider.overrideWith((ref) async => store),
      mockApiOverride((request) async {
        requests?.add('${request.method} ${request.url.path}');
        await answerAfter;
        return http.Response('{"error":"nope"}', 500);
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => Center(child: button(context, ref)),
          ),
        ),
      ),
    ),
  );
  return (container: container, store: store);
}

void main() {
  testWidgets('a refused delete is reported and the category stays', (
    tester,
  ) async {
    final r = await _pump(
      tester,
      button: (context, ref) => ElevatedButton(
        onPressed: () => confirmAndDeleteCategory(
          context,
          ProviderScope.containerOf(context),
          _general,
        ),
        child: const Text('delete'),
      ),
    );

    await tester.tap(find.text('delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(r.container.read(toastsProvider).map((t) => t.message), [
      contains('Could not delete the category'),
    ]);
    expect(await r.store.allCategories(), hasLength(2));
    await tester.pump(ToastsController.defaultDuration);
  });

  testWidgets('a delete confirmed after its menu is gone still reaches the '
      'server', (tester) async {
    final menuShown = ValueNotifier(true);
    addTearDown(menuShown.dispose);
    final requests = <String>[];
    await _pump(
      tester,
      requests: requests,
      button: (context, _) => ValueListenableBuilder<bool>(
        valueListenable: menuShown,
        builder: (context, shown, _) => shown
            ? Consumer(
                builder: (context, ref, _) => ElevatedButton(
                  onPressed: () => confirmAndDeleteCategory(
                    context,
                    ProviderScope.containerOf(context),
                    _general,
                  ),
                  child: const Text('delete'),
                ),
              )
            : const SizedBox.shrink(),
      ),
    );

    await tester.tap(find.text('delete'));
    await pumpFrames(tester);
    menuShown.value = false;
    await pumpFrames(tester);
    await tester.tap(find.text('Delete'));
    await pumpFrames(tester);

    expect(tester.takeException(), isNull);
    expect(requests, contains('DELETE /categories/cat-a'));
    await tester.pump(ToastsController.defaultDuration);
  });

  testWidgets('a refused move answered after the header is gone still '
      'reaches the rail', (tester) async {
    final answer = Completer<void>();
    final r = await _pump(
      tester,
      answerAfter: answer.future,
      button: (context, ref) => ElevatedButton(
        onPressed: () =>
            moveCategoryAndReport(context, [_general, _voice], _voice, -1),
        child: const Text('move'),
      ),
    );

    await tester.tap(find.text('move'));
    await tester.pump();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: r.container,
        child: const SizedBox.shrink(),
      ),
    );
    answer.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );

    expect(tester.takeException(), isNull);
    expect(
      r.container.read(categoryOrderControllerProvider).error,
      contains('Could not reorder categories'),
    );
  });

  testWidgets('a refused move is held for the rail, never a SnackBar', (
    tester,
  ) async {
    final r = await _pump(
      tester,
      button: (context, ref) => ElevatedButton(
        onPressed: () =>
            moveCategoryAndReport(context, [_general, _voice], _voice, -1),
        child: const Text('move'),
      ),
    );

    await tester.tap(find.text('move'));
    await tester.pumpAndSettle();

    expect(errorToasts(tester), isEmpty);
    expect(
      r.container.read(categoryOrderControllerProvider).error,
      contains('Could not reorder categories'),
    );
  });
}
