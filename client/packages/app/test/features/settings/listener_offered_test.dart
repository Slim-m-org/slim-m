// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A managed server without the call listener offers nothing that needs one.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/listener_offered.dart';
import 'package:slimm_app/src/features/settings/providers/settings_index_gates.dart';
import 'package:slimm_app/src/providers/server_info.dart';

bool _leftOut(bool managed) {
  final container = ProviderContainer(
    overrides: [managedServerProvider.overrideWithValue(managed)],
  );
  addTearDown(container.dispose);
  container.listen(spaceSearchEntriesProvider, (_, _) {});
  return container.read(listenerLeftOutProvider);
}

int _entries(bool managed) {
  final container = ProviderContainer(
    overrides: [managedServerProvider.overrideWithValue(managed)],
  );
  addTearDown(container.dispose);
  container.listen(spaceSearchEntriesProvider, (_, _) {});
  return container.read(spaceSearchEntriesProvider).length;
}

void main() {
  test('only a managed server leaves the listener rows out', () {
    expect(_leftOut(true), isTrue);
    expect(_leftOut(false), isFalse);
  });

  test('and then search does not offer them', () {
    expect(_entries(false) - _entries(true), greaterThanOrEqualTo(6));
  });
}
