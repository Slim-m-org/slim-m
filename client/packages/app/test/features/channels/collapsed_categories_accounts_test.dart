// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Folded categories are one list for the whole device while every signed-in
/// account holds its own copy, so a save keeps what another account folded.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/channels/providers/collapsed_categories_preference.dart';
import 'package:slimm_app/src/providers/providers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  ProviderContainer account() {
    final c = ProviderContainer(
      overrides: [
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.read(collapsedCategoriesProvider);
    return c;
  }

  Future<Set<String>> stored() async =>
      loadCollapsedCategories(await SharedPreferences.getInstance());

  test('control: one account folds two and both are kept', () async {
    final a = account();
    await pumpEventQueue();
    await a.read(collapsedCategoriesProvider.notifier).toggle('a-news');
    await a.read(collapsedCategoriesProvider.notifier).toggle('a-games');
    expect(await stored(), {'a-news', 'a-games'});
  });

  test('a fold in one account survives a fold in the other', () async {
    final a = account();
    final b = account();
    await pumpEventQueue();
    await a.read(collapsedCategoriesProvider.notifier).toggle('a-news');
    await b.read(collapsedCategoriesProvider.notifier).toggle('b-work');
    expect(await stored(), {'a-news', 'b-work'});
  });
}
